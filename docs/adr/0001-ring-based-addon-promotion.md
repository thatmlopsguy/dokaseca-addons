---
title: "0001: Ring-based addon version promotion for large cluster fleets"
adr:
  author: thatmlopsguy
  created: 2026-11-29
  status: proposed
---

# 0001: Ring-based addon version promotion for large cluster fleets

- **Status:** Proposed
- **Date:** 2026-11-29
- **Deciders:** Platform team

## Context

Addon chart versions are pinned per cluster in `inventory/<cluster>.yaml` under `addons.<key>.version`.
ApplicationSets join every Argo CD cluster secret with its inventory file, and Kargo promotes a new
chart version by editing those files (`kargo/03-promotion.yaml`, `kargo/04-stages.yaml`).

Today the promotion unit is the **cluster**:

- Every Kargo Stage lists one `addon-version-update` step per cluster
  (for example `dev-fleet` updates `spoke-dev` and `standalone-dev-local`).
- Production fans out per region and cloud provider (`stg-fleet → prod-us-aws-fleet | prod-apac-aws-fleet | prod-eu-aws-fleet`),
  with one inventory file per regional cluster.

The `inventory/` folder is expected to grow to **hundreds of clusters**. With the current pattern:

| Option | Problem at hundreds of clusters |
|---|---|
| One Kargo Stage per cluster | Hundreds of stages for every addon, hundreds of approvals, and a heavy Kargo UI and controller load. |
| One Stage listing N update steps (current) | Stage YAML grows with every cluster, each PR touches N files, there is no partial rollout, and every new cluster needs a Kargo change. |
| Kargo looping over files | Not available: promotion steps have no loop construct. |

In short, clusters are treated as **pets**: each one is individually named in the release process.
We need to treat them as **cattle**: clusters join and leave the fleet without anyone touching the
release pipeline.

## Decision

Promote addon versions to **rings** (groups of clusters) instead of to individual clusters.
Cluster identity and release state are kept separate.

### 1. Split identity from release state

```text
inventory/
  rings/                     # release state, written by Kargo: one file per ring
    dev.yaml
    stg-aws.yaml
    prod-aws-canary.yaml
    prod-aws-us-east.yaml
    prod-azure-eu-west.yaml
    prod-onprem-apac.yaml
    ...
  overrides/<cluster>.yaml   # rare, owned, time-boxed per-cluster exceptions
```

- Ring membership is set by an `addon_ring` label on the Argo CD cluster secret.
  Cluster provisioning (dokaseca-control-plane) sets it when it registers the cluster.
- A ring file holds `addons.<key>.version` for every addon, just like today's per-cluster files, so a
  ring's whole release state can be read and reviewed in one place.
  Promotions of different addons run concurrently in separate Kargo Projects and can edit the same ring
  file. Version bumps touch different lines and merge cleanly: Kargo rebases direct pushes, and GitHub
  only asks to update a PR's branch. The exception is two addons reaching a ring for the first time at
  once: both are appended at the end of the file, and the second PR needs a manual rebase.
- Override files are named after the cluster (`inventory/overrides/<cluster>.yaml`) and must state an
  owner, a ticket reference and an expiry date.

### 2. ApplicationSets resolve versions as ring + optional override

```yaml
generators:
  - merge:
      mergeKeys: [name]
      generators:
        - matrix:                      # base: cluster × its ring's file
            generators:
              - clusters:
                  selector:
                    matchLabels:
                      enable_eraser: 'true'
                    matchExpressions:
                      - key: addon_ring
                        operator: Exists
              - git:
                  repoURL: '{{metadata.annotations.addons_repo_url}}'
                  revision: '{{metadata.annotations.addons_repo_revision}}'
                  files:
                    - path: 'inventory/rings/{{metadata.labels.addon_ring}}.yaml'
        - matrix:                      # optional override: cluster × its own override file
            generators:
              - clusters:
                  selector:
                    matchLabels:
                      enable_eraser: 'true'
              - git:
                  repoURL: '{{metadata.annotations.addons_repo_url}}'
                  revision: '{{metadata.annotations.addons_repo_revision}}'
                  files:
                    - path: 'inventory/overrides/{{name}}.yaml'
```

- A `merge` generator is used so that a missing override file just means no override.
  With a single `matrix`, a missing file produces no Application, so the cluster would lose the addon.
- Both merge children are matrices because a git generator only sees cluster parameters, such as the
  `addons_repo_url` annotation, when it's the second child of a matrix.
- An override on its own never creates an Application: the merge only overrides clusters already
  produced by the base generator.

### 3. Kargo stages map to rings

The number of stages depends on the ring topology, not on how many clusters there are:

```mermaid
flowchart LR
  W[(Warehouse)] --> dev
  dev --> stg["stg-provider"]
  stg --> canary["prod-provider-canary"]
  canary --> us["prod-provider-us-east"]
  canary --> eu["prod-provider-eu-west"]
  canary --> apac["prod-provider-apac"]
```

- This path exists independently for `onprem`, `azure`, `gcp`, and `aws`.
- Each Stage sets `addons.<addon>.version` in `inventory/rings/<ring>.yaml`: `yaml-update` when the addon
  is already pinned (only that line changes), `yaml-merge` on its first promotion to the ring, because
  `yaml-update` cannot add keys. A new addon can be given a `0.0.0` placeholder in the ring files instead,
  so its first promotion is a `yaml-update` too (see `kargo/README.md`).
- Commit messages and PR titles name the version being replaced and the promoted one, e.g.
  `kargo: promote spegel addon from 0.8.1 -> 0.8.2 (ring dev)`, so a reviewer sees the jump without opening the diff.
- The task split is `addon-repo-checkout` → `addon-ring-version-write` (once per ring) → `addon-repo-publish`.

### 4. Gate on fleet health, not individual Applications

Each Stage has Kargo `verification` with an AnalysisTemplate that queries Prometheus/VictoriaMetrics for
ring-level health. An example check: the ratio of `argocd_app_info{health_status="Healthy"}` for
the addon's Applications in the ring is at least 99%.

- Argo CD must export `addon_ring` as a metrics label (`--metrics-application-labels`).
- Tracking hundreds of Applications one by one through Kargo's Argo CD integration does not scale.

### 5. Reuse across addons

- One Kargo Project per addon. Promotions to a Stage run one at a time, so a Stage shared by many
  addons would queue them behind each other, and one PR waiting for review would block every addon in
  that ring. Separate Projects also give each addon its own approvals, history and rollback.
- The promotion tasks are `ClusterPromotionTask`s parameterised by `addon`, `version` and `ring`.
  Each Stage computes `version` with `chartFrom()`, so classic and OCI chart repositories use the same tasks.
- Each addon's Namespace, `Project`, `ProjectConfig`, `Warehouse` and `Stage`s are rendered from one Helm
  chart (`kargo/addon-pipeline`) with a small values file per addon (`kargo/addons/<addon>.yaml`).
  The ring topology is defined once in the chart, so every addon gets the same rings.
- A `compact` topology (`dev` → `stg` → `prod-canary` → `prod`, each Stage updating a whole tier) keeps
  low-risk addons to four Stages instead of one per ring.

### 6. PR policy

- `dev` auto-promotes new Freight and opens a PR, so every new chart version is reviewed before it lands.
- `stg` pushes directly to `main` (`openPR: "false"`).
- Production rings open a PR and wait for it to merge, which keeps a change-management record.

## Consequences

### Positive

- **Cattle, not pets:** adding or removing a cluster only means registering it with an `addon_ring`
  label. No changes to Kargo, ApplicationSets or version files.
- **Small diffs:** a promotion changes one line in one file, so reviews and rollbacks are easy.
- **Fixed pipeline size:** the number of Kargo stages and approvals depends on rings, not clusters.
- **Progressive delivery:** canary and wave rings limit the blast radius, and fleet-level verification
  gates each step.
- **Visible exceptions:** per-cluster drift is only possible through explicit override files.

### Negative

- **Coarser granularity:** you can no longer promote one specific cluster through Kargo.
  That needs an override file or a dedicated ring.
- **New dependency on cluster labels:** a missing or wrong `addon_ring` label means the addon is not
  deployed. This needs a policy or CI check on cluster registration.
- **Merge generator complexity:** a nested `merge` + `matrix` generator is harder to debug.
- **Observability prerequisite:** ring-level verification requires Argo CD metrics with ring labels.

## Alternatives considered

1. **Keep per-cluster stages or per-cluster steps (status quo).** Rejected: the work grows with every
   cluster and every new cluster needs a Kargo change. See the Context section.
2. **One Stage per environment, with Argo CD ApplicationSet progressive sync
   (`strategy: RollingSync`) inside it.** Not chosen as the main mechanism, because progressive sync
   sits behind a feature flag and has no Kargo-level verification or approval per wave. It can be
   combined with rings later for gradual rollout within a ring.

## Migration plan

1. Add the `addon_ring` label to every Argo CD cluster secret
   (`dev`, `stg-<provider>`, `prod-<provider>-canary`, or `prod-<provider>-<region>`).
2. Switch ApplicationSets to the merge generator, one addon at a time.
   Validate that the generated Applications and their versions are unchanged for every cluster.
3. Replace the Kargo stages with ring stages, then convert the tasks to `ClusterPromotionTask`s
   and generate the per-addon Kargo resources.
4. Add CI checks: every registered cluster has a valid `addon_ring`, every ring file exists, and
   overrides include an owner and ticket.

## Implementation status

Kargo pipelines are generated per addon as they are onboarded.

| Ring                       | Kargo stage                      | Upstream stage                 |
|----------------------------|----------------------------------|--------------------------------|
| `dev`                      | `dev-fleet`                      | Warehouse                      |
| `stg-<provider>`           | `stg-<provider>-fleet`           | `dev-fleet`                    |
| `prod-<provider>-canary`   | `prod-<provider>-canary-fleet`   | `stg-<provider>-fleet`         |
| `prod-<provider>-<region>` | `prod-<provider>-<region>-fleet` | `prod-<provider>-canary-fleet` |

- Providers are `onprem`, `azure`, `gcp`, and `aws`; regions are `us-east`, `eu-west`, and `apac`.
- The shared tasks, the `addon-pipeline` chart and one Project per `kargo/addons/<addon>.yaml` are deployed by
  the `kargo-common` and `kargo-addon-pipelines` ApplicationSets (`argocd/appsets/internal/`) to the cluster
  labelled `enable_kargo_addon_pipelines: 'true'`.
- Ring-level verification (section 4) is implemented as the `addon-ring-health` ClusterAnalysisTemplate but is
  off by default: it needs the Argo Rollouts CRDs and Argo CD Application label metrics on the Kargo cluster.
- Not yet done: the CI checks (migration step 5) and onboarding the remaining addons.
