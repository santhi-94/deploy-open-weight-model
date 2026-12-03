{{- define "vllm.podAntiAffinity" }}

affinity:

  podAntiAffinity:

    preferredDuringSchedulingIgnoredDuringExecution:

      - weight: 100

        podAffinityTerm:

          topologyKey: kubernetes.io/hostname

          labelSelector:

            matchLabels:
              app: {{ .Release.Name }}

{{- end }}