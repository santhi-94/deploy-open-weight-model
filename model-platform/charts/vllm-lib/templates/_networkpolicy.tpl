{{- define "vllm.networkpolicy" }}
{{- $root := . }}
{{- $egress := .Values.networkPolicy.egress }}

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

    {{- with .Values.networkPolicy.ingress }}
    - from:
      - namespaceSelector:
          {{- toYaml .namespaceSelector | nindent 10 }}
        {{- with .podSelector }}
        podSelector:
          {{- toYaml . | nindent 10 }}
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

  egress:
    - to:
      - namespaceSelector:
          {{- toYaml $egress.dns.namespaceSelector | nindent 10 }}
        podSelector:
          {{- toYaml $egress.dns.podSelector | nindent 10 }}
      ports:
        - protocol: UDP
          port: 53
        - protocol: TCP
          port: 53
    - to:
      - ipBlock:
          cidr: {{ $egress.workloadIdentity.cidr | quote }}
      ports:
        - protocol: TCP
          port: {{ $egress.workloadIdentity.port }}
    {{- if .Values.storage.download.enabled }}
    - to:
      {{- range $egress.https.cidrs }}
      - ipBlock:
          cidr: {{ . | quote }}
      {{- end }}
      ports:
        - protocol: TCP
          port: {{ $egress.https.port }}
    {{- end }}

{{- end }}