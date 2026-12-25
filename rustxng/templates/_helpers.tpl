{{/*
Expand the name of the chart.
*/}}
{{- define "rustxng.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "rustxng.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "rustxng.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "rustxng.labels" -}}
helm.sh/chart: {{ include "rustxng.chart" . }}
{{ include "rustxng.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: rustxng
{{- end }}

{{/*
Selector labels (used by the NetworkPolicy so it applies to every pod of the
chart, including crawl CronJob pods).
*/}}
{{- define "rustxng.selectorLabels" -}}
app.kubernetes.io/name: {{ include "rustxng.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Server selector labels. The `component: server` label keeps the Service and
PodDisruptionBudget from matching crawl CronJob pods.
*/}}
{{- define "rustxng.serverSelectorLabels" -}}
{{ include "rustxng.selectorLabels" . }}
app.kubernetes.io/component: server
{{- end }}

{{/*
Crawl pod labels
*/}}
{{- define "rustxng.crawlLabels" -}}
{{ include "rustxng.selectorLabels" . }}
app.kubernetes.io/component: crawl
{{- end }}

{{/*
Container image reference: digest wins over tag when set, otherwise tag or
the chart appVersion.
*/}}
{{- define "rustxng.image" -}}
{{- if .Values.image.digest -}}
{{- printf "%s@%s" .Values.image.repository .Values.image.digest -}}
{{- else -}}
{{- printf "%s:%s" .Values.image.repository (.Values.image.tag | default .Chart.AppVersion) -}}
{{- end -}}
{{- end }}

{{/*
Name of the Secret holding settings.toml (existing or chart-managed).
*/}}
{{- define "rustxng.settingsSecretName" -}}
{{- if .Values.settings.existingSecret -}}
{{- .Values.settings.existingSecret -}}
{{- else -}}
{{- printf "%s-settings" (include "rustxng.fullname" .) -}}
{{- end -}}
{{- end }}

{{/*
Key inside the settings Secret holding the TOML file.
*/}}
{{- define "rustxng.settingsSecretKey" -}}
{{- if .Values.settings.existingSecret -}}
{{- .Values.settings.existingSecretKey -}}
{{- else -}}
settings.toml
{{- end -}}
{{- end }}

{{/*
Name of the PVC holding the local index directory.
*/}}
{{- define "rustxng.dataClaimName" -}}
{{- if .Values.persistence.existingClaim -}}
{{- .Values.persistence.existingClaim -}}
{{- else -}}
{{- printf "%s-data" (include "rustxng.fullname" .) -}}
{{- end -}}
{{- end }}

{{/*
Name of the ServiceAccount to use.
*/}}
{{- define "rustxng.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "rustxng.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end }}

{{/*
Whether MCP Streamable HTTP is enabled, for validation. Checks the explicit
`mcp.http` flag and scans inline settings.content for `[mcp] http = true` or
`mcp.http = true`. Secret contents are opaque to Helm, so existingSecret users
must set mcp.http themselves.
*/}}
{{- define "rustxng.mcpHttpEnabled" -}}
{{- $enabled := .Values.mcp.http }}
{{- if and (not .Values.settings.existingSecret) .Values.settings.content }}
{{- $inMcp := false }}
{{- $section := "" }}
{{- range $line := splitList "\n" .Values.settings.content }}
{{- $clean := trim (regexReplaceAll "#.*$" (trim $line) "") }}
{{- if regexMatch "^\\[.*\\]$" $clean }}
{{- $section = lower $clean }}
{{- $inMcp = regexMatch "^\\[\\s*mcp\\s*\\]$" $section }}
{{- else if and $inMcp (regexMatch "^http\\s*=\\s*true$" (lower $clean)) }}
{{- $enabled = true }}
{{- else if and (eq $section "") (regexMatch "^mcp\\.http\\s*=\\s*true$" (lower $clean)) }}
{{- $enabled = true }}
{{- end }}
{{- end }}
{{- end }}
{{- if $enabled }}true{{- end }}
{{- end }}

{{/*
Whether inline settings.content sets a non-empty [server].secret_key (or
top-level server.secret_key). Used to decide whether to generate a key.
*/}}
{{- define "rustxng.inlineHasServerSecretKey" -}}
{{- $found := false }}
{{- if and (not .Values.settings.existingSecret) .Values.settings.content }}
{{- $section := "" }}
{{- range $line := splitList "\n" .Values.settings.content }}
{{- $clean := trim (regexReplaceAll "#.*$" (trim $line) "") }}
{{- if regexMatch "^\\[.*\\]$" $clean }}
{{- $section = lower $clean }}
{{- else if and (eq $section "[server]") (regexMatch "^secret_key\\s*=" $clean) }}
{{- $val := trim (regexReplaceAll "^secret_key\\s*=\\s*" $clean "") }}
{{- if and (ne $val "") (ne $val "\"\"") (ne $val "''") }}
{{- $found = true }}
{{- end }}
{{- else if and (eq $section "") (regexMatch "^server\\.secret_key\\s*=" $clean) }}
{{- $val := trim (regexReplaceAll "^server\\.secret_key\\s*=\\s*" $clean "") }}
{{- if and (ne $val "") (ne $val "\"\"") (ne $val "''") }}
{{- $found = true }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- if $found }}true{{- end }}
{{- end }}

{{/*
Whether to generate a stable server.secret_key into a chart-managed Secret
(injected as SEARXNG_SECRET). Skipped when existingSecret is used, an explicit
non-empty key is in settings.content, or SEARXNG_SECRET is provided via env.
*/}}
{{- define "rustxng.generatedSecretKeyEnabled" -}}
{{- $enabled := true }}
{{- if .Values.settings.existingSecret }}
{{- $enabled = false }}
{{- end }}
{{- if eq (include "rustxng.inlineHasServerSecretKey" .) "true" }}
{{- $enabled = false }}
{{- end }}
{{- if hasKey (.Values.env | default dict) "SEARXNG_SECRET" }}
{{- $enabled = false }}
{{- end }}
{{- range .Values.extraEnv }}
{{- if eq (default "" .name) "SEARXNG_SECRET" }}
{{- $enabled = false }}
{{- end }}
{{- end }}
{{- if $enabled }}true{{- end }}
{{- end }}

{{/*
Name of the chart-managed generated secret-key Secret (empty when disabled).
*/}}
{{- define "rustxng.generatedSecretKeySecretName" -}}
{{- if eq (include "rustxng.generatedSecretKeyEnabled" .) "true" -}}
{{- printf "%s-secret-key" (include "rustxng.fullname" .) -}}
{{- end -}}
{{- end }}

{{/*
Name of the ConfigMap holding the crawl plan.
*/}}
{{- define "rustxng.crawlPlanConfigMapName" -}}
{{- if .Values.crawl.existingConfigMap -}}
{{- .Values.crawl.existingConfigMap -}}
{{- else -}}
{{- printf "%s-crawl-plan" (include "rustxng.fullname" .) -}}
{{- end -}}
{{- end }}

{{/*
Key inside the crawl plan ConfigMap.
*/}}
{{- define "rustxng.crawlPlanKey" -}}
{{- if .Values.crawl.existingConfigMap -}}
{{- .Values.crawl.existingConfigMapKey -}}
{{- else -}}
crawl-plan.toml
{{- end -}}
{{- end }}
