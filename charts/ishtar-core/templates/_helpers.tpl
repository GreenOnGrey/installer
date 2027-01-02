{{- define "ishtar.labels" -}}
app.kubernetes.io/name: ishtar-core
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/part-of: ishtar
{{- end }}
{{- define "ishtar.env" -}}
envFrom:
  - configMapRef: { name: {{ .Values.existingSecrets.config }} }
  - secretRef: { name: {{ .Values.existingSecrets.secrets }} }
{{- end }}
