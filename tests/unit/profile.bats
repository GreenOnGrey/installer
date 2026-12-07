#!/usr/bin/env bats
# shellcheck disable=SC2034,SC2016,SC2030,SC2031,SC2153,SC2329
# FTR.INFRA.INST-0001 R38: the resources of the profile of minikube against the configuration of the machine.

load helpers

setup() {
  setup_stubs
  load_script
  export MINIKUBE_HOME=$BATS_TEST_TMPDIR/minikube
  MK_PROFILE=stand
  mkdir -p "$MINIKUBE_HOME/profiles/stand"
}

# profile_json <cpus> <memory mib> <disk mib> — the profile as minikube keeps it.
profile_json() {
  printf '{"Name":"stand","Driver":"docker","CPUs":%s,"Memory":%s,"DiskSize":%s}\n' "$1" "$2" "$3" \
    >"$MINIKUBE_HOME/profiles/stand/config.json"
}

@test "R38: the resources of the profile against the configuration" {
  profile_json 4 12288 61440
  MK_CPUS=6 MK_MEMORY=20g MK_DISK=80g
  run profile_drift
  [ "$status" -eq 0 ]
  [ "$output" = "CPUs 4 → 6, memory 12g → 20g, disk 60g → 80g" ]
}

@test "R38: equal resources are no drift; a profile of another layout keeps them on its first node" {
  profile_json 6 20480 81920
  MK_CPUS=6 MK_MEMORY=20g MK_DISK=80g
  run profile_drift
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  printf '{"Nodes":[{"CPUs":2,"Memory":4096,"DiskSize":20480}]}\n' >"$MINIKUBE_HOME/profiles/stand/config.json"
  run profile_drift
  [ "$output" = "CPUs 2 → 6, memory 4g → 20g, disk 20g → 80g" ]
}

@test "R38: no profile and an existing cluster: nothing to compare" {
  rm -rf "$MINIKUBE_HOME/profiles/stand"
  MK_CPUS=6 MK_MEMORY=20g MK_DISK=80g
  run profile_drift
  [ -z "$output" ]
  mkdir -p "$MINIKUBE_HOME/profiles/stand"
  profile_json 4 12288 61440
  INSTALL_TARGET=external KUBE_CONTEXT=somewhere
  run profile_drift
  [ -z "$output" ]
}

@test "R38: update --resize changes the existing container and synchronizes its profile" {
  profile_json 4 12288 61440
  meminfo_gb 32
  MK_CPUS=6 MK_MEMORY=20g MK_DISK=80g
  RESIZE=1
  host_cpus() { echo 8; }
  stub docker 'case "$1" in
    info) echo 8 ;;
    inspect)
      if [[ $(grep -c "docker inspect" "$CALLS") -eq 1 ]]; then echo "12884901888 4000000000"; else echo "21474836480 6000000000"; fi ;;
  esac'
  cluster_running() { return 1; }
  registry_mirrors() { :; }
  kubelet_gc() { :; }
  preload_probe_images() { :; }
  ensure_stand_namespaces() { :; }
  install_autostart() { :; }
  run cluster_up
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  called "minikube stop -p stand"
  called "docker update --cpus=6 --memory=20g --memory-swap=20g stand"
  called "docker inspect --format {{.HostConfig.Memory}} {{.HostConfig.NanoCpus}} stand"
  called "minikube start -p stand --driver=docker --kubernetes-version=$K8S_VERSION --cpus=6 --memory=20g --disk-size=80g"
  not_called "minikube delete"
  [ "$(jq -r '.CPUs' "$MINIKUBE_HOME/profiles/stand/config.json")" = 6 ]
  [ "$(jq -r '.Memory' "$MINIKUBE_HOME/profiles/stand/config.json")" = 20480 ]
  [ "$(jq -r '.DiskSize' "$MINIKUBE_HOME/profiles/stand/config.json")" = 61440 ]
  local stop_line update_line start_line
  stop_line=$(grep -n 'minikube stop' "$CALLS" | cut -d: -f1)
  update_line=$(grep -n 'docker update' "$CALLS" | cut -d: -f1)
  start_line=$(grep -n 'minikube start' "$CALLS" | cut -d: -f1)
  [ "$stop_line" -lt "$update_line" ]
  [ "$update_line" -lt "$start_line" ]
}

@test "R38: resize also shrinks resources and preserves the other fields of a node profile" {
  printf '{"Name":"stand","Driver":"docker","CPUs":6,"Memory":20480,"DiskSize":61440,"Nodes":[{"Name":"stand","IP":"192.168.49.2","Port":8443,"KubernetesVersion":"v1.34.1","ControlPlane":true,"Worker":false}]}\n' \
    >"$MINIKUBE_HOME/profiles/stand/config.json"
  MK_CPUS=3 MK_MEMORY=8g
  stub docker 'case "$1" in
    inspect)
      if [[ $(grep -c "docker inspect" "$CALLS") -eq 1 ]]; then echo "21474836480 6000000000"; else echo "8589934592 3000000000"; fi ;;
  esac'
  run profile_resize
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  called "docker update --cpus=3 --memory=8g --memory-swap=8g stand"
  not_called "minikube delete"
  [ "$(jq -r '.CPUs' "$MINIKUBE_HOME/profiles/stand/config.json")" = 3 ]
  [ "$(jq -r '.Memory' "$MINIKUBE_HOME/profiles/stand/config.json")" = 8192 ]
  [ "$(jq -r '.DiskSize' "$MINIKUBE_HOME/profiles/stand/config.json")" = 61440 ]
  [ "$(jq -c '.Nodes[0]' "$MINIKUBE_HOME/profiles/stand/config.json")" = '{"Name":"stand","IP":"192.168.49.2","Port":8443,"KubernetesVersion":"v1.34.1","ControlPlane":true,"Worker":false}' ]
  run compgen -G "$MINIKUBE_HOME/profiles/stand/config.json.tmp.*"
  [ "$status" -eq 1 ]
}

@test "R38: the resized profile of minikube v1.39 no longer reports a drift" {
  # minikube keeps the resources at the top level of its profile, and a node has no such fields (#215)
  profile_json 4 12288 61440
  MK_CPUS=6 MK_MEMORY=20g MK_DISK=60g
  stub docker 'case "$1" in
    inspect)
      if [[ $(grep -c "docker inspect" "$CALLS") -eq 1 ]]; then echo "12884901888 4000000000"; else echo "21474836480 6000000000"; fi ;;
  esac'
  run profile_resize
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(jq -r '.CPUs' "$MINIKUBE_HOME/profiles/stand/config.json")" = 6 ]
  [ "$(jq -r '.Memory' "$MINIKUBE_HOME/profiles/stand/config.json")" = 20480 ]
  run profile_drift
  [ -z "$output" ]
}

@test "R38: the top level of the profile wins over a stale resource of its first node" {
  printf '{"CPUs":6,"Memory":20480,"DiskSize":61440,"Nodes":[{"Name":"stand","CPUs":4,"Memory":12288}]}\n' \
    >"$MINIKUBE_HOME/profiles/stand/config.json"
  MK_CPUS=6 MK_MEMORY=20g MK_DISK=60g
  run profile_drift
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run profile_value CPUs
  [ "$output" = 6 ]
  run profile_value Memory
  [ "$output" = 20480 ]
}

@test "R38: a failed docker update restores the actual old limits, not different values from JSON" {
  profile_json 4 12288 61440
  cp "$MINIKUBE_HOME/profiles/stand/config.json" "$BATS_TEST_TMPDIR/config-before.json"
  MK_CPUS=6 MK_MEMORY=20g
  stub docker 'case "$1" in
    update) [[ $* == *--cpus=0* ]] || exit 1 ;;
    inspect) echo "12884901888 0" ;;
  esac'
  run profile_resize
  [ "$status" -eq 12 ]
  [[ $output == *"docker update failed"* ]]
  called "docker update --cpus=0 --memory=12884901888 --memory-swap=12884901888 stand"
  called "minikube start -p stand --driver=docker --interactive=false"
  not_called "minikube delete"
  cmp "$MINIKUBE_HOME/profiles/stand/config.json" "$BATS_TEST_TMPDIR/config-before.json"
}

@test "R38: a limit that Docker did not apply is an error, not a successful resize" {
  profile_json 4 12288 61440
  cp "$MINIKUBE_HOME/profiles/stand/config.json" "$BATS_TEST_TMPDIR/config-before.json"
  MK_CPUS=6 MK_MEMORY=20g
  stub docker 'case "$1" in
    inspect) echo "12884901888 4000000000" ;;
  esac'
  run profile_resize
  [ "$status" -eq 12 ]
  [[ $output == *"Docker did not apply 6 CPU and 20g"* ]]
  called "docker update --cpus=4 --memory=12884901888 --memory-swap=12884901888 stand"
  called "minikube start -p stand --driver=docker --interactive=false"
  cmp "$MINIKUBE_HOME/profiles/stand/config.json" "$BATS_TEST_TMPDIR/config-before.json"
}

@test "R38: an invalid profile is not replaced and its temporary file is removed" {
  printf '{invalid\n' >"$MINIKUBE_HOME/profiles/stand/config.json"
  cp "$MINIKUBE_HOME/profiles/stand/config.json" "$BATS_TEST_TMPDIR/config-before.json"
  MK_CPUS=6 MK_MEMORY=20g
  run profile_config_resize
  [ "$status" -eq 1 ]
  cmp "$MINIKUBE_HOME/profiles/stand/config.json" "$BATS_TEST_TMPDIR/config-before.json"
  run compgen -G "$MINIKUBE_HOME/profiles/stand/config.json.tmp.*"
  [ "$status" -eq 1 ]
}

@test "R38: a failed profile update rolls the container back and leaves the original JSON" {
  profile_json 4 12288 61440
  cp "$MINIKUBE_HOME/profiles/stand/config.json" "$BATS_TEST_TMPDIR/config-before.json"
  MK_CPUS=6 MK_MEMORY=20g
  stub docker 'case "$1" in
    inspect)
      if [[ $(grep -c "docker inspect" "$CALLS") -eq 1 ]]; then echo "12884901888 4000000000"; else echo "21474836480 6000000000"; fi ;;
  esac'
  profile_config_resize() { return 1; }
  run profile_resize
  [ "$status" -eq 12 ]
  [[ $output == *"failed to update"* ]]
  called "docker update --cpus=4 --memory=12884901888 --memory-swap=12884901888 stand"
  called "minikube start -p stand --driver=docker --interactive=false"
  cmp "$MINIKUBE_HOME/profiles/stand/config.json" "$BATS_TEST_TMPDIR/config-before.json"
}

@test "R38: without --resize the running profile stays as it is, and the message names the flag" {
  profile_json 4 12288 61440
  meminfo_gb 32
  MK_CPUS=6 MK_MEMORY=20g MK_DISK=80g
  cluster_running() { return 0; }
  cluster_k8s_version() { echo "$K8S_VERSION"; }
  registry_mirrors() { :; }
  kubelet_gc() { :; }
  preload_probe_images() { :; }
  ensure_stand_namespaces() { :; }
  install_autostart() { :; }
  run cluster_up
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  not_called "minikube stop"
  not_called "minikube start"
  [[ $output == *"--resize"* ]]
}

@test "R38: a memory of the configuration beyond the machine stops with code 2 before the profile is stopped" {
  profile_json 4 12288 61440
  meminfo_gb 16
  MK_CPUS=6 MK_MEMORY=20g
  RESIZE=1
  run profile_resize_check
  [ "$status" -eq 2 ]
  [[ $output == *"MK_MEMORY=20g is more than the memory of this machine"* ]]
  # the CPUs of the configuration are checked the same way
  MK_MEMORY=8g MK_CPUS=99
  run profile_resize_check
  [ "$status" -eq 2 ]
  [[ $output == *"MK_CPUS=99"* ]]
}

@test "R38: MK_CPUS against the CPUs Docker sees, not only against nproc" {
  profile_json 4 12288 61440
  meminfo_gb 32
  MK_CPUS=6 MK_MEMORY=20g MK_DISK=80g
  host_cpus() { echo 6; }
  stub docker 'echo 4'
  run profile_resize_check
  [ "$status" -eq 2 ]
  [[ $output == *"MK_CPUS=6 is more than Docker sees (4 of 6 CPUs)"* ]]
  [[ $output == *"sudo systemctl restart docker"* ]]
  # the CPUs that Docker reports fit
  MK_CPUS=4
  run profile_resize_check
  [ "$status" -eq 0 ]
}

@test "R38: a MK_CPUS beyond the CPUs of Docker is refused before the profile is stopped" {
  profile_json 4 12288 61440
  meminfo_gb 32
  MK_CPUS=6 MK_MEMORY=20g MK_DISK=80g
  RESIZE=1
  host_cpus() { echo 6; }
  stub docker 'echo 4'
  run cluster_up
  [ "$status" -eq 2 ]
  [[ $output == *"restart Docker"* ]]
  not_called "minikube stop"
  not_called "minikube start"
}

@test "R38: a new profile with more CPUs than Docker sees is refused before the start" {
  rm -rf "$MINIKUBE_HOME/profiles/stand"
  meminfo_gb 32
  MK_CPUS=6 MK_MEMORY=20g MK_DISK=80g
  host_cpus() { echo 6; }
  stub docker 'echo 4'
  run cluster_up
  [ "$status" -eq 2 ]
  [[ $output == *"restart Docker"* ]]
  not_called "minikube start"
}
