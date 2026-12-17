#!/bin/bash

set -euo pipefail

# Install kubectl (https://kubernetes.io/docs/tasks/tools/install-kubectl-linux/)
apt-get update
apt-get install -y ca-certificates curl gnupg wget unzip
curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.37/deb/Release.key | gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
chmod 644 /etc/apt/keyrings/kubernetes-apt-keyring.gpg # allow unprivileged APT programs to read this keyring
echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.37/deb/ /' | tee /etc/apt/sources.list.d/kubernetes.list
chmod 644 /etc/apt/sources.list.d/kubernetes.list
apt-get update
apt-get install -y kubectl

# Install helm
curl https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-4 | bash

# Setup kubeconfig
mkdir -p ~/.kube
# NOTE: the doubled dollar sign stops Woodpecker's env substitution (which
# only knows CI/matrix vars) from swallowing the variable before the shell runs it.
# --certificate-authority needs PEM; kubeconfig's certificate-authority-data is
# base64. Normalise whatever the secret holds into PEM before handing it to kubectl,
# otherwise kubectl fails with "unable to load root certificates: unable to parse
# bytes as PEM block".
printf '%s' "${KUBE_CLUSTER_CA_DATA}" > cafile.raw
if head -c 32 cafile.raw | grep -q 'BEGIN CERTIFICATE'; then
  echo "CA secret is PEM (unescaping literal backslash-n just in case)"
  sed 's/\\n/\n/g' cafile.raw > /etc/k3s-ca.pem
else
  echo "CA secret is base64, decoding"
  base64 -d cafile.raw > /etc/k3s-ca.pem
fi
head -c 24 /etc/k3s-ca.pem; echo ' <- start of parsed CA'
kubectl config set-cluster default --server=https://${KUBE_MGR_IP}:6443 --certificate-authority=/etc/k3s-ca.pem

# Secret availability check (prints byte counts only, never the values).
printf '%s' "${KUBE_CLUSTER_CA_DATA}" | wc -c
printf '%s' "${KUBE_MGR_IP}" | wc -c
printf '%s' "${WOODPECKER_KEYCLOAK_CLIENT_SECRET}" | wc -c

# Install kubelogin
mkdir kubelogin_linux_amd64 # mkdir to not clobber and fail the pipeline
wget https://github.com/int128/kubelogin/releases/download/v1.36.5/kubelogin_linux_amd64.zip -P kubelogin_linux_amd64
unzip kubelogin_linux_amd64/kubelogin_linux_amd64.zip -d kubelogin_linux_amd64
cp kubelogin_linux_amd64/kubelogin /usr/local/bin/kubectl-oidc_login

# Machine-to-machine login as the Keycloak service account for the
# woodpecker-prod3 client (client_credentials grant, no browser).
# That client has an "Audience" protocol mapper adding the cluster's
# audience, so the API server accepts the token. kubelogin is then called
# by kubectl/helm on every request; the token is only good for 300s and
# there is no refresh token for this grant, so it is re-minted as needed.
kubectl config set-credentials oidc \
  --exec-interactive-mode=Never \
  --exec-api-version=client.authentication.k8s.io/v1 \
  --exec-command=kubectl \
  --exec-arg=oidc-login \
  --exec-arg=get-token \
  --exec-arg=--oidc-issuer-url=https://keycloak.nycmesh.net/realms/nycmesh \
  --exec-arg=--oidc-client-id=woodpecker-prod3 \
  --exec-arg=--oidc-client-secret="${WOODPECKER_KEYCLOAK_CLIENT_SECRET}" \
  --exec-arg=--grant-type=client-credentials
kubectl config set-context default --cluster=default --user=oidc
kubectl config use-context default

# Smoke test: who am I, and can I reach the API?
kubectl auth whoami
kubectl get node
