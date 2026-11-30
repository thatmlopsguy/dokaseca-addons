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

| Path                       | Purpose                                          | Written by                                    |
|----------------------------|--------------------------------------------------|-----------------------------------------------|
| `rings/<ring>.yaml`        | Every addon's version for the clusters in a ring | Kargo ([kargo/README.md](../kargo/README.md)) |
| `overrides/<cluster>.yaml` | Rare, time-boxed per-cluster exception           | Humans, via PR                                |

Each ring file holds all its addons, so promotions of different addons can edit the same file at the same time.
Version bumps touch different lines and merge cleanly: Kargo rebases its direct pushes, and on GitHub a PR may
only need **Update branch**. Two addons promoted to a ring for the *first* time at once are both appended at
the end of the file; that second PR needs a rebase by hand. Pinning a new addon with the placeholder
`version: 0.0.0` avoids this and makes its first promotion PR read `from 0.0.0 -> <version>`; see
[kargo/README.md](../kargo/README.md#placeholder-version-for-a-new-addon) for the caveats.

A cluster's ring comes from the `addon_ring` label on its Argo CD cluster secret, set by
dokaseca-control-plane. A cluster with no `addon_ring` label, or a label naming a ring that has no file,
gets no ring-promoted addons; a ring file without an entry for an addon does not get that addon.

Ring names, which the `addon_ring` labels must match exactly, are `dev`, `stg-<provider>`,
`prod-<provider>-canary` and `prod-<provider>-<region>`, where the providers are `onprem`, `azure`, `gcp`
and `aws`, and the regions are `us-east`, `eu-west` and `apac`. Promotion order, independently for each provider:
`dev` → `stg-<provider>` → `prod-<provider>-canary` → `prod-<provider>-<region>`.
