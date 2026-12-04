{{- define "vllm.httproute" -}}
{{- $libraryValues := index .Values "vllm-lib" -}}
{{- $httpRoute := index $libraryValues "httpRoute" -}}
{{- if $httpRoute.enabled -}}
{{- $parentRefs := required "vllm-lib.httpRoute.parentRefs is required when httpRoute.enabled=true" $httpRoute.parentRefs -}}
{{- $rules := required "vllm-lib.httpRoute.rules is required when httpRoute.enabled=true" $httpRoute.rules -}}
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: {{ .Release.Name }}
  {{- with $httpRoute.annotations }}
  annotations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
spec:
  parentRefs:
    {{- toYaml $parentRefs | nindent 4 }}
  {{- with $httpRoute.hostnames }}
  hostnames:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  rules:
    {{- range $rule := $rules }}
    -
      {{- toYaml $rule | nindent 6 }}
      {{- if not (hasKey $rule "backendRefs") }}
      backendRefs:
        - name: {{ $.Release.Name }}
          port: {{ $.Values.service.port }}
      {{- end }}
    {{- end }}
{{- end -}}
{{- end -}}
