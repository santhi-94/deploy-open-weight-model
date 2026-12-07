{{- define "vllm.deployment" }}
{{- $mountPath := required "model.path is required" .Values.model.path }}
{{- $libraryValues := index .Values "vllm-lib" }}
{{- $spreadReplicas := or (gt (int .Values.replicaCount) 1) .Values.keda.enabled }}
{{- $podLabels := merge (dict "app" .Release.Name) (.Values.podLabels | default dict) }}
{{- $gpuCount := int (required "gpu.count is required" .Values.gpu.count) }}
{{- $tensorParallelSize := int (required "vllm.tensorParallelSize is required" .Values.vllm.tensorParallelSize) }}
{{- if ne $gpuCount $tensorParallelSize }}
{{- fail "gpu.count must equal vllm.tensorParallelSize until other parallelism dimensions are explicitly configured" }}
{{- end }}
{{- $ephemeralRequest := required "resources.requests.ephemeral-storage must be set based on measured model and node capacity" (index .Values.resources.requests "ephemeral-storage") }}
{{- $ephemeralLimit := required "resources.limits.ephemeral-storage must be set based on measured model and node capacity" (index .Values.resources.limits "ephemeral-storage") }}
{{- $emptyDirValues := index .Values.storage "emptyDir" | default dict }}
{{- $emptyDirSizeLimit := "" }}
{{- if .Values.storage.download.enabled }}
{{- $emptyDirSizeLimit = required "storage.emptyDir.sizeLimit must be set based on measured model and node capacity" $emptyDirValues.sizeLimit }}
{{- end }}
{{- $imageDigest := .Values.image.digest | default "" }}
{{- $imageRepository := required "image.repository is required" .Values.image.repository }}
{{- $imageTag := .Values.image.tag | default "latest" }}
{{- $mainImage := printf "%s:%s" $imageRepository $imageTag }}
{{- if $imageDigest }}
{{- $mainImage = printf "%s@%s" $imageRepository $imageDigest }}
{{- end }}
{{- if lt (int $libraryValues.terminationGracePeriodSeconds) (int $libraryValues.shutdownTimeout) }}
{{- fail "vllm-lib.terminationGracePeriodSeconds must be greater than or equal to vllm-lib.shutdownTimeout" }}
{{- end }}
{{- if .Values.storage.download.enabled }}
{{- range .Values.volumes }}
{{- if eq .name "model-cache" }}
{{- fail "volumes must not use the reserved name model-cache while storage.download.enabled=true" }}
{{- end }}
{{- end }}
{{- end }}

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
{{ toYaml $podLabels | indent 8 }}
      {{- with .Values.podAnnotations }}
      annotations:
{{ toYaml . | indent 8 }}
      {{- end }}

    spec:

      terminationGracePeriodSeconds: {{ $libraryValues.terminationGracePeriodSeconds }}
      serviceAccountName: {{ include "vllm-lib.serviceAccountName" . }}
      {{- with .Values.podSecurityContext }}
      securityContext:
{{ toYaml . | indent 8 }}
      {{- end }}
      {{- with .Values.imagePullSecrets }}
      imagePullSecrets:
{{ toYaml . | indent 8 }}
      {{- end }}

      {{- with .Values.nodeSelector }}
      nodeSelector:
{{ toYaml . | indent 8 }}
      {{- end }}

      {{- with .Values.tolerations }}
      tolerations:
{{ toYaml . | indent 8 }}
      {{- end }}

      {{- if .Values.affinity }}
      affinity:
{{ toYaml .Values.affinity | indent 8 }}
      {{- else if $spreadReplicas }}
{{ include "vllm.podAntiAffinity" . | indent 6 }}
      {{- end }}

      {{- if .Values.topologySpreadConstraints }}
      topologySpreadConstraints:
{{ toYaml .Values.topologySpreadConstraints | indent 8 }}
      {{- else if $spreadReplicas }}
{{ include "vllm.topologySpreadConstraints" . | indent 6 }}
      {{- end }}

      {{- if .Values.storage.download.enabled }}
      {{- $bucket := required "storage.bucket is required when storage.download.enabled=true" .Values.storage.bucket }}
      {{- $sourcePrefix := required "storage.modelPath is required when storage.download.enabled=true" (trimAll "/" .Values.storage.modelPath) }}
      {{- $checksumFile := required "storage.checksumFile is required when storage.download.enabled=true" .Values.storage.checksumFile }}
      {{- $initImageValue := .Values.storage.initImage | default dict }}
      {{- $initImage := "gcr.io/google.com/cloudsdktool/google-cloud-cli:slim" }}
      {{- if kindIs "string" $initImageValue }}
      {{- $initImage = $initImageValue }}
      {{- else }}
      {{- $initDigest := $initImageValue.digest | default "" }}
      {{- $initRepository := required "storage.initImage.repository is required" $initImageValue.repository }}
      {{- $initTag := $initImageValue.tag | default "latest" }}
      {{- if $initDigest }}
      {{- $initImage = printf "%s@%s" $initRepository $initDigest }}
      {{- else }}
      {{- $initImage = printf "%s:%s" $initRepository $initTag }}
      {{- end }}
      {{- end }}
      initContainers:
        - name: download-model
          image: {{ $initImage | quote }}
          command: ["/bin/sh", "-ec"]
          args:
            - |
              gcloud storage rsync --recursive "$1" "$2"
              cd "$2"
              test -s "$3"
              python3 - "$3" <<'PY'
              import base64
              import binascii
              import hashlib
              import hmac
              import pathlib
              import sys

              root = pathlib.Path.cwd().resolve()
              manifest = pathlib.Path(sys.argv[1])
              expected_files = {}
              for line_number, line in enumerate(manifest.read_text().splitlines(), start=1):
                  line = line.strip()
                  if not line or line.startswith("#"):
                      continue
                  try:
                      checksum, filename = line.split(None, 1)
                      checksum = base64.b64decode(checksum, validate=True)
                  except (ValueError, binascii.Error) as error:
                      raise SystemExit(f"Invalid MD5SUMS entry on line {line_number}: {error}")
                  relative_path = pathlib.PurePosixPath(filename.strip())
                  if relative_path.is_absolute() or ".." in relative_path.parts:
                      raise SystemExit(f"Unsafe path in MD5SUMS on line {line_number}: {filename}")
                  if filename.strip() in expected_files:
                      raise SystemExit(f"Duplicate path in MD5SUMS on line {line_number}: {filename}")
                  expected_files[filename.strip()] = checksum

              if not expected_files:
                  raise SystemExit("MD5SUMS contains no checksums")

              for filename, expected in expected_files.items():
                  file_path = root.joinpath(*pathlib.PurePosixPath(filename).parts)
                  resolved_path = file_path.resolve()
                  if file_path.is_symlink() or not file_path.is_file() or root not in resolved_path.parents:
                      raise SystemExit(f"Missing or invalid model file: {filename}")
                  digest = hashlib.md5()
                  with file_path.open("rb") as model_file:
                      for chunk in iter(lambda: model_file.read(8 * 1024 * 1024), b""):
                          digest.update(chunk)
                  actual = digest.digest()
                  if not hmac.compare_digest(actual, expected):
                      raise SystemExit(f"MD5 checksum mismatch: {filename}")

              actual_files = {
                  path.relative_to(root).as_posix()
                  for path in root.rglob("*")
                  if path.is_file() and path != manifest and path != manifest.resolve()
              }
              unverified_files = actual_files.difference(expected_files)
              if unverified_files:
                  raise SystemExit("Files missing from MD5SUMS: " + ", ".join(sorted(unverified_files)))
              PY
            - "download-model"
            - {{ printf "gs://%s/%s" $bucket $sourcePrefix | quote }}
            - {{ $mountPath | quote }}
            - {{ $checksumFile | quote }}
          {{- with .Values.securityContext }}
          securityContext:
{{ toYaml . | indent 12 }}
          {{- end }}
          volumeMounts:
            - name: model-cache
              mountPath: {{ $mountPath | quote }}
          resources:
            requests:
              cpu: "100m"
              memory: "128Mi"
              ephemeral-storage: {{ $ephemeralRequest | quote }}
            limits:
              ephemeral-storage: {{ $ephemeralLimit | quote }}
      {{- end }}

      containers:

      - name: vllm

        image: {{ $mainImage | quote }}
        imagePullPolicy: {{ .Values.image.pullPolicy | default "IfNotPresent" }}

        args:
          - "--model={{ .Values.model.path }}"
          - "--served-model-name={{ .Values.model.name }}"
          - "--tensor-parallel-size={{ $tensorParallelSize }}"
          - "--gpu-memory-utilization={{ .Values.vllm.gpuMemoryUtilization }}"
          - "--max-num-seqs={{ .Values.vllm.maxNumSeqs }}"
          - "--max-num-batched-tokens={{ .Values.vllm.maxNumBatchedTokens }}"
          - "--enable-prefix-caching"
          - "--shutdown-timeout={{ $libraryValues.shutdownTimeout }}"

        {{- with .Values.securityContext }}
        securityContext:
{{ toYaml . | indent 10 }}
        {{- end }}

        resources:

          requests:
            cpu: {{ .Values.resources.requests.cpu }}
            memory: {{ .Values.resources.requests.memory }}
            ephemeral-storage: {{ $ephemeralRequest | quote }}

          limits:
            cpu: {{ .Values.resources.limits.cpu }}
            memory: {{ .Values.resources.limits.memory }}
            ephemeral-storage: {{ $ephemeralLimit | quote }}
            nvidia.com/gpu: {{ .Values.gpu.count }}

        ports:
          - name: http
            containerPort: 8000

        startupProbe:
{{ toYaml $libraryValues.startupProbe | indent 10 }}

        livenessProbe:
{{ toYaml $libraryValues.livenessProbe | indent 10 }}

        readinessProbe:
{{ toYaml $libraryValues.readinessProbe | indent 10 }}

        {{- if or .Values.storage.download.enabled .Values.volumeMounts }}
        volumeMounts:
          {{- if .Values.storage.download.enabled }}
          - name: model-cache
            mountPath: {{ $mountPath | quote }}
          {{- end }}
          {{- with .Values.volumeMounts }}
{{ toYaml . | indent 10 }}
          {{- end }}
        {{- end }}

      {{- if or .Values.storage.download.enabled .Values.volumes }}
      volumes:
        {{- if .Values.storage.download.enabled }}
        - name: model-cache
          emptyDir:
            sizeLimit: {{ $emptyDirSizeLimit | quote }}
        {{- end }}
        {{- with .Values.volumes }}
{{ toYaml . | indent 8 }}
        {{- end }}
      {{- end }}

{{- end }}