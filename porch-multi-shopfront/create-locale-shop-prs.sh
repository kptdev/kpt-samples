#!/usr/bin/env bash
#
# create-locale-shop-prs.sh — create Porch proposals for every shopfront in shopfronts.yaml.
#
# Usage:
#   ./create-locale-shop-prs.sh
#
# Each shopfront is stored in its locale's Porch Repository, which create-locale-repos.sh
# made in the cluster's namespace:
#   Repository  <locale-lowercase>-repo  (e.g. ja-jp-repo)
#   Namespace   <cluster-name>           (e.g. shopfront-ja-jp)
#
# For each shopfront entry across all clusters:
#   1. clones the shopfront package from the upstream repo into the locale's repo
#   2. pulls it, sets namespace/storeType/locale in ui-config.yaml, pushes it back
#   3. proposes and approves the package
#
# porchctl talks to the Porch API server in the current kubeconfig context. Deploying
# to the target clusters is handled separately by the GitOps framework.

set -euo pipefail

readonly UPSTREAM_REPO="https://github.com/kptdev/kpt-samples"
readonly PACKAGE_DIR="shopfront"
readonly WORKSPACE="firstver"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
config_file="${script_dir}/shopfronts.yaml"

for tool in yq porchctl sed; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    echo "error: ${tool} is required but not found on PATH" >&2
    exit 1
  fi
done

if [[ ! -f "${config_file}" ]]; then
  echo "error: ${config_file} not found" >&2
  exit 1
fi

# Emit one "locale cluster namespace storeType" line per shopfront in every cluster.
entries="$(yq -r '
  .clusters[] as $cluster
  | $cluster.shopfronts[]
  | [$cluster.locale, $cluster.name, .namespace, .storeType]
  | join(" ")
' "${config_file}")"

if [[ -z "${entries}" ]]; then
  echo "error: no shopfronts found in ${config_file}" >&2
  exit 1
fi

tempdir="$(mktemp -d)"
trap 'rm -rf "${tempdir}"' EXIT

while read -r locale cluster_name namespace store_type; do
  pkg="${cluster_name}-${store_type}"
  repo_name="$(tr '[:upper:]' '[:lower:]' <<< "${locale}")-repo"
  repo_namespace="${cluster_name}"
  rpkg="${repo_name}.${pkg}.${WORKSPACE}"
  pkg_dir="${tempdir}/${pkg}"

  echo "==> ${pkg}: repo=${repo_name} namespace=${repo_namespace} locale=${locale} storeType=${store_type}"

  porchctl rpkg clone "${UPSTREAM_REPO}" "${pkg}" \
    --repository="${repo_name}" \
    --namespace="${repo_namespace}" \
    --directory="${PACKAGE_DIR}" \
    --workspace="${WORKSPACE}"

  porchctl rpkg pull "${rpkg}" "${pkg_dir}" --namespace="${repo_namespace}"

  # Rewrite only the data keys so the header comments in ui-config.yaml survive.
  ui_config="${pkg_dir}/ui-config.yaml"
  sed \
    -e "s/^  namespace: .*/  namespace: ${namespace}/" \
    -e "s/^  storeType: .*/  storeType: ${store_type}/" \
    -e "s/^  locale: .*/  locale: ${locale}/" \
    "${ui_config}" > "${ui_config}.tmp"
  mv "${ui_config}.tmp" "${ui_config}"

  porchctl rpkg push "${rpkg}" "${pkg_dir}" --namespace="${repo_namespace}"
  rm -rf "${pkg_dir}"

  porchctl rpkg propose "${rpkg}" --namespace="${repo_namespace}"
  porchctl rpkg approve "${rpkg}" --namespace="${repo_namespace}"
done <<< "${entries}"

echo "done: created proposals for all shopfronts in ${config_file##*/}"
