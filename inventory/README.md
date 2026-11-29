# Cluster Inventory

Cluster inventory, one file per cluster, named `<topology>-<environment>-<region>-<cloud>-<type>.yaml`.

Examples:

```text
standalone-dev-us-east-onprem.yaml
standalone-stg-eu-west-azure.yaml
standalone-prod-apac-gcp.yaml
standalone-prod-apac-gcp-canary.yaml
standalone-prod-us-east-aws.yaml
```

## Ring-promoted addons

Some addons are not pinned per cluster. They are promoted to **rings** (groups of clusters) instead,
as described in [ADR 0001](../docs/adr/0001-ring-based-addon-promotion.md).

| Path                       | Purpose                                | Written by                     |
|----------------------------|----------------------------------------|--------------------------------|
| `rings/<ring>.yaml`        | Version for every cluster in the ring  | Kargo (`kargo/04-stages.yaml`) |
| `overrides/<cluster>.yaml` | Rare, time-boxed per-cluster exception | Humans, via PR                 |

A cluster's ring comes from the `addon_ring` label on its Argo CD cluster secret, set by
dokaseca-control-plane. A cluster with no `addon_ring` label, or a label naming a ring that has no file,
gets no ring-promoted addons.

Promotion order, independently for each provider (`onprem`, `azure`, `gcp`, `aws`):
`dev` → `stg-<provider>` → `prod-<provider>-canary` → `prod-<provider>-<region>`,
where the regions are `us-east`, `eu-west`, and `apac`.

For a safe rollout, first publish the new files while keeping the old ones, then migrate
cluster `addon_ring` labels, and finally remove the old files and stages.
An unresolved ring can delete the corresponding Argo CD Application and its resources.
