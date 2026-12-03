{{- define "vllm.pdb" }}

apiVersion: policy/v1
kind: PodDisruptionBudget

metadata:
  name: {{ .Release.Name }}

  labels:
    app.kubernetes.io/name: {{ .Release.Name }}
    app.kubernetes.io/component: inference

spec:

{{- if gt (int .Values.replicaCount) 1 }}

  minAvailable: {{ .Values.pdb.minAvailable }}

{{- else }}

  maxUnavailable: 0

{{- end }}

  selector:
    matchLabels:
      app: {{ .Release.Name }}

{{- end }}