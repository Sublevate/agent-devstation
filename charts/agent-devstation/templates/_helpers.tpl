{{- define "agent-devstation.fullname" -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "agent-devstation.selectorLabels" -}}
app.kubernetes.io/name: agent-devstation
app.kubernetes.io/instance: {{ .Release.Name | quote }}
{{- end -}}

{{- define "agent-devstation.metricsSelector" -}}
namespace="{{ .Release.Namespace }}",devstation_release="{{ .Release.Name }}"
{{- end -}}

{{- define "agent-devstation.labels" -}}
{{ include "agent-devstation.selectorLabels" . }}
app.kubernetes.io/managed-by: {{ .Release.Service | quote }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | quote }}
{{- end -}}

{{- define "agent-devstation.claimName" -}}
{{- if .claim.existingClaim -}}
{{- .claim.existingClaim -}}
{{- else -}}
{{- /* PVC names allow DNS subdomains. Keep the whole release name to avoid collisions. */ -}}
{{- printf "%s-%s" .root.Release.Name .name -}}
{{- end -}}
{{- end -}}
