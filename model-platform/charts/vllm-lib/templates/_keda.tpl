{{- define "vllm.keda" }}

apiVersion: keda.sh/v1alpha1
kind: ScaledObject

metadata:
  name: {{ .Release.Name }}

spec:

  scaleTargetRef:
    name: {{ .Release.Name }}

  minReplicaCount: {{ .Values.keda.minReplicas }}
  maxReplicaCount: {{ .Values.keda.maxReplicas }}

  triggers:

  - type: prometheus

    metadata:

      serverAddress: {{ required "keda.prometheus.server is required when KEDA is enabled" .Values.keda.prometheus.server | quote }}

      metricName: vllm_waiting_requests

      threshold: {{ required "keda.prometheus.threshold is required when KEDA is enabled" .Values.keda.prometheus.threshold | quote }}

      query: |
        avg(vllm:num_requests_waiting{model_name={{ .Values.model.name | quote }}})

{{- end }}