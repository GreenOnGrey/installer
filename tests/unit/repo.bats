#!/usr/bin/env bats
# shellcheck disable=SC2034,SC2016,SC2030,SC2031,SC2153,SC2329
# OBS-06, PORT-01, DPL-02, DPL-05, DPL-09, RES: dashboards, portability, rollout.

load helpers

@test "OBS-06: dashboards reference only victoriametrics/victorialogs, without __inputs" {
  local f bad
  for f in "$ROOT"/dashboards/*.json; do
    jq -e 'has("__inputs") | not' "$f" >/dev/null || { echo "$f: __inputs"; return 1; }
    jq -e 'has("id") | not' "$f" >/dev/null || { echo "$f: id"; return 1; }
    bad=$(jq -r '[.. | objects | select(has("datasource")) | .datasource | select(. != null)
      | if type == "object" then (.uid // "") else . end]
      | map(select(. as $u | ["victoriametrics", "victorialogs", "__expr__", "grafana", "-- Grafana --", "-- Mixed --", "-- Dashboard --"] | index($u) | not))
      | unique | join(",")' "$f")
    [ -z "$bad" ] || { echo "$f: $bad"; return 1; }
    jq -e '.uid | startswith("hammurapi-")' "$f" >/dev/null || { echo "$f: uid"; return 1; }
  done
}

@test "OBS-06: the targets of a panel have unique refIds" {
  local f dup
  for f in "$ROOT"/dashboards/*.json; do
    dup=$(jq -r '[.. | objects | select(has("targets")) | [.targets[].refId]
      | select(length != (unique | length)) | .[0]] | unique | join(",")' "$f")
    [ -z "$dup" ] || { echo "$f: duplicate refId $dup"; return 1; }
  done
}

@test "R7: nine dashboards (six of the stand, ASR, sandboxes and agents of Nabu); the MCP dashboard is in the mcps chart" {
  [ "$(find "$ROOT/dashboards" -name '*.json' | wc -l)" -eq 9 ]
}

@test "PORT-01: no cloud API calls outside docs/, tests/e2e and .github" {
  run grep -rnE 'gcloud|metadata\.google|169\.254\.169\.254|googleapis\.com/compute' "$ROOT" \
    --include='*.sh' --include='*.yaml' --include='*.env' --include='*.tpl' \
    --exclude-dir=docs --exclude-dir=e2e --exclude-dir=.github --exclude-dir=.git --exclude-dir=.work --exclude-dir=logs \
    --exclude=local.env.example
  [ "$status" -eq 1 ]
}

@test "DPL-02: a tag not in the format vX.Y.Z: an error" {
  run bash "$ROOT/.github/scripts/resolve-tag.sh" v1.4
  [ "$status" -eq 1 ]
  run bash "$ROOT/.github/scripts/resolve-tag.sh" "v1.4.0; rm -rf /"
  [ "$status" -eq 1 ]
  run bash "$ROOT/.github/scripts/resolve-tag.sh" v1.4.0
  [ "$status" -eq 0 ]
  [ "$output" = v1.4.0 ]
}

@test "DPL-02: the workflow runs only on tags v*.*.*" {
  grep -q 'tags: \["v\*\.\*\.\*"\]' "$ROOT/.github/workflows/deploy-prod.yml"
  grep -q 'concurrency: { group: deploy-prod, cancel-in-progress: false }' "$ROOT/.github/workflows/deploy-prod.yml"
}

@test "DPL-09: host key checking stays on" {
  ssh-keygen -q -t ed25519 -N '' -f "$BATS_TEST_TMPDIR/k"
  export SSH_DIR=$BATS_TEST_TMPDIR/ssh PROD_HOST=203.0.113.10 PROD_USER=deploy
  PROD_SSH_KEY=$(cat "$BATS_TEST_TMPDIR/k")
  export PROD_SSH_KEY
  PROD_KNOWN_HOSTS="203.0.113.10 ssh-ed25519 AAAA" run bash "$ROOT/.github/scripts/ssh-setup.sh"
  [ "$status" -eq 0 ]
  [[ $output == *"$(cut -d' ' -f1-2 "$BATS_TEST_TMPDIR/k.pub")"* ]]
  grep -q 'StrictHostKeyChecking yes' "$SSH_DIR/config"
  not_grep -qi 'StrictHostKeyChecking no' "$SSH_DIR/config"
  grep -q "UserKnownHostsFile $SSH_DIR/deploy_known_hosts" "$SSH_DIR/config"
  not_grep -rqi 'StrictHostKeyChecking=no' "$ROOT/.github"
}

@test "DPL-09: an unreadable key: an error before connecting" {
  export SSH_DIR=$BATS_TEST_TMPDIR/ssh PROD_HOST=h PROD_USER=u PROD_SSH_KEY=not-a-key PROD_KNOWN_HOSTS="h ssh-ed25519 AAAA"
  run bash "$ROOT/.github/scripts/ssh-setup.sh"
  [ "$status" -eq 1 ]
  [[ $output == *"PROD_SSH_KEY cannot be read"* ]]
}

@test "DPL-09: connecting without a host fingerprint is forbidden" {
  export SSH_DIR=$BATS_TEST_TMPDIR/ssh PROD_HOST=h PROD_USER=u PROD_SSH_KEY=key PROD_KNOWN_HOSTS=""
  run bash "$ROOT/.github/scripts/ssh-setup.sh"
  [ "$status" -eq 1 ]
  [[ $output == *"PROD_KNOWN_HOSTS"* ]]
}

@test "DPL-05: an up is running on the machine: code 17" {
  command -v flock >/dev/null || skip "no flock"
  setup_stubs
  load_script
  LOCK_FILE=$BATS_TEST_TMPDIR/lock
  : >"$LOCK_FILE"
  flock "$LOCK_FILE" sleep 5 &
  sleep 0.5
  run acquire_lock
  [ "$status" -eq 17 ]
  [[ $output == *"already running"* ]]
  kill %1 2>/dev/null || true
}

# fake_release <production directory> — an export v1.0.0 whose installer prints its environment and arguments.
fake_release() {
  mkdir -p "$1/releases/v1.0.0" "$1/logs"
  printf '#!/usr/bin/env bash\necho "args: $*"\necho "public=${PUBLIC_ACCESS:-} email=${ACME_EMAIL:-} id=${GRAFANA_GITHUB_CLIENT_ID:-} org=${GRAFANA_GITHUB_ORG:-} secret=${GRAFANA_GITHUB_CLIENT_SECRET:-}"\n' \
    >"$1/releases/v1.0.0/installer"
}

@test "PUB-15: parameters from GitHub go to the environment of up through stdin, not argv or disk" {
  local d=$BATS_TEST_TMPDIR/prod
  fake_release "$d"
  run bash "$ROOT/.github/scripts/deploy-remote.sh" up "$d" v1.0.0 abc anna \
    <<<$'PUBLIC_ACCESS=true\nACME_EMAIL=ops@example.org\nGRAFANA_GITHUB_CLIENT_ID=Ov23li1\r\nGRAFANA_GITHUB_CLIENT_SECRET=s3cr=t $x;`y`\n'
  [ "$status" -eq 0 ]
  [[ $output == *'public=true email=ops@example.org id=Ov23li1 org= secret=s3cr=t $x;`y`'* ]]
  [[ $output == *"parameter from GitHub: GRAFANA_GITHUB_CLIENT_SECRET"* ]]
  [[ $(grep 'args:' <<<"$output") != *s3cr* ]]
  not_grep -rq s3cr "$d" --exclude=installer
  # Git Bash emulates symlinks with a copy, so this check is Linux only.
  [[ $(uname) != Linux ]] || [ "$(readlink "$d/current")" = releases/v1.0.0 ]
}

@test "FTR.INFRA.INST-0001 tech §9: an up of a tag before the rename holds the old lock: code 17" {
  load_script
  LOCK_FILE=$BATS_TEST_TMPDIR/lock
  OLD_LOCK_FILE=$BATS_TEST_TMPDIR/old-lock
  : >"$LOCK_FILE"
  : >"$OLD_LOCK_FILE"
  flock "$OLD_LOCK_FILE" sleep 5 &
  sleep 0.2
  run acquire_lock
  [ "$status" -eq 17 ]
  [[ $output == *"$OLD_LOCK_FILE"* ]]
}

@test "FTR.INFRA.INST-0001 R26: a rollback to a tag before the rename: up and status through hammurapi-infra.sh" {
  local d=$BATS_TEST_TMPDIR/prod
  fake_release "$d"
  mv "$d/releases/v1.0.0/installer" "$d/releases/v1.0.0/hammurapi-infra.sh"
  run bash "$ROOT/.github/scripts/deploy-remote.sh" up "$d" v1.0.0 abc anna </dev/null
  [ "$status" -eq 0 ]
  [[ $output == *"args: up"* ]]
  run bash "$ROOT/.github/scripts/deploy-remote.sh" status "$d" v1.0.0
  [ "$status" -eq 0 ]
  [[ $output == *"args: status"* ]]
}

@test "FTR.NAB.CMN-0006: MCP server options from GitHub go to the environment of up" {
  local d=$BATS_TEST_TMPDIR/prod
  mkdir -p "$d/releases/v1.0.0" "$d/logs"
  printf '#!/usr/bin/env bash\necho "mcp=${MCP_DOCLING:-}/${MCP_YANDEX_MAIL:-}/${MCP_DOCGEN:-} url=${MCP_SEARCH_URL:-}"\n' >"$d/releases/v1.0.0/installer"
  run bash "$ROOT/.github/scripts/deploy-remote.sh" up "$d" v1.0.0 abc anna \
    <<<$'MCP_DOCLING=true\nMCP_YANDEX_MAIL=true\nMCP_DOCGEN=true\nMCP_SEARCH_URL=https://api.deepseek.com\n'
  [ "$status" -eq 0 ]
  [[ $output == *"mcp=true/true/true url=https://api.deepseek.com"* ]]
}

@test "PUB-15: a foreign parameter from GitHub: code 2, up does not start" {
  local d=$BATS_TEST_TMPDIR/prod
  fake_release "$d"
  run bash "$ROOT/.github/scripts/deploy-remote.sh" up "$d" v1.0.0 abc anna <<<'POSTGRES_PASSWORD=x'
  [ "$status" -eq 2 ]
  [[ $output == *"POSTGRES_PASSWORD"* && $output != *"args:"* ]]
}

@test "RES: to_bytes understands Kubernetes units" {
  source "$ROOT/lib/common.sh"
  [ "$(to_bytes 512Mi)" -eq 536870912 ]
  [ "$(to_bytes 1Gi)" -eq 1073741824 ]
  [ "$(to_bytes 16384Ki)" -eq 16777216 ]
  [ "$(to_bytes 1G)" -eq 1000000000 ]
  [ "$(to_bytes 1024)" -eq 1024 ]
}
