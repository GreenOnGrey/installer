{{- define "plugin.name" -}}
{{- printf "nabu-plugin-%s" (.Values.pluginId | required "pluginId is required") -}}
{{- end -}}

{{- define "plugin.labels" -}}
app.kubernetes.io/name: nabu-plugin
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: {{ printf "plugin-%s" .Values.pluginId }}
app.kubernetes.io/part-of: nabu
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "plugin.image" -}}
{{- $tag := required "image.tag is required (set by the rollout)" .Values.image.tag -}}
{{ printf "%s:%s" (.Values.image.repository | required "image.repository is required") $tag }}
{{- end -}}
