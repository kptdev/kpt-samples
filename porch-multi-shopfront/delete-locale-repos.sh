#!/usr/bin/env bash
#
# delete-locale-repos.sh — undo create-locale-repos.sh for each cluster in shopfronts.yaml.
#
# Usage:
#   ./delete-locale-repos.sh
#
# Deletes from the current default kubeconfig context using kubectl. For each cluster it
# removes the kpt-samples upstream Repository, the locale Repository, the gitea Secret,
# and then the namespace. Objects that are
# already gone are skipped quietly.

set -euo pipefail

readonly SECRET_NAME="gitea"
readonly UPSTREAM_REPO_NAME="kpt-samples"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
config_file="${script_dir}/shopfronts.yaml"

for tool in yq kubectl; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    echo "error: ${tool} is required but not found on PATH" >&2
    exit 1
  fi
done

if [[ ! -f "${config_file}" ]]; then
  echo "error: ${config_file} not found" >&2
  exit 1
fi

# Emit one "cluster-name locale" line per cluster.
clusters="$(yq -r '.clusters[] | [.name, .locale] | join(" ")' "${config_file}")"

if [[ -z "${clusters}" ]]; then
  echo "error: no clusters found in ${config_file}" >&2
  exit 1
fi

echo "deleting from kubectl context: $(kubectl config current-context)"

while read -r cluster_name locale; do
  namespace="${cluster_name}"
  repo_name="$(tr '[:upper:]' '[:lower:]' <<< "${locale}")-repo"

  echo "==> ${namespace} (locale=${locale})"
  # Upstream registration and the locale Repository go first, so Porch can clean up
  # before the Secret goes away.
  kubectl delete repository.config.porch.kpt.dev "${UPSTREAM_REPO_NAME}" \
    --namespace="${namespace}" --ignore-not-found
  kubectl delete repository.config.porch.kpt.dev "${repo_name}" \
    --namespace="${namespace}" --ignore-not-found
  kubectl delete secret "${SECRET_NAME}" \
    --namespace="${namespace}" --ignore-not-found
  kubectl delete namespace "${namespace}" --ignore-not-found
done <<< "${clusters}"

echo "done: removed repositories, secrets, and namespaces for all clusters"
