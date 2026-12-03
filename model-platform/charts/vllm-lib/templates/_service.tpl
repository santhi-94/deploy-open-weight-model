{{- define "vllm.service" }}

apiVersion: v1
kind: Service

metadata:
  name: {{ .Release.Name }}

spec:
  type: ClusterIP

  selector:
    app: {{ .Release.Name }}

  ports:
    - name: http
      port: {{ .Values.service.port | default 8000 }}
      targetPort: http
      protocol: TCP

{{- end }}