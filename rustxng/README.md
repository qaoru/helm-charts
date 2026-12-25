# rustxng

![Version: 0.1.1](https://img.shields.io/badge/Version-0.1.1-informational?style=flat-square)
![Type: application](https://img.shields.io/badge/Type-application-informational?style=flat-square)
![AppVersion: 1.4.1](https://img.shields.io/badge/AppVersion-1.4.1-informational?style=flat-square)

Self-hosted metasearch and web-extraction server in Rust (a SearXNG rewrite) -- web UI, JSON API, optional local Tantivy indexes and MCP, with configurable TOML settings and optional index persistence/crawl CronJob.

Runs the [RustXNG](https://github.com/RustXNG/RustXNG) container as a
Deployment. One process serves the web UI, the SearXNG-compatible `/search`
API, content endpoints (`/scrape`, `/crawl`, `/map`, `/extract`), `/research`
(SSE/NDJSON) and optionally the `/mcp` Streamable HTTP endpoint. Configuration
is a TOML overlay mounted read-only at `/etc/rustxng/settings.toml`; built-in
profiles are `standard` (keyless external providers), `full` (standard +
reviewed BYOK providers) and `clean` (local indexes only, no external search).

## What this chart deploys

- `Deployment` -- the RustXNG HTTP server on port `29483`, running as UID/GID
  `10001` with a read-only root filesystem and `/tmp` as a memory emptyDir.
  Liveness probes `/healthz`; readiness probes `/readyz` (returns `503` when
  no engine or local index can serve searches).
- `Service` (ClusterIP, port `29483`) -- the in-cluster endpoint.
- `Secret` -- chart-managed `settings.toml` when `settings.content` is used
  (or reference an existing Secret with `settings.existingSecret`).
- Optional `Ingress`, `PersistentVolumeClaim`, `CronJob` (local index crawl),
  `NetworkPolicy` / `CiliumNetworkPolicy`, `PodDisruptionBudget`,
  `ServiceMonitor`, `ServiceAccount`, and an optional bundled `valkey`
  subchart for the shared response cache (disabled by default).

## Prerequisites

- Kubernetes >= 1.21
- Helm >= 3.7 (OCI support)
- No database or external dependency is required for the default `standard`
  profile. Local indexes are optional and must be built/populated separately
  (or by the optional `crawl` CronJob). The optional bundled Valkey subchart
  is disabled by default.
- From a source checkout, fetch the chart dependency before rendering/linting:
  `helm dependency build rustxng/` (the published package/OCI artifact already
  includes it).

## Installation

Default `standard` profile, chart-managed minimal settings (suitable for a
quick in-cluster test):

```bash
helm install rustxng oci://ghcr.io/qaoru/helm-charts/rustxng --version 0.1.1
```

For production, create a Secret containing your `settings.toml` (keeps
`server.secret_key`, `mcp.auth_token` and provider API keys out of Helm
values):

```bash
kubectl create secret generic rustxng-settings \
  --from-file=settings.toml="$HOME/rustxng-settings.toml"

helm install rustxng oci://ghcr.io/qaoru/helm-charts/rustxng --version 0.1.1 \
  --set settings.existingSecret=rustxng-settings
```

Or with a local `values.yaml`:

```bash
helm install rustxng oci://ghcr.io/qaoru/helm-charts/rustxng --version 0.1.1 -f values.yaml
```

## Configuration

### Settings Secret

`settings.content` is rendered into a chart-managed Secret and mounted at
`/etc/rustxng/settings.toml`. Prefer `settings.existingSecret` in production;
the chart never rewrites your TOML, so only list values that differ from the
built-in defaults/profile.

Before exposing an instance publicly, set all of the following (upstream
checklist):

- `server.base_url` -- the public URL, e.g. `https://search.example.org/`.
- `server.secret_key` -- a long random value (empty generates a new key on
  every start and in every replica). With chart-managed `settings.content`,
  the chart can generate and persist this key automatically (see below).
- `server.limiter` -- enable rate limiting; behind an ingress set
  `[server.limiter] trusted_proxies` to the ingress pod/network CIDR, because
  the proxy peer is not loopback in Kubernetes:

  ```toml
  [server]
  base_url = "https://search.example.org/"
  secret_key = "<openssl rand -hex 32>"

  [server.limiter]
  enabled = true
  trusted_proxies = ["10.244.0.0/16"]

  [server.limiter.botdetection.ip_lists]
  pass_ip = ["203.0.113.10/32"] # your API/MCP clients
  ```

- If `[mcp] http = true`, set `mcp.auth_token` and list the public host name
  in `mcp.allowed_hosts`. MCP HTTP is off by default.

### Generated server secret key

When `settings.existingSecret` is **not** set and chart-managed
`settings.content` has no non-empty `server.secret_key`, the chart
automatically generates one:

- checks the TOML for a non-empty `server.secret_key` (`[server] secret_key` or
  top-level `server.secret_key`);
- if missing or empty, generates a 64-character random key into a
  chart-managed Secret (`<release>-secret-key`, key `secret_key`);
- injects it into the container as `SEARXNG_SECRET`, which RustXNG applies
  over the TOML value;
- preserves the generated key across Helm upgrades using `lookup`, so all
  replicas share the same key and restarts keep signatures stable.

Generation is skipped when `settings.existingSecret` is set, when a non-empty
`server.secret_key` is already present in `settings.content`, or when
`SEARXNG_SECRET` is supplied via `env`/`extraEnv`. To manage the key yourself,
put it in `settings.content` or use `settings.existingSecret`.

> **GitOps / `helm template` note:** `lookup` is unavailable when rendering
offline (or in some GitOps controllers), so each render generates a new random
key. In that setup, put a fixed `server.secret_key` in `settings.content` or
use `settings.existingSecret`. To rotate a generated key, delete the
`<release>-secret-key` Secret and run `helm upgrade`, then restart the pods
(the env var is read at container start).

### Profiles

| Profile | Sources | External search |
| --- | --- | --- |
| `standard` (default) | Keyless providers, documentation catalog, identifier resolver, optional local indexes | Yes |
| `full` | Standard + reviewed optional BYOK providers (skipped if no API key) | Yes |
| `clean` | Local crawl index + Wikipedia dump index only | No (explicit page fetches still go outbound) |

`clean` requires a populated local index; without one `/readyz` returns
`503`.

### Ingress and reverse proxy

Ingress is disabled by default. When enabled, the proxy must forward `Host`
and `X-Real-IP` / `X-Forwarded-For` / `X-Forwarded-Proto`, and must not buffer
`/research` SSE responses. For ingress-nginx:

```yaml
ingress:
  enabled: true
  className: nginx
  annotations:
    nginx.ingress.kubernetes.io/proxy-buffering: "off"
    nginx.ingress.kubernetes.io/proxy-read-timeout: "600"
    nginx.ingress.kubernetes.io/proxy-send-timeout: "600"
  hosts:
    - host: search.example.org
      paths:
        - path: /
          pathType: Prefix
```

Remember to set `server.base_url` to the same public URL in `settings.toml`.

### Persistence and local indexes

`persistence.enabled` is false by default (standard/full profiles work
without a local index). When enabled, the chart creates a PVC (or uses
`persistence.existingClaim`) mounted at `/var/lib/rustxng`. Set the index
paths in `settings.toml`:

```toml
[search]
local_index_path = "/var/lib/rustxng/index-docs"
wikipedia_index_path = "/var/lib/rustxng/index-wikipedia"
```

To populate the crawl index, either run `rustxng-index crawl` in a one-off
Job/pod using the same image and PVC, or enable the optional CronJob:

```yaml
crawl:
  enabled: true
  schedule: "*/15 * * * *"
  plan: |
    [[site]]
    name = "rust-book"
    seeds = ["https://doc.rust-lang.org/book/"]
    interval = "24h"
    sitemaps = true
    max_pages = 5000
```

The CronJob runs `rustxng-index crawl --plan ... --due`; schedule it more
often than the shortest interval in the plan. The server reads the index; the
crawler writes it under a single-writer lock. If the server and CronJob can
run on different nodes, use `persistence.accessMode: ReadWriteMany` (the
default `ReadWriteOnce` only allows one node to mount the volume).

### Shared cache with bundled Valkey

The chart includes the official
[`valkey`](https://github.com/valkey-io/valkey-helm) subchart as an optional
dependency (`valkey.enabled: false` by default). RustXNG does not require it:
its default cache backend is in-process memory. Enable it when you want a
shared Valkey cache (especially with multiple replicas).

```yaml
valkey:
  enabled: true
  # Optional: pin the Service name used in the settings URL.
  # fullnameOverride: rustxng-cache
  # Production hardening (subchart defaults: standalone, no auth, ephemeral):
  auth:
    enabled: true
    aclUsers:
      default:
        permissions: "~* &* +@all"
        password: "change-me" # prefer auth.usersExistingSecret in production
  # Cache data is ephemeral by default; enable persistence if you want it to
  # survive restarts (the response cache TTL is only 300s by default).
  persistence:
    enabled: true
    size: 2Gi
```

Then point RustXNG at the Valkey Service in `settings.toml`:

```toml
[cache]
backend = "valkey"
# Service name is normally <release>-valkey (set valkey.fullnameOverride to pin it).
url = "redis://<release>-valkey:6379/0"
# With auth enabled: url = "redis://default:<password>@<release>-valkey:6379/0"
# ttl = 300
# max_bytes = 33554432
```

The subchart defaults to standalone Valkey (one pod, `valkey` Service on
`6379`), no auth, and no persistence. Its values are passed through the
`valkey:` block (all keys other than `enabled`). For a shared cache,
standalone or replicated mode with the primary `valkey` Service fits
RustXNG's single-URL cache configuration; Sentinel needs client-side Sentinel
support rather than a single URL. Verify the Service name with:

```bash
kubectl get svc -l app.kubernetes.io/name=valkey,app.kubernetes.io/instance=<release>
```

If `networkPolicy.enabled` is true, the chart automatically adds egress from
RustXNG to the bundled Valkey pods on the Valkey service port. If you use an
external Valkey/Redis instead, add its endpoint to `networkPolicy.egress`
(the default public-internet egress rule excludes private ranges).

### Multiple replicas

`replicaCount > 1` works behind the single Service/Ingress (round-robin) for
normal web UI and HTTP API traffic. Account for RustXNG's process-local state:

- **MCP HTTP:** blocked by the chart when `replicaCount > 1`. The chart
  detects `[mcp] http = true` (or `mcp.http = true`) in inline
  `settings.content`; when using `settings.existingSecret`, set Helm value
  `mcp.http: true` as well so the guard can see it. MCP sessionful sessions
  and the stateless seen-URL ring are per pod, so a ClusterIP Service that
  round-robins requests between pods breaks follow-up `read_page` /
  `scrape_page` calls. A single Ingress cannot reliably pin only `/mcp`
  without affecting the rest of the Ingress (cookie affinity depends on the
  MCP client persisting cookies; ClientIP affinity lumps clients behind NAT).
  If MCP is needed at scale, run it on a separate single-replica deployment /
  Service, or keep one replica.
- **Cache:** configure shared Valkey/Redis (`[cache] backend = "valkey"` and
  `url = "redis://..."`); otherwise each pod has its own memory cache. You can
  enable the bundled subchart with `valkey.enabled: true` or point at an
  existing Valkey/Redis instance.
- **Rate limiter, engine state and metrics:** per pod. Effective limits
  multiply by replica count; set `[server.limiter] trusted_proxies` to the
  ingress controller network and add API/MCP clients to `pass_ip` as needed.
  Enforce exact global limits at the ingress if required, and aggregate
  metrics in Prometheus (the optional `ServiceMonitor` scrapes all pods).
- **Settings:** use one stable `server.secret_key` shared by every replica
  (an empty value generates a different key on each pod start). The generated
  key feature creates one shared Secret for all replicas; for GitOps prefer
  `settings.existingSecret` or a pinned key in `settings.content`.
- **Local index / persistence:** either keep `persistence.enabled = false`
  (standard/full external engines) or provide a shared `ReadWriteMany` volume
  (`persistence.accessMode: ReadWriteMany`, chart-managed or
  `existingClaim`). `ReadWriteOnce` / `ReadWriteOncePod` cannot be shared
  across nodes, so the chart rejects `replicaCount > 1` with non-RWX
  persistence. Ensure the shared filesystem suits concurrent read-only
  Tantivy index opens and that crawl CronJob writes become visible to all
  pods.
- **Availability:** enable `podDisruptionBudget` (e.g. `maxUnavailable: 1`)
  and spread pods with `topologySpreadConstraints` or affinity.

Example values for a stateless, external-engine deployment:

```yaml
replicaCount: 3
persistence:
  enabled: false
podDisruptionBudget:
  enabled: true
  maxUnavailable: 1
topologySpreadConstraints:
  - maxSkew: 1
    topologyKey: kubernetes.io/hostname
    whenUnsatisfiable: ScheduleAnyway
    labelSelector:
      matchLabels:
        app.kubernetes.io/name: rustxng
```

Matching settings overlay:

```toml
[server]
secret_key = "<same stable key in every pod>"

[server.limiter]
enabled = true
trusted_proxies = ["10.244.0.0/16"]

[cache]
backend = "valkey"
url = "redis://valkey.cache.svc:6379/0"

[mcp]
http = false
```

Without persistence the Deployment uses `RollingUpdate` (`maxSurge: 1`,
`maxUnavailable: 0`). With a single-replica non-RWX index volume it defaults
to `Recreate`, so old and new pods never mount that volume concurrently.

### Network policy

Disabled by default (RustXNG needs public internet egress). Supported flavors:

- `kubernetes`: standard `NetworkPolicy` -- default allows ingress to `29483`
  from the `ingress-nginx` namespace, DNS to kube-dns, and public `80/443`
  excluding private ranges when `networkPolicy.allowInternetEgress` is true.
- `cilium`: `CiliumNetworkPolicy` equivalent.

Adjust `networkPolicy.ingress` / `cilium.ingress` to match your ingress
controller namespace/labels. Keep egress to public HTTP/HTTPS for external
engines and page fetches; even `clean` profile still needs egress for explicit
`/scrape` and page reads.

### Monitoring

The server exposes OpenMetrics at `/metrics` on the HTTP port (disable with
`[general] enable_metrics = false`). Add Prometheus scrape annotations with
`podAnnotations`, or enable the optional Prometheus Operator `ServiceMonitor`
(`serviceMonitor.enabled: true`). Useful metrics include `searxng_ready`,
`searxng_engines_circuit_state`, `searxng_engines_suspended_seconds`,
`searxng_search_duration_seconds_*` and
`searxng_http_responses_total{status="5xx"}`.

## Security posture

- Runs as UID/GID `10001` (matching the upstream `searxng` user), non-root,
  all capabilities dropped, `allowPrivilegeEscalation: false`, seccomp
  `RuntimeDefault`, read-only root filesystem and `/tmp` as a memory emptyDir.
- Settings are mounted read-only from a Secret; no service account token is
  automounted by default.
- Outbound fetches use RustXNG's built-in SSRF validation (public-address
  resolution, redirect re-validation, robots.txt); do not disable it.
- Upstream RustXNG is AGPL-3.0-or-later; provider terms apply to external
  search sources. See the upstream repository and license.

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| affinity | object | `{}` | Affinity for the pod |
| containerSecurityContext | object | `{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]},"readOnlyRootFilesystem":true}` | Security context for the server/crawler containers |
| crawl | object | `{"backoffLimit":1,"concurrencyPolicy":"Forbid","contact":"","enabled":false,"existingConfigMap":"","existingConfigMapKey":"crawl-plan.toml","extraArgs":[],"failedJobsHistoryLimit":1,"out":"/var/lib/rustxng/index-docs","plan":"","resources":{},"schedule":"*/15 * * * *","successfulJobsHistoryLimit":3,"suspend":false}` | Optional CronJob that maintains a local index with `rustxng-index crawl` against the same index volume as the server. Requires `persistence.enabled`. It runs with `--due`, so schedule the CronJob more often than the shortest interval in your plan (e.g. every 15 minutes for a 24h plan interval). |
| env | object | `{}` | Environment variables for the server container (name -> value map) |
| extraArgs | list | `[]` | Additional arguments appended to the `rustxng` server command |
| extraEnv | list | `[]` | Additional environment variables as a full Kubernetes EnvVar list (supports valueFrom/secretKeyRef for provider API keys) |
| extraEnvFrom | list | `[]` | Additional envFrom sources |
| extraVolumeMounts | list | `[]` | Extra volume mounts for the server container |
| extraVolumes | list | `[]` | Extra volumes for the pod |
| fullnameOverride | string | `""` | Fully override the resource name prefix |
| image | object | `{"digest":"","pullPolicy":"IfNotPresent","repository":"ghcr.io/rustxng/rustxng","tag":null}` | Container image. `tag` defaults to the chart `appVersion` (pinned to an upstream release tag, kept up to date by Renovate). Set `digest` to pin a byte-exact image (repository@sha256:...); when set it wins over `tag`. |
| ingress | object | `{"annotations":{},"className":"","enabled":false,"hosts":[{"host":"rustxng.example.com","paths":[{"path":"/","pathType":"Prefix"}]}],"tls":[]}` | Ingress configuration. The reverse proxy must forward Host and X-Forwarded-* headers and must flush/disable buffering for /research SSE streams (see README.md for ingress-nginx/Caddy examples). |
| logLevel | string | `"info"` | Log verbosity via `RUST_LOG` (e.g. `info`, `debug`, `rustxng=debug`) |
| mcp | object | `{"http":false}` | MCP HTTP state used for validation. The chart does not modify settings.toml: keep this in sync with `[mcp] http` in your settings. Inline `settings.content` is scanned automatically; set this when using `settings.existingSecret` so the chart can block `replicaCount > 1` with MCP HTTP enabled. |
| nameOverride | string | `""` | Override the chart name (used in resource names) |
| networkPolicy | object | `{"allowInternetEgress":true,"cilium":{"egress":[],"ingress":[]},"egress":[],"enabled":false,"flavor":"kubernetes","ingress":[{"from":[{"namespaceSelector":{"matchLabels":{"kubernetes.io/metadata.name":"ingress-nginx"}}}],"ports":[{"port":29483,"protocol":"TCP"}]}]}` | Network policy configuration. Disabled by default (RustXNG needs public internet egress for external engines and page fetches; enabling this policy with an ingress/egress setup that does not match your cluster can break it). |
| nodeSelector | object | `{}` | Node selector for the pod |
| persistence | object | `{"accessMode":"ReadWriteOnce","annotations":{},"enabled":false,"existingClaim":"","mountPath":"/var/lib/rustxng","size":"10Gi","storageClass":""}` | Persistent storage for local Tantivy indexes (/var/lib/rustxng). Disabled by default: the standard/full profiles work with external engines and no local index. Enable for local-index/clean deployments. The server reads the index; the optional crawl CronJob writes it. With `replicaCount > 1`, enable this only with `accessMode: ReadWriteMany` (or an existing shared claim). |
| podAnnotations | object | `{}` | Additional pod annotations (the settings checksum is added automatically when using inline settings.content) |
| podDisruptionBudget | object | `{"enabled":false,"maxUnavailable":1,"minAvailable":""}` | PodDisruptionBudget configuration |
| podLabels | object | `{}` | Additional pod labels (cannot override the selector labels) |
| podSecurityContext | object | `{"fsGroup":10001,"fsGroupChangePolicy":"OnRootMismatch","runAsGroup":10001,"runAsNonRoot":true,"runAsUser":10001,"seccompProfile":{"type":"RuntimeDefault"}}` | Pod-level security context. UID/GID 10001 matches the `searxng` user in the upstream image; fsGroup makes the index volume writable by the pod. |
| priorityClassName | string | `""` | PriorityClassName for the pod (must reference an existing PriorityClass) |
| probes | object | `{"liveness":{"enabled":true,"failureThreshold":3,"initialDelaySeconds":10,"periodSeconds":30,"timeoutSeconds":5},"readiness":{"enabled":true,"failureThreshold":3,"initialDelaySeconds":5,"periodSeconds":10,"timeoutSeconds":5}}` | Liveness (/healthz) and readiness (/readyz) probe configuration. Readiness returns 503 when no engine or local index can serve searches. |
| profile | string | `"standard"` | Built-in RustXNG profile (`standard`, `full` or `clean`), passed as `--profile`. `clean` makes no external search requests and requires a populated local index (enable persistence and populate it) to become ready. |
| replicaCount | int | `1` | Number of replicas. Multiple replicas work behind the single Service/ Ingress for the web UI and HTTP API, but process-local state must be accounted for: keep `mcp.http = false` when scaled (or use sticky/separate MCP routing), use a shared Valkey/Redis cache if you need shared caching, set one stable `server.secret_key`, and use either no local index or a ReadWriteMany shared index volume. See README.md "Multiple replicas". |
| resources | object | `{"limits":{"cpu":"2","memory":"512Mi"},"requests":{"cpu":"250m","memory":"128Mi"}}` | Resource requests and limits (upstream defaults: 250m/128Mi requests, 2 CPU/512Mi limits). |
| revisionHistoryLimit | int | `3` | Number of revisions to keep in history |
| service | object | `{"annotations":{},"port":29483,"type":"ClusterIP"}` | Service configuration |
| serviceAccount | object | `{"annotations":{},"automount":false,"create":true,"name":""}` | Service account configuration |
| serviceMonitor | object | `{"annotations":{},"enabled":false,"interval":"30s","labels":{},"metricRelabelings":[],"namespace":"","relabelings":[],"scrapeTimeout":""}` | Prometheus Operator ServiceMonitor configuration (optional). The chart always exposes /metrics on the HTTP port; enable this when the CRD is installed and you want Prometheus to scrape it through a ServiceMonitor. |
| settings | object | `{"content":"[general]\ninstance_name = \"RustXNG\"\nenable_metrics = true\n\n[server]\nbind_address = \"0.0.0.0\"\nport = 29483\nbase_url = \"http://localhost:29483/\"\nsecret_key = \"\"\nlimiter = false\n\n[search]\nlocal_index_path = \"/var/lib/rustxng/index-docs\"\nwikipedia_index_path = \"/var/lib/rustxng/index-wikipedia\"\n\n[mcp]\nhttp = false\nallowed_hosts = []\n","existingSecret":"","existingSecretKey":"settings.toml"}` | Server settings (TOML overlay mounted read-only at /etc/rustxng/settings.toml). Only values that differ from the built-in defaults/profiles need to be listed. When `existingSecret` is empty and the content has no non-empty `server.secret_key`, the chart generates a stable key into a Secret injected as SEARXNG_SECRET. |
| strategy | object | `{}` | Deployment strategy object, e.g. `{type: RollingUpdate}`. When empty the chart uses `Recreate` when persistence is enabled with a non-ReadWriteMany access mode (an RWO volume must not be mounted by two pods), and RollingUpdate (maxSurge 1, maxUnavailable 0) otherwise. |
| terminationGracePeriodSeconds | int | `20` | Pod termination grace period. Upstream recommends 20s so in-flight requests can drain after SIGTERM (server.shutdown_grace defaults to 10). |
| tolerations | list | `[]` | Tolerations for the pod |
| topologySpreadConstraints | list | `[]` | Topology spread constraints for the pod |
| valkey | object | `{"enabled":false}` | Optional bundled Valkey subchart (`valkey` chart, for the shared response cache). Disabled by default. When enabled, configure `[cache]` in settings.toml (backend = "valkey" and the service URL, normally redis://<release>-valkey:6379/0) -- see README.md "Shared cache with bundled Valkey". All keys below `valkey:` (other than `enabled`) are passed to the Valkey subchart; its defaults are standalone (no replication), no auth and ephemeral storage. Enable auth (and optionally persistence) for production. |
