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
4. The vLLM container is exposed on port `8000` through a ClusterIP Service. The service itself is internal; the optional shared Gateway and HTTPRoutes provide external access.

Each replica downloads its own model copy to ephemeral pod storage. Each model artifact must include an `MD5SUMS` manifest, with one entry per downloaded file in this format:

```text
<base64 GCS md5_hash>  <relative-file-path>
```

The base64 checksum is the `md5_hash` reported by `gcloud storage objects describe`; paths are relative to the configured model prefix. The init container downloads the files, streams each through MD5, and verifies that every downloaded file (except `MD5SUMS`) is listed and matches. Missing, malformed, duplicate, unsafe, extra, or mismatching files stop pod startup. A versioned GCS prefix alone is not immutable: protect published model objects and `MD5SUMS` from overwrite (for example, with bucket retention/object holds and a write-once publishing process). The Kubernetes service account used by the pod needs Workload Identity access to read the model objects (for example, `roles/storage.objectViewer` on the bucket).

## Charts

| Chart | Purpose |
| --- | --- |
| `model-platform/charts/qwen` | Deploys the configured Qwen model. |
| `model-platform/charts/gemma` | Deploys the configured Gemma model. |
| `model-platform/charts/vllm-lib` | Shared Deployment, Service, autoscaling, disruption-budget, NetworkPolicy, HTTPRoute, health-check, and monitoring templates. |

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

## Image pinning and compatibility

Both model charts pin vLLM to `v0.34.0` with the Docker manifest digest `sha256:20fdb089454afbb324efa4110a2c025ff7b27cc1a086e07aa580b18df8ad1ce1`. The model image configuration prefers `digest` over `tag`; set `image.digest` to an amd64 or multi-platform manifest digest that has been verified on the target GPU nodes.

The init container is pinned to the Google Cloud CLI amd64 manifest digest `sha256:6113d783c3b7e62b124257e6f290e1b4ceefa71e39e9fa44b3d2eef2573ed52b`. `storage.initImage.digest` takes precedence over `storage.initImage.tag`.

Before promoting an image pin, verify the target GKE node's NVIDIA driver and container CUDA compatibility with the image's `nvidia-smi`, record the vLLM version reported by the server startup, and run `/v1/models` plus a chat-completion request for each model. A manifest digest pins image content, but a multi-platform digest still resolves platform-specific layers; verify the amd64 platform digest on GKE.

### Tested compatibility record

| Component | Current record | Verification status |
| --- | --- | --- |
| vLLM | `v0.34.0`, manifest digest `sha256:20fdb089454afbb324efa4110a2c025ff7b27cc1a086e07aa580b18df8ad1ce1` | Qwen API serving was previously verified; final amd64 platform digest and full GPU stack evidence must be recorded after the next upgrade |
| Qwen | `qwen2.5-1.5b`, chat completions and `/v1/models` | Previously verified with vLLM `0.34.0` |
| Gemma | `gemma-3-1b` | Not verified against this pinned image in this repository session |
| NVIDIA driver | Target GPU node pool | Pending: record `nvidia-smi` output |
| CUDA runtime | vLLM image contents | Pending: record `nvidia-smi`/container CUDA and PyTorch/CUDA versions |
| Google Cloud CLI init image | amd64 manifest digest `sha256:6113d783c3b7e62b124257e6f290e1b4ceefa71e39e9fa44b3d2eef2573ed52b` | Verified as the current amd64 manifest from GCR; run model-download test |

## Gateway API HTTPRoute

The model charts can optionally create an HTTPRoute when a Gateway API controller and the `HTTPRoute` CRD are installed. Configure the library dependency values in the model chart's values file:

```yaml
vllm-lib:
  httpRoute:
    enabled: true
    parentRefs:
      - name: <gateway-name>
        namespace: <gateway-namespace>
    hostnames:
      - <domain>
    rules:
      - matches:
          - path:
              type: PathPrefix
              value: /model-qwen
        filters:
          - type: URLRewrite
            urlRewrite:
              path:
                type: ReplacePrefixMatch
                replacePrefixMatch: /
```

By default, the route forwards to the release Service on `service.port`. The example removes the `/model-qwen` prefix, so a client can call `/model-qwen/v1/chat/completions` and vLLM receives `/v1/chat/completions`. For an in-cluster gateway proxy, configure its namespace and pod labels under `networkPolicy.ingress`. For GKE-managed Gateway traffic, allow the relevant load-balancer source ranges with `networkPolicy.allowedCIDRs`.

For the GKE global external Gateway example, apply [`model-platform/common/gateway.yaml`](./model-platform/common/gateway.yaml). The Gateway provisions one public HTTP load balancer shared by the Qwen and Gemma routes; point both hostname A records to its assigned address. HTTP is unencrypted, and the sample does not configure API authentication. Before production use, add HTTPS with a valid TLS certificate and protect the API.

Both model charts create a GKE `HealthCheckPolicy` that probes `/health`, because vLLM does not return a successful health-check response at `/`. This policy requires the GKE `HealthCheckPolicy` CRD.

### Network policies

The model NetworkPolicies allow ingress to port `8000` from pods matching both `networkPolicy.ingress.namespaceSelector` and `networkPolicy.ingress.podSelector`, plus the configured `networkPolicy.allowedCIDRs` (used for GKE load-balancer health checks). The default client peer is namespace `application` with label `app.kubernetes.io/name: inference-client`. The Helm test pod is not granted a special ingress exception.

Egress is limited to cluster DNS (UDP/TCP 53), the GKE Workload Identity metadata server (`169.254.169.252:988`), and HTTPS (TCP 443) when model downloads are enabled. Core Kubernetes NetworkPolicy cannot filter by hostname, so the HTTPS rule uses `0.0.0.0/0`; this permits HTTPS to other destinations too. For destination-level GCS restrictions, use an FQDN-aware CNI policy or controlled egress gateway. No additional vLLM runtime egress is opened by default.

Acceptance test from an authorized client pod:

```sh
kubectl create namespace application --dry-run=client -o yaml | kubectl apply -f -
kubectl run inference-client-test --namespace application \
  --image=curlimages/curl:8.12.1 \
  --labels=app.kubernetes.io/name=inference-client \
  --restart=Never --command -- sleep 3600
kubectl exec --namespace application inference-client-test -- \
  curl --fail http://qwen.qwen.svc.cluster.local:8000/v1/models

kubectl run unapproved-client-test --namespace application \
  --image=curlimages/curl:8.12.1 \
  --labels=app.kubernetes.io/name=unapproved-client \
  --restart=Never --command -- sleep 3600
kubectl exec --namespace application unapproved-client-test -- \
  curl --connect-timeout 5 --max-time 10 \
  http://qwen.qwen.svc.cluster.local:8000/v1/models

kubectl delete pod inference-client-test unapproved-client-test --namespace application
```

The approved client request must succeed; the unapproved pod request must time out or otherwise fail to connect. Run the same pair of checks against `gemma.gemma.svc.cluster.local:8000` for Gemma. Clean up the temporary pods after testing. The Helm inference test uses the same approved namespace and pod selector as a real client; it does not bypass the ingress policy.

The shared Deployment uses `/health` startup and liveness probes, `/health_generate?timeout_s=20` readiness, a 60-second termination grace period, and vLLM's 45-second shutdown timeout. `gpu.count` must equal `vllm.tensorParallelSize`; rendering fails on mismatch until pipeline/data parallelism is modeled explicitly. Multi-GPU workloads still need deliberate shared-memory, topology, NCCL, and placement configuration.

Both `resources.requests.ephemeral-storage` and `resources.limits.ephemeral-storage`, plus `storage.emptyDir.sizeLimit`, are required. Set them from the complete artifact size, download/checksum temporary overhead, logs and writable-layer needs, and available node ephemeral capacity. The Qwen artifact currently totals 2.89 GiB, but that alone is not a sufficient production sizing measurement. Gemma sizing must be measured separately.

## Optional resources

- `networkPolicy.enabled` controls pod traffic policy. A NetworkPolicy restricts network traffic; it does not route external requests to the service.
- `keda.enabled` defaults to `false`. To enable KEDA, configure `keda.prometheus.server` and a numeric `keda.prometheus.threshold`.
- `serviceMonitor.enabled` defaults to `false`. Enable it only after the Prometheus Operator `ServiceMonitor` CRD is installed, and set `serviceMonitor.labels` to labels matched by that operator's ServiceMonitor selector.

Run `helm test <release> --namespace <namespace>` after deployment to check that `/v1/models` lists the configured `model.name` and that a chat-completions request succeeds. With the provided NetworkPolicy selectors, the smoke-test pod runs in the approved `application` namespace using the configured approved-client pod labels; ensure that namespace exists and that the labels match `networkPolicy.ingress`.

This repository contains Helm charts, not Terraform configuration for creating the GKE cluster, Workload Identity bindings, or GCS buckets.

## Install

Build the local library dependency, then install either model chart:

```sh
helm dependency build model-platform/charts/qwen
helm upgrade --install qwen model-platform/charts/qwen \
  --namespace qwen --create-namespace
```

For Gemma, install it in the `gemma` namespace:

```sh
helm dependency build model-platform/charts/gemma
helm upgrade --install gemma model-platform/charts/gemma \
  --namespace gemma --create-namespace
```

Provide an environment-specific values file with `-f <values-file>` when needed.

To access a deployed model from a workstation, port-forward the service:

```sh
kubectl --namespace qwen port-forward service/qwen 8000:8000
```

Then query the vLLM API from another terminal:

```sh
curl http://127.0.0.1:8000/v1/models
```

![Existing architecture illustration](image.png)
