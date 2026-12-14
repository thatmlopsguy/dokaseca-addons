# Kargo addon pipelines

Kargo promotes cluster addon chart versions through **rings** of clusters, as decided in
[ADR 0001](../docs/adr/0001-ring-based-addon-promotion.md).

Every addon gets its own Kargo Project with the same ring topology.
The topology and the promotion steps are defined once and shared by all addons.

```text
kargo/
  common/                   ClusterPromotionTasks used by every pipeline (applied once)
    verification/           optional ring health gate (ClusterAnalysisTemplate)
  addon-pipeline/           Helm chart: Namespace, Project, ProjectConfig, Warehouse and Stages for one addon
    values.yaml             ring topology, tier policies and other defaults
  addons/<addon>.yaml       one small values file per addon
inventory/rings/<ring>.yaml   every addon's version for one ring, written by Kargo
```

## How a promotion works

```mermaid
flowchart LR
  W[(Warehouse<br/>Helm chart)] --> dev
  dev --> stg["stg-provider"]
  stg --> canary["prod-provider-canary"]
  canary --> us["prod-provider-us-east"]
  canary --> eu["prod-provider-eu-west"]
  canary --> apac["prod-provider-apac"]
```

1. The addon's Warehouse discovers a new chart version matching `chart.semverConstraint` and creates Freight.
2. Each Stage runs `addon-repo-checkout` → `addon-ring-version-write` (once per ring) → `addon-repo-publish`.
   The write step sets `addons.<addon>.version` in `inventory/rings/<ring>.yaml`: `yaml-update` changes just
   that line when the addon is already pinned, and `yaml-merge` adds the entry on its first promotion to the ring.
   It also records the version the ring pinned before, for the commit message and PR title.

Commits and PR titles name the previous and the promoted version, e.g.
`kargo: promote spegel addon from 0.8.1 -> 0.8.2 (ring dev)`. A ring that did not pin the addon shows
`from none`. A `compact` Stage lists each distinct previous version of its rings, e.g. `from 0.8.0, 0.8.1 -> 0.8.2`.
3. The addon's ApplicationSet reads the ring file for every cluster whose `addon_ring` label names the ring,
   merges an optional `inventory/overrides/<cluster>.yaml` on top, and sets the chart `targetRevision`.

### Multiple charts

List the chart URLs under `chart.repoURLs`. The first chart's version is written to
`addons.<addon>.version`:

```yaml
chart:
  repoURLs:
    - oci://ghcr.io/buoyantio/charts/gateway
    - oci://cr.kinference.ai/kinference-ai/charts/kinference
```

Single-chart pipelines can continue to use `chart.repoURL`; do not set it together with `chart.repoURLs`.
All URLs share `name`, `semverConstraint`, and `discoveryLimit`. Classic repositories require the same
chart name; OCI URLs include the chart name and cannot be mixed with classic repositories. A Warehouse
produces Freight containing the latest discovered version of each subscription, but the promotion writes
only the first chart's version. Configure the ApplicationSet to use that version for all charts.
Kargo does not verify that this version exists in the other repositories or is compatible with their charts;
confirm that the charts share compatible version numbers before promoting.

Default promotion policy per tier, set under `tiers` in [values.yaml](addon-pipeline/values.yaml):

| Tier     | Stages                           | Auto-promote | Git                                |
|----------|----------------------------------|--------------|------------------------------------|
| `dev`    | `dev-fleet`                      | yes          | open a PR and wait for it to merge |
| `stg`    | `stg-<provider>-fleet`           | no           | push to `main`                     |
| `canary` | `prod-<provider>-canary-fleet`   | no           | open a PR and wait for it to merge |
| `prod`   | `prod-<provider>-<region>-fleet` | no           | open a PR and wait for it to merge |

Promotion PRs are labelled `kargo`, `addon-promotion`, the addon, its `category` (e.g. `databases` for
`weaviate`) and the Stage.

With `topology: compact` an addon gets four Stages (`dev`, `stg`, `prod-canary`, `prod`), each of which updates
every ring in its tier at once. Use it for low-risk addons to keep the number of Stages and PRs down.

### Concurrent promotions

All addons of a ring share `inventory/rings/<ring>.yaml`, so promotions of different addons can be in flight
on the same file. Version bumps edit different lines and merge cleanly: direct pushes are rebased by Kargo's
`git-push`, and a PR may only need **Update branch** on GitHub before it can merge (Kargo's `git-wait-for-pr`
keeps waiting meanwhile). The one real conflict is two addons reaching a ring for the first time at once,
because both entries are appended at the end of the file: rebase the second PR by hand.

### Placeholder version for a new addon

When a cluster addon is new to a ring, add a placeholder entry to `inventory/rings/<ring>.yaml` for every
ring it lists, so the first promotion PR reads `from 0.0.0 -> <version>` instead of `from none -> <version>`:

```yaml
addons:
  spegel:
    version: 0.0.0 # placeholder until Kargo promotes the first version
```

- Argo CD treats the placeholder as a real version. Clusters in that ring with `enable_<addon>: 'true'` get an
  Application pinned to chart `0.0.0` that fails to sync until the ring's first promotion. Set the placeholder
  before enabling the addon on the ring's clusters, or promote the ring first.
- A placeholder is optional: without one Kargo still adds the entry (`yaml-merge`). With one, the first promotion
  only rewrites the existing line, so it also avoids the append conflict described in
  [Concurrent promotions](#concurrent-promotions).

It refuses addons it cannot convert safely, such as Kustomize-based addons and `goTemplate` ApplicationSets.
Review the diff before opening a PR: once merged, every cluster with `enable_<addon>: 'true'` and an
`addon_ring` label runs the version its ring file pins (today, `dev.yaml` pins most addons).

## Installing

Kargo pipelines run on a single Kargo instance. Label that cluster's Argo CD cluster secret with
`enable_kargo: 'true'` and `enable_kargo_addon_pipelines: 'true'`.

The following ApplicationSets in `argocd/appsets/internal/` then deploy:

- `kargo-common`: the shared ClusterPromotionTasks in [common/](common);
- `kargo-addon-pipelines`: one Application per `kargo/addons/<addon>.yaml`. It sets `git.repoURL` to the
  cluster's `addons_repo_url` annotation, so Kargo writes to the same repository the ApplicationSets read.

### Ring health verification

Set `verification.enabled: true` in an addon file to gate each Stage on the share of the addon's Applications
in its rings that are Healthy and Synced. Before enabling it, on the Kargo cluster:

1. install the Argo Rollouts CRDs, then uncomment `verification` in [common/kustomization.yaml](common/kustomization.yaml);
2. export the `addon` and `addon_ring` Application labels as Argo CD metrics
   (`controller.metrics.applicationLabels`), and scrape them with Prometheus;
3. override `verification.args.prometheusAddress` if Prometheus is not
   `kube-prometheus-stack-prometheus.monitoring.svc:9090`.
