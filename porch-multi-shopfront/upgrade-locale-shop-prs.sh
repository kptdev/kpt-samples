#!/usr/bin/env bash
#
# upgrade-locale-shop-prs.sh — upgrade every locale PR created by create-locale-shop-prs.sh
# to the latest available revision of the kpt-samples.shopfront package it was cloned from.
#
# Usage:
#   ./upgrade-locale-shop-prs.sh
#
# Each locale PR lives in its locale's Porch Repository in the cluster's namespace, as set
# up by create-locale-repos.sh and create-locale-shop-prs.sh:
#   Repository  <locale-lowercase>-repo  (e.g. ja-jp-repo)
#   Namespace   <cluster-name>           (e.g. shopfront-ja-jp)
#
# For each shopfront entry across all clusters:
#   1. porchctl rpkg upgrade  the published <repo>.<pkg>.firstver into a new secondver draft,
#                             at the latest revision of its upstream (no --revision flag)
#   2. porchctl rpkg propose  the new secondver draft
#   3. porchctl rpkg approve  the new secondver draft, which publishes it
#
# porchctl talks to the Porch API server in the current kubeconfig context.

set -euo pipefail

readonly SOURCE_WORKSPACE="firstver"
readonly WORKSPACE="secondver"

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

while read -r locale cluster_name store_type; do
  pkg="${cluster_name}-${store_type}"
  repo_name="$(tr '[:upper:]' '[:lower:]' <<< "${locale}")-repo"
  repo_namespace="${cluster_name}"
  source_rpkg="${repo_name}.${pkg}.${SOURCE_WORKSPACE}"
  target_rpkg="${repo_name}.${pkg}.${WORKSPACE}"

  echo "==> ${pkg}: upgrade ${source_rpkg} -> ${target_rpkg} (namespace ${repo_namespace})"

  porchctl rpkg upgrade "${source_rpkg}" \
    --workspace="${WORKSPACE}" \
    --namespace="${repo_namespace}"

  porchctl rpkg propose "${target_rpkg}" --namespace="${repo_namespace}"
  porchctl rpkg approve "${target_rpkg}" --namespace="${repo_namespace}"
done <<< "${entries}"

echo "done: upgraded and approved all shopfronts in ${config_file##*/}"
