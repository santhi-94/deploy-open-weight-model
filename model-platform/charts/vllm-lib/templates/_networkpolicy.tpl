{{- define "vllm.networkpolicy" }}
{{- $root := . }}

apiVersion: networking.k8s.io/v1
kind: NetworkPolicy

metadata:
  name: {{ .Release.Name }}

spec:

  podSelector:
    matchLabels:
      app: {{ .Release.Name }}

  policyTypes:
    - Ingress
    - Egress

  ingress:

    {{- with .Values.networkPolicy.allowedNamespaces }}
    - from:
      {{- range . }}
      - namespaceSelector:
          matchLabels:
            kubernetes.io/metadata.name: {{ . | quote }}
      {{- end }}
      ports:
        - protocol: TCP
          port: {{ $root.Values.service.port | default 8000 }}
    {{- end }}

    {{- with .Values.networkPolicy.allowedCIDRs }}
    - from:
      {{- range . }}
      - ipBlock:
          cidr: {{ . | quote }}
      {{- end }}
      ports:
        - protocol: TCP
          port: {{ $root.Values.service.port | default 8000 }}
    {{- end }}

    - from:
      - namespaceSelector:
          matchLabels:
            kubernetes.io/metadata.name: {{ .Release.Namespace | quote }}
        podSelector:
          matchLabels:
            app.kubernetes.io/component: helm-test
      ports:
        - protocol: TCP
          port: 8000



  egress:

    - {}

{{- end }}