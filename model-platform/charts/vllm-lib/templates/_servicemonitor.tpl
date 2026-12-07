{{- define "vllm.servicemonitor" }}

{{- if not (.Capabilities.APIVersions.Has "monitoring.coreos.com/v1") }}
{{- fail "serviceMonitor.enabled=true requires the Prometheus Operator ServiceMonitor CRD (monitoring.coreos.com/v1)" }}
{{- end }}

apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor

metadata:
  name: {{ .Release.Name }}
  {{- with .Values.serviceMonitor.labels }}
  labels:
{{ toYaml . | indent 4 }}
  {{- end }}

spec:

  selector:
    matchLabels:
      app: {{ .Release.Name }}

  namespaceSelector:
    matchNames:
      - {{ .Release.Namespace }}

  endpoints:
    - port: http
      path: /metrics
      interval: 15s

{{- end }}