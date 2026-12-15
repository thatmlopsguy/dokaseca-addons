{{- define "addon-pipeline.project" -}}
{{- printf "%s-cluster-addon" .Values.addon -}}
{{- end -}}

{{- define "addon-pipeline.warehouse" -}}
{{- printf "%s-charts" .Values.addon -}}
{{- end -}}

{{- define "addon-pipeline.chartRepoURLs" -}}
{{- $urls := .Values.chart.repoURLs -}}
{{- if not (kindIs "slice" $urls) -}}
{{- fail "chart.repoURLs must be a list" -}}
{{- end -}}
{{- if and $urls .Values.chart.repoURL -}}
{{- fail "set either chart.repoURL or chart.repoURLs, not both" -}}
{{- end -}}
{{- if not $urls -}}
{{- $urls = list .Values.chart.repoURL -}}
{{- end -}}
{{- toJson $urls -}}
{{- end -}}

{{/* Kargo expression resolving the promoted chart version from the Freight. */}}
{{- define "addon-pipeline.versionExpr" -}}
{{- $repo := first (include "addon-pipeline.chartRepoURLs" . | fromJsonArray) -}}
{{- if .Values.chart.name -}}
{{- printf "${{ quote(chartFrom('%s', '%s').Version) }}" $repo .Values.chart.name -}}
{{- else -}}
{{- printf "${{ quote(chartFrom('%s').Version) }}" $repo -}}
{{- end -}}
{{- end -}}

{{/*
Kargo expression for the version(s) the given rings pinned before the promotion, read from the
compose-output of each write-<ring> task step. Distinct versions are joined, e.g. "1.2.0, 1.3.0".
*/}}
{{- define "addon-pipeline.previousVersionExpr" -}}
{{- $refs := list -}}
{{- range . -}}
{{- $refs = append $refs (printf "outputs['write-%s'].previousVersion" .) -}}
{{- end -}}
{{- if eq (len $refs) 1 -}}
{{- printf "${{ %s }}" (first $refs) -}}
{{- else -}}
{{- printf "${{ join(uniq([%s]), ', ') }}" (join ", " $refs) -}}
{{- end -}}
{{- end -}}

{{- define "addon-pipeline.validate" -}}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" .Values.addon) -}}
{{- fail (printf "addon must be a DNS label, got %q" .Values.addon) -}}
{{- end -}}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" (toString .Values.category)) -}}
{{- fail (printf "category is required and must be a DNS label (folder under argocd/appsets/<group>/), got %q" (toString .Values.category)) -}}
{{- end -}}
{{- $seen := dict -}}
{{- range $repo := (include "addon-pipeline.chartRepoURLs" . | fromJsonArray) -}}
{{- if not (kindIs "string" $repo) -}}
{{- fail "chart repository URLs must be strings" -}}
{{- end -}}
{{- if hasKey $seen $repo -}}
{{- fail (printf "duplicate chart repository URL %q" $repo) -}}
{{- end -}}
{{- $_ := set $seen $repo true -}}
{{- if hasPrefix "oci://" $repo -}}
{{- if $.Values.chart.name -}}
{{- fail "chart.name must be empty for OCI charts; include the chart name in the URL" -}}
{{- end -}}
{{- else if regexMatch "^https?://" $repo -}}
{{- if not $.Values.chart.name -}}
{{- fail "chart.name is required for http(s) chart repositories" -}}
{{- end -}}
{{- else -}}
{{- fail (printf "chart repository URL must start with https://, http:// or oci://, got %q" $repo) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Stage graph as JSON: {"stages": [{"name", "tier", "upstream", "rings"}]}.
Upstream "" means the Stage takes Freight straight from the Warehouse.
*/}}
{{- define "addon-pipeline.stages" -}}
{{- $stages := list (dict "name" "dev" "tier" "dev" "upstream" "" "rings" (list "dev")) -}}
{{- $stg := list -}}
{{- $canary := list -}}
{{- $prod := list -}}
{{- range $provider := .Values.fleet.providers -}}
{{- $stgRing := printf "stg-%s" $provider -}}
{{- $canaryRing := printf "prod-%s-canary" $provider -}}
{{- $stg = append $stg $stgRing -}}
{{- $canary = append $canary $canaryRing -}}
{{- if eq $.Values.topology "full" -}}
{{- $stages = append $stages (dict "name" $stgRing "tier" "stg" "upstream" "dev" "rings" (list $stgRing)) -}}
{{- $stages = append $stages (dict "name" $canaryRing "tier" "canary" "upstream" $stgRing "rings" (list $canaryRing)) -}}
{{- end -}}
{{- range $region := $.Values.fleet.regions -}}
{{- $ring := printf "prod-%s-%s" $provider $region -}}
{{- $prod = append $prod $ring -}}
{{- if eq $.Values.topology "full" -}}
{{- $stages = append $stages (dict "name" $ring "tier" "prod" "upstream" $canaryRing "rings" (list $ring)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if eq .Values.topology "compact" -}}
{{- $stages = append $stages (dict "name" "stg" "tier" "stg" "upstream" "dev" "rings" $stg) -}}
{{- $stages = append $stages (dict "name" "prod-canary" "tier" "canary" "upstream" "stg" "rings" $canary) -}}
{{- $stages = append $stages (dict "name" "prod" "tier" "prod" "upstream" "prod-canary" "rings" $prod) -}}
{{- else if ne .Values.topology "full" -}}
{{- fail (printf "topology must be full or compact, got %q" .Values.topology) -}}
{{- end -}}
{{- toJson (dict "stages" $stages) -}}
{{- end -}}

{{/*
Stage step running an Argo Workflows WorkflowTemplate through the argo-workflow-run ClusterPromotionTask.
Takes a dict with alias, template (WorkflowTemplate name), wf (.Values.argoWorkflows) and rings.
*/}}
{{- define "addon-pipeline.argoWorkflowStep" -}}
{{- if not (regexMatch "^[a-z0-9]([-.a-z0-9]*[a-z0-9])?$" .template) -}}
{{- fail (printf "argoWorkflows templates must be WorkflowTemplate names, got %q" .template) -}}
{{- end -}}
- task:
    name: argo-workflow-run
    kind: ClusterPromotionTask
  as: {{ .alias }}
  vars:
    - name: workflowTemplate
      value: {{ .template | quote }}
    - name: argoServerURL
      value: {{ .wf.serverURL | trimSuffix "/" | quote }}
    - name: argoNamespace
      value: {{ .wf.namespace | quote }}
    - name: tokenSecret
      value: {{ .wf.tokenSecret | quote }}
    - name: rings
      value: {{ join "," .rings | quote }}
    {{- with .extraParameters }}
    - name: extraParameters
      value: {{ join "\n" . | quote }}
    {{- end }}
{{- end -}}

{{/*
Workflow parameters for the argoWorkflows.diffTemplate step of a Stage: the chart source and the values
files the addon ApplicationSet layers (environments/default, then the Stage tier's environment).
Takes a dict with root (the chart context) and stage.
*/}}
{{- define "addon-pipeline.diffParameters" -}}
{{- $v := .root.Values -}}
{{- $repo := first (include "addon-pipeline.chartRepoURLs" .root | fromJsonArray) -}}
{{- $chartDir := $v.chart.name | default (base $repo) -}}
{{- $env := get (dict "dev" "dev" "stg" "stg" "canary" "prod" "prod" "prod") .stage.tier | default .stage.tier -}}
{{- $params := list
  (printf "previousVersion=%s" (include "addon-pipeline.previousVersionExpr" .stage.rings))
  (printf "chartRepoURL=%s" $repo)
  (printf "chartName=%s" $v.chart.name)
  (printf "releaseName=%s" $chartDir)
  (printf "namespace=%s" ($v.argoWorkflows.diffNamespace | default $v.addon))
  (printf "valuesFiles=configs/addons/environments/default/%s/values.yaml configs/addons/environments/%s/%s/values.yaml" $chartDir $env $chartDir)
  "gitRepoURL=${{ vars.gitRepoURL }}"
  "gitBranch=${{ vars.gitBranch }}"
-}}
{{- toJson $params -}}
{{- end -}}
