# map-infra

Helm chart for the map site (`map.nycmesh.net`) running on the prod3 k3s cluster.

## Secrets

Secrets come from OpenBao (`bao.mesh.nycmesh.net`) via the agent injector, the
same way `helm/garage` in k8s-infra does. Nothing secret is in git, in CI, or in
a Kubernetes Secret.

- KV path: `kv/prod3/website-map` → `github_client_id`, `github_install_id`, `github_secret`
  (the GitHub App RSA PEM)
- The injector renders each of those into an ephemeral volume at `/vault/secrets/<name>`
  before the containers start; `get_content.py` reads them from the files named by
  `GH_CLIENT_ID_FILE` / `GH_INSTALL_ID_FILE` / `GH_SECRET_FILE`.
- Auth: OpenBao Kubernetes auth, role `prod3-website-map`, bound to the
  `website-map` ServiceAccount in the `websitemap` namespace.

Bootstrap (idempotent; needs an `openbao-admin` OIDC token):

```bash
bao login -address=https://bao.mesh.nycmesh.net -method=oidc

WEBSITE_MAP_GH_CLIENT_ID=... \
WEBSITE_MAP_GH_INSTALL_ID=... \
WEBSITE_MAP_GH_SECRET="$(cat gh_app_key.pem)" \
  ./scripts/openbao_bootstrap_website_map.sh prod3 websitemap
```

Deploy:

```bash
helm --namespace websitemap upgrade --install website-map ./website-map -f website-map/values.yaml
```

Verify the injected files:

```bash
kubectl -n websitemap exec website-map-backend-0 -- ls /vault/secrets
```

Note: the Docker Hub pull secret is gone. Both images (`nginx`, `python`) are
public and pinned by digest, so kubelet does not need registry credentials. If
prod3 ever hits Docker Hub rate limits, add `imagePullSecrets` back rather than
re-introducing a rendered `pull-secret`.
