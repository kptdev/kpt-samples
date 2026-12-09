# porch-multi-shopfront

This demo takes the `shopfront` kpt package and uses Porch to publish it to several
git repositories, one per locale. Porch upgrades those published packages when a newer
upstream revision is available. A small GitOps-style watcher then deploys each published
shopfront to its own kind cluster, and redeploys it when the published version changes.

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
2. The `kpt-samples` git repository is registered with Porch in each cluster namespace.
   Porch reads the repository and creates an upstream package for each kpt package it
   finds, one per `shopfront` tag. That gives `kpt-samples.shopfront.v1` and
   `kpt-samples.shopfront.v2` in each namespace.
3. For each shopfront, Porch clones `kpt-samples.shopfront.v1` into the locale's
   Repository, sets that shopfront's `ui-config.yaml`, then proposes and approves it.
   Approval publishes it to the git repository for that locale.
4. Each locale has its own Porch Repository in the `porch-test` Gitea. Its directory is
   the locale, for example `ja-JP/`.
5. `pseudo-gitops.sh` polls those directories. When a shopfront appears, it fetches it
   with `kpt pkg get`, initializes the inventory with `kpt live init`, and applies it to
   the matching kind cluster with `kpt live apply`. It then opens a `kubectl port-forward`
   to the shopfront on localhost.
6. When a newer published version of a shopfront appears, the watcher redeploys it over
   the existing inventory, so resources the new version drops are pruned. When a
   shopfront disappears from Gitea, the watcher destroys it.

## Upgrades

`upgrade-locale-shop-prs.sh` upgrades each published locale package to the latest
revision of its upstream, which is `kpt-samples.shopfront.v2` once Porch has created it.
The result is published as a `secondver` package. The watcher reads the `LATEST` column
of `porchctl rpkg get` for each shopfront and redeploys it when that changes.

## Files

| File | Purpose |
| --- | --- |
| `shopfronts.yaml` | Source of truth: clusters, locales, and shopfronts |
| `create-kind-clusters.sh` | Creates a kind cluster per entry, each with MetalLB |
| `delete-kind-clusters.sh` | Deletes those kind clusters |
| `create-locale-repos.sh` | Applies a namespace, Secret, and locale Repository per cluster, and registers `kpt-samples` in each namespace |
| `delete-locale-repos.sh` | Removes the `kpt-samples` registration, locale Repositories, Secrets, and namespaces |
| `create-locale-shop-prs.sh` | Clones each shopfront from `kpt-samples.shopfront.v1`, sets its `ui-config.yaml`, proposes, and approves it |
| `upgrade-locale-shop-prs.sh` | Upgrades each published shopfront to the latest upstream revision (`secondver`), then proposes and approves it |
| `delete-locale-shop-prs.sh` | Deletes the `secondver`, `firstver`, and `main` packages for each shopfront |
| `pseudo-gitops.sh` | Watches Gitea, deploys, upgrades, port-forwards, and destroys shopfronts |
| `repo.yaml` | Single-locale template for the Secret and Repository |

The `shopfront` package itself is in the parent directory of this demo.

## Prerequisites

- Docker, running
- `kind`, `kubectl`, and `porchctl` on the PATH
- `kpt` v1.0.2-pre.4, the version Porch's Kptfile format expects. The release binary
  is on the `cli/v1.0.2-pre.4` tag of `kptdev/kpt`. Newer or older `kpt` builds fail
  to read the Kptfile that Porch writes for these clones.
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

2. Create the namespaces, Secrets, Repositories, and the `kpt-samples` registration on
   the `porch-test` cluster.

   ```
   kubectl config use-context kind-porch-test
   ./create-locale-repos.sh
   ```

   For each cluster entry, this applies a namespace, a `gitea` Secret, and a locale
   Repository. It then registers `https://github.com/kptdev/kpt-samples` in that
   namespace with `porchctl repo register`. Porch creates the `kpt-samples.shopfront.v1`
   and `kpt-samples.shopfront.v2` packages from that registration. A registration that
   already exists is skipped.

3. Start the watcher.

   ```
   ./pseudo-gitops.sh
   ```

   The watcher runs in the foreground and polls every 10 seconds. It deploys each
   shopfront to its cluster once it appears in Gitea, opens a port-forward, and redeploys
   when a newer published version appears. Leave it running and do the next steps in a
   second shell. Stop it with Ctrl-C, which also stops the port-forwards.

4. Create the shopfront proposals in Porch.

   In a second shell:

   ```
   ./create-locale-shop-prs.sh
   ```

   For each shopfront, this clones `kpt-samples.shopfront.v1` into the locale's
   Repository, sets `namespace`, `storeType`, and `locale` in `ui-config.yaml`, pushes it,
   then proposes and approves it. Approved packages appear under `<locale>/` on `main` in
   Gitea, and the watcher deploys them.

5. Upgrade the shopfronts to the latest upstream revision.

   ```
   ./upgrade-locale-shop-prs.sh
   ```

   This creates a `secondver` revision for each shopfront from the latest upstream
   revision, then proposes and approves it. The watcher picks up the new `LATEST`
   revision on its next poll.

6. Open a shopfront.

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

   This deletes the `secondver`, `firstver`, and `main` packages for each shopfront.

2. Delete the `kpt-samples` registrations, Secrets, Repositories, and namespaces.

   ```
   ./delete-locale-repos.sh
   ```

   Removing the `kpt-samples` registration also removes the `kpt-samples.shopfront.*`
   packages Porch created from it.

3. Delete the kind clusters.

   ```
   ./delete-kind-clusters.sh
   ```

## Notes

- The Gitea credentials (`porch` / `secret`) are the demo credentials from `repo.yaml`.
  The watcher uses them to read Gitea and to clone with `kpt pkg get`.
- `porchctl` talks to Porch in the current kubeconfig context. Deployment to the locale
  clusters is handled by the watcher, not by Porch.
- Deleting a package commits to the repository's main branch.
