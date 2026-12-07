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
    gateway["HTTPS ingress + LiteLLM auth"]
    external["External API client"]

    qwen --> lib
    gemma --> lib
    lib --> init
    bucket -->|"read with Workload Identity"| init
    init -->|"copy configured model prefix"| disk
    disk -->|"init must finish before startup"| vllm
    vllm --> service
    gateway --> service
    external --> gateway
```

### What happens when a model pod starts

1. Kubernetes starts the model-download init container before the vLLM container.
2. The init container runs `gcloud storage rsync --recursive` to copy the configured bucket prefix into the pod's shared `/models` volume.
3. If the download succeeds, Kubernetes starts vLLM with `model.path` pointing at the downloaded files.
4. The vLLM container is exposed on port `8000` through a ClusterIP Service. The Service stays internal; LiteLLM is the authenticated API gateway and routes to the model Services.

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

## API gateway and external access

Direct vLLM HTTPRoutes are disabled by default. Keep LiteLLM as the only externally reachable inference API: clients connect to LiteLLM over HTTPS, LiteLLM enforces authentication and request policy, and LiteLLM calls the model charts' internal ClusterIP Services. Do not expose a raw model Service or enable a direct model HTTPRoute in a production values file.

The production ingress design is:

1. Use a GKE Gateway HTTPS listener with a valid certificate managed by the platform (Certificate Manager map or a supported TLS Secret, according to the cluster's Gateway configuration). Do not publish an HTTP listener for inference; if HTTP is retained solely for redirects, it must not forward API requests.
2. Attach only the LiteLLM route to the external Gateway. Terminate TLS at the Gateway, and enforce API-key/OIDC authentication in LiteLLM before forwarding to a backend.
3. Configure LiteLLM rate/concurrency limits and request-body limits. Use Cloud Armor or an equivalent edge policy for network-level abuse controls.
4. Keep each vLLM Service as `ClusterIP`; restrict `networkPolicy.ingress` to the actual LiteLLM namespace and pod labels plus the required load-balancer health-check ranges.
5. Keep `vllm-lib.httpRoute.enabled: false` in base values. Put any environment-specific LiteLLM route configuration in a local/secret-managed overlay, not in the chart defaults.

This repository does not deploy LiteLLM, its credentials, or the production certificate resource. The shared [`model-platform/common/gateway.yaml`](./model-platform/common/gateway.yaml) is a development HTTP example only and must not be used as the production API ingress. Do not enable a direct model route as a substitute for LiteLLM.

To explicitly enable a direct route for a controlled non-production environment, configure the library dependency values:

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

Both model charts create a GKE `HealthCheckPolicy` that probes `/health`, because vLLM does not return a successful health-check response at `/`. This policy requires the GKE `HealthCheckPolicy` CRD.

### Network policies

The model NetworkPolicies allow ingress to port `8000` from pods matching both `networkPolicy.ingress.namespaceSelector` and `networkPolicy.ingress.podSelector`, plus the configured `networkPolicy.allowedCIDRs` (used for GKE load-balancer health checks). Update the ingress selectors to match the LiteLLM workload when using it as the gateway. The default selector is a development client in namespace `application`. The Helm test pod uses the approved selector and does not receive a policy exception.

Model pod egress is limited to cluster DNS (UDP/TCP 53), the GKE Workload Identity metadata server (`169.254.169.252:988`), and the restricted Google APIs VIP (`199.36.153.4/30`) plus Google's direct-connectivity range (`34.126.0.0/18`) on TCP 443 when model downloads are enabled. Configure VPC DNS for `restricted.googleapis.com`, Private Google Access, routes, and VPC firewall egress as described in [Google's Private Google Access documentation](https://cloud.google.com/vpc/docs/configure-private-google-access). These destinations are for Google APIs/GCS; Hugging Face and general internet egress are not allowed by the pod NetworkPolicy. Validate the selected Google API endpoint and GCS access in the target VPC before rollout. The CPU-based artifact publishing job must use the same controlled Google API egress, and should not be granted access from the serving namespace.

The pod templates apply the configured pod/container security contexts, image pull secrets and pull policy, pod annotations/labels, generic volumes, and generic volume mounts. The chart defaults drop Linux capabilities, disallow privilege escalation, and use `RuntimeDefault` seccomp. `runAsNonRoot` and a read-only root filesystem are not forced because the pinned images' runtime UID and writable paths must first be verified.

Single-replica deployments do not create a PDB by default. A PDB can be enabled only when the guaranteed minimum replica count is at least two; for KEDA this is `keda.minReplicas`. Multi-replica scheduling uses required hostname topology spreading so a replica remains Pending rather than silently colocating when no second node is available. The termination grace period must be at least the vLLM shutdown timeout.

## Model artifact publishing and provenance

The serving init container reads a pre-published, versioned GCS prefix using Workload Identity; it does not fetch model files from Hugging Face. Publish artifacts from a separate controlled job, record the upstream model ID/revision, source license, publisher identity, GCS object generations, and SHA-256 values, and protect completed prefixes with separate publisher/reader IAM roles and a bucket retention policy or object holds. Do not overwrite a published version.

The current `MD5SUMS` check detects accidental transfer corruption but is not an authenticity check. Before relying on it as a supply-chain control, add a signed SHA-256 manifest and verify its signature against a separately managed public-key trust root before starting vLLM. Signing key custody, rotation, and public-key delivery must be chosen by the platform owner; no signing key or trust root is embedded in these charts.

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
