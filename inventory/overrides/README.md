# Per-cluster overrides

Exceptions to a cluster's ring version, one file per Argo CD cluster: `inventory/overrides/<cluster>.yaml`.
Any key set here replaces the value from `inventory/rings/<ring>.yaml` for that cluster only.
Kargo never writes to this folder.

Keep overrides rare and time-boxed. Every file must state an owner, a ticket and an expiry date:

```yaml
---
# Owner: platform-team | Ticket: 123 | Expires: 2027-01-31
# Reason: eraser 1.4.2 breaks image cleanup on this cluster's containerd version
addons:
  eraser:
    version: 1.4.1
```

Delete the file to put the cluster back on its ring's version.
See [ADR 0001](../../docs/adr/0001-ring-based-addon-promotion.md).
