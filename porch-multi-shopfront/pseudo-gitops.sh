#!/usr/bin/env bash
#
# pseudo-gitops.sh — watch the locale directories in the Gitea porch-test repo and deploy
# each new shopfront to its kind cluster.
#
# Usage:
#   ./pseudo-gitops.sh
#
# Runs in the foreground until interrupted. Every POLL_INTERVAL seconds it lists each
# cluster's locale directory (<locale>/ on main) through the Gitea API. For a shopfront
# package that has appeared and has not been deployed yet:
#   1. kpt pkg get   the package into .gitops-state/work
#   2. kpt live init  with the namespace from shopfronts.yaml (skipped if already set)
#   3. kpt live apply into the cluster's kind context
#   4. kubectl port-forward the shopfront Service to localhost
#
# Each shopfront gets its own local port: BASE_PORT + cluster index * 2 + shopfront index.
# A deployed shopfront is upgraded when its latest published workspace changes (see the
# LATEST column of porchctl rpkg get), for example after an upgrade to secondver. The new
# revision is applied over the existing inventory, which prunes anything it removed.
# The port-forwards stop when this script exits.
#
# Environment overrides:
#   GITEA_BASE     default http://172.18.255.204:3000
#   GITEA_USER     default porch
#   GITEA_PASS     default secret (same demo credentials as repo.yaml)
#   POLL_INTERVAL  seconds between polls, default 10
#   BASE_PORT      first local port, default 9050

set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
config_file="${script_dir}/shopfronts.yaml"

readonly GITEA_BASE="${GITEA_BASE:-http://172.18.255.204:3000}"
readonly GITEA_USER="${GITEA_USER:-porch}"
readonly GITEA_PASS="${GITEA_PASS:-secret}"
readonly GITEA_OWNER="porch"
readonly GITEA_REPO="porch-test"
readonly POLL_INTERVAL="${POLL_INTERVAL:-10}"
readonly BASE_PORT="${BASE_PORT:-9050}"
readonly SERVICE_NAME="shopfront"
readonly STATE_DIR="${script_dir}/.gitops-state"

gitea_host="${GITEA_BASE#http://}"
repo_url="http://${GITEA_USER}:${GITEA_PASS}@${gitea_host}/${GITEA_OWNER}/${GITEA_REPO}.git"

for tool in yq kpt kubectl curl jq; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    echo "error: ${tool} is required but not found on PATH" >&2
    exit 1
  fi
done

if [[ ! -f "${config_file}" ]]; then
  echo "error: ${config_file} not found" >&2
  exit 1
fi

mkdir -p "${STATE_DIR}/work"
tmp_dir="$(mktemp -d)"

cleanup() {
  for pid_file in "${STATE_DIR}"/pf-*.pid; do
    [[ -f "${pid_file}" ]] || continue
    kill "$(cat "${pid_file}")" 2>/dev/null || true
    rm -f "${pid_file}"
  done
  rm -rf "${tmp_dir}"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# Prints the package directories under <locale>/ on main. Prints nothing if the directory
# is missing (404). Returns non-zero if Gitea could not be read, so a network error is
# never mistaken for "every package was removed".
list_packages() {
  local locale="$1" code body
  body="${tmp_dir}/listing-${locale}.json"
  code="$(curl -s -m 20 -o "${body}" -w '%{http_code}' -u "${GITEA_USER}:${GITEA_PASS}" \
    "${GITEA_BASE}/api/v1/repos/${GITEA_OWNER}/${GITEA_REPO}/contents/${locale}?ref=main")" || return 1
  case "${code}" in
    200) jq -r '.[] | select(.type == "dir") | .name' "${body}" ;;
    404) return 0 ;;
    *) return 1 ;;
  esac
}

# Stops the port-forward for one package and removes its pid and log files.
stop_port_forward() {
  local pkg="$1"
  local pid_file="${STATE_DIR}/pf-${pkg}.pid"
  if [[ -f "${pid_file}" ]]; then
    kill "$(cat "${pid_file}")" 2>/dev/null || true
    rm -f "${pid_file}" "${STATE_DIR}/pf-${pkg}.log"
  fi
}

# Destroys one shopfront that has vanished from Gitea, using its local kpt inventory.
# Returns non-zero on failure so the caller keeps it in the processed list for a retry.
destroy_package() {
  local cluster="$1" pkg="$2"
  local work="${STATE_DIR}/work/${cluster}/${pkg}"
  local kubeconfig="${tmp_dir}/kubeconfig-${cluster}"

  echo "removed from Gitea: ${pkg} -> destroying in kind-${cluster}"
  stop_port_forward "${pkg}"

  if [[ ! -d "${work}" ]]; then
    echo "  warning: no local copy of ${pkg} at ${work}, cannot run kpt live destroy"
    return 1
  fi

  kubectl config view --minify --flatten --context="kind-${cluster}" > "${kubeconfig}" || return 1
  KUBECONFIG="${kubeconfig}" kpt live destroy "${work}" || return 1
  rm -rf "${work}"
  rm -f "${STATE_DIR}/ver-${pkg}"
}

# Prints the workspace of the latest published revision of one package in the cluster's
# namespace, taken from the LATEST column of porchctl rpkg get. Prints nothing if there is none.
latest_workspace() {
  local cluster="$1" pkg="$2" output
  output="$(porchctl rpkg get --namespace "${cluster}")" || return 1
  awk -v pkg="${pkg}" '$2 == pkg && $5 == "true" && $6 == "Published" { print $3 }' <<< "${output}"
}

# Fetches one shopfront package and applies it to its cluster. A first deploy gets a new
# kpt inventory. An upgrade keeps the existing inventory, so kpt live apply updates the
# current objects and prunes any that the new revision no longer has.
# Returns non-zero on failure, leaving the previous copy in place.
deploy_package() {
  local cluster="$1" locale="$2" pkg="$3" ns="$4"
  local work="${STATE_DIR}/work/${cluster}/${pkg}"
  local fresh="${work}.fresh"
  local kubeconfig="${tmp_dir}/kubeconfig-${cluster}"

  rm -rf "${fresh}"
  mkdir -p "$(dirname "${work}")"

  echo "  kpt pkg get ${locale}/${pkg}"
  kpt pkg get "${repo_url}/${locale}/${pkg}@main" "${fresh}" || return 1

  kubectl config view --minify --flatten --context="kind-${cluster}" > "${kubeconfig}" || return 1

  if [[ -d "${work}" ]]; then
    echo "  carrying over the inventory from the previous copy"
    cp "${work}/resourcegroup.yaml" "${fresh}/" || return 1
    yq -i ".inventory = load(\"${work}/Kptfile\").inventory" "${fresh}/Kptfile" || return 1
  else
    echo "  kpt live init"
    KUBECONFIG="${kubeconfig}" kpt live init "${fresh}" --namespace "${ns}" || return 1
  fi

  echo "  kpt live apply into kind-${cluster}"
  KUBECONFIG="${kubeconfig}" kpt live apply "${fresh}" || return 1

  rm -rf "${work}"
  mv "${fresh}" "${work}"
}

# Redeploys a deployed shopfront when its latest published workspace differs from the one
# it was deployed from, for example after an upgrade to secondver.
upgrade_if_newer() {
  local cluster="$1" locale="$2" pkg="$3" ns="$4"
  local ver_file="${STATE_DIR}/ver-${pkg}"
  local latest deployed

  if ! latest="$(latest_workspace "${cluster}" "${pkg}")"; then
    echo "warning: could not read ${pkg} from porchctl in ${cluster}, skipping the upgrade check"
    return 1
  fi
  [[ -n "${latest}" ]] || return 0

  deployed="$(cat "${ver_file}" 2>/dev/null || true)"
  [[ "${latest}" == "${deployed}" ]] && return 0

  echo "upgrade: ${pkg} latest published workspace is ${latest} (deployed: ${deployed:-none}) -> redeploying to kind-${cluster}"
  if deploy_package "${cluster}" "${locale}" "${pkg}" "${ns}"; then
    echo "${latest}" > "${ver_file}"
  else
    echo "  failed: upgrade of ${pkg} will be retried on the next poll"
    return 1
  fi
}

# Keeps a kubectl port-forward running for one shopfront. Restarts it if it has stopped.
ensure_port_forward() {
  local cluster="$1" ns="$2" port="$3" pkg="$4"
  local pid_file="${STATE_DIR}/pf-${pkg}.pid"
  local log_file="${STATE_DIR}/pf-${pkg}.log"

  if [[ -f "${pid_file}" ]] && kill -0 "$(cat "${pid_file}")" 2>/dev/null; then
    return 0
  fi

  # Wait for the Service to exist before forwarding to it.
  local attempt
  for attempt in $(seq 1 30); do
    if kubectl --context "kind-${cluster}" -n "${ns}" get svc "${SERVICE_NAME}" >/dev/null 2>&1; then
      break
    fi
    sleep 2
  done
  if ! kubectl --context "kind-${cluster}" -n "${ns}" get svc "${SERVICE_NAME}" >/dev/null 2>&1; then
    echo "  warning: svc/${SERVICE_NAME} not found in ${ns} on kind-${cluster}, no port-forward"
    return 1
  fi

  kubectl --context "kind-${cluster}" -n "${ns}" port-forward \
    --address 127.0.0.1 "svc/${SERVICE_NAME}" "${port}:80" >"${log_file}" 2>&1 &
  echo $! > "${pid_file}"
  echo "  http://localhost:${port} -> kind-${cluster} ${ns}/svc/${SERVICE_NAME}"
}

poll_once() {
  local cluster_count i j
  cluster_count="$(yq -r '.clusters | length' "${config_file}")"

  for ((i = 0; i < cluster_count; i++)); do
    local cluster locale listing shopfront_count
    cluster="$(yq -r ".clusters[${i}].name" "${config_file}")"
    locale="$(yq -r ".clusters[${i}].locale" "${config_file}")"
    if ! listing="$(list_packages "${locale}")"; then
      echo "warning: could not list ${locale} on Gitea, skipping ${cluster} this poll"
      continue
    fi
    shopfront_count="$(yq -r ".clusters[${i}].shopfronts | length" "${config_file}")"

    local processed_file="${STATE_DIR}/processed-${cluster}.txt"
    touch "${processed_file}"

    # Destroy any processed package that is no longer in Gitea.
    local processed_snapshot pkg
    processed_snapshot="$(cat "${processed_file}")"
    while read -r pkg; do
      [[ -n "${pkg}" ]] || continue
      if ! grep -qx "${pkg}" <<< "${listing}"; then
        if destroy_package "${cluster}" "${pkg}"; then
          grep -vx "${pkg}" "${processed_file}" > "${processed_file}.tmp" || true
          mv "${processed_file}.tmp" "${processed_file}"
        else
          echo "  failed: destroy of ${pkg} will be retried on the next poll"
        fi
      fi
    done <<< "${processed_snapshot}"

    for ((j = 0; j < shopfront_count; j++)); do
      local store ns pkg port
      store="$(yq -r ".clusters[${i}].shopfronts[${j}].storeType" "${config_file}")"
      ns="$(yq -r ".clusters[${i}].shopfronts[${j}].namespace" "${config_file}")"
      pkg="${cluster}-${store}"
      port=$((BASE_PORT + i * 2 + j))

      if grep -qx "${pkg}" "${processed_file}"; then
        if grep -qx "${pkg}" <<< "${listing}"; then
          upgrade_if_newer "${cluster}" "${locale}" "${pkg}" "${ns}" || true
          ensure_port_forward "${cluster}" "${ns}" "${port}" "${pkg}" || true
        fi
      elif grep -qx "${pkg}" <<< "${listing}"; then
        echo "new shopfront: ${locale}/${pkg} -> kind-${cluster} namespace ${ns}"
        if deploy_package "${cluster}" "${locale}" "${pkg}" "${ns}"; then
          echo "${pkg}" >> "${processed_file}"
          latest="$(latest_workspace "${cluster}" "${pkg}")" && echo "${latest}" > "${STATE_DIR}/ver-${pkg}" || true
          ensure_port_forward "${cluster}" "${ns}" "${port}" "${pkg}" || true
        else
          echo "  failed: ${pkg} will be retried on the next poll"
        fi
      fi
    done
  done
}

echo "watching ${GITEA_BASE}/${GITEA_OWNER}/${GITEA_REPO} every ${POLL_INTERVAL}s (Ctrl-C to stop)"
while true; do
  poll_once
  sleep "${POLL_INTERVAL}"
done
