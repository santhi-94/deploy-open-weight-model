{{- define "vllm.networkpolicy" }}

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