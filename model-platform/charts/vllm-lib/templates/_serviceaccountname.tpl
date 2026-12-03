{{- define "vllm.serviceaccountname" }}
apiVersion: v1
kind: ServiceAccount
metadata:
  name: {{ include "vllm.serviceAccountName" . }}
  labels:
    {{- include "vllm_waiting_requests.labels" . | nindent 4 }}
  {{- with .Values.serviceAccount.annotations }}
  annotations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
automountServiceAccountToken: {{ .Values.serviceAccount.automount }}
{{- end }}
