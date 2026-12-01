# shellcheck shell=bash
# Helm releases in the order of the architecture (§4): operators → secrets → external
# storages → storages → observability stores → collectors → Grafana and dashboards.

declare -A HELM_REPOS=(
  [strimzi]=https://strimzi.io/charts/
  [cnpg]=https://cloudnative-pg.github.io/charts
  [seaweedfs]=https://seaweedfs.github.io/seaweedfs/helm
  [vm]=https://victoriametrics.github.io/helm-charts/
  [prometheus-community]=https://prometheus-community.github.io/helm-charts
  [vector]=https://helm.vector.dev
  [grafana-community]=https://grafana-community.github.io/helm-charts
  [traefik]=https://traefik.github.io/charts
  [jetstack]=https://charts.jetstack.io
)

# Release versions derived from the configuration, for the summary.
RELEASES=()

helm_repos() {
  local name
  for name in "${!HELM_REPOS[@]}"; do
    retry 3 10 helm repo add --force-update "$name" "${HELM_REPOS[$name]}" >/dev/null ||
      die "$E_DEPLOY" "failed to add chart repository $name"
  done
  retry 3 15 helm repo update >/dev/null || die "$E_DEPLOY" "helm repo update failed"
}

# chart_tarball <chart> <version> — the file of a chart from a repository, downloaded with retries into
# the work directory, next to the other downloads of a run. A download is the part of a release that
# fails on a bad network and does not depend on the cluster, so it is repeated; the release itself is
# not: its rollout keeps its timeout (R37). The path is left in CHART_TARBALL; code 1 on failure, with
# the reason of helm in CHART_ERROR.
chart_tarball() {
  local chart=$1 version=$2
  local repo=${chart%%/*} name=${chart##*/}
  local dir=$WORK_DIR/charts/$repo
  local file=$dir/$name-$version.tgz tmp pulled answer
  CHART_TARBALL=$file CHART_ERROR=
  [[ -f $file ]] && return 0
  mkdir -p "$dir"
  tmp=$(mktemp -d "$dir/pull.XXXXXX")
  local error=
  if ! retry 3 10 helm pull "$chart" --version "$version" --destination "$tmp" >"$tmp/pull.log" 2>&1; then
    answer=$(log_tail "$tmp/pull.log" 1)
    error="failed to download chart $chart $version: ${answer:-no answer of helm}"
  else
    # The file is named after the chart, and a chart such as strimzi names it its own way: take what
    # the download left, not the name it should have.
    pulled=$(find "$tmp" -maxdepth 1 -name '*.tgz' -print -quit)
    if [[ -z $pulled ]]; then
      error="failed to download chart $chart $version: nothing was written to $dir"
    elif ! mv -f "$pulled" "$file" 2>/dev/null; then
      error="failed to download chart $chart $version: cannot move $pulled to $file"
    fi
  fi
  rm -rf "$tmp"
  if [[ -n $error ]]; then
    CHART_ERROR=$error
    return 1
  fi
}

# release <release> <ns> <chart> <version|-> <values file|-> [helm arguments…]
release() {
  local name=$1 ns=$2 chart=$3 version=$4 values=$5
  shift 5
  local chart_src=$chart
  # The chart of a repository is downloaded first: a failed download is reported here, with the reason
  # of helm, instead of a release that was not deployed.
  if [[ $version != - ]]; then
    if chart_tarball "$chart" "$version"; then
      chart_src=$CHART_TARBALL
    else
      RESULT_FAILED+=("$name")
      die "$E_DEPLOY" "release $name: $CHART_ERROR"
    fi
  fi
  # The file of the chart carries its version, the directory of a local chart has nothing to pin.
  local args=(upgrade --install "$name" "$chart_src" -n "$ns" --wait --timeout "$HELM_TIMEOUT")
  [[ $values != - ]] && args+=(-f "$ROOT/values/$values")
  if [[ $version == - ]]; then log "release $name (local chart)"; else log "release $name ($chart $version)"; fi
  if ! run_cmd hm "${args[@]}" "$@" >"$RUN_DIR/helm-$name.log" 2>&1; then
    RESULT_FAILED+=("$name")
    # The reason stays in the log of the release; its last lines go into the run log too, because on a
    # CI runner and in a closed terminal nobody reads the file.
    local reason
    while read -r reason; do warn "release $name: $reason"; done < <(log_tail "$RUN_DIR/helm-$name.log")
    die "$E_DEPLOY" "release $name was not deployed, see $RUN_DIR/helm-$name.log"
  fi
  RELEASES+=("$name $version")
  RESULT_UPDATED+=("$name")
}

# release_local <release> <ns> <chart directory> [helm arguments…] — a release
# of a local chart; the summary shows the version as "local".
release_local() {
  local name=$1 ns=$2 chart=$3
  shift 3
  release "$name" "$ns" "$chart" - - "$@"
  RELEASES[-1]="$name local"
}

# uninstall_if_present <release> <ns> — for what the configuration has switched off.
uninstall_if_present() {
  if hm status "$1" -n "$2" >/dev/null 2>&1; then
    log "removing release $1: the configuration turns it off"
    hm uninstall "$1" -n "$2" --wait --timeout "$HELM_TIMEOUT" >/dev/null ||
      die "$E_DEPLOY" "failed to remove release $1"
  fi
}

wait_crd() {
  kc wait --for=condition=Established "crd/$1" --timeout=120s >/dev/null ||
    die "$E_DEPLOY" "CRD $1 is not registered"
}

deploy_operators() {
  local ns=$NS_STORAGES
  if [[ $KAFKA_MODE == internal ]]; then
    release strimzi "$ns" strimzi/strimzi-kafka-operator "$STRIMZI_CHART_VERSION" strimzi.yaml
    wait_crd kafkas.kafka.strimzi.io
    wait_crd kafkanodepools.kafka.strimzi.io
  fi
  if [[ $POSTGRES_MODE == internal ]]; then
    release cnpg "$ns" cnpg/cloudnative-pg "$CNPG_CHART_VERSION" cnpg.yaml
    wait_crd clusters.postgresql.cnpg.io
  fi
}

storages_args() {
  local args=(
    --set "postgres.mode=$POSTGRES_MODE" --set "kafka.mode=$KAFKA_MODE" --set "s3.mode=$S3_MODE"
    --set-string "postgres.image=$POSTGRES_IMAGE" --set-string "kafka.version=$KAFKA_VERSION"
    --set "postgres.storage=$PG_STORAGE" --set "kafka.storage=$KAFKA_STORAGE"
    --set-string "postgres.database=$PG_DATABASE" --set-string "postgres.owner=$PG_USER"
  )
  printf '%s\n' "${args[@]}"
  external_values
}

deploy_storages() {
  local ns=$NS_STORAGES args
  if [[ $S3_MODE == internal ]]; then
    release seaweedfs "$ns" seaweedfs/seaweedfs "$SEAWEEDFS_CHART_VERSION" seaweedfs.yaml \
      --set "allInOne.data.size=$S3_STORAGE" --set-string "allInOne.s3.createBuckets[0].name=$S3_BUCKET"
  else
    uninstall_if_present seaweedfs "$ns"
  fi
  mapfile -t args < <(storages_args)
  release storages "$ns" "$ROOT/charts/hammurapi-storages" - - "${args[@]}"
  RELEASES[-1]="storages local"
  if [[ $KAFKA_MODE == internal ]]; then
    log "waiting for Kafka"
    kc -n "$ns" wait kafka/hammurapi --for=condition=Ready --timeout="$HELM_TIMEOUT" >/dev/null ||
      die "$E_DEPLOY" "Kafka did not become Ready"
  else
    uninstall_if_present strimzi "$ns"
  fi
  if [[ $POSTGRES_MODE == internal ]]; then
    log "waiting for Postgres"
    kc -n "$ns" wait cluster.postgresql.cnpg.io/hammurapi-pg --for=condition=Ready --timeout="$HELM_TIMEOUT" >/dev/null ||
      die "$E_DEPLOY" "Postgres did not become Ready"
  else
    uninstall_if_present cnpg "$ns"
  fi
}

# vmagent_scrape_values <file> — scrape jobs of the current configuration (R8).
vmagent_scrape_values() {
  {
    printf 'config:\n  scrape_configs:\n'
    cat "$ROOT/values/scrape/base.yaml"
    # Hammurapi (FTR.HMR.INFRA-0002): not required by the checks until it is installed.
    cat "$ROOT/values/scrape/hammurapi.yaml"
    [[ $KAFKA_MODE == internal ]] && cat "$ROOT/values/scrape/kafka.yaml"
    [[ $POSTGRES_MODE == internal ]] && cat "$ROOT/values/scrape/postgres.yaml"
    [[ $S3_MODE == internal ]] && cat "$ROOT/values/scrape/s3.yaml"
    [[ $KAFKA_MODE == internal || $POSTGRES_MODE == internal ]] && cat "$ROOT/values/scrape/operators.yaml"
    true
  } >"$1"
}

# stage_dashboards <directory> — a copy of the dashboards chart with JSON from dashboards/.
stage_dashboards() {
  local dir=$1
  rm -rf "$dir"
  mkdir -p "$dir"
  cp -r "$ROOT/charts/hammurapi-dashboards/." "$dir/"
  mkdir -p "$dir/files"
  cp "$ROOT"/dashboards/*.json "$dir/files/"
  # The MCP dashboard ships in their chart (repository mcps).
  if mcp_enabled; then
    mcp_load
    cp "$MCP_CHART_DIR/files/dashboard.json" "$dir/files/mcp.json"
  fi
}

# remove_observability — OBSERVABILITY=false (R17). The volumes of metrics and logs stay; those of Grafana
# go with its release, so its secrets go too.
remove_observability() {
  local rel
  for rel in dashboards grafana vector vmagent node-exporter kube-state-metrics victoria-logs victoria-metrics; do
    uninstall_if_present "$rel" "$NS_OBSERVABILITY"
  done
  kc -n "$NS_OBSERVABILITY" delete secret grafana-admin grafana-github-oauth grafana-oidc-oauth "$GRAFANA_TLS_SECRET" --ignore-not-found >/dev/null 2>&1 ||
    warn "failed to delete the secrets of Grafana in $NS_OBSERVABILITY"
}

deploy_observability() {
  local ns=$NS_OBSERVABILITY
  if ! observability_enabled; then
    remove_observability
    return 0
  fi
  release victoria-metrics "$ns" vm/victoria-metrics-single "$VM_SINGLE_CHART_VERSION" victoria-metrics.yaml \
    --set-string "server.retentionPeriod=$VM_RETENTION" --set "server.persistentVolume.size=$VM_STORAGE"
  release victoria-logs "$ns" vm/victoria-logs-single "$VL_SINGLE_CHART_VERSION" victoria-logs.yaml \
    --set-string "server.retentionPeriod=$VL_RETENTION" --set "server.persistentVolume.size=$VL_STORAGE"
  release kube-state-metrics "$ns" prometheus-community/kube-state-metrics "$KSM_CHART_VERSION" kube-state-metrics.yaml
  release node-exporter "$ns" prometheus-community/prometheus-node-exporter "$NODE_EXPORTER_CHART_VERSION" node-exporter.yaml
  vmagent_scrape_values "$RUN_DIR/vmagent-scrape.yaml"
  release vmagent "$ns" vm/victoria-metrics-agent "$VMAGENT_CHART_VERSION" vmagent.yaml -f "$RUN_DIR/vmagent-scrape.yaml"
  release vector "$ns" vector/vector "$VECTOR_CHART_VERSION" vector.yaml
  # Public access: Ingress of Grafana and sign-in through GitHub (FTR.HMR.INFRA-0002, R20).
  local grafana_public=()
  if public_enabled; then
    grafana_public_values "$RUN_DIR/grafana-public.yaml"
    grafana_public=(-f "$RUN_DIR/grafana-public.yaml")
  fi
  release grafana "$ns" grafana-community/grafana "$GRAFANA_CHART_VERSION" grafana.yaml \
    --set-string "grafana\.ini.plugins.preinstall_sync=victoriametrics-logs-datasource@$VL_PLUGIN_VERSION" \
    --set "persistence.size=$GRAFANA_STORAGE" "${grafana_public[@]}"
  stage_dashboards "$WORK_DIR/hammurapi-dashboards"
  release_local dashboards "$ns" "$WORK_DIR/hammurapi-dashboards"
}

deploy_all() {
  step deploy
  # R3 FTR.NAB.CMN-0006: the memory budget of MCP servers, before any change to the stand
  mcp_preflight
  ensure_namespace "$NS_STATE"
  helm_repos
  deploy_operators
  ensure_secrets
  ensure_public_secrets
  check_external
  public_prepare
  grafana_oidc_prepare
  step deploy
  deploy_storages
  deploy_observability
  deploy_public
  deploy_mcp
  step deploy
  ok "all releases are deployed"
}

# release_field <TAG|COMMIT> — the value of the file RELEASE of an unpacked archive, or nothing. A working copy
# tells its version through git: a RELEASE left there from an archive is ignored.
release_field() {
  [[ ! -e $ROOT/.git && -f $ROOT/RELEASE ]] || return 0
  sed -n "s/^$1=//p" "$ROOT/RELEASE" | head -1
}

# installer_version — the tag of this code, or dev. In an archive RELEASE comes before git: unpacked inside
# another working copy, git would report that one.
installer_version() {
  local tag=${INFRA_TAG:-}
  [[ -n $tag ]] || tag=$(release_field TAG)
  [[ -n $tag ]] || tag=$(git -C "$ROOT" describe --tags --exact-match 2>/dev/null) || true
  echo "${tag:-dev}"
}

# write_version — the deployed tag and commit in a ConfigMap (R18). Prod has no
# git checkout (the workflow unpacks the tag), so they come in INFRA_TAG and
# INFRA_COMMIT; a git working copy provides them itself, and the release archive in its
# file RELEASE (FTR.INFRA.INST-0001 R7).
write_version() {
  local tag commit
  tag=$(installer_version)
  commit=${INFRA_COMMIT:-$(release_field COMMIT)}
  [[ -n $commit ]] || commit=$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null) || commit=unknown
  commit=${commit:0:7}
  # The pins of update --to stay (FTR.INFRA.INST-0001 R23).
  local pinned
  pinned=$(pinned_versions) || exit
  kc -n "$NS_STATE" create configmap "$STATE_VERSION_CM" \
    --from-literal="tag=$tag" --from-literal="commit=$commit" \
    --from-literal="deployedAt=$(now_utc)" --from-literal="deployedBy=${DEPLOYED_BY:-$(id -un)}" \
    --from-literal="pinned=$pinned" --dry-run=client -o yaml | apply_stdin
  DEPLOYED_TAG=$tag
}
