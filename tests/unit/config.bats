#!/usr/bin/env bats
# shellcheck disable=SC2034,SC2016,SC2030,SC2031,SC2153,SC2329
# R12, R13: configuration, external mode, secrets.

load helpers

setup() {
  setup_stubs
  load_script
}

@test "SEC-03: a password directly in local.env: code 2" {
  printf 'POSTGRES_MODE=external\nPOSTGRES_PASSWORD=s3cret\n' >"$BATS_TEST_TMPDIR/local.env"
  run load_config "$ROOT" "$BATS_TEST_TMPDIR/local.env"
  [ "$status" -eq 2 ]
  [[ $output == *"POSTGRES_PASSWORD is written directly"* ]]
  [[ $output != *"s3cret"* ]]
}

@test "R11: a version of the release set in local.env: code 2, every key named" {
  # FTR.INFRA.INST-0001 R11, R25: versions come from config/versions.env only; a stale pin in the file of the machine
  # made a rollout differ from the file of the release and from the rollouts of CI
  printf 'NABU_CHART_VERSION=0.3.63\nHAMMURAPI_CORE_VERSION=v0.15.0\n' >"$BATS_TEST_TMPDIR/local.env"
  run load_config "$ROOT" "$BATS_TEST_TMPDIR/local.env"
  [ "$status" -eq 2 ]
  [[ $output == *NABU_CHART_VERSION* && $output == *HAMMURAPI_CORE_VERSION* ]]
  [[ $output == *"config/versions.env"* ]]
}

@test "R11: an environment variable still wins over a version of the release set" {
  # an escape hatch for one run: the value of the environment, not of the file and not of the release set
  printf 'NOTHING=1\n' >"$BATS_TEST_TMPDIR/local.env"
  export NABU_CHART_VERSION=9.9.9
  load_config "$ROOT" "$BATS_TEST_TMPDIR/local.env"
  [ "$NABU_CHART_VERSION" = "9.9.9" ]
}

@test "R17, R25: the charts of the release set install on a stand with TLS on a load balancer" {
  # FTR.INFRA.INST-0001 R25, decision 62: the set names published charts of the release line; a chart below
  # TLS_EXTERNAL_CHART_MIN stops every install of a two-product stand with TLS on a load balancer with code 2,
  # and no version may be pinned in the file of the machine to work around it (R11)
  local chart
  for chart in "$NABU_CHART_VERSION" "$HAMMURAPI_CHART_VERSION"; do
    [ "$(printf '%s\n%s\n' "$TLS_EXTERNAL_CHART_MIN" "$chart" | sort -V | head -1)" = "$TLS_EXTERNAL_CHART_MIN" ]
  done
}

@test "SEC-03: a path to a password file (*_FILE) in local.env is allowed" {
  printf 'POSTGRES_PASSWORD_FILE=/secure/pg\n' >"$BATS_TEST_TMPDIR/local.env"
  run load_config "$ROOT" "$BATS_TEST_TMPDIR/local.env"
  [ "$status" -eq 0 ]
}

@test "configuration: an environment variable wins over local.env, and local.env over defaults.env" {
  printf 'MK_CPUS=5\nVM_RETENTION=30d\n' >"$BATS_TEST_TMPDIR/local.env"
  # load_script already loaded the defaults, so reset them as in a new process.
  unset MK_CPUS VM_RETENTION VL_RETENTION
  MK_CPUS=6 load_config "$ROOT" "$BATS_TEST_TMPDIR/local.env"
  [ "$MK_CPUS" = 6 ]
  [ "$VM_RETENTION" = 30d ]
  [ "$VL_RETENTION" = 3d ]
}

@test "EXT-06: external Postgres without a host: code 2 with the parameter name" {
  POSTGRES_MODE=external POSTGRES_HOST=""
  run validate_config
  [ "$status" -eq 2 ]
  [[ $output == *"POSTGRES_HOST"* ]]
}

@test "EXT-06: external Postgres without a password: code 2" {
  POSTGRES_MODE=external POSTGRES_HOST=db POSTGRES_PORT=5432 POSTGRES_DATABASE=h POSTGRES_USER=h POSTGRES_SSLMODE=require
  unset POSTGRES_PASSWORD POSTGRES_PASSWORD_FILE
  run validate_config
  [ "$status" -eq 2 ]
  [[ $output == *"POSTGRES_PASSWORD"* ]]
}

@test "EXT-06: a password from a *_FILE file is accepted" {
  POSTGRES_MODE=external POSTGRES_HOST=db POSTGRES_PORT=5432 POSTGRES_DATABASE=h POSTGRES_USER=h POSTGRES_SSLMODE=require
  echo -n secret >"$BATS_TEST_TMPDIR/pg"
  POSTGRES_PASSWORD_FILE=$BATS_TEST_TMPDIR/pg
  run validate_config
  [ "$status" -eq 0 ]
  [ "$(secret_value POSTGRES_PASSWORD)" = secret ]
}

@test "EXT-06: external Kafka SASL_SSL without a mechanism: code 2" {
  KAFKA_MODE=external KAFKA_BOOTSTRAP=b:9092 KAFKA_SECURITY_PROTOCOL=SASL_SSL KAFKA_SASL_MECHANISM=""
  run validate_config
  [ "$status" -eq 2 ]
  [[ $output == *"KAFKA_SASL_MECHANISM"* ]]
}

@test "EXT-06: an unknown Kafka protocol: code 2" {
  KAFKA_MODE=external KAFKA_BOOTSTRAP=b:9092 KAFKA_SECURITY_PROTOCOL=SSL
  run validate_config
  [ "$status" -eq 2 ]
}

@test "EXT-06: a wrong mode: code 2" {
  S3_MODE=managed
  run validate_config
  [ "$status" -eq 2 ]
  [[ $output == *"S3_MODE"* ]]
}

@test "EXT-02 (U): an external IP host gives isIP, a DNS name does not" {
  POSTGRES_MODE=external POSTGRES_HOST=10.20.0.5 POSTGRES_PORT=5432
  S3_MODE=external S3_ENDPOINT=https://storage.googleapis.com
  run external_values
  [[ $output == *"postgres.external.isIP=true"* ]]
  [[ $output == *"s3.external.host=storage.googleapis.com"* && $output == *"s3.external.port=443"* ]]
  [[ $output != *"s3.external.isIP"* ]]
}

@test "built-in mode: external_values prints nothing" {
  run external_values
  [ -z "$output" ]
}

@test "SEC-02: an existing secret is not recreated" {
  stub kubectl 'exit 0'
  run ensure_secret storages postgres-credentials kubernetes.io/basic-auth username hammurapi password x
  [ "$status" -eq 0 ]
  called "kubectl --context greenongrey -n storages get secret postgres-credentials"
  not_called "kubectl --context greenongrey create"
}

@test "SEC-02: a missing secret is created, the value goes through stdin" {
  stub kubectl '[[ $* == *"get secret"* ]] && exit 1; [[ $* == *"create -f -"* ]] && cat >"$STUBS/../created.yaml"; exit 0'
  run ensure_secret storages grafana-admin Opaque admin-password topsecret
  [ "$status" -eq 0 ]
  not_called topsecret
  grep -q "admin-password: $(printf topsecret | base64)" "$BATS_TEST_TMPDIR/created.yaml"
  grep -q "app.kubernetes.io/managed-by: installer" "$BATS_TEST_TMPDIR/created.yaml"
}

@test "SEC: a generated password has 32 alphanumeric characters" {
  run gen_password
  [[ $output =~ ^[A-Za-z0-9]{32}$ ]]
}

@test "STO-04 (U): keys of postgres-conn in external mode match the specification" {
  stub kubectl '[[ $* == *"apply -f -"* ]] && cat >"$STUBS/../conn.yaml"; exit 0'
  POSTGRES_MODE=external POSTGRES_HOST=db POSTGRES_PORT=5432 POSTGRES_DATABASE=h POSTGRES_USER=u POSTGRES_SSLMODE=require POSTGRES_PASSWORD='p@ss'
  run write_postgres_conn
  [ "$status" -eq 0 ]
  keys=$(sed -n 's/^  \([a-z_]*\): .*/\1/p' "$BATS_TEST_TMPDIR/conn.yaml" | grep -v -e '^name$' -e '^namespace$' | sort | tr '\n' ' ')
  [ "$keys" = "database host password port sslmode uri username " ]
  uri=$(sed -n 's/^  uri: //p' "$BATS_TEST_TMPDIR/conn.yaml" | base64 -d)
  [ "$uri" = "postgresql://u:p%40ss@db:5432/h?sslmode=require" ]
}

@test "STO-04 (U): keys of kafka-conn and s3-conn" {
  stub kubectl '[[ $* == *"apply -f -"* ]] && cat >>"$STUBS/../conn.yaml"; exit 0'
  KAFKA_MODE=external KAFKA_BOOTSTRAP=b:9092 KAFKA_SECURITY_PROTOCOL=SASL_SSL KAFKA_SASL_MECHANISM=PLAIN KAFKA_USERNAME=u KAFKA_PASSWORD=p
  S3_MODE=external S3_ENDPOINT=https://storage.googleapis.com S3_REGION=r S3_BUCKET=b S3_ACCESS_KEY=a S3_SECRET_KEY=s S3_PATH_STYLE=false
  write_kafka_conn
  write_s3_conn
  keys=$(sed -n 's/^  \([a-z_]*\): .*/\1/p' "$BATS_TEST_TMPDIR/conn.yaml" | grep -v -e '^name$' -e '^namespace$' | sort | tr '\n' ' ')
  [ "$keys" = "access_key bootstrap_servers bucket endpoint password path_style region sasl_mechanism secret_key security_protocol username " ]
}

@test "configuration: image garbage collection: IMAGE_GC_LOW < IMAGE_GC_HIGH ≤ 100, the age is a duration" {
  IMAGE_GC_HIGH=80 IMAGE_GC_LOW=85
  run validate_config
  [ "$status" -eq 2 ]
  [[ $output == *"IMAGE_GC_LOW < IMAGE_GC_HIGH"* ]]
  IMAGE_GC_HIGH=85 IMAGE_GC_LOW=80 IMAGE_GC_MAX_AGE=14d
  run validate_config
  [ "$status" -eq 2 ]
  [[ $output == *"IMAGE_GC_MAX_AGE"* ]]
}

@test "FTR.INFRA.INST-0001 R28: check_pods skips probes of this release and of an older tag" {
  run grep -c "managed-by notin (installer,hammurapi-infra)" "$ROOT/lib/checks.sh"
  [ "$output" -eq 1 ]
}

@test "probes: a label on the Job and the pod, check_pods of other runs skips them" {
  run bash -c 'source "$1"; probe_job_manifest storage-probe check - - -' _ "$ROOT/lib/checks.sh"
  [ "$status" -eq 0 ]
  [ "$(grep -c 'app.kubernetes.io/managed-by: installer' <<<"$output")" -eq 2 ]
}

@test "FTR.INFRA.INST-0001 R8: all cluster access goes to KUBE_CONTEXT, by default the context of the profile" {
  stub kubectl 'exit 0'
  stub helm 'exit 0'
  kc get ns
  hm list
  called "kubectl --context $MK_PROFILE get ns"
  called "helm --kube-context $MK_PROFILE list"
  KUBE_CONTEXT=other
  kc get pods
  hm status x
  called "kubectl --context other get pods"
  called "helm --kube-context other status x"
}

@test "FTR.INFRA.INST-0001 R8: the context is set only through kc and hm" {
  not_grep -nE '(kubectl|helm) +--(kube-)?context' "$ROOT"/lib/[a-bd-z]*.sh "$ROOT"/lib/cluster.sh "$ROOT"/lib/checks.sh
}

@test "PROD-05 (U), FTR.INFRA.INST-0001 R28: a new install has the names of the installer" {
  [ "$MK_PROFILE" = greenongrey ]
  [ "$UNIT_PREFIX" = greenongrey ]
  [ "$CERT_NAME" = greenongrey-public ]
  [ "$LOCK_FILE" = /var/lock/installer.lock ]
  [ "$(kube_context)" = greenongrey ]
}

@test "TGT-09, FTR.INFRA.INST-0001 R28: another profile exists: code 2, no second cluster" {
  mkdir -p "$MINIKUBE_HOME/profiles/hammurapi"
  : >"$MINIKUBE_HOME/profiles/hammurapi/config.json"
  run check_single_profile
  [ "$status" -eq 2 ]
  [[ $output == *"profile hammurapi"* && $output == *"MK_PROFILE=greenongrey"* ]]
  [[ $output == *UNIT_PREFIX* && $output == *CERT_NAME* ]]
}

@test "FTR.INFRA.INST-0001 R28: the profile of the config exists, or none exists: no error" {
  run check_single_profile
  [ "$status" -eq 0 ]
  mkdir -p "$MINIKUBE_HOME/profiles/hammurapi" "$MINIKUBE_HOME/profiles/other"
  : >"$MINIKUBE_HOME/profiles/hammurapi/config.json"
  : >"$MINIKUBE_HOME/profiles/other/config.json"
  MK_PROFILE=hammurapi run check_single_profile
  [ "$status" -eq 0 ]
}

@test "FTR.INFRA.INST-0001 R28: an invalid UNIT_PREFIX or CERT_NAME: code 2" {
  UNIT_PREFIX='a b;' run validate_config
  [ "$status" -eq 2 ]
  CERT_NAME='../x' run validate_config
  [ "$status" -eq 2 ]
}

@test "FTR.INFRA.INST-0001 tech §3: the config file of deploy scripts, the old name still works" {
  unset INSTALLER_CONFIG HAMMURAPI_INFRA_CONFIG
  [ "$(installer_config)" = /opt/installer/local.env ]
  [ "$(HAMMURAPI_INFRA_CONFIG=/old installer_config)" = /old ]
  [ "$(INSTALLER_CONFIG=/new HAMMURAPI_INFRA_CONFIG=/old installer_config)" = /new ]
}

@test "RES-07 (U): an invalid OBSERVABILITY: code 2" {
  OBSERVABILITY=maybe run validate_config
  [ "$status" -eq 2 ]
  [[ $output == *OBSERVABILITY* ]]
}

# --- Probes of external storages: the container scripts with stubs (R15, R16) ---

# probe <script> — runs a container script as the Job does.
probe() { MODE=check sh -c "$1"; }

s3_stub() {
  stub aws '
case "$*" in
  *configure*) exit 0 ;;
  *"head-bucket --bucket ${NO_BUCKET:-none}"*) echo "An error occurred (404)" >&2; exit 1 ;;
  *head-bucket*) exit 0 ;;
  *"s3 cp - s3://"*) cat >/dev/null; [[ -z $NO_WRITE ]] || { echo "AccessDenied" >&2; exit 1; } ;;
  *"s3 cp s3://"*) [[ -z $NO_READ ]] || exit 1; echo "$PROBE_ID" ;;
  *"s3 rm"*) [[ -z $NO_DELETE ]] || { echo "AccessDenied" >&2; exit 1; } ;;
esac'
  export S3_endpoint=https://s3.example S3_access_key=a S3_secret_key=b S3_region=r S3_path_style=true PROBE_ID=id1 S3_BUCKETS="b1 b2"
}

@test "RES-03 (U): writes, reads and deletes the object in each bucket, nothing stays" {
  s3_stub
  run probe "$S3_PROBE"
  [ "$status" -eq 0 ]
  called "s3 cp - s3://b1/.installer-check/id1"
  called "s3 rm s3://b1/.installer-check/id1"
  called "s3 rm s3://b2/.installer-check/id1"
}

@test "RES-03 (U): no bucket: the bucket is named" {
  s3_stub
  NO_BUCKET=b2 run probe "$S3_PROBE"
  [ "$status" -eq 1 ]
  [[ $output == *"bucket b2 at https://s3.example does not exist"* ]]
}

@test "RES-03 (U): read-only keys: the bucket and the operation are named" {
  s3_stub
  NO_WRITE=1 run probe "$S3_PROBE"
  [ "$status" -eq 1 ]
  [[ $output == *"bucket b1: write failed: AccessDenied"* ]]
}

@test "RES-04 (U): a failed read still removes the object; a failed delete is reported" {
  s3_stub
  NO_READ=1 run probe "$S3_PROBE"
  [ "$status" -eq 1 ]
  [[ $output == *"bucket b1: read failed"* && $output != *stays* ]]
  called "s3 rm s3://b1/.installer-check/id1"
  NO_DELETE=1 run probe "$S3_PROBE"
  [ "$status" -eq 1 ]
  [[ $output == *"bucket b1: delete failed, .installer-check/id1 stays"* ]]
}

pg_stub() {
  stub pg_isready 'exit 0'
  stub psql 'cat >/dev/null; echo "$PG_ANSWER"'
  export PG_host=db PG_port=5432 PG_username=owner PG_password=p PG_database=d PG_sslmode=require NABU_DB=nabu NABU_ROLE=nabu
}

@test "RES-05 (U): Postgres with vector and the rights: passes" {
  pg_stub
  PG_ANSWER="1 t t f" run probe "$PG_PROBE"
  [ "$status" -eq 0 ]
}

@test "RES-05 (U): no vector: the reason is named" {
  pg_stub
  PG_ANSWER="0 t t f" run probe "$PG_PROBE"
  [ "$status" -eq 1 ]
  [[ $output == *"extension vector is not available at db"* ]]
}

@test "RES-05 (U): no rights and no database: fails; a database created in advance passes" {
  pg_stub
  PG_ANSWER="1 f t f" run probe "$PG_PROBE"
  [ "$status" -eq 1 ]
  [[ $output == *"owner cannot create databases and database nabu does not exist"* ]]
  PG_ANSWER="1 f t t" run probe "$PG_PROBE"
  [ "$status" -eq 0 ]
}

@test "RES-05 (U): no CREATEROLE fails even with the database in advance: the rollout sets the password of the role" {
  pg_stub
  PG_ANSWER="1 t f t" run probe "$PG_PROBE"
  [ "$status" -eq 1 ]
  [[ $output == *"owner has no CREATEROLE"* ]]
}

@test "RES-05 (U): a wrong password or an unknown answer is not taken for a pass" {
  pg_stub
  PG_ANSWER='psql: FATAL: password authentication failed' run probe "$PG_PROBE"
  [ "$status" -eq 1 ]
  [[ $output == "Postgres: authentication failed" ]]
  PG_ANSWER='ERROR: permission denied' run probe "$PG_PROBE"
  [ "$status" -eq 1 ]
  [[ $output == *"permission denied"* ]]
}

@test "R15: the Job checks the buckets of both products" {
  run probe_job_manifest external-check check - - s3
  [ "$status" -eq 0 ]
  [[ $output == *'S3_BUCKETS, value: "hammurapi nabu"'* ]]
  NABU_S3_BUCKET=old run probe_job_manifest external-check check - - s3
  [[ $output == *'S3_BUCKETS, value: "hammurapi old"'* ]]
}

@test "FTR.NAB.PLG-0001: NABU_PLUGINS names known plugins only" {
  NABU_PLUGINS=memory,dashboards
  run validate_nabu_plugins
  [ "$status" -eq 0 ]
  NABU_PLUGINS=memory,unknown
  run validate_nabu_plugins
  [ "$status" -eq 2 ]
  [[ $output == *unknown* ]]
  NABU_PLUGINS=memory,memory
  run validate_nabu_plugins
  [ "$status" -eq 2 ]
  [[ $output == *twice* ]]
}

@test "RES-06 (U): the Kafka probe reads from the earliest retained offset and names the last kcat line" {
  stub kcat '
echo "% Reading configuration from file /tmp/kcat.conf" >&2
case "$*" in
  *" -P "*) cat >/dev/null; exit 0 ;;
  *" -C "*) echo "$PROBE_ID"; exit 0 ;;
esac'
  export KAFKA_bootstrap_servers=k:9092 KAFKA_security_protocol=PLAINTEXT KAFKA_sasl_mechanism="" MODE=full PROBE_ID=id1
  run sh -c "$KAFKA_PROBE"
  [ "$status" -eq 0 ]
  [[ $output == *"Kafka: write and read ok"* ]]
  called "kcat -F /tmp/kcat.conf -C -t installer-probe -o -20 -X auto.offset.reset=earliest -e -q -m 15"
}

@test "RES-06 (U): a Kafka readback failure names the kcat error, not the config note" {
  stub kcat '
case "$*" in
  *" -P "*) cat >/dev/null; exit 0 ;;
  *" -C "*) echo "% Reading configuration from file /tmp/kcat.conf" >&2; echo "% ERROR: Broker transport failure" >&2; exit 0 ;;
esac'
  export KAFKA_bootstrap_servers=k:9092 KAFKA_security_protocol=PLAINTEXT KAFKA_sasl_mechanism="" MODE=full PROBE_ID=id1
  run sh -c "$KAFKA_PROBE"
  [ "$status" -eq 1 ]
  [[ $output == *"Kafka: the written message was not read back % ERROR: Broker transport failure"* ]]
  [[ $output != *"Reading configuration"* ]]
}
