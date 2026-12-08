# porch-multi-shopfront

This demo takes the `shopfront` kpt package and uses Porch to publish it to several
git repositories, one per locale. A small GitOps-style watcher then deploys each
published shopfront to its own kind cluster.

## What the demo shows

`shopfront` is a lightweight storefront. Stock nginx serves a static site from a
ConfigMap, and a Starlark KRM function stamps a store type and a locale into the site
at render time. The store type is `florist` or `astronomy`. The locale is one of
the values that `validate-shop.yaml` allows. Each variant is configured by a single
`ui-config.yaml`.

The demo runs one kind cluster per cluster entry in `shopfronts.yaml`. Each cluster
hosts the shopfronts listed for it, one per store, in their own namespaces.

The flow works like this:

1. `shopfronts.yaml` describes the clusters, their locales, and the shopfronts in each.
2. Porch clones `shopfront` once per shopfront and sets that shopfront's `ui-config.yaml`.
   Porch renders the package, then proposes and approves it. Approval publishes it to
   the git repository for that locale.
3. Each locale has its own Porch Repository in the `porch-test` Gitea. The directory in
   that repository is the locale, for example `ja-JP/`.
4. `pseudo-gitops.sh` polls those directories. When a shopfront appears, it fetches it
   with `kpt pkg get`, initializes the inventory with `kpt live init`, and applies it
   to the matching kind cluster with `kpt live apply`. It then opens a
   `kubectl port-forward` to the shopfront on localhost. When a shopfront disappears from
   Gitea, the watcher destroys it again.

The `repo.yaml` file is the single-locale template for the Repository, Secret, and
namespace. `create-locale-repos.sh` generates the same pattern for every cluster.

## Files

| File | Purpose |
| --- | --- |
| `shopfronts.yaml` | Source of truth: clusters, locales, and shopfronts |
| `create-kind-clusters.sh` | Creates a kind cluster per entry, with MetalLB |
| `delete-kind-clusters.sh` | Deletes those kind clusters |
| `create-locale-repos.sh` | Applies a namespace, Secret, and Porch Repository per cluster |
| `delete-locale-repos.sh` | Removes those namespaces, Secrets, and Repositories |
| `create-locale-shop-prs.sh` | Clones, updates, pushes, proposes, and approves each shopfront |
| `delete-locale-shop-prs.sh` | Deletes the Porch packages the create script made |
| `pseudo-gitops.sh` | Watches Gitea and deploys, port-forwards, and destroys shopfronts |
| `repo.yaml` | Single-locale template for the Repository, Secret, and namespace |

The `shopfront` package itself is in the parent directory of this demo.

## Prerequisites

- Docker, running
- `kind`, `kubectl`, `kpt`, and `porchctl` on the PATH
- `yq` (mikefarah v4), `jq`, and `curl`
- A `porch-test` kind cluster running Porch and the Gitea server, as set up by the Porch
  dev environment. The Repositories point at Gitea on `172.18.255.204:3000`, and the
  kubectl current context must be `kind-porch-test` for the repository and package scripts.

## Execution steps

Run these from the `porch-multi-shopfront` directory.

1. Create the locale clusters.

   ```
   ./create-kind-clusters.sh
   ```

   This creates one single-node kind cluster per entry in `shopfronts.yaml`. Each
   cluster gets MetalLB with its own address pool. The script restores your original
   kubectl context at the end.

2. Create the namespaces, Secrets, and Repositories on the `porch-test` cluster.

   ```
   kubectl config use-context kind-porch-test
   ./create-locale-repos.sh
   ```

   This applies a namespace, a `gitea` Secret, and a Repository for each locale. Each
   Repository points at its locale directory in the `porch-test` Gitea repository.

3. Start the watcher.

   ```
   ./pseudo-gitops.sh
   ```

   The watcher runs in the foreground and polls every 10 seconds. It deploys each new
   shopfront to its cluster and opens a port-forward. Stop it with Ctrl-C, which also
   stops the port-forwards.

4. Create the shopfront proposals in Porch.

   In another shell:
   
   ```
   ./create-locale-shop-prs.sh
   ```

   For each shopfront, this clones `shopfront` into the locale's Repository, sets
   `namespace`, `storeType`, and `locale` in `ui-config.yaml`, pushes it, then proposes
   and approves it. Approved packages appear under `<locale>/` on `main` in Gitea.

5. Open a shopfront.

   Each shopfront gets its own local port, starting at 9050. The port is
   `9050 + cluster index * 2 + shopfront index`, with indexes counted in
   `shopfronts.yaml` order. The watcher prints the exact mapping as each shopfront
   comes up, for example `http://localhost:9050 -> kind-<cluster> <namespace>/svc/shopfront`.

   Open the URL for the first shopfront in `shopfronts.yaml` to see it in a browser.

## Tearing down

Reverse the steps. Stop the watcher first, so it doesn't redeploy anything.

1. Delete the Porch packages.

   ```
   kubectl config use-context kind-porch-test
   ./delete-locale-shop-prs.sh
   ```

2. Delete the namespaces, Secrets, and Repositories on `porch-test`.

   ```
   ./delete-locale-repos.sh
   ```

3. Delete the kind clusters.

   ```
   ./delete-kind-clusters.sh
   ```

## Notes

- The Gitea credentials (`porch` / `secret`) are the demo credentials from `repo.yaml`.
  The watcher uses them to read Gitea and to clone with `kpt pkg get`.
- `porchctl` talks to Porch in the current kubeconfig context. Deployment to the locale
  clusters is handled by the watcher, not by Porch.
- The `delete-locale-shop-prs.sh` script removes both `firstver` and `main` packages.
  Deleting a package commits to the repository's main branch.
