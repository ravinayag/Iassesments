# Target Architecture — AKS Store Demo on AKS

Consolidated design for the Rancher→AKS migration of the aks-store-demo stack (Wave 2). Per-module detail lives in the module docs; this is the single architecture reference and design-rationale summary for the multi-service workload.

**Fixture:** `aksmigrationlab.com`, ACR `aksmigrationlab.azurecr.io` (see README §2). Wave 2 is sequenced after Wave 1 (petclinic) hypercare exit criteria are met.

> **Companion documents:** `docs/service-comm-map-store-demo.md` (14-edge service dependency map, AMQP flow detail, NetworkPolicy per edge), `runbooks/aks_store_demo_cutover_runbook.md` (cutover steps, rollback procedure, hypercare additions).

---

## 1. Flow architecture diagram

![AKS Store Demo flow diagram](./arch-diag-store-demo.svg)

Key flows shown:
- Internet → NGINX Ingress → `store-front` (public) / `store-admin` (VPN-restricted)
- `order-service` → AMQP ENQUEUE → Azure Service Bus → AMQP DEQUEUE ← `makeline-service`
- `makeline-service` → WRITE → Cosmos DB (after AMQP ACK)
- `product-service` → GET/SET → Azure Cache for Redis (TLS :6380)
- `ai-service` → HTTPS → Azure OpenAI (prod only, FQDN egress)
- All managed-service traffic routed through private endpoints in `snet-store-demo-pe`

---

## 2. Layered design summary

| Layer | Choice | Notes |
|---|---|---|
| Container | Multi-stage builds · language-specific hardened bases | Go → distroless/static:nonroot; Rust → musl static + distroless; Node/nginx → nginx-unprivileged (UID 101); Python → venv + appuser |
| Packaging | **Helm** chart (upstream 1.5.0 patched → 1.5.1), 2 AKS overlays | 5 surgical patches per template: securityContext, tolerations, nodeSelector, serviceAccountName; sub-charts disabled via `useRabbitMQ: false`, `useMongoDB: false` |
| Pod security | PSA `restricted` · readOnlyRootFS · drop ALL caps · seccomp RuntimeDefault | Applied via `values-nonprod-aks.yaml` and `values-prod-aks.yaml` |
| Identity / secrets | **Per-service workload identity** (one UAMI per service) + Key Vault + Secret Store CSI | order-service: SB Sender; makeline-service: SB Receiver + Cosmos DB; ai-service: Azure OpenAI; `automountServiceAccountToken: false` |
| Ingress | **NGINX** (app routing add-on), cert-manager DNS-01 TLS | `store.aksmigrationlab.com` (public); `store-admin.aksmigrationlab.com` (IP-restricted to VPN range) |
| Messaging | **Azure Service Bus** Standard (replaces in-cluster RabbitMQ) | AMQP 1.0; `max_delivery_count: 5`; dead-letter enabled; `local_auth_enabled: false` |
| Document store | **Cosmos DB (MongoDB API)**, serverless | Wire-protocol compatible; private endpoint; `public_network_access_enabled: false` |
| Cache | **Azure Cache for Redis** Standard (prod) | TLS-only port 6380; private endpoint; key in Key Vault |
| AI | **Azure OpenAI** (prod only) | ai-service; workload identity auth; guarded by `aiService.create: true` in prod values |
| Network (in/out) | Default-deny + **CiliumNetworkPolicy** FQDN egress | 5 additive policies: dns, intra-namespace, ingress-controller, FQDN-egress |
| Egress (cluster) | `userDefinedRouting` → **Azure Firewall** FQDN allowlist | Second independent enforcement layer for SB/Cosmos FQDN rules |
| Node isolation | `storeapp` node pool, taint `storeapp=true:NoSchedule` | Separate pool from petclinic (`user` pool); toleration in values overlay |
| Runtime security | **Tetragon** eBPF detection + enforcement | Observe-first; TracingPolicies in `kubernetes/aks-store-demo/tetragon/` |
| Cluster | AKS · **Azure CNI powered by Cilium** (overlay) · system + user + storeapp pools | Private API server; pod CIDR 10.244.0.0/16 |
| CI/CD | **GitHub Actions** OIDC · 6-service matrix build → Trivy → ACR → Helm atomic | `cicd/cd-store-demo.yml`; smoke-test reusable workflow |
| Observability | Azure Monitor + Managed Prometheus/Grafana + Hubble + Tetragon | Wave 2 additions: dead-letter alert, Cosmos RU panel, Redis cache-hit ratio |

---

## 3. Key design decisions and rationale

**Per-service workload identity (ADR-15).** aks-store-demo has three services needing distinct Azure RBAC permissions: order-service (Service Bus Sender), makeline-service (Service Bus Receiver + Cosmos DB Contributor), ai-service (Cognitive Services User on Azure OpenAI). A single shared UAMI would grant all three permissions to every service — a compromised order-service pod could then dequeue or call OpenAI. One UAMI per service, with separate federated credentials and role assignments in `identity.tf`, gives true least-privilege matching the PSA `restricted` posture applied at the pod level.

**RabbitMQ → Azure Service Bus (ADR-13).** AMQP 1.0 is wire-compatible with the upstream SDKs; only the connection string changes. The managed service delivers `dead_lettering_on_message_expiration`, `max_delivery_count: 5`, and `lock_duration` — reliability guarantees that require significant manual configuration in self-managed RabbitMQ. `local_auth_enabled: false` enforces workload identity only; no AMQP username/password ever exists. Port changes from 5672 → 5671 (TLS), reflected in the CiliumNetworkPolicy egress rule.

**MongoDB → Cosmos DB MongoDB API (ADR-14).** The MongoDB wire protocol is preserved — `makeline-service` uses the same driver with only a connection string change. Serverless tier avoids pre-provisioned RU cost for a variable order workload; the private endpoint (`subresource_names = ["MongoDB"]`) keeps the connection on the VNet. Consequence: a `mongodump`/`mongorestore` data migration is required before cutover, with document count verification as a hard gate.

**Distroless and musl static binaries (ADR-16).** Four languages, four different hardening paths:
- **Go** (`makeline-service`): `CGO_ENABLED=0 GOOS=linux -trimpath -ldflags="-s -w"` produces a static binary. Runner: `gcr.io/distroless/static-debian12:nonroot` (no shell, no package manager, UID 65532).
- **Rust** (`product-service`): upstream used `debian:bookworm-slim` with `apt-get wget libssl` for dynamic linking. We switch to `x86_64-unknown-linux-musl` target → fully static binary → runner is distroless/static (no apt-get layer needed).
- **Node/nginx** (`store-front`, `store-admin`): upstream `nginx:stable-alpine` binds port 80 as root. We switch to `nginxinc/nginx-unprivileged:1.27-alpine` (UID 101, pre-configured for non-privileged port 8080).
- **Python** (`ai-service`): venv in build stage, copied to slim runtime image; `appuser` (UID 1000) via `adduser -S`.

**Upstream chart patched, not replaced.** Maintaining a fork of the upstream chart would require tracking upstream releases manually. Instead we bump the version to `1.5.1` and apply 5 well-defined patches per template (all guarded by `{{- with .Values.*}}`). Values overlays control the behaviour; the chart scaffolding stays close to upstream. If upstream releases `1.6.0`, a diff-and-merge is a defined operation rather than a full rebuild.

**Service Bus is PULL-based (AMQP subscriber), not push.** `order-service` enqueues messages; `makeline-service` dequeues them — it polls the queue on its own schedule and ACKs (completes) only after a successful Cosmos DB write. An ABANDON returns the message to the queue for retry; after `max_delivery_count: 5` retries, the message moves to the dead-letter queue and triggers an alert. This architecture means `makeline-service` can be scaled, restarted, or rolled back without losing in-flight orders, as long as they are not yet ACKed.

---

## 4. Network and subnet design

| Subnet | CIDR | Purpose | Sizing rationale |
|---|---|---|---|
| `snet-aks` | 10.20.0.0/24 | Nodes + ILB (system, user, storeapp pools) | Overlay → pods not on node subnet; /24 supports ~240 nodes across all pools |
| `AzureFirewallSubnet` | 10.20.1.0/26 | Azure Firewall | /26 is the Azure minimum (name is literal requirement) |
| `snet-mysql-pe` | 10.20.30.0/28 | MySQL Private Endpoint (Wave 1 — petclinic) | Small; CIDR matches Wave 1 NetworkPolicy `ipBlock` rule |
| `snet-store-demo-pe` | 10.20.40.0/28 | Cosmos DB + Redis Private Endpoints (Wave 2) | /28 fits 2 PEs; used as `toCIDR` in CiliumNetworkPolicy for Redis egress |
| pod overlay | 10.244.0.0/16 | Pod IPs (overlay-managed) | Not on node subnet; pods routable within cluster only |
| services | 10.96.0.0/16 | ClusterIP range | — |

**Private DNS zones:** two zones linked to the VNet:
- `privatelink.documents.azure.com` → Cosmos DB PE IP (makeline-service MongoDB connection)
- `privatelink.redis.cache.windows.net` → Redis PE IP (product-service cache connection)

If either VNet link is missing, the FQDN resolves to the public IP, which is either blocked by the firewall or rejected by the service (`public_network_access_enabled: false`). Both DNS zones are provisioned in `cosmosdb.tf` and `redis.tf` respectively; verified in smoke tests before traffic switch (`known_risks.md` 6.4).

**Intra-namespace service discovery:** all six services communicate via Kubernetes ClusterIP DNS (e.g., `order-service.aks-store-demo.svc.cluster.local`). No service mesh (no Istio/Linkerd sidecars) — Cilium CNI handles L3/L4 policy enforcement; Hubble provides L7 flow visibility without sidecar overhead.

---

## 5. Security architecture (preventive + detective)

| Control | Type | Layer | Wave 2 specifics |
|---|---|---|---|
| PSA `restricted`, securityContext | Preventive | Pod admission | All 6 services; per-language UID (101, 1000, 65532) |
| Per-service workload identity (UAMI) | Preventive | Identity | 3 UAMIs: order-service, makeline-service, ai-service; least-privilege role scope |
| `local_auth_enabled: false` on Service Bus | Preventive | Messaging | No AMQP username/password; workload identity only |
| `public_network_access_enabled: false` on Cosmos DB + Redis | Preventive | Network (managed services) | All traffic on VNet via private endpoints |
| Default-deny + CiliumNetworkPolicy FQDN egress | Preventive | Network (pod) | 5 additive policies; SB AMQP :5671, Cosmos :443, Redis CIDR :6380, OpenAI :443 |
| Azure Firewall FQDN rules | Preventive | Network (cluster egress) | Second independent enforcement layer |
| Tetragon TracingPolicies | Detective→Enforcing | Runtime (eBPF) | Observe-first; scope to `aks-store-demo` namespace |
| Hubble flow observability | Detective | Network observability | Dead-letter alert, unexpected-egress detection |
| Key Vault + Secret Store CSI | Preventive | Secrets | Redis key, SB connection string, Cosmos connection string; no values in cluster |

The layered model mirrors petclinic (Wave 1) with Wave 2 additions: per-service identity for the three Azure-connected services, and `local_auth_enabled: false` / `public_network_access_enabled: false` as a complement to the network-layer controls.

---

## 6. Service startup order

The aks-store-demo services have implicit startup dependencies. Deploy in this order to avoid readiness probe failures:

1. `product-service` — no upstream dependencies; must be up before store-front/admin can render catalogue
2. `order-service` — depends on Service Bus connection (Azure-managed, always available)
3. `makeline-service` — depends on Service Bus + Cosmos DB (both Azure-managed)
4. `ai-service` — optional; depends on Azure OpenAI (prod only)
5. `store-front` — depends on order-service and product-service
6. `store-admin` — depends on product-service and makeline-service

The Helm `helm upgrade --install --atomic` deploys all six simultaneously; Kubernetes readiness probes handle the startup ordering implicitly (pods restart until dependencies are available). For explicit ordering, see the cutover runbook `§4.2`.

---

## 7. Operational support boundaries

| Owns | Component |
|---|---|
| Microsoft | AKS control plane, Service Bus platform, Cosmos DB engine + backups, Redis engine, Azure OpenAI model, ACR/Key Vault platform |
| Platform team | Node pools, workloads, Helm releases, policy enforcement, ingress, CI/CD pipelines |
| App owner | Service behaviour, order/product data validation, business journey validation |
| Security | Tetragon/Cilium policy, workload identity configuration, runtime incidents |
| DBA / Data | Cosmos DB data migration (pre-cutover), document count verification, PITR restore |


---
