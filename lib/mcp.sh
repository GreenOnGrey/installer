# shellcheck shell=bash disable=SC2016
# SC2016: probe scripts are in single quotes on purpose: they run inside containers.
# MCP servers of the stand (FTR.NAB.CMN-0006, FTR.INFRA.MCPS-0001, tech §2): document conversion, web search,
# read-only Yandex Mail, and the personal servers of the company systems — Jira, Confluence, GitLab,
# ClickHouse. Each is enabled by its own option; namespace $NS_MCP,
# one release mcp-servers: the chart and server descriptions come from a release of mcps. Keys are generated on the first `up` and kept only
# in secrets of the namespace.

MCP_RELEASE=mcp-servers
# The address of a company system: one regular expression for the checks of install and the questions of the wizard.
MCP_URL_RE='^https?://[^/[:space:]]+(/[^[:space:]]*)?$'

# --- Server properties: descriptions from the chart mcp-servers of repository mcps ---

MCP_SERVERS=()
# chart value enabling a server; MCP service and port; Deployments (readiness in status)
declare -gA MCP_VALUES_KEY=() MCP_SERVICE=() MCP_DEPLOYMENTS=()
# secrets `up` creates for a server; their values come from the configuration (`configSecrets` of the description);
# the platform access key, only for platform servers
declare -gA MCP_SECRETS=() MCP_CONFIG_SECRETS=() MCP_KEY_SECRET=()
# tools the check expects in tools/list
declare -gA MCP_WANT_TOOLS=()
# OAuth of personal servers, their personal token and hints for the Nabu catalog entry (creds)
declare -gA MCP_OAUTH=() MCP_TOKEN=() MCP_CATALOG_HINT=()
# number of tools from the check results (status)
declare -gA MCP_TOOL_COUNT=()
MCP_LOADED=0

# mcp_opt <server> — the option name: yandex-mail → MCP_YANDEX_MAIL.
mcp_opt() { local s=${1^^}; echo "MCP_${s//-/_}"; }

# mcp_on <server> — the server is enabled.
mcp_on() {
  local o
  o=$(mcp_opt "$1")
  [[ " ${MCP_OPTIONS[*]} " == *" $o "* && ${!o:-false} == true ]]
}

# mcp_option_names — enabling options (load_config). No server list is needed here:
# the configuration is validated before Helm exists. A new server's option goes in the config file.
mcp_option_names() { printf '%s\n' "${MCP_OPTIONS[@]}"; }

mcp_enabled() {
  local o
  while read -r o; do
    [[ ${!o:-false} == true ]] && return 0
  done < <(mcp_option_names)
  return 1
}

# mcp_fetch_chart — the directory of the pinned chart: MCP_CHART_DIR or the release cache.
# The pull is anonymous: the package is public and a registry login may be stale. status and creds
# run without the up lock, so each run has its own temporary directory. On failure: code 1,
# with the reason in MCP_FETCH_ERROR.
mcp_fetch_chart() {
  [[ -n ${MCP_CHART_DIR:-} ]] && return 0
  local cache=$ROOT/.cache/mcp-servers-$MCP_CHART_VERSION tmp
  if [[ ! -f $cache/Chart.yaml ]]; then
    mkdir -p "$ROOT/.cache"
    tmp=$(mktemp -d "$ROOT/.cache/pull.XXXXXX")
    if ! MCP_FETCH_ERROR=$(retry 3 10 helm pull "$MCP_CHART_REPO" --version "$MCP_CHART_VERSION" --untar --untardir "$tmp" \
      --registry-config "$tmp/registry.json" 2>&1); then
      rm -rf "$tmp"
      MCP_FETCH_ERROR="failed to download chart $MCP_CHART_REPO $MCP_CHART_VERSION: $(tail -1 <<<"$MCP_FETCH_ERROR")"
      return 1
    fi
    # A parallel run may have finished first: its directory is ready.
    mv -T "$tmp/mcp-servers" "$cache" 2>/dev/null || true
    rm -rf "$tmp"
  fi
  MCP_CHART_DIR=$cache
}

# mcp_try_load — server descriptions from the chart; code 1 if the chart is unavailable. While no
# server is enabled, the chart is not needed.
mcp_try_load() {
  ((MCP_LOADED)) && return 0
  mcp_enabled || return 0
  mcp_fetch_chart || return 1
  local f srv o known=" "
  MCP_SERVERS=()
  for f in "$MCP_CHART_DIR"/files/servers/*.json; do
    if [[ ! -f $f ]]; then
      MCP_FETCH_ERROR="chart $MCP_CHART_DIR has no server descriptions"
      return 1
    fi
    srv=$(basename "$f" .json)
    MCP_SERVERS+=("$srv")
    known+="$(mcp_opt "$srv") "
    MCP_VALUES_KEY[$srv]=$(jq -r .valuesKey "$f")
    MCP_SERVICE[$srv]=$(jq -r .service "$f")
    MCP_DEPLOYMENTS[$srv]=$(jq -r '.deployments | join(" ")' "$f")
    MCP_SECRETS[$srv]=$(jq -r '.secrets | join(" ")' "$f")
    MCP_CONFIG_SECRETS[$srv]=$(jq -c '.configSecrets // []' "$f")
    MCP_KEY_SECRET[$srv]=$(jq -r '.keySecret // empty' "$f")
    MCP_WANT_TOOLS[$srv]=$(jq -r '.wantTools | join(" ")' "$f")
    MCP_OAUTH[$srv]=$(jq -c '.oauth // empty' "$f")
    MCP_TOKEN[$srv]=$(jq -c '.token // empty' "$f")
    MCP_CATALOG_HINT[$srv]=$(jq -c '.catalogHint // empty' "$f")
  done
  # An enabled option without a server is a typo, or the server left the chart.
  while read -r o; do
    if [[ ${!o:-false} == true && $known != *" $o "* ]]; then
      MCP_FETCH_ERROR="$o: chart mcp-servers $MCP_CHART_VERSION has no such server"
      MCP_FETCH_CODE=$E_USAGE
      return 1
    fi
  done < <(mcp_option_names)
  MCP_LOADED=1
}

# mcp_load — the same, but an install cannot continue without the chart.
mcp_load() { mcp_try_load || die "${MCP_FETCH_CODE:-$E_DEPLOY}" "$MCP_FETCH_ERROR"; }

# mcp_enabled_list — enabled servers, one per line.
mcp_enabled_list() {
  local s
  mcp_load
  for s in "${MCP_SERVERS[@]}"; do if mcp_on "$s"; then echo "$s"; fi; done
}

mcp_url() { mcp_load; echo "http://${MCP_SERVICE[$1]%%:*}.$NS_MCP.svc:${MCP_SERVICE[$1]##*:}/mcp"; }

mcp_mode() { mcp_load; if [[ -n ${MCP_KEY_SECRET[$1]:-} ]]; then echo platform; else echo personal; fi; }

# validate_mcp_config — options and parameters of servers (R1).
validate_mcp_config() {
  local o
  while read -r o; do
    case ${!o:-false} in
      true | false) ;;
      *) die "$E_USAGE" "$o must be true or false, not '${!o}'" ;;
    esac
  done < <(mcp_option_names)
  if ! [[ $MCP_DOCLING_MAX_MB =~ ^[0-9]+$ ]] || ((MCP_DOCLING_MAX_MB < 1 || MCP_DOCLING_MAX_MB > 200)); then
    die "$E_USAGE" "MCP_DOCLING_MAX_MB: a whole number of megabytes from 1 to 200"
  fi
  # FTR.INFRA.MCPS-0003 R2, R3: the address of the DeepSeek API. The key itself is a secret: it comes from the
  # environment or MCP_SEARCH_KEY_FILE (secret_value), never from the config file (SECRET_KEYS).
  if [[ ${MCP_SEARCH:-false} == true ]]; then
    [[ -z ${MCP_SEARCH_KEY:-} || ${MCP_SEARCH_KEY} != *[[:space:]]* ]] ||
      die "$E_USAGE" "MCP_SEARCH_KEY: the key must not contain spaces"
    [[ -z ${MCP_SEARCH_URL:-} || ${MCP_SEARCH_URL} =~ ^https://[^/[:space:]]+(/[^[:space:]]*)?$ ]] ||
      die "$E_USAGE" "MCP_SEARCH_URL: an https:// address of the DeepSeek API, such as https://api.deepseek.com"
  fi
  # R21: the networks of the company the servers reach besides the internet (a site of the company network).
  local cidr='([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}'
  [[ -z ${MCP_EGRESS_ALLOW:-} || ${MCP_EGRESS_ALLOW} =~ ^$cidr(,$cidr)*$ ]] ||
    die "$E_USAGE" "MCP_EGRESS_ALLOW: CIDRs separated by commas, such as 10.20.30.0/24, not '$MCP_EGRESS_ALLOW'"
  validate_personal_mcp
}

# validate_personal_mcp — the settings of the personal servers (FTR.INFRA.MCPS-0001 R4): an enabled server
# needs the address of its system; Cloud of Atlassian needs the cloud id of the site.
validate_personal_mcp() {
  local srv param url mode cloud_id
  for srv in jira confluence; do
    param="MCP_${srv^^}"
    [[ ${!param:-false} == true ]] || continue
    url="MCP_${srv^^}_URL" mode="MCP_${srv^^}_AUTH_MODE" cloud_id="MCP_${srv^^}_CLOUD_ID"
    [[ ${!url} =~ $MCP_URL_RE ]] || die "$E_USAGE" "$url: the http(s):// address of ${srv}, not '${!url}'"
    [[ ${!mode} == cloud || ${!mode} == dc ]] || die "$E_USAGE" "$mode must be cloud or dc, not '${!mode}'"
    [[ ${!mode} != cloud || -n ${!cloud_id} ]] ||
      die "$E_USAGE" "$cloud_id: the cloud id of the Atlassian site, it is required for auth mode cloud"
  done
  if [[ ${MCP_GITLAB:-false} == true ]]; then
    [[ ${MCP_GITLAB_URL} =~ $MCP_URL_RE ]] ||
      die "$E_USAGE" "MCP_GITLAB_URL: the http(s):// address of GitLab, not '$MCP_GITLAB_URL'"
  fi
  if [[ ${MCP_CLICKHOUSE:-false} == true ]]; then
    [[ -n ${MCP_CLICKHOUSE_HOST} ]] || die "$E_USAGE" "MCP_CLICKHOUSE_HOST: the host of ClickHouse is required"
    [[ ${MCP_CLICKHOUSE_HOST} =~ ^[A-Za-z0-9._-]+$ ]] ||
      die "$E_USAGE" "MCP_CLICKHOUSE_HOST: a host name or an address, not '$MCP_CLICKHOUSE_HOST'"
    if ! [[ ${MCP_CLICKHOUSE_PORT} =~ ^[0-9]+$ ]] || ((MCP_CLICKHOUSE_PORT < 1 || MCP_CLICKHOUSE_PORT > 65535)); then
      die "$E_USAGE" "MCP_CLICKHOUSE_PORT: a port from 1 to 65535, not '$MCP_CLICKHOUSE_PORT'"
    fi
    # a boolean MCP_* key would read as a server option: the scheme is a word, not a flag
    [[ ${MCP_CLICKHOUSE_SCHEME} == https || ${MCP_CLICKHOUSE_SCHEME} == http ]] ||
      die "$E_USAGE" "MCP_CLICKHOUSE_SCHEME must be https or http, not '$MCP_CLICKHOUSE_SCHEME'"
  fi
  # FTR.INFRA.MCPS-0002: the master of Greenplum, its database and the mode of SSL.
  if [[ ${MCP_GREENPLUM:-false} == true ]]; then
    [[ -n ${MCP_GREENPLUM_HOST} ]] || die "$E_USAGE" "MCP_GREENPLUM_HOST: the master of Greenplum is required"
    [[ ${MCP_GREENPLUM_HOST} =~ ^[A-Za-z0-9._-]+$ ]] ||
      die "$E_USAGE" "MCP_GREENPLUM_HOST: a host name or an address, not '$MCP_GREENPLUM_HOST'"
    if ! [[ ${MCP_GREENPLUM_PORT} =~ ^[0-9]+$ ]] || ((MCP_GREENPLUM_PORT < 1 || MCP_GREENPLUM_PORT > 65535)); then
      die "$E_USAGE" "MCP_GREENPLUM_PORT: a port from 1 to 65535, not '$MCP_GREENPLUM_PORT'"
    fi
    [[ -n ${MCP_GREENPLUM_DATABASE} ]] || die "$E_USAGE" "MCP_GREENPLUM_DATABASE: the database of Greenplum is required"
    [[ ${MCP_GREENPLUM_DATABASE} =~ ^[A-Za-z0-9_]+$ ]] ||
      die "$E_USAGE" "MCP_GREENPLUM_DATABASE: a database name, not '$MCP_GREENPLUM_DATABASE'"
    case ${MCP_GREENPLUM_SSLMODE} in
      disable|allow|prefer|require|verify-ca|verify-full) ;;
      *) die "$E_USAGE" "MCP_GREENPLUM_SSLMODE must be disable, allow, prefer, require, verify-ca or verify-full, not '$MCP_GREENPLUM_SSLMODE'" ;;
    esac
  fi
  [[ -z ${MCP_CA_SECRET:-} || ${MCP_CA_SECRET} =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]] ||
    die "$E_USAGE" "MCP_CA_SECRET: the name of a Secret of the namespace $NS_MCP, not '$MCP_CA_SECRET'"
}

# require_mcp_secrets — a secret whose value comes from the configuration must have that value or already exist
# in the cluster: a repeated `up` without the parameter keeps the key, as every other secret does. Runs before the
# namespace is created, so a missing key changes nothing (FTR.INFRA.MCPS-0003 R2).
require_mcp_secrets() {
  local srv name key option value
  mcp_load
  while read -r srv; do
    while IFS=$'\t' read -r name key option; do
      [[ -n $name ]] || continue
      value=$(secret_value "$option")
      [[ -n $value ]] && continue
      kc -n "$NS_MCP" get secret "$name" >/dev/null 2>&1 && continue
      die "$E_USAGE" "$option: $(mcp_opt "$srv")=true needs the key of secret $name: set $option or ${option}_FILE"
    done < <(jq -r '.[] | [.secret, .key, .option] | @tsv' <<<"${MCP_CONFIG_SECRETS[$srv]:-[]}")
  done < <(mcp_enabled_list)
}

# mcp_helm_args — enabling servers and configuration parameters. Images and their versions
# are in the values of the chart pinned by MCP_CHART_VERSION.
mcp_helm_args() {
  local srv args=()
  mcp_load
  for srv in "${MCP_SERVERS[@]}"; do
    printf '%s\n' --set "${MCP_VALUES_KEY[$srv]}.enabled=$(mcp_on "$srv" && echo true || echo false)"
  done
  args=(--set "docling.serve.maxFileMB=$MCP_DOCLING_MAX_MB")
  # an empty address keeps the default of the chart; validate_mcp_config checked the scheme
  [[ -z ${MCP_SEARCH_URL:-} ]] || args+=(--set-string "search.url=$MCP_SEARCH_URL")
  printf '%s\n' "${args[@]}" --set-string "s3.namespace=$NS_STORAGES"
  # FTR.INFRA.INST-0001 R21: the networks of the company besides the internet — the private ranges are closed to
  # the servers. The web search of FTR.INFRA.MCPS-0003 does not read such networks: it goes through DeepSeek, so
  # the list only opens the policy and no longer changes the search.
  if [[ -n ${MCP_EGRESS_ALLOW:-} ]]; then
    printf '%s\n' --set-json "egressAllow=$(tr ',' '\n' <<<"$MCP_EGRESS_ALLOW" | sed '/^$/d' | jq -Rnc '[inputs]')"
  fi
  # FTR.INFRA.MCPS-0001 R4: the address of a company system is a setting of the stand, not of a user.
  mcp_personal_args
}

# mcp_ca_arg <valuesKey> — the Secret of the company CA, when the operator named one.
mcp_ca_arg() { [[ -z ${MCP_CA_SECRET:-} ]] || printf '%s\n' --set-string "$1.caSecret=$MCP_CA_SECRET"; }

# mcp_atlassian_arg <server> <valuesKey> — the values of Jira or Confluence: address, mode of access, cloud id.
mcp_atlassian_arg() {
  local srv=$1 key=$2 url mode cloud_id
  url="MCP_${srv^^}_URL" mode="MCP_${srv^^}_AUTH_MODE" cloud_id="MCP_${srv^^}_CLOUD_ID"
  printf '%s\n' --set-string "$key.url=${!url}" --set-string "$key.authMode=${!mode}" --set-string "$key.cloudId=${!cloud_id}"
  mcp_ca_arg "$key"
}

# mcp_personal_args — values of the personal servers: the address of a system and the certificate of a private CA.
mcp_personal_args() {
  local srv
  for srv in jira confluence; do
    mcp_on "$srv" && mcp_atlassian_arg "$srv" "${MCP_VALUES_KEY[$srv]}"
  done
  if mcp_on gitlab; then
    printf '%s\n' --set-string "gitlab.url=$MCP_GITLAB_URL"
    mcp_ca_arg gitlab
  fi
  if mcp_on clickhouse; then
    local secure=false
    [[ $MCP_CLICKHOUSE_SCHEME == https ]] && secure=true
    printf '%s\n' --set-string "clickhouse.host=$MCP_CLICKHOUSE_HOST" --set-string "clickhouse.port=$MCP_CLICKHOUSE_PORT" \
      --set-string "clickhouse.secure=$secure"
    mcp_ca_arg clickhouse
  fi
  # FTR.INFRA.MCPS-0002: the master, the database and the mode of SSL of Greenplum.
  if mcp_on greenplum; then
    printf '%s\n' --set-string "greenplum.host=$MCP_GREENPLUM_HOST" --set-string "greenplum.port=$MCP_GREENPLUM_PORT" \
      --set-string "greenplum.database=$MCP_GREENPLUM_DATABASE" --set-string "greenplum.sslmode=$MCP_GREENPLUM_SSLMODE"
    mcp_ca_arg greenplum
  fi
}

gen_key() { openssl rand -hex 32; }

# ensure_mcp_secrets — keys of enabled servers; existing ones stay (STD-12). A secret of `configSecrets` takes its
# value from the configuration of the stand (FTR.INFRA.MCPS-0003 R2): a changed value is written and the
# Deployment of the server restarts, because an environment variable of a Secret reaches a pod only on restart.
ensure_mcp_secrets() {
  local srv name changed
  mcp_load
  while read -r srv; do
    for name in ${MCP_SECRETS[$srv]:-}; do
      if [[ $name == mcp-doc-convert-auth ]]; then
        # basic auth of Gotenberg and legacy (FTR.NAB.CHAT-0003 tech §9.2)
        ensure_secret "$NS_MCP" "$name" Opaque username docconvert password "$(gen_key)"
      else
        ensure_secret "$NS_MCP" "$name" Opaque key "$(gen_key)"
      fi
    done
    changed=$(mcp_config_secrets "$srv")
    if [[ -n $changed ]]; then
      local dep
      for dep in ${MCP_DEPLOYMENTS[$srv]:-}; do
        kc -n "$NS_MCP" get deploy "$dep" >/dev/null 2>&1 || continue
        kc -n "$NS_MCP" rollout restart "deploy/$dep" >/dev/null && log "$srv restarted: its key changed"
      done
    fi
  done < <(mcp_enabled_list)
}

# mcp_config_secrets <server> — creates or updates the secrets whose value comes from the configuration; prints the
# names whose value changed. An empty parameter is skipped: validate_mcp_config refused an enabled server without it.
mcp_config_secrets() {
  local srv=$1 json name key option value before
  json=${MCP_CONFIG_SECRETS[$srv]:-[]}
  [[ $json != "[]" ]] || return 0
  while IFS=$'\t' read -r name key option; do
    [[ -n $name ]] || continue
    value=$(secret_value "$option")
    [[ -n $value ]] || continue
    before=$(secret_key "$NS_MCP" "$name" "$key" 2>/dev/null || true)
    if [[ $before != "$value" ]]; then
      put_secret "$NS_MCP" "$name" Opaque "$key" "$value"
      printf '%s\n' "$name"
    fi
  done < <(jq -r '.[] | [.secret, .key, .option] | @tsv' <<<"$json")
}

# sync_preview_secret — the secret nabu-docs-preview for the Nabu api (FTR.NAB.CHAT-0003
# tech §9.2): addresses and credentials of doc-convert and docgen while the documents
# service is on; without it office file preview is off. api restarts
# only if the secret changed.
sync_preview_secret() {
  local ns=${NABU_NAMESPACE:-nabu} before after
  kc get ns "$ns" >/dev/null 2>&1 || return 0
  before=$(kc -n "$ns" get secret nabu-docs-preview -o jsonpath='{.data}' 2>/dev/null || true)
  if ! mcp_on docgen; then
    [[ -z $before ]] && return 0
    kc -n "$ns" delete secret nabu-docs-preview --ignore-not-found >/dev/null
  else
    # secrets reach jq through the environment, not argv
    PREVIEW_USER=$(secret_key "$NS_MCP" mcp-doc-convert-auth username) \
    PREVIEW_PASS=$(secret_key "$NS_MCP" mcp-doc-convert-auth password) \
    PREVIEW_KEY=$(secret_key "$NS_MCP" mcp-docgen-key key) \
    jq -cn --arg ns "$ns" --arg mcp "$NS_MCP" \
      '$ENV.PREVIEW_USER as $user | $ENV.PREVIEW_PASS as $pass | $ENV.PREVIEW_KEY as $key | {apiVersion: "v1", kind: "Secret", type: "Opaque",
        metadata: {name: "nabu-docs-preview", namespace: $ns, labels: {"app.kubernetes.io/managed-by": "installer"}},
        stringData: {PREVIEW_CONVERT_URL: "http://doc-convert.\($mcp).svc:3000", PREVIEW_CONVERT_USER: $user, PREVIEW_CONVERT_PASSWORD: $pass,
          PREVIEW_LEGACY_URL: "http://doc-convert.\($mcp).svc:3001", PREVIEW_DOCGEN_URL: "http://docgen.\($mcp).svc:8000", PREVIEW_DOCGEN_KEY: $key}}' |
      apply_stdin
  fi
  after=$(kc -n "$ns" get secret nabu-docs-preview -o jsonpath='{.data}' 2>/dev/null || true)
  if [[ $before != "$after" ]] && kc -n "$ns" get deploy api >/dev/null 2>&1; then
    kc -n "$ns" rollout restart deploy/api >/dev/null && log "Nabu api restarted: preview settings changed"
  fi
}

# drop_disabled_secrets — keys of disabled servers (STD-03); only after a
# release that no longer references them.
drop_disabled_secrets() {
  local srv name changed
  mcp_load
  for srv in "${MCP_SERVERS[@]}"; do
    mcp_on "$srv" && continue
    for name in ${MCP_SECRETS[$srv]:-}; do
      kc -n "$NS_MCP" delete secret "$name" --ignore-not-found >/dev/null
    done
    # the secret of a disabled server whose value came from the configuration (FTR.INFRA.MCPS-0003 R1)
    while read -r name; do
      [[ -n $name ]] && kc -n "$NS_MCP" delete secret "$name" --ignore-not-found >/dev/null
    done < <(jq -r '.[] | .secret' <<<"${MCP_CONFIG_SECRETS[$srv]:-[]}")
  done
}

# drop_disabled_workloads — Deployments and Services of servers the configuration turned off. Helm edits only
# what its manifest describes, so an object of an earlier, failed revision stays in the namespace: it keeps
# running (or keeps crashing) and the check of the stand waits for its pods. Removing it is idempotent, and an
# enabled server is never touched.
drop_disabled_workloads() {
  local srv dep svc
  mcp_load
  for srv in "${MCP_SERVERS[@]}"; do
    mcp_on "$srv" && continue
    for dep in ${MCP_DEPLOYMENTS[$srv]:-}; do
      kc -n "$NS_MCP" delete deployment "$dep" --ignore-not-found >/dev/null 2>&1 || true
    done
    svc=${MCP_SERVICE[$srv]%%:*}
    [[ -n $svc ]] && { kc -n "$NS_MCP" delete service "$svc" --ignore-not-found >/dev/null 2>&1 || true; }
  done
}

# copy_pull_secret — ghcr-pull from the Nabu namespace: built images are in
# ghcr.io/greenongrey, like the images of Nabu.
copy_pull_secret() {
  local src
  src=$(kc -n nabu get secret ghcr-pull -o json 2>/dev/null) || {
    warn "no secret nabu/ghcr-pull: images are pulled without it"
    return 0
  }
  jq -c --arg ns "$NS_MCP" '{apiVersion: "v1", kind: "Secret", type: .type, data: .data,
    metadata: {name: "ghcr-pull", namespace: $ns, labels: {"app.kubernetes.io/managed-by": "installer"}}}' <<<"$src" |
    apply_stdin
}

# mcp_rendered_memory — total memory requests of containers of enabled servers, bytes.
# The rendered chart turns into JSON through kubectl (client dry-run): the machine has
# jq but no yq.
mcp_rendered_memory() {
  local args=() rendered
  mapfile -t args < <(mcp_helm_args)
  rendered=$(hm template "$MCP_RELEASE" "$MCP_CHART_DIR" -n "$NS_MCP" "${args[@]}") ||
    die "$E_DEPLOY" "chart mcp-servers does not render"
  kc create --dry-run=client -o json -f - <<<"$rendered" |
    jq -r '(if .kind == "List" then .items[] else . end) | select(.kind == "Deployment")
      | .spec.template.spec.containers[] | .resources.requests.memory // empty' |
    while read -r q; do to_bytes "$q"; done |
    awk '{ s += $1 } END { print s + 0 }'
}

# mcp_budget <requested outside mcp> <servers> <allocatable> <capacity> [<system>] — ok, or a
# message with the missing amount and the needed MK_MEMORY (R3, STD-09). The system part is what the
# node's OS takes; on minikube it comes from the host allocatable, not from the clamped profile.
mcp_budget() {
  local others=$1 servers=$2 alloc=$3 capacity=$4
  local need=$((others + servers)) limit=$((alloc * 2 / 3))
  if ((need <= limit)); then
    echo ok
    return
  fi
  if target_external; then
    printf 'MCP servers lack %s GiB of memory: add nodes to the cluster or turn servers off\n' "$(gib $((need - limit)))"
    return
  fi
  local system=${5:-$((capacity - alloc))}
  # node memory where need is two thirds of allocatable, plus the system part
  local want_gib=$(((need * 3 / 2 + system + 1073741823) / 1073741824))
  # A profile larger than the machine is refused (check_host): then servers have to go, not MK_MEMORY up.
  if ! mk_memory_fits "${want_gib}g"; then
    printf 'MCP servers lack %s GiB of memory: MK_MEMORY=%sg would be needed, more than this machine has; turn servers off\n' \
      "$(gib $((need - limit)))" "$want_gib"
    return
  fi
  printf 'MCP servers lack %s GiB of memory: MK_MEMORY=%sg is needed (now %s). Set it in the configuration, then run ./installer update --resize --yes\n' \
    "$(gib $((need - limit)))" "$want_gib" "$MK_MEMORY"
}

# mcp_preflight — the memory budget before any change to the stand (R3: "changing
# nothing"). Counts pods of the stand (the namespaces of the resources check) and enabled
# servers; on the first `up` there are no pods yet, so only servers count.
mcp_preflight() {
  mcp_enabled || return 0
  mcp_load
  local others=0 q servers alloc capacity verdict ns
  while read -r q; do
    [[ -n $q ]] && others=$((others + $(to_bytes "$q")))
  done < <({ for ns in $(stand_namespaces); do kc get pods -n "$ns" -o json 2>/dev/null; done; } |
    jq -rs '.[].items[] | select(.status.phase == "Running" or .status.phase == "Pending")
      | .spec.containers[] | .resources.requests.memory // empty')
  servers=$(mcp_rendered_memory) || die "$E_DEPLOY" "failed to count the memory of MCP servers"
  local host_alloc system
  host_alloc=$(cluster_allocatable_memory)
  alloc=$host_alloc
  capacity=$(to_bytes "$(kc get nodes -o jsonpath='{.items[0].status.capacity.memory}')")
  # What the node's OS takes: the host capacity minus the host allocatable, not the clamped profile.
  system=$((capacity - host_alloc))
  # On minikube the node is a container of MK_MEMORY: it reports the memory of the machine, but cannot use more
  # than the profile. The budget follows the smaller of the two (R3).
  if ! target_external; then
    local profile_bytes
    profile_bytes=$(mk_memory_limit)
    ((profile_bytes > 0 && profile_bytes < alloc)) && alloc=$profile_bytes
  fi
  verdict=$(mcp_budget "$others" "$servers" "$alloc" "$capacity" "$system")
  [[ $verdict == ok ]] || die "$E_USAGE" "$verdict"
  log "memory: stand $(gib "$others") + MCP servers $(gib "$servers") of the $(gib $((alloc * 2 / 3))) GiB budget"
}

# deploy_mcp — the release mcp-servers, or its removal if all options are off (R1).
deploy_mcp() {
  step mcp
  if ! mcp_enabled; then
    if hm status "$MCP_RELEASE" -n "$NS_MCP" >/dev/null 2>&1; then
      log "all MCP servers are off: removing the release and namespace $NS_MCP"
      hm uninstall "$MCP_RELEASE" -n "$NS_MCP" --wait --timeout "$HELM_TIMEOUT" >/dev/null ||
        die "$E_DEPLOY" "failed to remove release $MCP_RELEASE"
    fi
    kc delete ns "$NS_MCP" --ignore-not-found --wait=false >/dev/null
    sync_preview_secret
    return
  fi
  mcp_load
  require_mcp_secrets
  ensure_namespace "$NS_MCP"
  ensure_mcp_secrets
  copy_pull_secret
  local args=()
  mapfile -t args < <(mcp_helm_args)
  release_local "$MCP_RELEASE" "$NS_MCP" "$MCP_CHART_DIR" "${args[@]}"
  RELEASES[-1]="$MCP_RELEASE $MCP_CHART_VERSION"
  sync_preview_secret
  drop_disabled_secrets
  drop_disabled_workloads
  ok "MCP servers: $(mcp_enabled_list | paste -sd, -)"
}

# --- Addresses for the Nabu catalog (R5) ---

# mcp_creds_json — the mcp section of creds --json: enabled servers only.
mcp_creds_json() {
  local out='{}' srv entry
  mcp_load
  while read -r srv; do
    entry=$(jq -cn --arg u "$(mcp_url "$srv")" --arg m "$(mcp_mode "$srv")" '{url: $u, mode: $m}')
    if [[ -n ${MCP_KEY_SECRET[$srv]:-} ]]; then
      entry=$(MCP_KEY=$(secret_key "$NS_MCP" "${MCP_KEY_SECRET[$srv]}" key) \
        jq -c '. + {header: "Authorization", value: "Bearer \($ENV.MCP_KEY)"}' <<<"$entry")
    fi
    if [[ -n ${MCP_OAUTH[$srv]:-} ]]; then
      entry=$(jq -c --argjson o "${MCP_OAUTH[$srv]}" '. + {oauth: $o}' <<<"$entry")
    fi
    if [[ -n ${MCP_TOKEN[$srv]:-} ]]; then
      entry=$(jq -c --argjson t "${MCP_TOKEN[$srv]}" '. + {token: $t}' <<<"$entry")
    fi
    if [[ -n ${MCP_CATALOG_HINT[$srv]:-} ]]; then
      entry=$(jq -c --argjson h "${MCP_CATALOG_HINT[$srv]}" '. + $h' <<<"$entry")
    fi
    out=$(jq -c --arg s "$srv" --argjson e "$entry" '. + {($s): $e}' <<<"$out")
  done < <(mcp_enabled_list)
  echo "$out"
}

mcp_creds_text() {
  mcp_enabled || return 0
  mcp_load
  printf '\nMCP servers (namespace %s), to add to the Nabu catalog\n' "$NS_MCP"
  jq -r 'to_entries[] | .key as $s | .value |
    "  \($s | .[0:11] | . + (" " * (12 - length)))\(.url)   \(if .mode == "platform" then "platform" else "personal" end)",
    (if .value then "              Authorization: \(.value)" else empty end),
    (if .oauth then "              OAuth: authorize \(.oauth.authorizeUrl), token \(.oauth.tokenUrl), scope \(.oauth.scopes | join(" "))\(if .oauth.clientId then ", client_id \(.oauth.clientId)" else "" end)" else empty end),
    (if .token then "              Token: \(.token.hint) (header \(.token.header), prefix \"\(.token.prefix)\")" else empty end),
    (if .fileArgs then "              file arguments: \(.fileArgs | map("\(.tool).\(.arg)") | join(", "))" else empty end),
    (if .resultArgs then "              result paths: \(.resultArgs | map("\(.tool).\(.arg)") | join(", ")); writes only to the space: \(.spaceOnlyTools // [] | join(", "))" else empty end)' \
    <<<"$(mcp_creds_json)"
}

# --- Checks (R5, R6) ---

mcp_probe_manifest() {
  cat <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: mcp-probe-$PROBE_RUN
  namespace: $NS_MCP
  labels: { app.kubernetes.io/name: checks-probe, app.kubernetes.io/managed-by: installer }
spec:
  restartPolicy: Never
  terminationGracePeriodSeconds: 1
  automountServiceAccountToken: false
  containers:
    - name: curl
      image: $PROBE_CURL_IMAGE
      command: ["sh", "-c", "sleep 900"]
      env:
        - { name: PROBE, value: "1" }
EOF
  # optional: the key Secret appears on the first rollout of its server, and the checks run before it, so a missing
  # Secret must not keep the probe pod from starting (an enabled server that is not rolled out is a warning anyway).
  local srv
  while read -r srv; do
    [[ -n ${MCP_KEY_SECRET[$srv]:-} ]] &&
      printf '        - { name: %s, valueFrom: { secretKeyRef: { name: %s, key: key, optional: true } } }\n' "$(mcp_key_var "$srv")" "${MCP_KEY_SECRET[$srv]}"
  done < <(mcp_enabled_list)
  if mcp_on docling; then
    printf '        - { name: DOCLING_SERVE_KEY, valueFrom: { secretKeyRef: { name: mcp-docling-serve-key, key: key, optional: true } } }\n'
  fi
  if mcp_on docgen; then
    printf '        - { name: DOC_CONVERT_USER, valueFrom: { secretKeyRef: { name: mcp-doc-convert-auth, key: username, optional: true } } }\n'
    printf '        - { name: DOC_CONVERT_PASSWORD, valueFrom: { secretKeyRef: { name: mcp-doc-convert-auth, key: password, optional: true } } }\n'
  fi
  cat <<EOF
      resources: { requests: { cpu: 10m, memory: 32Mi }, limits: { cpu: 200m, memory: 128Mi } }
      # the curl image sets its user by name (curl_user): without a numeric UID kubelet
      # cannot verify runAsNonRoot and does not start the container
      securityContext: { runAsNonRoot: true, runAsUser: 100, runAsGroup: 101, allowPrivilegeEscalation: false, capabilities: { drop: [ALL] } }
EOF
}

# mcp_key_var <server> — the probe pod's environment variable with the key: search → SEARCH_KEY.
mcp_key_var() { local s=${1^^}; echo "${s//-/_}_KEY"; }

mcp_probe() { kc -n "$NS_MCP" exec "mcp-probe-$PROBE_RUN" -c curl -- sh -c "$1" 2>&1; }

# mcp_rpc_script <url> <variable with the key in the probe, or -> <method> <params JSON> —
# the JSON-RPC answer after initialize and notifications/initialized; SSE events
# are unwrapped. The key comes from the probe pod's environment and reaches curl
# through stdin (-K -): it is in neither kubectl's nor curl's argv.
mcp_rpc_script() {
  local url=$1 keyvar=$2 method=$3 params=$4
  cat <<EOF
set -e
KEY=
[ "$keyvar" != "-" ] && eval "KEY=\\\$$keyvar"
call() {
  if [ -n "\$SID" ]; then set -- -H "Mcp-Session-Id: \$SID" "\$@"; fi
  { if [ -n "\$KEY" ]; then printf 'header = "Authorization: Bearer %s"\n' "\$KEY"; fi; } |
    curl -K - -sS -m 120 -D /tmp/hdr -H "Content-Type: application/json" -H "Accept: application/json, text/event-stream" \\
      -H "MCP-Protocol-Version: 2025-06-18" "\$@" "$url"
}
SID=
call -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"installer","version":"1"}}}' >/dev/null
CODE=\$(head -1 /tmp/hdr | cut -d" " -f2)
if [ "\$CODE" != "200" ]; then echo "HTTP \$CODE"; exit 0; fi
SID=\$(grep -i "^mcp-session-id:" /tmp/hdr | cut -d" " -f2 | tr -d "\\r")
call -d '{"jsonrpc":"2.0","method":"notifications/initialized"}' >/dev/null
call -d '{"jsonrpc":"2.0","id":2,"method":"$method","params":$params}' |
  awk '/^data: /{sub(/^data: /,""); print; next} /^\{/{print}'
EOF
}

mcp_rpc() { mcp_probe "$(mcp_rpc_script "$@")"; }

# mcp_tools <tools/list answer> — tool names.
mcp_tools() { jq -r '.result.tools[]?.name' 2>/dev/null <<<"$1" | sort | tr '\n' ' '; }

# check_mcp_server <server> — the checks of tech §2.6, each with its own record:
# mcp-<server>-tools, -auth; mcp-search-query; mcp-docling-serve-auth, mcp-docling-convert.
check_mcp_server() {
  local srv=$1 url out names dep
  mcp_load
  # R21, MCP-07: a server enabled in the config but not rolled out yet — the first enable on a stand where other
  # servers already run, or a chart that removed it. Its Service does not exist, so there is nothing to check and
  # nothing is wrong: install and update mcp-servers deploy it after the checks.
  for dep in ${MCP_DEPLOYMENTS[$srv]:-}; do
    if ! kc -n "$NS_MCP" get deploy "$dep" >/dev/null 2>&1; then
      record "mcp-$srv-auth" warn "enabled, not rolled out yet: install or update mcp-servers deploys it"
      return 0
    fi
  done
  url=$(mcp_url "$srv")
  # R6, R21: without a key or token: 401
  out=$(mcp_rpc "$url" - tools/list '{}')
  if [[ $out == "HTTP 401" ]]; then
    record "mcp-$srv-auth" ok "without a $([[ $(mcp_mode "$srv") == platform ]] && echo key || echo token): 401"
  else
    record "mcp-$srv-auth" fail "expected 401 without a key, got: ${out:0:120}"
  fi
  [[ $(mcp_mode "$srv") == platform ]] || return 0
  local key
  key=$(mcp_key_var "$srv")
  out=$(mcp_rpc "$url" "$key" tools/list '{}')
  names=$(mcp_tools "$out")
  local t missing=()
  for t in ${MCP_WANT_TOOLS[$srv]:-}; do [[ " $names " == *" $t "* ]] || missing+=("$t"); done
  if [[ -z $names || ${#missing[@]} -gt 0 ]]; then
    record "mcp-$srv-tools" fail "tools/list: missing ${missing[*]:-tools}; answer: ${out:0:160}"
  else
    MCP_TOOL_COUNT[$srv]=$(wc -w <<<"$names" | tr -d ' ')
    record "mcp-$srv-tools" ok "${MCP_TOOL_COUNT[$srv]} tools"
  fi
  case $srv in
    search) check_mcp_search_query "$url" "$key" ;;
    docling) check_mcp_docling_serve ;;
    docgen) check_mcp_docgen ;;
  esac
}

# check_mcp_search_query — one live web_search (FTR.INFRA.MCPS-0003 R10). It is the only paid call of the stand
# checks: it proves the key and the balance of DeepSeek. A wrong key or an empty balance never fixes itself, so it
# is a failure; an exhausted rate limit or an unavailable vendor is a warning, and the install goes on.
check_mcp_search_query() {
  local out text
  out=$(mcp_rpc "$1" "$2" tools/call '{"name":"web_search","arguments":{"query":"kubernetes"}}')
  text=$(jq -r '.result.content[0].text // ""' 2>/dev/null <<<"$out" || true)
  if jq -e '.result.isError != true and ((.result.content[0].text // "") | test("http"))' >/dev/null 2>&1 <<<"$out"; then
    record mcp-search-query ok "the query kubernetes found pages"
  elif [[ $out == "HTTP 401" || $out == "HTTP 402" ]] ||
    grep -qiE 'not accepted|balance|not configured|MCP_SEARCH_KEY' <<<"$text"; then
    record mcp-search-query fail "the key or the balance of DeepSeek: ${out:0:160}"
  elif grep -qiE 'rate limit|unavailable|no results|retry later' <<<"$text"; then
    record mcp-search-query warn "the server answers, DeepSeek refused or is unavailable: ${out:0:160}"
  else
    record mcp-search-query fail "the query kubernetes found nothing: ${out:0:160}"
  fi
}

# check_mcp_docling_serve — docling-serve answers 401 without a key, and the reference
# document converts to Markdown (R6). The document is part of the installer: the release archive has no tests/.
check_mcp_docling_serve() {
  local code html out
  code=$(mcp_probe 'curl -sS -m 10 -o /dev/null -w "%{http_code}" http://docling-serve:5001/v1/convert/source -H "Content-Type: application/json" -d "{}"')
  if [[ $code == 401 ]]; then record mcp-docling-serve-auth ok "without a key: 401"; else
    record mcp-docling-serve-auth fail "expected 401 without a key, got: $code"
  fi
  html=$(base64 -w0 "$ROOT/lib/mcp-sample.html")
  out=$(mcp_probe 'echo '"$html"' | base64 -d > /tmp/sample.html &&
    printf "header = \"X-Api-Key: %s\"\n" "$DOCLING_SERVE_KEY" | curl -K - -sS -m 300 http://docling-serve:5001/v1/convert/file \
      -F "files=@/tmp/sample.html;type=text/html" -F "to_formats=md"')
  if jq -e '.document.md_content | test("Hammurapi infra probe")' >/dev/null 2>&1 <<<"$out"; then
    record mcp-docling-convert ok "the reference document converted to Markdown"
  else
    record mcp-docling-convert fail "the reference document did not convert: ${out:0:160}"
  fi
}

# check_mcp_docgen — doc-convert answers 401 without credentials, and the reference
# HTML (with a JavaScript chart) and HTML with a link to a cluster address
# become PDF, while the link is not fetched (FTR.NAB.CHAT-0003 R22, tech §9.5).
# The probe pod sends files directly to Gotenberg: the check needs no S3 links.
check_mcp_docgen() {
  local code out
  code=$(mcp_probe 'curl -sS -m 10 -o /dev/null -w "%{http_code}" -X POST http://doc-convert:3000/forms/chromium/convert/html')
  if [[ $code == 401 ]]; then record mcp-docgen-convert-auth ok "doc-convert without credentials: 401"; else
    record mcp-docgen-convert-auth fail "doc-convert: expected 401 without credentials, got: $code"
  fi
  out=$(mcp_probe 'printf "%s" "<html><body><h1>Hammurapi infra probe</h1><canvas id=c width=200 height=100></canvas><script>var x=document.getElementById(\"c\").getContext(\"2d\");x.fillRect(10,10,80,50);window.status=\"ready\"</script></body></html>" > /tmp/index.html &&
    printf "user = \"%s:%s\"\n" "$DOC_CONVERT_USER" "$DOC_CONVERT_PASSWORD" | curl -K - -sS -m 120 -o /tmp/out.pdf -w "%{http_code}" \
      http://doc-convert:3000/forms/chromium/convert/html -F "files=@/tmp/index.html" -F "waitForExpression=window.status === '"'"'ready'"'"'" &&
    head -c 5 /tmp/out.pdf')
  if [[ $out == "200%PDF-" ]]; then record mcp-docgen-html ok "HTML with JavaScript → PDF"; else
    record mcp-docgen-html fail "HTML → PDF failed: ${out:0:120}"
  fi
  out=$(mcp_probe 'printf "%s" "<html><body><img src=\"http://docgen.'"$NS_MCP"'.svc:8000/healthz\"><iframe src=\"https://kubernetes.default.svc/api\"></iframe></body></html>" > /tmp/index.html &&
    printf "user = \"%s:%s\"\n" "$DOC_CONVERT_USER" "$DOC_CONVERT_PASSWORD" | curl -K - -sS -m 120 -o /tmp/out.pdf -w "%{http_code}" \
      http://doc-convert:3000/forms/chromium/convert/html -F "files=@/tmp/index.html"')
  # the image test (sink) proves no requests were made; this proves links to the
  # cluster and cloud metadata do not hang the conversion
  if [[ $out == 200 ]]; then record mcp-docgen-ssrf ok "HTML with links to cluster services → PDF without waiting for the network"; else
    record mcp-docgen-ssrf fail "HTML with links to the cluster: answer ${out:0:120}"
  fi
}

# wait_mcp_deployments — every Deployment of every enabled server is ready (R21). Pods of a server the
# configuration turned off are not waited for: they belong to no manifest, they may be Terminating or
# crash-looping, and a pod on its way out never becomes Ready.
wait_mcp_deployments() {
  local srv dep
  while read -r srv; do
    for dep in ${MCP_DEPLOYMENTS[$srv]:-}; do
      if ! kc -n "$NS_MCP" rollout status "deployment/$dep" --timeout="$CHECK_TIMEOUT" >/dev/null 2>&1; then
        record mcp fail "deployment $dep of $srv is not ready"
        return 1
      fi
    done
  done < <(mcp_enabled_list)
  return 0
}

# check_mcp — readiness of pods and checks of enabled servers.
check_mcp() {
  # Component rollouts check only the stand (see cmd_status).
  [[ ${INSTALLER_STAND_ONLY:-} != 1 ]] || return 0
  mcp_enabled || return 0
  if ! mcp_try_load; then
    record mcp fail "$MCP_FETCH_ERROR"
    return
  fi
  local out deploys deployed
  # A chart other than the pinned one is a rollout the update performs itself: the old server may answer with other
  # tools (SearXNG before the DeepSeek search of FTR.INFRA.MCPS-0003), and `update` runs the checks before it
  # changes anything (R24). The checks after the rollout judge the new chart.
  deployed=$(hm status "$MCP_RELEASE" -n "$NS_MCP" -o json 2>/dev/null | jq -r '.chart.metadata.version // empty' 2>/dev/null || true)
  if [[ -n $deployed && $deployed != "$MCP_CHART_VERSION" ]]; then
    record mcp warn "chart $deployed is deployed, $MCP_CHART_VERSION is pinned: install or update mcp-servers rolls it out"
    return
  fi
  # Servers enabled but not rolled out yet: the first enable on a running stand, or a stand whose release was
  # removed. Nothing to wait for, and nothing is wrong — `install` and `update mcp-servers` deploy them after the
  # checks. `update` runs the checks before it changes anything (R24), so a pending rollout must not stop it.
  if ! deploys=$(kc -n "$NS_MCP" get deploy -l 'app.kubernetes.io/part-of=mcp-servers' -o name 2>/dev/null) ||
    [[ -z $deploys ]]; then
    record mcp warn "enabled, not rolled out yet: install or update mcp-servers deploys them"
    return
  fi
  # a recorded failure is enough: the caller reads CHECK_RESULTS, and this function never stops the run
  wait_mcp_deployments || return 0
  kc -n "$NS_MCP" delete pod "mcp-probe-$PROBE_RUN" --ignore-not-found --wait=true >/dev/null 2>&1 || true
  if ! mcp_probe_manifest | kc create -f - >/dev/null; then
    record mcp fail "the probe pod mcp-probe was not created"
    return
  fi
  if ! kc -n "$NS_MCP" wait --for=condition=Ready "pod/mcp-probe-$PROBE_RUN" --timeout=300s >/dev/null 2>&1; then
    kc -n "$NS_MCP" describe pod "mcp-probe-$PROBE_RUN" >"$RUN_DIR/mcp-probe.txt" 2>&1 || true
    record mcp fail "the probe pod mcp-probe did not start: $(pod_not_running_reason "$NS_MCP" "mcp-probe-$PROBE_RUN") (see mcp-probe.txt)"
    return
  fi
  local srv
  while read -r srv; do check_mcp_server "$srv"; done < <(mcp_enabled_list)
  kc -n "$NS_MCP" delete pod "mcp-probe-$PROBE_RUN" --ignore-not-found --wait=false >/dev/null 2>&1 || true
}

# mcp_status_json [deployments JSON] — the mcp section of status --json (R5):
# readiness from the server's Deployments, tool count and checks from the
# results of this run.
mcp_status_json() {
  local deploys=${1:-}
  if ! mcp_try_load; then
    jq -cn --arg e "$MCP_FETCH_ERROR" '{error: $e}'
    return
  fi
  if [[ -z $deploys ]] && mcp_enabled; then
    deploys=$(kc -n "$NS_MCP" get deploy -o json 2>/dev/null || echo '{"items":[]}')
  fi
  [[ -n $deploys ]] || deploys='{"items":[]}'
  local out='{}' srv r name state msg checks
  for srv in "${MCP_SERVERS[@]}"; do
    if ! mcp_on "$srv"; then
      out=$(jq -c --arg s "$srv" '. + {($s): {enabled: false}}' <<<"$out")
      continue
    fi
    checks='[]'
    for r in "${CHECK_RESULTS[@]}"; do
      IFS='|' read -r name state msg <<<"$r"
      [[ $name == "mcp-$srv-"* ]] || continue
      checks=$(jq -c --arg n "$name" --arg s "$state" --arg m "$msg" '. + [{name: $n, ok: ($s == "ok" or $s == "warn"), warning: ($s == "warn"), message: $m}]' <<<"$checks")
    done
    out=$(jq -c --arg s "$srv" --arg u "$(mcp_url "$srv")" --arg d "${MCP_DEPLOYMENTS[$srv]}" \
      --argjson t "${MCP_TOOL_COUNT[$srv]:-null}" --argjson c "$checks" --argjson dep "$deploys" \
      '($d | split(" ")) as $names
       | ([$dep.items[] | select(.metadata.name | IN($names[]))
           | ((.status.readyReplicas // 0) >= (.spec.replicas // 1))]) as $ready
       | . + {($s): {enabled: true, ready: (($ready | length) == ($names | length) and ($ready | all)),
            tools: $t, url: $u, checks: $c}}' <<<"$out")
  done
  echo "$out"
}
