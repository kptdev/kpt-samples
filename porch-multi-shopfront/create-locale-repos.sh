#!/usr/bin/env bash
#
# create-locale-repos.sh — create a namespace, Secret, and Porch Repository for each
# cluster in shopfronts.yaml, following the pattern in repo.yaml.
#
# Usage:
#   ./create-locale-repos.sh
#
# Applies to the current default kubeconfig context using kubectl. Each apply is
# idempotent, so reruns update the existing objects.
#
# For each cluster:
#   Namespace   <cluster-name>
#   Secret      gitea (basic-auth, same credentials as repo.yaml)
#   Repository  <locale-lowercase>-repo, git directory /<locale>
#   Upstream    kpt-samples registered with porchctl repo register, so shopfront
#               upstream packages can be cloned from it in the same namespace

set -euo pipefail

readonly GIT_REPO="http://172.18.255.204:3000/porch/porch-test.git"
readonly GIT_BRANCH="main"
readonly UPSTREAM_GIT="https://github.com/kptdev/kpt-samples"
readonly SECRET_NAME="gitea"
readonly SECRET_USERNAME="cG9yY2g="
readonly SECRET_PASSWORD="c2VjcmV0"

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

# Renders the namespace, Secret, and Repository manifests for one locale.
render_manifests() {
  local namespace="$1"
  local locale="$2"
  local repo_name
  repo_name="$(tr '[:upper:]' '[:lower:]' <<< "${locale}")-repo"

  cat <<EOF
apiVersion: v1
kind: Namespace
metadata:
  name: ${namespace}

---
apiVersion: v1
kind: Secret
metadata:
  name: ${SECRET_NAME}
  namespace: ${namespace}
type: kubernetes.io/basic-auth
data:
  username: ${SECRET_USERNAME}
  password: ${SECRET_PASSWORD}

---
apiVersion: config.porch.kpt.dev/v1alpha1
kind: Repository
metadata:
  name: ${repo_name}
  namespace: ${namespace}
spec:
  description: porch-test
  content: Package
  deployment: true
  type: git
  git:
    repo: ${GIT_REPO}
    directory: /${locale}
    branch: ${GIT_BRANCH}
    createBranch: true
    secretRef:
      name: ${SECRET_NAME}
EOF
}

echo "applying to kubectl context: $(kubectl config current-context)"

# Registers the kpt-samples upstream in one namespace. An existing registration is skipped.
register_upstream() {
  local namespace="$1" output
  if output="$(porchctl repo register --namespace="${namespace}" "${UPSTREAM_GIT}" 2>&1)"; then
    echo "  registered ${UPSTREAM_GIT} in ${namespace}"
  elif grep -qi "already exists" <<< "${output}"; then
    echo "  ${UPSTREAM_GIT} already registered in ${namespace}"
  else
    echo "error: porchctl repo register failed in ${namespace}:" >&2
    echo "${output}" >&2
    return 1
  fi
}

while read -r cluster_name locale; do
  echo "==> ${cluster_name} (locale=${locale})"
  render_manifests "${cluster_name}" "${locale}" | kubectl apply -f -
  register_upstream "${cluster_name}"
done <<< "${clusters}"

echo "done: applied namespace, secret, and repository for all clusters, with kpt-samples registered"
