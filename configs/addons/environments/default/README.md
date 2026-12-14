# Default addon values

Each `<addon>/values.yaml` here is the baseline Helm values for that addon.
Start from the chart's own defaults, then keep only what you override.

Chart location and version: see `chart.repoURL` and `chart.name` in
`kargo/addons/<addon>.yaml`.

## HTTP(S) Helm repository

```bash
helm repo add jetstack https://charts.jetstack.io
helm repo update
helm show values jetstack/cert-manager --version 1.16.2 > values.yaml
```

Without adding the repo:

```bash
helm show values cert-manager --repo https://charts.jetstack.io --version 1.16.2 > values.yaml
```

## OCI registry

OCI charts need no `helm repo add`; use the full `oci://` reference
(`repoURL` + `/` + chart name):

```bash
crane ls oci://ghcr.io/example/charts/my-chart
helm show values oci://ghcr.io/example/charts/my-chart --version 1.2.3 > values.yaml
```

Log in first if the registry is private: `helm registry login <registry>`.

## Tips

- Omit `--version` to get the latest release; pin it to match the version Kargo promotes.
- `helm show readme <chart>` and `helm show crds <chart>` give extra context.
