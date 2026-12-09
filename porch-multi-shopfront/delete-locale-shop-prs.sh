#!/usr/bin/env bash
#
# delete-locale-shop-prs.sh — undo create-locale-shop-prs.sh for every shopfront in shopfronts.yaml.
#
# Usage:
#   ./delete-locale-shop-prs.sh
#
# Packages live in each locale's Porch Repository, in the cluster's namespace:
#   Repository  <locale-lowercase>-repo  (e.g. ja-jp-repo)
#   Namespace   <cluster-name>           (e.g. shopfront-ja-jp)
#
# For each shopfront entry across all clusters, deletes the Porch packages for each
# workspace in WORKSPACES: "secondver" (the upgraded PRs made by the upgrade script),
# "firstver" (made by the create script), and "main" (the
# published packages left behind earlier). A package that is already gone is skipped
# quietly. Any other error stops the run, so an unreachable Porch API is not mistaken
# for "nothing to delete".
#
# porchctl talks to the Porch API server in the current kubeconfig context.

set -euo pipefail

readonly WORKSPACES=("secondver" "firstver" "main")

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
config_file="${script_dir}/shopfronts.yaml"

for tool in yq porchctl; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    echo "error: ${tool} is required but not found on PATH" >&2
    exit 1
  fi
done

if [[ ! -f "${config_file}" ]]; then
  echo "error: ${config_file} not found" >&2
  exit 1
fi

# Emit one "locale cluster storeType" line per shopfront in every cluster.
entries="$(yq -r '
  .clusters[] as $cluster
  | $cluster.shopfronts[]
  | [$cluster.locale, $cluster.name, .storeType]
  | join(" ")
' "${config_file}")"

if [[ -z "${entries}" ]]; then
  echo "error: no shopfronts found in ${config_file}" >&2
  exit 1
fi

# Runs a porchctl command. Returns 0 on success, 1 if the target was not found,
# and exits the script on any other failure.
porch_try() {
  local output
  if output="$(porchctl "$@" 2>&1)"; then
    return 0
  fi
  if grep -qiE 'not found|could not find|notfound' <<< "${output}"; then
    return 1
  fi
  echo "error: porchctl $* failed:" >&2
  echo "${output}" >&2
  exit 1
}

# Deletes one package in the given namespace. Published packages are proposed for
# deletion first; drafts and other lifecycles are deleted directly.
delete_package() {
  local rpkg="$1"
  local namespace="$2"

  if ! porch_try rpkg get "${rpkg}" --namespace="${namespace}" >/dev/null; then
    echo "skip: ${rpkg} not found"
    return
  fi

  local lifecycle
  lifecycle="$(porchctl rpkg get "${rpkg}" --namespace="${namespace}" | awk 'NR==2 {print $(NF-1)}')"
  if [[ "${lifecycle}" == "Published" ]]; then
    if ! porch_try rpkg propose-delete "${rpkg}" --namespace="${namespace}" >/dev/null; then
      echo "skip: ${rpkg} not found"
      return
    fi
  fi

  if porch_try rpkg del "${rpkg}" --namespace="${namespace}" >/dev/null; then
    echo "deleted: ${rpkg}"
  else
    echo "skip: ${rpkg} not found"
  fi
}

while read -r locale cluster_name store_type; do
  pkg="${cluster_name}-${store_type}"
  repo_name="$(tr '[:upper:]' '[:lower:]' <<< "${locale}")-repo"
  for workspace in "${WORKSPACES[@]}"; do
    delete_package "${repo_name}.${pkg}.${workspace}" "${cluster_name}"
  done
done <<< "${entries}"

echo "done: removed Porch packages for all shopfronts in ${config_file##*/}"
