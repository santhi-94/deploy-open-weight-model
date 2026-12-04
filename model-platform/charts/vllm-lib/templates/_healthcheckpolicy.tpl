{{- define "vllm.healthcheckpolicy" -}}
{{- $libraryValues := index .Values "vllm-lib" -}}
{{- $healthCheckPolicy := index $libraryValues "healthCheckPolicy" -}}
{{- if $healthCheckPolicy.enabled -}}
apiVersion: networking.gke.io/v1
kind: HealthCheckPolicy
metadata:
  name: {{ .Release.Name }}
spec:
  default:
    config:
      type: HTTP
      httpHealthCheck:
        portSpecification: USE_SERVING_PORT
        requestPath: {{ $healthCheckPolicy.requestPath | quote }}
  targetRef:
    group: ""
    kind: Service
    name: {{ .Release.Name }}
{{- end -}}
{{- end -}}
