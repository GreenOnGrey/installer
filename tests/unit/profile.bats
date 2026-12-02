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

@test "R38: equal resources are no drift; a machine of several nodes keeps them on the first node" {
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

@test "R38: update --resize stops the profile and starts it with the resources of the configuration" {
  profile_json 4 12288 61440
  meminfo_gb 32
  MK_CPUS=6 MK_MEMORY=20g MK_DISK=80g
  RESIZE=1
  # the machine of the test has the CPUs of the configuration, whatever the runner has
  host_cpus() { echo 8; }
  # the cluster is stopped after the resize: the start of cluster_up takes the flags of this run
  cluster_running() { return 1; }
  registry_mirrors() { :; }
  kubelet_gc() { :; }
  preload_probe_images() { :; }
  ensure_stand_namespaces() { :; }
  install_autostart() { :; }
  run cluster_up
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  called "minikube stop -p stand"
  called "minikube start -p stand --driver=docker --kubernetes-version=$K8S_VERSION --cpus=6 --memory=20g --disk-size=80g"
  # the stop comes first: minikube takes the resources only when it creates the machine
  [ "$(grep -n 'minikube stop' "$CALLS" | cut -d: -f1)" -lt "$(grep -n 'minikube start' "$CALLS" | cut -d: -f1)" ]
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
