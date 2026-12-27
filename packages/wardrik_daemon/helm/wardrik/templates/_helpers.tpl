{{- define "wardrik.labels" -}}
app.kubernetes.io/name: wardrik
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "wardrik.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default .Release.Name .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{- define "wardrik.clustered" -}}
{{- if gt (int .Values.replicas) 1 }}true{{ end }}
{{- end }}

{{- define "wardrik.config" -}}
{{- $config := deepCopy .Values.config }}
{{- if include "wardrik.clustered" . }}
{{- $dns := printf "%s-nodes.%s.svc.cluster.local" .Release.Name .Release.Namespace }}
{{- $_ := set $config "cluster" (dict "dns" $dns "size" (int .Values.replicas)) }}
{{- end }}
{{- toYaml $config }}
{{- end }}

{{- define "wardrik.fileKey" -}}
{{- . | replace "/" "__" }}
{{- end }}
