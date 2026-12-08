#!/usr/bin/env bash
#
# create-kind-clusters.sh — create a minimal kind cluster with MetalLB for each cluster in
# shopfronts.yaml.
#
# Usage:
#   ./create-kind-clusters.sh
#
# Each cluster is a single-node kind cluster with no host port mappings, and MetalLB
# (same version as the Porch dev setup). Each cluster gets its own address pool from the
# kind Docker network so the clusters don't hand out the same IPs:
#   cluster index 0 -> <kind-net-prefix>.200.1-.254
#   cluster index 1 -> <kind-net-prefix>.201.1-.254
#   ...
# The kind network is assumed to be a /16.

set -euo pipefail

readonly METALLB_VERSION="v0.14.9"
readonly METALLB_MANIFEST="https://raw.githubusercontent.com/metallb/metallb/${METALLB_VERSION}/config/manifests/metallb-native.yaml"
readonly POOL_OCTET_BASE=200

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
config_file="${script_dir}/shopfronts.yaml"

for tool in yq kind kubectl docker; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    echo "error: ${tool} is required but not found on PATH" >&2
    exit 1
  fi
done

tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

original_context="$(kubectl config current-context 2>/dev/null || true)"
existing_clusters="$(kind get clusters)"

index=0
for cluster_name in $(yq -r '.clusters[].name' "${config_file}"); do
  context="kind-${cluster_name}"
  echo "==> ${cluster_name}"

  if grep -qx "${cluster_name}" <<< "${existing_clusters}"; then
    echo "cluster already exists, skipping creation"
  else
    kind_config="${tmp_dir}/${cluster_name}.yaml"
    cat > "${kind_config}" <<EOF
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
nodes:
  - role: control-plane
EOF
    kind create cluster --name "${cluster_name}" --config "${kind_config}"
  fi

  echo "installing MetalLB ${METALLB_VERSION}"
  kubectl --context "${context}" apply -f "${METALLB_MANIFEST}"
  kubectl --context "${context}" wait --namespace metallb-system deploy controller \
    --for=condition=available --timeout=120s

  # The kind network is created by the first cluster, so read its subnet here.
  kind_subnet="$(docker network inspect kind -f '{{range .IPAM.Config}}{{.Subnet}}{{"\n"}}{{end}}' | grep -v ':' | head -n 1)"
  prefix="$(cut -d. -f1-2 <<< "${kind_subnet}")"
  pool_octet=$((POOL_OCTET_BASE + index))
  pool_range="${prefix}.${pool_octet}.1-${prefix}.${pool_octet}.254"

  cat <<EOF | kubectl --context "${context}" apply -f -
apiVersion: metallb.io/v1beta1
kind: IPAddressPool
metadata:
  name: kind-pool
  namespace: metallb-system
spec:
  addresses:
    - ${pool_range}
---
apiVersion: metallb.io/v1beta1
kind: L2Advertisement
metadata:
  name: kind-l2
  namespace: metallb-system
spec:
  ipAddressPools:
    - kind-pool
EOF

  echo "MetalLB pool: ${pool_range}"
  index=$((index + 1))
done

# kind create cluster switches the current context, so put the original one back.
if [[ -n "${original_context}" ]]; then
  kubectl config use-context "${original_context}" >/dev/null
fi

echo "done: created kind clusters with MetalLB for all entries in ${config_file##*/}"
