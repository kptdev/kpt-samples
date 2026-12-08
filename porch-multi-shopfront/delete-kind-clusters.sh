#!/usr/bin/env bash
#
# delete-kind-clusters.sh — delete the kind cluster for each cluster in shopfronts.yaml.
#
# Usage:
#   ./delete-kind-clusters.sh
#
# Clusters that do not exist are skipped. The kubeconfig file that setup-dev-env.sh
# wrote to ~/.kube/kind-<name> is removed with each cluster.

set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

existing_clusters="$(kind get clusters)"

for cluster_name in $(yq -r '.clusters[].name' "${script_dir}/shopfronts.yaml"); do
  if ! grep -qx "${cluster_name}" <<< "${existing_clusters}"; then
    echo "skip: kind cluster ${cluster_name} not found"
    continue
  fi

  echo "deleting: kind cluster ${cluster_name}"
  kind delete cluster --name "${cluster_name}"
  rm -f "${HOME}/.kube/kind-${cluster_name}"
done
