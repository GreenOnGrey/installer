{{- define "nabu-asr.labels" -}}
app.kubernetes.io/name: nabu-asr
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Values.image.tag | quote }}
app.kubernetes.io/part-of: nabu
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end }}

{{- define "nabu-asr.selector" -}}
app.kubernetes.io/name: nabu-asr
app.kubernetes.io/instance: {{ .root.Release.Name }}
app.kubernetes.io/component: {{ .lane }}
{{- end }}

{{- define "nabu-asr.image" -}}
{{- $tag := required "image.tag is required (set by the rollout)" .Values.image.tag -}}
{{ printf "%s:%s" .Values.image.repository $tag }}
{{- end }}

{{/* The name of a lane's objects: nabu-asr-live, nabu-asr-batch. */}}
{{- define "nabu-asr.name" -}}
{{ printf "%s-%s" .root.Release.Name .lane }}
{{- end }}

{{/* The service of a lane: the live lane keeps the address asr.<ns>.svc:9000; batch is asr-batch. */}}
{{- define "nabu-asr.service" -}}
{{- if eq .lane "live" -}}asr{{- else -}}asr-batch{{- end -}}
{{- end }}

{{/* The volume of weights: the claim of the lane, or an existing one. */}}
{{- define "nabu-asr.cache" -}}
{{- if .settings.cache.existingClaim -}}
{{ .settings.cache.existingClaim }}
{{- else -}}
{{ include "nabu-asr.name" . }}-cache
{{- end -}}
{{- end }}
