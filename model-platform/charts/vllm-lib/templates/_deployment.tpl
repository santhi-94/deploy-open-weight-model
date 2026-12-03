{{- define "vllm.deployment" }}
{{- $mountPath := required "model.path is required" .Values.model.path }}

apiVersion: apps/v1
kind: Deployment

metadata:
  name: {{ .Release.Name }}

spec:
  replicas: {{ .Values.replicaCount }}

  selector:
    matchLabels:
      app: {{ .Release.Name }}

  template:
    metadata:
      labels:
        app: {{ .Release.Name }}

    spec:

      serviceAccountName: {{ include "vllm-lib.serviceAccountName" . }}

      {{- with .Values.nodeSelector }}
      nodeSelector:
{{ toYaml . | indent 8 }}
      {{- end }}

      {{- with .Values.tolerations }}
      tolerations:
{{ toYaml . | indent 8 }}
      {{- end }}

      {{- with .Values.affinity }}
      affinity:
{{ toYaml . | indent 8 }}
      {{- end }}

      {{- with .Values.topologySpreadConstraints }}
      topologySpreadConstraints:
{{ toYaml . | indent 8 }}
      {{- end }}

      {{- if .Values.storage.download.enabled }}
      {{- $bucket := required "storage.bucket is required when storage.download.enabled=true" .Values.storage.bucket }}
      {{- $sourcePrefix := required "storage.modelPath is required when storage.download.enabled=true" (trimAll "/" .Values.storage.modelPath) }}
      {{- $initImage := .Values.storage.initImage | default "gcr.io/google.com/cloudsdktool/google-cloud-cli:slim" }}
      initContainers:
        - name: download-model
          image: {{ $initImage | quote }}
          command: ["gcloud"]
          args:
            - storage
            - rsync
            - --recursive
            - {{ printf "gs://%s/%s" $bucket $sourcePrefix | quote }}
            - {{ $mountPath | quote }}
          volumeMounts:
            - name: model-cache
              mountPath: {{ $mountPath | quote }}
      {{- end }}

      containers:

      - name: vllm

        image: "{{ .Values.image.repository }}:{{ .Values.image.tag }}"

        args:
          - "--model={{ .Values.model.path }}"
          - "--served-model-name={{ .Values.model.name }}"
          - "--gpu-memory-utilization={{ .Values.vllm.gpuMemoryUtilization }}"
          - "--max-num-seqs={{ .Values.vllm.maxNumSeqs }}"
          - "--max-num-batched-tokens={{ .Values.vllm.maxNumBatchedTokens }}"
          - "--enable-prefix-caching"

        resources:

          requests:
            cpu: {{ .Values.resources.requests.cpu }}
            memory: {{ .Values.resources.requests.memory }}

          limits:
            cpu: {{ .Values.resources.limits.cpu }}
            memory: {{ .Values.resources.limits.memory }}
            nvidia.com/gpu: {{ .Values.gpu.count }}

        ports:
          - name: http
            containerPort: 8000

        {{- if .Values.storage.download.enabled }}
        volumeMounts:
          - name: model-cache
            mountPath: {{ $mountPath | quote }}
        {{- end }}

      {{- if .Values.storage.download.enabled }}
      volumes:
        - name: model-cache
          emptyDir: {}
      {{- end }}

{{- end }}