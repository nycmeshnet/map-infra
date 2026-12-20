#!/usr/bin/env bash
# Bootstrap OpenBao so the website-map helm chart can pull its secrets from
# OpenBao, exactly like helm/garage does in k8s-infra.
#
# Creates/updates:
#   kv/<cluster>/website-map            KV v2 secret (github_client_id,
#                                       github_install_id, github_secret)
#   policy/<cluster>-website-map        read-only policy on that path
#   auth/kubernetes/role/<cluster>-website-map  role bound to the chart's
#                                               ServiceAccount
#
# Requires a token that can write secrets, policies and auth roles (e.g. an
# openbao-admin OIDC token:  bao login -address=https://bao.mesh.nycmesh.net -method=oidc)
#
#   BAO_ADDR=https://bao.mesh.nycmesh.net \
#     ./scripts/openbao_bootstrap_website_map.sh prod3 websitemap
#
# The secret values themselves are not generated here (they come from the
# GitHub App). Set them on first run:
#   WEBSITE_MAP_GH_CLIENT_ID=... WEBSITE_MAP_GH_INSTALL_ID=... \
#   WEBSITE_MAP_GH_SECRET="$(cat gh_app_key.pem)" \
#     ./scripts/openbao_bootstrap_website_map.sh prod3 websitemap
#
# Re-running is safe: existing values are left alone unless --force.

set -euo pipefail

CLUSTER="${1:-prod3}"
NAMESPACE="${2:-websitemap}"
BAO_ADDR="${BAO_ADDR:-https://bao.mesh.nycmesh.net}"
export BAO_ADDR

FORCE=0
for arg in "$@"; do
  [[ "$arg" == "--force" ]] && FORCE=1
done

ROLE="${CLUSTER}-website-map"
KV_MOUNT="kv"
KV_PATH="${CLUSTER}/website-map"
SA_NAME="website-map"

echo "== OpenBao at ${BAO_ADDR}"
bao status | sed -n '1,6p'

if ! bao kv get -mount="$KV_MOUNT" "$KV_PATH" >/dev/null 2>&1; then
  if [[ -z "${WEBSITE_MAP_GH_CLIENT_ID:-}" || -z "${WEBSITE_MAP_GH_INSTALL_ID:-}" || -z "${WEBSITE_MAP_GH_SECRET:-}" ]]; then
    echo "ERROR: ${KV_PATH} does not exist and WEBSITE_MAP_GH_CLIENT_ID /" >&2
    echo "       WEBSITE_MAP_GH_INSTALL_ID / WEBSITE_MAP_GH_SECRET are not set." >&2
    exit 1
  fi
  echo "== ${KV_PATH} not found, writing secrets"
  bao kv put -mount="$KV_MOUNT" "$KV_PATH" \
    github_client_id="$WEBSITE_MAP_GH_CLIENT_ID" \
    github_install_id="$WEBSITE_MAP_GH_INSTALL_ID" \
    github_secret="$WEBSITE_MAP_GH_SECRET"
elif [[ "$FORCE" == 1 ]]; then
  echo "== ${KV_PATH} already exists; --force given, overwriting values"
  bao kv put -mount="$KV_MOUNT" "$KV_PATH" \
    github_client_id="${WEBSITE_MAP_GH_CLIENT_ID:?WEBSITE_MAP_GH_CLIENT_ID is required with --force}" \
    github_install_id="${WEBSITE_MAP_GH_INSTALL_ID:?WEBSITE_MAP_GH_INSTALL_ID is required with --force}" \
    github_secret="${WEBSITE_MAP_GH_SECRET:?WEBSITE_MAP_GH_SECRET is required with --force}"
else
  echo "== ${KV_PATH} already exists, leaving values untouched (use --force to replace)"
fi

echo "== policy ${ROLE}"
bao policy write "$ROLE" - <<EOF
path "${KV_MOUNT}/data/${KV_PATH}"
{
    capabilities = ["read"]
}

path "${KV_MOUNT}/metadata/${KV_PATH}"
{
    capabilities = ["read"]
}
EOF

# Kubernetes auth must exist for the injector to work. It has to be configured
# from inside the openbao pod so the pod's own service account is used as the
# TokenReview reviewer (no long-lived reviewer JWT to store).
if ! bao read auth/kubernetes/config >/dev/null 2>&1; then
  echo "== enabling kubernetes auth via the openbao pod"
  bao auth enable kubernetes
  kubectl --context "${KUBE_CONTEXT:-prod3}" exec -n openbao openbao-0 -- /bin/sh -c \
    "BAO_TOKEN='$BAO_TOKEN' bao write auth/kubernetes/config kubernetes_host=\"https://\$KUBERNETES_SERVICE_HOST:\$KUBERNETES_SERVICE_PORT\""
fi

echo "== kubernetes auth role ${ROLE} (bound to service account '${SA_NAME}' in namespace '${NAMESPACE}')"
bao write "auth/kubernetes/role/${ROLE}" \
  bound_service_account_names="$SA_NAME" \
  bound_service_account_namespaces="$NAMESPACE" \
  policies="$ROLE" \
  ttl=1h

echo "== verify"
if command -v jq >/dev/null 2>&1; then
  bao kv get -format=json -mount="$KV_MOUNT" "$KV_PATH" | jq -r '.data.data | keys[]'
else
  bao kv get -mount="$KV_MOUNT" "$KV_PATH" | sed -n '/Data/,$p'
fi
bao policy read "$ROLE"
bao read "auth/kubernetes/role/${ROLE}"

cat <<EOF

Next: helm --namespace ${NAMESPACE} upgrade --install website-map ./website-map -f website-map/values.yaml
Then: kubectl -n ${NAMESPACE} exec website-map-backend-0 -- ls /vault/secrets
EOF
