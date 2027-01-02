# shellcheck shell=bash
# Shared functions: logging, exit codes, retries, configuration.

# Exit codes (technical specification, §1).
readonly E_OK=0 E_UNKNOWN=1 E_USAGE=2 E_HOST=10 E_PREREQ=11 E_CLUSTER=12 E_DEPLOY=13 \
  E_EXTERNAL=14 E_CHECKS=15 E_CANCELLED=16 E_LOCKED=17 E_PREFLIGHT=18 E_DNS=19

STEP=${STEP:-main}
VERBOSE=${VERBOSE:-0}
COLOR=${COLOR:-auto}
RUN_DIR=${RUN_DIR:-}

# Keys whose values must not be written directly into local.env (tech, §2).
# Secrets of the products given by the user (lib/product.sh keeps them in installer/product-inputs).
readonly PRODUCT_SECRET_KEYS=(NABU_GITHUB_CLIENT_SECRET OIDC_CLIENT_SECRET BOOTSTRAP_LLM_API_KEY
  HAMMURAPI_GITHUB_APP_PRIVATE_KEY HAMMURAPI_GITHUB_CLIENT_SECRET HAMMURAPI_GITLAB_CLIENT_SECRET
  ISHTAR_GITHUB_CLIENT_SECRET ISHTAR_NABU_CLIENT_SECRET
  HAMMURAPI_GITLAB_BOT_TOKEN NABU_CLIENT_SECRET NABU_SKILLS_GIT_TOKEN)
readonly SECRET_KEYS=(POSTGRES_PASSWORD KAFKA_PASSWORD S3_ACCESS_KEY S3_SECRET_KEY GRAFANA_GITHUB_CLIENT_SECRET
  GRAFANA_OIDC_CLIENT_SECRET MCP_SEARCH_KEY "${PRODUCT_SECRET_KEYS[@]}")

setup_color() {
  if [[ $COLOR == auto ]]; then
    if [[ -t 1 ]]; then COLOR=1; else COLOR=0; fi
  fi
  if [[ $COLOR == 1 ]]; then
    C_RED=$'\e[31m' C_GREEN=$'\e[32m' C_YELLOW=$'\e[33m' C_DIM=$'\e[2m' C_RESET=$'\e[0m'
  else
    C_RED='' C_GREEN='' C_YELLOW='' C_DIM='' C_RESET=''
  fi
}

now_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# log <message> — a log line: time [step] message.
log() { printf '%s %s[%s]%s %s\n' "$(now_utc)" "$C_DIM" "$STEP" "$C_RESET" "$*" >&2; }
ok() { printf '%s %s[%s]%s %s✓%s %s\n' "$(now_utc)" "$C_DIM" "$STEP" "$C_RESET" "$C_GREEN" "$C_RESET" "$*" >&2; }
warn() { printf '%s %s[%s]%s %s!%s %s\n' "$(now_utc)" "$C_DIM" "$STEP" "$C_RESET" "$C_YELLOW" "$C_RESET" "$*" >&2; }
debug() { [[ $VERBOSE == 1 ]] && log "$*"; return 0; }

# die <code> <message>
die() {
  local code=$1
  shift
  printf '%s %s[%s]%s %s✗ %s%s\n' "$(now_utc)" "$C_DIM" "$STEP" "$C_RESET" "$C_RED" "$*" "$C_RESET" >&2
  exit "$code"
}

step() { STEP=$1; }

# run_cmd <command…> — runs the command; prints it with --verbose.
run_cmd() {
  debug "\$ $*"
  "$@"
}

# retry <attempts> <delay> <command…> — retries network operations.
retry() {
  local attempts=$1 delay=$2 n=1
  shift 2
  until "$@"; do
    if ((n >= attempts)); then
      return 1
    fi
    warn "retry $n/$attempts in ${delay}s: $1"
    sleep "$delay"
    n=$((n + 1))
  done
}

# log_tail <file> <lines> — the last non-empty lines of a log: the reason of a failure goes into a
# message from the log of the command that failed.
log_tail() {
  local lines=${2:-3}
  grep -v '^$' "$1" 2>/dev/null | tail -"$lines" || true
}

have() { command -v "$1" >/dev/null 2>&1; }

# as_root <command…> — through sudo unless already root.
as_root() {
  if [[ $(id -u) == 0 ]]; then "$@"; else sudo "$@"; fi
}

# env_keys <file> — names of KEY=… keys in an env file.
env_keys() {
  sed -nE 's/^[[:space:]]*([A-Z_][A-Z0-9_]*)=.*/\1/p' "$1"
}

# nabu_bucket — the bucket of Nabu; NABU_S3_BUCKET is its old name.
nabu_bucket() { echo "${NABU_S3_BUCKET:-$S3_BUCKET_NABU}"; }

# installer_config — the config file of bin/*-deploy; HAMMURAPI_INFRA_CONFIG is its old name.
# Without either, the system file of the installer, then the file of the production machine.
installer_config() {
  local system=${SYSTEM_CONFIG:-/etc/greenongrey/installer.env}
  if [[ -n ${INSTALLER_CONFIG:-${HAMMURAPI_INFRA_CONFIG:-}} ]]; then
    echo "${INSTALLER_CONFIG:-$HAMMURAPI_INFRA_CONFIG}"
  elif [[ -f $system ]]; then
    echo "$system"
  else
    echo /opt/installer/local.env
  fi
}

# load_config — defaults.env → local.env → environment (flags apply earlier,
# by exporting variables at the entry point).
load_config() {
  local root=$1 local_file=$2 key
  local -A from_env=()
  # Keys set by this run through the file or the environment (restore_config leaves them alone).
  declare -gA CONFIG_EXPLICIT=()
  local files=("$root/config/versions.env" "$root/config/defaults.env")
  [[ -f $local_file ]] && files+=("$local_file")
  for f in "${files[@]}"; do
    while read -r key; do
      if [[ -n ${!key+x} && -z ${from_env[$key]+x} ]]; then
        from_env[$key]=${!key}
      fi
    done < <(env_keys "$f")
  done
  if [[ -f $local_file ]]; then
    for key in "${SECRET_KEYS[@]}"; do
      if env_keys "$local_file" | grep -qx "$key"; then
        die "$E_USAGE" "$key is written directly in $local_file; use ${key}_FILE or an environment variable"
      fi
    done
    # R11, R25: the versions are the release set of config/versions.env and change only through a PR, so an install and
    # a rollout of any tag are reproducible. A version in the file of the machine would differ from the file of the
    # release and from the rollouts CI makes; one service is pinned by `update <service> --to vX.Y.Z`.
    local -a pinned=()
    local release_keys
    release_keys=$(env_keys "$root/config/versions.env")
    while read -r key; do
      grep -qx "$key" <<<"$release_keys" && pinned+=("$key")
    done < <(env_keys "$local_file")
    if ((${#pinned[@]})); then
      die "$E_USAGE" "$(IFS=,; echo "${pinned[*]}") in $local_file: versions are the release set of config/versions.env and are not set per machine; remove the line — one service is pinned by update <service> --to vX.Y.Z"
    fi
  fi
  set -a
  for f in "${files[@]}"; do
    # shellcheck disable=SC1090
    source "$f"
  done
  set +a
  for key in "${!from_env[@]}"; do
    printf -v "$key" '%s' "${from_env[$key]}"
    export "${key?}"
    CONFIG_EXPLICIT[$key]=1
  done
  if [[ -f $local_file ]]; then
    while read -r key; do CONFIG_EXPLICIT[$key]=1; done < <(env_keys "$local_file")
  fi
  # MCP server options are the MCP_*=true|false keys of config files: the environment may hold
  # foreign MCP_* variables, and config files hold parameters with other values.
  MCP_OPTIONS=()
  for f in "${files[@]}"; do
    while read -r key; do
      MCP_OPTIONS+=("$key")
    done < <(sed -n 's/^\(MCP_[A-Z0-9_]*\)=\(true\|false\)$/\1/p' "$f")
  done
}

# secret_value <key> [lines] — the value from the environment variable or the file <key>_FILE, else the one
# the cluster keeps for the same resource (stand_secret, tech §3.1). With lines, the lines of a multi-line
# value (a PEM key) are joined by a literal \n; without, line ends go.
secret_value() {
  local key=$1 file_key="${1}_FILE"
  if [[ -n ${!key:-} ]]; then
    [[ ${2:-} == lines ]] || {
      printf '%s' "${!key}"
      return 0
    }
    printf '%s' "${!key}" | join_lines
  elif [[ -n ${!file_key:-} ]]; then
    [[ -r ${!file_key} ]] || die "$E_USAGE" "$file_key: cannot read file ${!file_key}"
    if [[ ${2:-} == lines ]]; then join_lines <"${!file_key}"; else tr -d '\r\n' <"${!file_key}"; fi
  else
    stand_secret "$key"
  fi
}

# stand_secret <key> — the secret of an external storage or of Grafana as the cluster keeps it, while the
# configuration names the same resource: a changed host or user (S3: endpoint or bucket) is a new resource,
# and its secret is asked for again. Nothing if the cluster does not answer.
stand_secret() {
  local key=$1 ns name match field
  have jq || return 0
  case $key in
    POSTGRES_PASSWORD)
      ns=$NS_STORAGES name=postgres-conn field=password
      match=$(jq -cn --arg h "${POSTGRES_HOST:-}" --arg u "${POSTGRES_USER:-}" '{host: $h, username: $u}')
      ;;
    KAFKA_PASSWORD)
      ns=$NS_STORAGES name=kafka-conn field=password
      match=$(jq -cn --arg b "${KAFKA_BOOTSTRAP:-}" --arg u "${KAFKA_USERNAME:-}" '{bootstrap_servers: $b, username: $u}')
      ;;
    S3_ACCESS_KEY | S3_SECRET_KEY)
      ns=$NS_STORAGES name=s3-conn field=$(tr '[:upper:]' '[:lower:]' <<<"${key#S3_}")
      match=$(jq -cn --arg e "${S3_ENDPOINT:-}" --arg b "${S3_BUCKET:-}" '{endpoint: $e, bucket: $b}')
      ;;
    GRAFANA_GITHUB_CLIENT_SECRET)
      ns=$NS_OBSERVABILITY name=grafana-github-oauth field=GF_AUTH_GITHUB_CLIENT_SECRET
      match=$(jq -cn --arg c "${GRAFANA_GITHUB_CLIENT_ID:-}" '{GF_AUTH_GITHUB_CLIENT_ID: $c}')
      ;;
    GRAFANA_OIDC_CLIENT_SECRET)
      ns=$NS_OBSERVABILITY name=grafana-oidc-oauth field=GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET
      match=$(jq -cn --arg c "$(grafana_oidc_client_id)" --arg i "$(grafana_oidc_issuer)" \
        '{GF_AUTH_GENERIC_OAUTH_CLIENT_ID: $c, GRAFANA_OIDC_ISSUER: $i}')
      ;;
    *) return 0 ;;
  esac
  # Called as $(secret_value …): a cache would not outlive the subshell, and the calls are few.
  kc -n "$ns" get secret "$name" --request-timeout=10s -o json 2>/dev/null |
    jq -r --argjson m "$match" --arg f "$field" '(.data // {}) | map_values(@base64d)
      | select(. as $d | $m | to_entries | all(.value != "" and $d[.key] == .value)) | .[$f] // empty' 2>/dev/null || true
}

# join_lines — lines joined by a literal \n, carriage returns dropped.
join_lines() { awk 'NR > 1 { printf "\\n" } { sub(/\r$/, ""); printf "%s", $0 }'; }

# grafana_auth_provider — admin, github or oidc: GRAFANA_AUTH, or what the settings name.
grafana_auth_provider() {
  local p=${GRAFANA_AUTH:-}
  if [[ -n $p ]]; then
    echo "$p"
  elif [[ -n ${GRAFANA_OIDC_ISSUER:-} || -n ${GRAFANA_OIDC_CLIENT_ID:-} ]]; then
    echo oidc
  elif [[ -n ${GRAFANA_GITHUB_CLIENT_ID:-} ]]; then
    echo github
  else
    echo admin
  fi
}
# grafana_oidc_issuer, grafana_oidc_client_id, grafana_oidc_client_secret — the OIDC client of Grafana: its own, or
# the client of the products (GRAFANA_OIDC_REUSE=true, the default), which then needs the Grafana callback added.
grafana_oidc_issuer() {
  if [[ -n ${GRAFANA_OIDC_ISSUER:-} ]]; then echo "$GRAFANA_OIDC_ISSUER"; else echo "${OIDC_ISSUER:-}"; fi
}
grafana_oidc_client_id() {
  if [[ ${GRAFANA_OIDC_REUSE:-true} == true ]]; then echo "${OIDC_CLIENT_ID:-}"; else echo "${GRAFANA_OIDC_CLIENT_ID:-}"; fi
}
grafana_oidc_client_secret() {
  if [[ ${GRAFANA_OIDC_REUSE:-true} == true ]]; then
    product_secret OIDC_CLIENT_SECRET
  else
    secret_value GRAFANA_OIDC_CLIENT_SECRET
  fi
}

# require_param, require_secret: a missing value is recorded in CONFIG_MISSING, and validate_config
# names them all at once (FTR.INFRA.INST-0001 R6), so a CI run does not fix them one by one.
# CONFIG_MISSING_KEYS carries the same values by key: in a terminal install asks for exactly those.
CONFIG_MISSING=() CONFIG_MISSING_KEYS=()

# add_missing <key> <message> — one missing value, once per key.
add_missing() {
  local key=$1 message=$2
  CONFIG_MISSING+=("$message")
  [[ " ${CONFIG_MISSING_KEYS[*]} " == *" $key "* ]] || CONFIG_MISSING_KEYS+=("$key")
}

require_param() {
  local mode_name=$1 key=$2
  [[ $mode_name == *=* ]] || mode_name+="=external"
  if [[ -z ${!key:-} ]]; then
    add_missing "$key" "$mode_name: parameter $key is not set"
  fi
}

require_secret() {
  local mode_name=$1 key=$2
  [[ $mode_name == *=* ]] || mode_name+="=external"
  if [[ -z $(secret_value "$key") ]]; then
    add_missing "$key" "$mode_name: neither $key (environment variable) nor ${key}_FILE is set, and the cluster keeps none for this resource"
  fi
}

# die_if_missing — code 2 with every missing parameter, one per line.
die_if_missing() {
  ((${#CONFIG_MISSING[@]} == 0)) && return 0
  local list
  list=$(printf '  %s\n' "${CONFIG_MISSING[@]}")
  die "$E_USAGE" "missing parameters:"$'\n'"$list"
}

target_external() { [[ ${INSTALL_TARGET:-minikube} == external ]]; }

ingress_external() { [[ ${INGRESS_MODE:-internal} == external ]]; }

# tls_external — TLS terminates on a load balancer in front of the install (TLS_TERMINATION=external), which
# sends HTTP to the ingress: no cert-manager, no certificates, no redirect to HTTPS here.
tls_external() { [[ ${TLS_TERMINATION:-ingress} == external ]]; }

# Addresses or CIDRs of IPv4, comma-separated without spaces: TLS_PROXY_CIDRS in the file and in the wizard.
readonly CIDR_LIST_RE='^[0-9]{1,3}(\.[0-9]{1,3}){3}(/[0-9]{1,2})?(,[0-9]{1,3}(\.[0-9]{1,3}){3}(/[0-9]{1,2})?)*$'
# The first release of the charts of the products with ingress.tls (TLS_TERMINATION=external).
readonly TLS_EXTERNAL_CHART_MIN=0.3.10

# ingress_from_status <status JSON> — the ingress recorded by `up`: a rollout follows the stand, whatever
# its own config says.
ingress_from_status() {
  INGRESS_MODE=$(jq -r '.public.ingressMode // "internal"' <<<"$1")
  INGRESS_CLASS=$(jq -r '.public.ingressClass // "traefik"' <<<"$1")
  ACME_ISSUER=$(jq -r '.public.issuer // "letsencrypt"' <<<"$1")
  TLS_TERMINATION=$(jq -r '.public.tlsTermination // "ingress"' <<<"$1")
}

# resource_ready <kubectl get arguments…> — True when the condition Ready of the object holds.
resource_ready() {
  kc get "$@" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true
}

# wait_certificate <ns> <name> — waits until Ready. cert-manager creates the certificate of an Ingress
# some time after the Ingress, and kubectl wait stops at once on a missing object.
wait_certificate() {
  local deadline=$((SECONDS + ${CERT_TIMEOUT:-300}))
  until [[ $(resource_ready -n "$1" certificate "$2") == True ]]; do
    ((SECONDS < deadline)) || return 1
    sleep 5
  done
}

# wait_product_certificate <ns> <component> — external ingress: the certificate of a product's Ingress.
# A warning only: a pending certificate is not a failed release, and DNS may still be on its way.
wait_product_certificate() {
  ingress_external && ! tls_external || return 0
  local secret=web-tls
  [[ $2 == *-core ]] && secret=api-tls
  wait_certificate "$1" "$secret" ||
    warn "certificate $1/$secret is not ready: check DNS of the host and the issuer $ACME_ISSUER, and that the chart has ingress.clusterIssuer"
}

# ingress_helm_args — chart values of a product's Ingress, one per line.
ingress_helm_args() {
  printf '%s\n' --set-string "ingress.className=${INGRESS_CLASS:-traefik}"
  if tls_external; then
    printf '%s\n' --set ingress.tls=false
  elif ingress_external; then
    printf '%s\n' --set-string "ingress.clusterIssuer=$ACME_ISSUER"
  fi
}

observability_enabled() { [[ ${OBSERVABILITY:-true} == true ]]; }

# stand_namespaces — the namespaces with the stand's own pods.
stand_namespaces() {
  echo "$NS_STORAGES"
  if observability_enabled; then echo "$NS_OBSERVABILITY"; fi
}

# validate_names — these names go into paths of files written and deleted as root.
validate_names() {
  local key
  for key in UNIT_PREFIX CERT_NAME; do
    [[ ${!key} =~ ^[a-z0-9][a-z0-9-]*$ ]] ||
      die "$E_USAGE" "$key must hold lowercase letters, digits and hyphens, not '${!key}'"
  done
}

# validate_target — the target and, for an existing cluster, its context: never the default one.
validate_target() {
  case ${INSTALL_TARGET:-minikube} in
    minikube) ;;
    external)
      [[ -n ${CONFIG_EXPLICIT[KUBE_CONTEXT]+x} && -n ${KUBE_CONTEXT:-} ]] ||
        add_missing KUBE_CONTEXT "INSTALL_TARGET=external: set KUBE_CONTEXT to a context of kubeconfig"
      ;;
    *) die "$E_USAGE" "INSTALL_TARGET must be minikube or external" ;;
  esac
}

# validate_config [products] — modes and required parameters of external storages; with products
# (install) also the products and their sign-in.
# VALIDATE_COLLECT=1 — record the missing values and return: install asks for them in a terminal and
# validates strictly afterwards (lib/wizard.sh, wizard_missing_parameters).
validate_config() {
  local m
  CONFIG_MISSING=() CONFIG_MISSING_KEYS=()
  case ${STAND_AUTOSTART:-true} in
    true | false) ;;
    *) die "$E_USAGE" "STAND_AUTOSTART must be true or false" ;;
  esac
  validate_target
  case ${OBSERVABILITY:-true} in
    true | false) ;;
    *) die "$E_USAGE" "OBSERVABILITY must be true or false" ;;
  esac
  if ! [[ ${IMAGE_GC_HIGH:-85} =~ ^[0-9]+$ && ${IMAGE_GC_LOW:-80} =~ ^[0-9]+$ ]] ||
    ((${IMAGE_GC_LOW:-80} >= ${IMAGE_GC_HIGH:-85} || ${IMAGE_GC_HIGH:-85} > 100)); then
    die "$E_USAGE" "IMAGE_GC_LOW and IMAGE_GC_HIGH are percentages, IMAGE_GC_LOW < IMAGE_GC_HIGH ≤ 100"
  fi
  validate_names
  [[ ${IMAGE_GC_MAX_AGE:-336h} =~ ^[0-9]+[hms]$ ]] ||
    die "$E_USAGE" "IMAGE_GC_MAX_AGE must be a duration like 336h, not '$IMAGE_GC_MAX_AGE'"
  # The registry becomes a directory of certs.d in the node, and the list goes into a systemd unit: no dots of a path,
  # no repeats, none of the specifiers and escapes of systemd (% and \), and no login: the value is logged and
  # written into the unit, and a proxy with a login is not supported.
  local mirror seen=" " shown
  for mirror in ${REGISTRY_MIRRORS:-}; do
    [[ $mirror =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:[0-9]+)?=https?://[^/\"%\\@]+(/[^\"%\\@]*)?$ && ${mirror%%=*} != *..* ]] || {
      # A login in the URL must not reach the log either: name the address without it.
      shown=$(printf '%s' "$mirror" | sed -E 's#(://)[^/@]*@#\1#')
      die "$E_USAGE" "REGISTRY_MIRRORS: expected <registry>=<URL> without a login, such as docker.io=https://mirror.example.com, not '$shown'"
    }
    [[ $seen != *" ${mirror%%=*} "* ]] || die "$E_USAGE" "REGISTRY_MIRRORS: ${mirror%%=*} is named twice"
    seen+="${mirror%%=*} "
  done
  for m in POSTGRES_MODE KAFKA_MODE S3_MODE; do
    case ${!m} in
      internal | external) ;;
      *) die "$E_USAGE" "$m must be internal or external, not '${!m}'" ;;
    esac
  done
  if [[ $POSTGRES_MODE == external ]]; then
    local k
    for k in POSTGRES_HOST POSTGRES_PORT POSTGRES_DATABASE POSTGRES_USER POSTGRES_SSLMODE; do
      require_param POSTGRES_MODE "$k"
    done
    require_secret POSTGRES_MODE POSTGRES_PASSWORD
  fi
  if [[ $KAFKA_MODE == external ]]; then
    require_param KAFKA_MODE KAFKA_BOOTSTRAP
    require_param KAFKA_MODE KAFKA_SECURITY_PROTOCOL
    case ${KAFKA_SECURITY_PROTOCOL:-} in
      PLAINTEXT | "") ;;
      SASL_SSL)
        require_param KAFKA_MODE KAFKA_SASL_MECHANISM
        case ${KAFKA_SASL_MECHANISM:-} in
          PLAIN | SCRAM-SHA-512 | OAUTHBEARER | "") ;;
          *) die "$E_USAGE" "KAFKA_SASL_MECHANISM must be PLAIN, SCRAM-SHA-512 or OAUTHBEARER" ;;
        esac
        require_param KAFKA_MODE KAFKA_USERNAME
        require_secret KAFKA_MODE KAFKA_PASSWORD
        ;;
      *) die "$E_USAGE" "KAFKA_SECURITY_PROTOCOL must be PLAINTEXT or SASL_SSL" ;;
    esac
  fi
  if [[ $S3_MODE == external ]]; then
    for k in S3_ENDPOINT S3_REGION S3_BUCKET S3_PATH_STYLE; do
      require_param S3_MODE "$k"
    done
    require_secret S3_MODE S3_ACCESS_KEY
    require_secret S3_MODE S3_SECRET_KEY
  fi
  [[ $MK_MEMORY =~ ^[0-9]+[gGmM]$ ]] || die "$E_USAGE" "MK_MEMORY: expected a number with g or m, such as 12g"
  validate_public_config
  validate_grafana_auth
  validate_mcp_config
  validate_nabu_plugins
  # FTR.NAB.MEM-0003: speech recognition of Nabu and the personal space of one user
  case ${NABU_ASR:-true} in
    true | false) ;;
    *) die "$E_USAGE" "NABU_ASR must be true or false, not '$NABU_ASR'" ;;
  esac
  case ${NABU_ASR_STREAM:-true} in
    true | false) ;;
    *) die "$E_USAGE" "NABU_ASR_STREAM must be true or false, not '$NABU_ASR_STREAM'" ;;
  esac
  local engine
  for engine in "${NABU_ASR_ENGINE:-whisper}" "${NABU_ASR_BATCH_ENGINE:-whisper}" "${NABU_ASR_STREAM_ENGINE:-gigaam}"; do
    case $engine in
      whisper | gigaam) ;;
      *) die "$E_USAGE" "NABU_ASR_ENGINE, NABU_ASR_BATCH_ENGINE and NABU_ASR_STREAM_ENGINE must be whisper or gigaam, not '$engine'" ;;
    esac
  done
  case ${NABU_ASR_STREAM_CONTEXT_MS:-640} in
    160 | 320 | 640) ;;
    *) die "$E_USAGE" "NABU_ASR_STREAM_CONTEXT_MS must be 160, 320 or 640, not '$NABU_ASR_STREAM_CONTEXT_MS'" ;;
  esac
  [[ ${NABU_ASR_STREAM_SESSIONS:-2} =~ ^[1-9][0-9]*$ ]] ||
    die "$E_USAGE" "NABU_ASR_STREAM_SESSIONS: a number of dictations from 1, not '$NABU_ASR_STREAM_SESSIONS'"
  local model
  for model in "${NABU_ASR_MODEL:-small}" "${NABU_ASR_BATCH_MODEL:-large-v3-turbo}"; do
    [[ $model =~ ^[A-Za-z0-9._-]+$ ]] ||
      die "$E_USAGE" "NABU_ASR_MODEL and NABU_ASR_BATCH_MODEL: a model name such as small, distil-large-v3 or v4_rnnt, not '$model'"
  done
  [[ ${NABU_ASR_BATCH_REPLICAS:-1} =~ ^[1-9][0-9]*$ ]] ||
    die "$E_USAGE" "NABU_ASR_BATCH_REPLICAS: a number of replicas from 1, not '$NABU_ASR_BATCH_REPLICAS'"
  [[ ${NABU_SPACE_QUOTA:-20GB} =~ ^([1-9]|[1-9][0-9]|100)[Gg][Bb]$ ]] ||
    die "$E_USAGE" "NABU_SPACE_QUOTA: the space of one user from 1GB to 100GB, such as 20GB, not '$NABU_SPACE_QUOTA'"
  # FTR.INFRA.INST-0001 R11: the networks of the models of the company network — CIDRs separated by commas, or the
  # host of the model in NABU_MODEL_ADDRESS, which resolve_model_address turns into /32 entries.
  local cidr='([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}'
  [[ -z ${NABU_MODEL_EGRESS:-} || ${NABU_MODEL_EGRESS} =~ ^$cidr(,$cidr)*$ ]] ||
    die "$E_USAGE" "NABU_MODEL_EGRESS: CIDRs separated by commas, such as 10.20.30.0/24, not '$NABU_MODEL_EGRESS'"
  [[ -z ${NABU_MODEL_ADDRESS:-} || ${NABU_MODEL_ADDRESS} =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] ||
    die "$E_USAGE" "NABU_MODEL_ADDRESS: a host or an IPv4 address of the model, such as litellm.example.corp, not '$NABU_MODEL_ADDRESS'"
  if [[ ${1:-} == products ]]; then validate_products; fi
  [[ ${VALIDATE_COLLECT:-0} == 1 ]] || die_if_missing
}

# validate_nabu_plugins — NABU_PLUGINS: known plugin names, no repeats, and every plugin has a version.
validate_nabu_plugins() {
  local list=${NABU_PLUGINS:-} p var seen=""
  [[ -n $list ]] || return 0
  [[ $list =~ ^[a-z0-9-]+(,[a-z0-9-]+)*$ ]] ||
    die "$E_USAGE" "NABU_PLUGINS: plugin names separated by commas, such as memory,dashboards, not '$list'"
  local IFS=,
  for p in $list; do
    [[ " $seen " != *" $p "* ]] || die "$E_USAGE" "NABU_PLUGINS: plugin '$p' is named twice"
    var="NABU_PLUGIN_${p^^}_VERSION"
    var=${var//-/_}
    [[ -n ${!var:-} ]] || die "$E_USAGE" "NABU_PLUGINS: unknown plugin '$p' (no $var in config/versions.env)"
    seen+=" $p"
  done
}

# validate_grafana_auth — the sign-in of Grafana (R34): nothing for the local administrator, the GitHub app, or
# an OIDC client of its own or of the products. It needs public access: the callback is https://grafana.<domain>.
validate_grafana_auth() {
  local provider
  provider=$(grafana_auth_provider)
  case $provider in
    admin) return 0 ;;
    github | oidc) ;;
    *) die "$E_USAGE" "GRAFANA_AUTH must be admin, github or oidc, not '$provider'" ;;
  esac
  # A provider derived from an old configuration (only the app is set) is not an error when there is no
  # public access or no Grafana at all: it simply does not apply.
  if [[ -z ${GRAFANA_AUTH:-} ]] && { ! observability_enabled || [[ ${PUBLIC_ACCESS:-false} != true ]]; }; then
    return 0
  fi
  [[ -n ${GRAFANA_AUTH:-} || -z ${GRAFANA_GITHUB_CLIENT_ID:-} || (-z ${GRAFANA_OIDC_ISSUER:-} && -z ${GRAFANA_OIDC_CLIENT_ID:-}) ]] ||
    die "$E_USAGE" "both GitHub and OIDC are configured for Grafana: set GRAFANA_AUTH to github or oidc"
  observability_enabled || die "$E_USAGE" "Grafana sign-in needs OBSERVABILITY=true"
  [[ ${PUBLIC_ACCESS:-false} == true ]] ||
    die "$E_USAGE" "Grafana sign-in needs PUBLIC_ACCESS=true: the callback is https://grafana.<domain>"
  if [[ $provider == github ]]; then
    require_param PUBLIC_ACCESS=true GRAFANA_GITHUB_CLIENT_ID
    require_secret PUBLIC_ACCESS=true GRAFANA_GITHUB_CLIENT_SECRET
    require_param PUBLIC_ACCESS=true GRAFANA_GITHUB_ORG
    return 0
  fi
  [[ -n $(grafana_oidc_issuer) ]] ||
    add_missing GRAFANA_OIDC_ISSUER "GRAFANA_AUTH=oidc: neither GRAFANA_OIDC_ISSUER nor OIDC_ISSUER is set"
  if [[ ${GRAFANA_OIDC_REUSE:-true} == true ]]; then
    [[ ${AUTH_PROVIDER:-} == oidc ]] ||
      die "$E_USAGE" "GRAFANA_OIDC_REUSE=true needs AUTH_PROVIDER=oidc: the products have no OIDC client to reuse"
    [[ -n ${OIDC_CLIENT_ID:-} ]] ||
      add_missing OIDC_CLIENT_ID "GRAFANA_AUTH=oidc reuses the OIDC client of the products: OIDC_CLIENT_ID is not set"
    [[ -n $(grafana_oidc_client_secret) ]] ||
      add_missing OIDC_CLIENT_SECRET "GRAFANA_AUTH=oidc reuses the OIDC client of the products: neither OIDC_CLIENT_SECRET nor its _FILE is set, and no earlier install kept it"
  else
    require_param PUBLIC_ACCESS=true GRAFANA_OIDC_CLIENT_ID
    require_secret PUBLIC_ACCESS=true GRAFANA_OIDC_CLIENT_SECRET
  fi
  [[ ${GRAFANA_OIDC_SCOPES:-openid profile email groups} =~ ^[A-Za-z0-9_.:/-]+( [A-Za-z0-9_.:/-]+)*$ ]] ||
    die "$E_USAGE" "GRAFANA_OIDC_SCOPES: scopes separated by spaces, such as openid profile email groups"
}

validate_ingress_internal() {
  [[ ${INGRESS_CLASS:-traefik} == traefik ]] ||
    die "$E_USAGE" "INGRESS_MODE=internal installs Traefik, so INGRESS_CLASS must be traefik or INGRESS_MODE external"
  if tls_external; then
    # Traefik trusts X-Forwarded-* of the load balancer only: a client past it must not claim HTTPS.
    require_param TLS_TERMINATION=external TLS_PROXY_CIDRS
    [[ -z ${TLS_PROXY_CIDRS:-} || $TLS_PROXY_CIDRS =~ $CIDR_LIST_RE ]] ||
      die "$E_USAGE" "TLS_PROXY_CIDRS: addresses or CIDRs of the load balancer, comma-separated without spaces, not '$TLS_PROXY_CIDRS'"
    return 0
  fi
  require_param PUBLIC_ACCESS=true ACME_EMAIL
  [[ -z ${ACME_EMAIL:-} || $ACME_EMAIL == *@*.* ]] || die "$E_USAGE" "ACME_EMAIL: an email address is required"
  case ${ACME_ISSUER:-letsencrypt} in
    letsencrypt | letsencrypt-staging) ;;
    *) die "$E_USAGE" "ACME_ISSUER must be letsencrypt or letsencrypt-staging" ;;
  esac
}

# validate_ingress_external — the defaults name what the stand installs, so they do not count here.
validate_ingress_external() {
  local key keys=(INGRESS_CLASS ACME_ISSUER)
  # Behind a load balancer that terminates TLS the cluster issues no certificate.
  tls_external && keys=(INGRESS_CLASS)
  for key in "${keys[@]}"; do
    if [[ -z ${CONFIG_EXPLICIT[$key]+x} || -z ${!key} ]]; then
      add_missing "$key" "INGRESS_MODE=external: set $key to the name of an existing object of the cluster"
    elif ! [[ ${!key} =~ ^[a-z0-9][a-z0-9.-]*$ ]]; then
      die "$E_USAGE" "INGRESS_MODE=external: $key must be the name of an object of the cluster, not '${!key}'"
    fi
  done
  require_param INGRESS_MODE=external PUBLIC_BASE_DOMAIN
}

# validate_public_config — public access parameters (FTR.HMR.INFRA-0002, R21).
validate_public_config() {
  case ${PUBLIC_ACCESS:-false} in
    true) ;;
    false) return 0 ;;
    *) die "$E_USAGE" "PUBLIC_ACCESS must be true or false" ;;
  esac
  case ${PUBLIC_DNS_CHECK:-true} in
    true | false) ;;
    *) die "$E_USAGE" "PUBLIC_DNS_CHECK must be true or false" ;;
  esac
  case ${TLS_TERMINATION:-ingress} in
    ingress) ;;
    external) require_param TLS_TERMINATION=external PUBLIC_BASE_DOMAIN ;;
    *) die "$E_USAGE" "TLS_TERMINATION must be ingress or external" ;;
  esac
  if target_external; then require_param INSTALL_TARGET=external PUBLIC_BASE_DOMAIN; fi
  case ${INGRESS_MODE:-internal} in
    internal) validate_ingress_internal ;;
    external) validate_ingress_external ;;
    *) die "$E_USAGE" "INGRESS_MODE must be internal or external" ;;
  esac
  if [[ -n ${PUBLIC_BASE_DOMAIN:-} && ! $PUBLIC_BASE_DOMAIN =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]]; then
    die "$E_USAGE" "PUBLIC_BASE_DOMAIN: invalid name '$PUBLIC_BASE_DOMAIN'"
  fi
  if [[ -n ${PUBLIC_IP:-} && ! $PUBLIC_IP =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    die "$E_USAGE" "PUBLIC_IP: an IPv4 address is required"
  fi
}

# mem_mib <12g|12288m> — minikube memory in MiB.
mem_mib() {
  local v=${1,,}
  case $v in
    *g) echo $((${v%g} * 1024)) ;;
    *m) echo "${v%m}" ;;
    *) echo "$v" ;;
  esac
}

# to_bytes <Kubernetes quantity> — 512Mi, 1Gi, 1536Mi, 1G, 100k, 1024.
to_bytes() {
  local q=$1 n unit
  [[ -z $q ]] && {
    echo 0
    return
  }
  n=${q%%[A-Za-z]*}
  unit=${q#"$n"}
  case $unit in
    Ki) echo $((n * 1024)) ;;
    Mi) echo $((n * 1024 * 1024)) ;;
    Gi) echo $((n * 1024 * 1024 * 1024)) ;;
    Ti) echo $((n * 1024 * 1024 * 1024 * 1024)) ;;
    k) echo $((n * 1000)) ;;
    M) echo $((n * 1000 * 1000)) ;;
    G) echo $((n * 1000 * 1000 * 1000)) ;;
    '') echo "${n%%.*}" ;;
    *) echo 0 ;;
  esac
}

# human_duration <seconds> — 14m 32s.
human_duration() {
  local s=$1
  if ((s >= 60)); then printf '%dm %ds' $((s / 60)) $((s % 60)); else printf '%ds' "$s"; fi
}

# kube_context — the kubeconfig context: KUBE_CONTEXT or the context of the minikube profile.
kube_context() { echo "${KUBE_CONTEXT:-$MK_PROFILE}"; }
kc() { kubectl --context "$(kube_context)" "$@"; }
hm() { helm --kube-context "$(kube_context)" "$@"; }

# apply_stdin — kubectl apply from stdin (the manifest stays out of the arguments).
apply_stdin() { kc apply -f - >/dev/null; }

# env_fingerprint — the digest of the configuration and the secrets a pod reads at its start.
env_fingerprint() { jq -Sc '{config: (.config // {}), secrets: (.secrets // {})}' | sha256sum | awk '{print $1}'; }

# restart_stale_env <ns> <name> <fingerprint> <deployment…> — restarts the deployments whose environment differs from
# the one of their last start. A rollout at the same tag does not restart pods when only a secret or a ConfigMap
# changed, and a pod that started before its secret keeps the old values forever (a client of another secret answers
# invalid_client, and no install changes anything). The fingerprint of the last restart is kept in a ConfigMap of the
# namespace: absent — the pods are restarted once, which also fixes a stand whose pod is older than its secret.
restart_stale_env() {
  local ns=$1 name=$2 fp=$3 saved d
  shift 3
  saved=$(kc -n "$ns" get configmap "$name" -o jsonpath='{.data.sha256}' 2>/dev/null || true)
  [[ $fp != "$saved" ]] || return 0
  for d in "$@"; do
    log "$d reads another configuration now: restarting it"
    kc -n "$ns" rollout restart "deployment/$d" >/dev/null || return 1
  done
  for d in "$@"; do
    kc -n "$ns" rollout status "deployment/$d" --timeout="${HELM_TIMEOUT:-10m}" >/dev/null || return 1
  done
  jq -n --arg ns "$ns" --arg n "$name" --arg s "$fp" \
    '{apiVersion: "v1", kind: "ConfigMap",
      metadata: {name: $n, namespace: $ns, labels: {"app.kubernetes.io/managed-by": "installer"}},
      data: {sha256: $s}}' | apply_stdin
}
