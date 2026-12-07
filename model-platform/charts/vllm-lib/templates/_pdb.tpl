{{- define "vllm.pdb" }}
{{- $minimumReplicas := int .Values.replicaCount }}
{{- if .Values.keda.enabled }}
{{- $minimumReplicas = int .Values.keda.minReplicas }}
{{- end }}
{{- if lt $minimumReplicas 2 }}
{{- fail "pdb.enabled=true requires at least two guaranteed replicas (replicaCount or keda.minReplicas)" }}
{{- end }}
{{- if gt (int .Values.pdb.minAvailable) $minimumReplicas }}
{{- fail "pdb.minAvailable cannot exceed the minimum configured replica count" }}
{{- end }}

apiVersion: policy/v1
kind: PodDisruptionBudget

metadata:
  name: {{ .Release.Name }}

  labels:
    app.kubernetes.io/name: {{ .Release.Name }}
    app.kubernetes.io/component: inference

spec:

  minAvailable: {{ .Values.pdb.minAvailable }}

  selector:
    matchLabels:
      app: {{ .Release.Name }}

{{- end }}