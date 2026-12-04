# Deploy open-weight models

This repository contains Helm charts for serving open-weight models with vLLM on Kubernetes. The Qwen and Gemma charts share deployment templates from the `vllm-lib` library chart.

## Architecture

```mermaid
flowchart LR
    qwen["Qwen Helm chart"]
    gemma["Gemma Helm chart"]
    lib["vllm-lib shared templates"]
    bucket[("Google Cloud Storage bucket")]
    init["Model download init container"]
    disk[("Pod-local emptyDir<br/>mounted at /models")]
    vllm["vLLM container"]
    service["ClusterIP Service<br/>port 8000"]
    client["In-cluster client"]

    qwen --> lib
    gemma --> lib
    lib --> init
    bucket -->|"read with Workload Identity"| init
    init -->|"copy configured model prefix"| disk
    disk -->|"init must finish before startup"| vllm
    vllm --> service
    client --> service
```

### What happens when a model pod starts

1. Kubernetes starts the model-download init container before the vLLM container.
2. The init container runs `gcloud storage rsync --recursive` to copy the configured bucket prefix into the pod's shared `/models` volume.
3. If the download succeeds, Kubernetes starts vLLM with `model.path` pointing at the downloaded files.
4. The vLLM container is exposed on port `8000` through a ClusterIP Service. The service is internal to the cluster; it does not create an Ingress or external endpoint.

Each replica downloads its own model copy to ephemeral pod storage. Ensure the node has enough ephemeral disk space. The Kubernetes service account used by the pod needs Workload Identity access to read the model objects (for example, `roles/storage.objectViewer` on the bucket).

## Charts

| Chart | Purpose |
| --- | --- |
| `model-platform/charts/qwen` | Deploys the configured Qwen model. |
| `model-platform/charts/gemma` | Deploys the configured Gemma model. |
| `model-platform/charts/vllm-lib` | Shared Deployment, Service, autoscaling, disruption-budget, NetworkPolicy, and monitoring templates. |

Qwen and Gemma chart settings are in each chart's `values.yaml`. In particular:

| Setting | Meaning |
| --- | --- |
| `model.name` | Name vLLM advertises to API clients. |
| `model.path` | Local filesystem path vLLM loads after initialization; defaults to `/models`. |
| `storage.bucket` | GCS bucket containing the model. |
| `storage.modelPath` | Prefix within the bucket copied into `model.path`. |
| `storage.download.enabled` | Runs the init-container download; defaults to `true`. If set to `false`, the model must already be available at `model.path` by another mechanism. |
| `storage.initImage` | Google Cloud CLI image used by the init container. |

The download requires Google Cloud credentials through Workload Identity. No service-account key is stored in the chart.

## Optional resources

- `networkPolicy.enabled` controls pod traffic policy. A NetworkPolicy restricts network traffic; it does not route external requests to the service.
- `keda.enabled` defaults to `false`. To enable KEDA, configure `keda.prometheus.server` and a numeric `keda.prometheus.threshold`.
- `serviceMonitor.enabled` defaults to `false`. Enable it only after the Prometheus Operator `ServiceMonitor` CRD is installed.

This repository contains Helm charts, not Terraform configuration for creating the GKE cluster, Workload Identity bindings, or GCS buckets.

## Install

Build the local library dependency, then install either model chart:

```sh
helm dependency build model-platform/charts/qwen
helm upgrade --install qwen model-platform/charts/qwen \
  --namespace model-platform --create-namespace
```

For Gemma, use `model-platform/charts/gemma` as the chart path and a release name such as `gemma`. Provide an environment-specific values file with `-f <values-file>` when needed.

To access a deployed model from a workstation, port-forward the service:

```sh
kubectl --namespace model-platform port-forward service/qwen 8000:8000
```

Then query the vLLM API from another terminal:

```sh
curl http://127.0.0.1:8000/v1/models
```

![Existing architecture illustration](image.png)
