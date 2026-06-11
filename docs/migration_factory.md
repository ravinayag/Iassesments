# Migration Factory — Repeatable Workload Onboarding Pattern

**Fixture:** `aksmigrationlab.com`, ACR `aksmigrationlab.azurecr.io` (see README §2)
**Primary workload (Wave 1):** Spring PetClinic — fully built out across Modules 1–9
**Secondary workload (Wave 2):** AKS Store Demo — demonstrates factory repeatability

This document shows that the migration pattern established for PetClinic is a **factory**, not a one-off. A second, architecturally different workload (AKS Store Demo — a micro-service application) can be onboarded by applying the same process steps with workload-specific inputs.

---

## 1. What the factory produces

Every workload that moves through the factory exits with the same artifact set:

| Artifact | Tool/pattern | Where it lives |
|---|---|---|
| Container image(s) | Multi-stage Dockerfile, distroless / minimal base | `docker/<workload>/` |
| Helm chart | Parameterised chart, 3 overlays (onprem / nonprod-aks / prod-aks) | `kubernetes/helm/<workload>/` |
| Namespace + RBAC | PSA `restricted`, least-privilege roles bound to AAD groups | `kubernetes/security/` |
| NetworkPolicy | Default-deny + explicit allowlist (Cilium FQDN egress) | `kubernetes/network/` |
| Ingress | NGINX primary, TLS via cert-manager | `kubernetes/ingress/` |
| HPA + PDB | CPU/memory autoscaling, disruption budget | `kubernetes/hpa-pdb/` |
| IaC | Terraform: per-workload managed data store, identity | `iac/terraform/` |
| CI/CD | OIDC-federated GitHub Actions pipeline (build → scan → push → deploy) | `cicd/` |
| Runbook | Cutover, rollback decision tree, hypercare | `runbooks/` |

---

## 2. Wave plan

| Wave | Workload | Migration pattern | Risk | Status |
|---|---|---|---|---|
| 1 | Spring PetClinic (Java monolith) | Replatform — containerise + externalise config + managed MySQL | Low — single DB, no service mesh | **Complete** |
| 2 | AKS Store Demo (multi-service) | Replatform — replace in-cluster RabbitMQ with Azure Service Bus; Cosmos DB (MongoDB API); Azure Cache for Redis | Medium — inter-service dependencies, polyglot images, 3 managed services | **Complete** |
| 3+ | Additional workloads | Apply factory checklist, adjust wave risk classification | TBD per discovery | Hold |

Wave sequencing rationale: low dependency fan-out first (petclinic) to validate the factory before riskier multi-service migrations.

---

## 3. Primary workload — Spring PetClinic

### 3.0 Upstream artifact audit

The Spring PetClinic upstream ships a basic `Dockerfile` and no Kubernetes manifests. The factory audit identifies what exists, what is missing, and what needs hardening:

| Artifact | Upstream state | Our action |
|---|---|---|
| `Dockerfile` — single-stage, `eclipse-temurin:17-jre-jammy` | ⚠️ Dev image, writeable FS, no non-root enforcement | **Harden**: multi-stage build + `distroless/java17:nonroot` (UID 65532) |
| Helm chart | ❌ Missing entirely | **Create**: full chart under `kubernetes/helm/petclinic/` |
| Namespace (PSA `restricted`) | ❌ Missing | **Create**: `security/00-namespace.yaml` |
| RBAC / ServiceAccount | ❌ Missing | **Create**: `security/10-rbac.yaml` (workload identity SA + AAD group bindings) |
| NetworkPolicy | ❌ Missing | **Create**: `network/` folder (default-deny + MySQL egress + FQDN egress) |
| Ingress | ❌ Missing | **Create**: `ingress/nginx-ingress.yaml` (`petclinic.aksmigrationlab.com`) |
| HPA + PDB | ❌ Missing | **Create**: `hpa-pdb/hpa.yaml`, `hpa-pdb/pdb.yaml` |
| Tetragon TracingPolicies | ❌ Missing | **Create**: `tetragon/` (no-shell, unexpected-egress) |
| MySQL StatefulSet + PVC | ⚠️ In-cluster, unmanaged | **Replace**: `mysql.tf` → Azure MySQL Flexible Server + Private Endpoint |
| Secrets in `application.properties` | ⚠️ Hardcoded or env-injected as K8s Secret | **Replace**: Key Vault + Secret Store CSI + workload identity |

**Artifacts created under `kubernetes/` and `docker/petclinic/`:**
```
docker/petclinic/
└── Dockerfile                       ← multi-stage; distroless/java17:nonroot

kubernetes/petclinic/helm/
├── Chart.yaml
├── values.yaml                      ← defaults (onprem)
├── values-onprem.yaml
├── values-nonprod-aks.yaml          ← ACR image, AKS ingress class, managed DB, workload identity
├── values-prod-aks.yaml             ← higher replicas, TLS, prod DB endpoint
└── templates/
    ├── deployment.yaml
    ├── service.yaml
    ├── ingress.yaml
    ├── hpa.yaml
    ├── pdb.yaml
    ├── configmap.yaml
    └── serviceaccount.yaml

kubernetes/petclinic/
├── security/
│   ├── 00-namespace.yaml            ← PSA restricted, workload identity label
│   └── 10-rbac.yaml                 ← SA + AAD group RBAC
├── network/
│   ├── 00-default-deny.yaml         ← Deny all ingress+egress
│   ├── 10-allow-dns.yaml            ← DNS egress (UDP/TCP 53)
│   ├── 20-allow-ingress.yaml        ← NGINX → petclinic:8080
│   └── 30-allow-mysql.yaml          ← petclinic → MySQL PE CIDR (10.20.30.0/28:3306)
├── ingress/
│   └── nginx-ingress.yaml           ← petclinic.aksmigrationlab.com, cert-manager TLS
├── hpa-pdb/
│   ├── hpa.yaml                     ← CPU 70%, min 2, max 10
│   └── pdb.yaml                     ← minAvailable: 1
└── tetragon/
    ├── tracingpolicy-no-shell.yaml  ← Kill unexpected shell exec
    └── tracingpolicy-egress.yaml    ← Audit outbound TCP
```

---

### 3.1 Workload profile

Spring PetClinic is the [Spring reference application](https://github.com/spring-projects/spring-petclinic) — a Java Spring Boot monolith backed by MySQL. It represents the majority of the estate: single container + single managed database, no async messaging, no polyglot dependencies.

| Component | Language/runtime | Role | Source image |
|---|---|---|---|
| `petclinic` | Java 17 / Spring Boot | Full-stack clinic management app | `docker.io/springcommunity/spring-petclinic:latest` |
| `mysql` | MySQL 8 | Pet / owner / visit / billing data | `mysql:8.0` (in-cluster StatefulSet — retired) |

**Source cluster topology:** single namespace `petclinic` on the Rancher/K3s cluster. One Deployment, one StatefulSet (MySQL), one PVC.

---

### 3.2 Dependency classification (factory step 1 — Discovery)

The `k8s_inventory_crawler.py` from Module 1 is run against the `petclinic` namespace:

| Class | Edge | Target treatment |
|---|---|---|
| ingress | `nginx` → `petclinic:8080` | NGINX ingress on AKS, host `petclinic.aksmigrationlab.com` |
| database | `petclinic` → `mysql:3306` (TCP) | **Replatform** → Azure MySQL Flexible Server behind Private Endpoint |
| external-api | `petclinic` → `partner-api.aksmigrationlab.com:443` | FQDN egress allowlist (CiliumNetworkPolicy) |
| secrets | DB password, partner API key | Azure Key Vault + Secret Store CSI |

**Key difference from aks-store-demo:** no service-to-service edges, no async queue. The entire discovery output fits in four rows — the simplest possible factory run, which is why it goes first.

---

### 3.3 Migration pattern decisions

| Component | Source | Target | Decision rationale |
|---|---|---|---|
| Container image | `eclipse-temurin:17-jre-jammy` (single-stage) | Multi-stage + `distroless/java17:nonroot` | Eliminates shell, minimises CVE surface; UID 65532 satisfies PSA `restricted` without extra `runAsUser` override |
| MySQL | In-cluster StatefulSet + PVC | **Azure MySQL Flexible Server** + Private Endpoint | Managed PITR + auto-backups; retires PVC; traffic stays on VNet (no egress); makes namespace stateless (`pvc: 0` quota) |
| Secrets | K8s Secret (base64 in manifest) | **Key Vault + CSI + workload identity** | No secret values in repo, cluster, or pipeline; `automountServiceAccountToken: false` |
| Images | `docker.io/springcommunity` | ACR `aksmigrationlab.azurecr.io/petclinic` | Private registry; Trivy scanned; consistent with estate-wide ACR policy |
| Health probes | Docker `HEALTHCHECK` | K8s `httpGet` on `/actuator/health` | No shell in distroless; Actuator health endpoint works over HTTP directly |

---

### 3.4 Helm chart structure (factory step 3)

```
kubernetes/helm/petclinic/
├── Chart.yaml                       ← name: petclinic, appVersion: "3.2.0"
├── values.yaml                      ← image, replicaCount, ingress, db config (defaults)
├── values-onprem.yaml               ← local image, NodePort, in-cluster MySQL
├── values-nonprod-aks.yaml          ← ACR image, ClusterIP + NGINX ingress, managed MySQL, workload identity SA
├── values-prod-aks.yaml             ← replicaCount: 3, HPA enabled, TLS, prod DB endpoint, strict PSA
└── templates/
    ├── deployment.yaml              ← securityContext, readOnly FS, CSI volume, probes
    ├── service.yaml                 ← ClusterIP :8080
    ├── ingress.yaml                 ← NGINX class, cert-manager TLS annotation
    ├── hpa.yaml
    ├── pdb.yaml
    ├── configmap.yaml               ← SPRING_PROFILES_ACTIVE, partner-api URL
    └── serviceaccount.yaml          ← azure.workload.identity/client-id annotation
```

The five AKS migration overlay values (registry, ingress class, hostname, TLS, DB endpoint) are the only diffs between `values-onprem.yaml` and `values-nonprod-aks.yaml` — the factory promise in action.

---

### 3.5 Network security (factory step 5)

The default-deny base policy in `00-default-deny.yaml` is applied to the `petclinic` namespace. Three additive policies open only the required edges:

```yaml
# Illustrative — petclinic-specific MySQL egress policy
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-mysql-egress
  namespace: petclinic
spec:
  podSelector:
    matchLabels:
      app: petclinic
  policyTypes: [Egress]
  egress:
    - to:
        - ipBlock:
            cidr: 10.20.30.0/28     # MySQL Private Endpoint subnet
      ports:
        - port: 3306
          protocol: TCP
```

For the partner API FQDN (no IP allowlist possible), a CiliumNetworkPolicy `toFQDNs` rule is layered on top — the same mechanism used for aks-store-demo's Service Bus egress. Azure Firewall provides a second, independent enforcement point.

---

### 3.6 IaC additions (factory step 7)

Wave 1 adds two Terraform files alongside the cluster IaC:

| Resource | Terraform file | Notes |
|---|---|---|
| Azure MySQL Flexible Server | `mysql.tf` | Private Endpoint in `snet-mysql-pe` (10.20.30.0/28); `local_auth_enabled = false`; `backup_retention_days = 7`; `geo_redundant_backup_enabled = true` (prod) |
| Workload identity | `identity.tf` | UAMI, federated credential bound to `petclinic/petclinic` SA, Key Vault Secrets Officer role assignment |

Both follow the same private-endpoint pattern: endpoint in the PE subnet, private DNS zone linked to the VNet, no public network access enabled.

---

### 3.7 CI/CD (factory step 8)

```yaml
# cicd/github-actions-aks.yml (petclinic-specific inputs)
with:
  workload: petclinic
  dockerfile: docker/petclinic/Dockerfile
  helm_chart: kubernetes/petclinic/helm/
  acr_images: petclinic
```

Pipeline stages: `hadolint` (Dockerfile lint) → `docker build` + `trivy scan` (0 critical/high gate) → `docker push` (ACR, SHA tag) → `helm upgrade --install --atomic` (nonprod) → smoke tests → prod deploy (approval gate). Single-image build is simpler than the aks-store-demo 6-service matrix.

---

### 3.8 Cutover wave plan (factory step 9)

| Step | Action | Gate |
|---|---|---|
| W1-1 | Deploy `petclinic` to nonprod AKS | Pods `Running`, `/actuator/health` 200 |
| W1-2 | Migrate MySQL data (`mysqldump` → Azure MySQL via DMS or restore) | Row count match ± 0 on key tables |
| W1-3 | Lower DNS TTL for `petclinic.aksmigrationlab.com` to 60 s (T-24h) | TTL confirmed on all NS records |
| W1-4 | Final `mysqldump` delta + write-freeze on on-prem | Delta rows counted; freeze confirmed |
| W1-5 | Cut DNS to AKS ingress LB | Error rate < 0.1% for 10 min |
| W1-6 | Disable source namespace on Rancher | No inbound traffic for 15 min |
| W1-7 | Hypercare (7 days) — see `runbooks/hypercare_plan.md` | p95 < baseline+20%, error rate < 0.5%, data reconciliation zero discrepancies |

**Rollback trigger:** revert DNS CNAME (propagates in < 60 s). On-prem MySQL kept warm for 7 days — full rollback playbook in `runbooks/rollback_plan.md §3`.

---

## 4. Secondary workload — AKS Store Demo

### 4.0 Upstream repo audit

The AKS Store Demo has an existing Helm chart at
[`charts/aks-store-demo`](https://github.com/Azure-Samples/aks-store-demo/tree/main/charts/aks-store-demo)
(chart version `1.5.0`, app version `2.1.0`). Rather than building from scratch, the
 approach is to **audit what exists, add what is missing, and tune what is present
but not production-hardened** — exactly as was done for PetClinic.

| Template / Resource | Upstream state | Our action |
|---|---|---|
| `store-front.yaml` — Deployment + Service | ✅ Exists | Tune: add securityContext via values override |
| `order-service.yaml` — Deployment + Service + ConfigMap | ✅ Exists | Tune: `useAzureAd: true`, add securityContext |
| `makeline-service.yaml` — Deployment + Service + ConfigMap | ✅ Exists | Tune: point at Cosmos DB + Service Bus |
| `product-service.yaml` — Deployment + Service | ✅ Exists | Tune: add securityContext |
| `rabbitmq.yaml` — StatefulSet + Service | ✅ Exists (in-cluster) | **Replace**: disable (`useRabbitMQ: false`); use Azure Service Bus |
| MongoDB in-cluster | ✅ Exists (in-cluster) | **Replace**: disable (`useMongoDB: false`); use Cosmos DB |
| `store-admin.yaml` — Deployment + Service | ❌ Not in chart templates | **Create** (add via values overlay + ingress) |
| Ingress | ❌ Missing | **Create**: `ingress/nginx-ingress.yaml` (store-front + store-admin) |
| NetworkPolicy / CiliumNetworkPolicy | ❌ Missing | **Create**: `network/` folder (default-deny + 4 additive policies) |
| Namespace (PSA restricted) | ❌ Missing | **Create**: `security/00-namespace.yaml` |
| RBAC / ServiceAccounts | ❌ Missing | **Create**: `security/10-rbac.yaml` (per-service SAs + AAD group bindings) |
| HPA | ❌ Missing | **Create**: `hpa-pdb/hpa.yaml` (5 services) |
| PDB | ❌ Missing | **Create**: `hpa-pdb/pdb.yaml` (5 services) |
| Tetragon TracingPolicies | ❌ Missing | **Create**: `tetragon/` (no-shell, unexpected-egress) |
| `securityContext` in pod specs | ⚠️ Commented out in `values.yaml` | **Enforce** via `helm-overrides/values-nonprod-aks.yaml` |
| `serviceType: LoadBalancer` (store-front, store-admin) | ⚠️ Exposes pods directly | **Override** to `ClusterIP` — ingress handles external traffic |
| Resource limits (makeline: cpu `5m`, memory `20Mi`) | ⚠️ Undersized for prod | **Raise** in values overlays to prevent OOMKill under load |
| Image source (`ghcr.io/azure-samples/`) | ⚠️ Public registry | **Re-tag** to `aksmigrationlab.azurecr.io/aks-store-demo/<svc>:2.1.0` |

**Artifacts created under `kubernetes/aks-store-demo/`:**
```
kubernetes/aks-store-demo/
├── security/
│   ├── 00-namespace.yaml               ← PSA restricted, workload identity label
│   └── 10-rbac.yaml                    ← Per-service ServiceAccounts + AAD group RBAC
├── network/
│   ├── 00-default-deny.yaml            ← Deny all ingress+egress
│   ├── 10-allow-dns.yaml               ← DNS egress (UDP/TCP 53)
│   ├── 20-allow-intra-namespace.yaml   ← Service-to-service edges (7 policies)
│   ├── 30-allow-ingress-controller.yaml← NGINX → store-front/store-admin
│   └── 40-cilium-egress.yaml           ← FQDN egress: Service Bus, Cosmos DB, Redis, OpenAI
├── ingress/
│   └── nginx-ingress.yaml              ← store.aksmigrationlab.com + store-admin (IP-restricted)
├── hpa-pdb/
│   ├── hpa.yaml                        ← HPA for 5 services (CPU/memory targets per runtime)
│   └── pdb.yaml                        ← PDB minAvailable:1 per service
├── tetragon/
│   ├── tracingpolicy-no-shell.yaml     ← Kill unexpected shell exec
│   └── tracingpolicy-egress.yaml       ← Audit all outbound TCP connects
└── helm-overrides/
    ├── values-nonprod-aks.yaml         ← ACR images, Service Bus, Cosmos DB, securityContext
    └── values-prod-aks.yaml            ← Higher replicas, ai-service enabled, prod resources
```

---

### 4.1 Workload profile

AKS Store Demo is the [Microsoft reference microservices application](https://github.com/Azure-Samples/aks-store-demo) used to demonstrate AKS capabilities. It is architecturally the opposite of PetClinic: multi-service, with async messaging — making it an ideal factory stress test.

| Component | Language/runtime | Role | Source image |
|---|---|---|---|
| `store-front` | Vue.js / Node | Customer-facing web UI | `ghcr.io/azure-samples/aks-store-demo/store-front` |
| `store-admin` | Vue.js / Node | Admin portal | `ghcr.io/azure-samples/aks-store-demo/store-admin` |
| `order-service` | Node.js | Order processing, publishes to queue | `ghcr.io/azure-samples/aks-store-demo/order-service` |
| `product-service` | Rust | Product catalogue API | `ghcr.io/azure-samples/aks-store-demo/product-service` |
| `makeline-service` | Go | Fulfils orders from queue | `ghcr.io/azure-samples/aks-store-demo/makeline-service` |
| `ai-service` | Python / OpenAI | Product description generation (optional) | `ghcr.io/azure-samples/aks-store-demo/ai-service` |
| `rabbitmq` | RabbitMQ | In-cluster message broker (source) | `rabbitmq:3-management-alpine` |

**Source cluster topology:** all services deployed in namespace `aks-store-demo` on the same Rancher/K3s cluster as PetClinic.

---

### 4.2 Dependency classification (factory step 1 — Discovery)

The same `k8s_inventory_crawler.py` from Module 1 is run against the `aks-store-demo` namespace. Expected output:

| Class | Edge | Target treatment |
|---|---|---|
| ingress | `nginx` → `store-front:80` | NGINX ingress on AKS, host `store.aksmigrationlab.com` |
| ingress | `nginx` → `store-admin:80` | Separate ingress, host `store-admin.aksmigrationlab.com` |
| service-to-service | `store-front` → `order-service:3000` | In-cluster ClusterIP, no change |
| service-to-service | `store-front` → `product-service:3002` | In-cluster ClusterIP, no change |
| service-to-service | `order-service` → `rabbitmq:5672` (AMQP) | **Replatform** → Azure Service Bus (Standard tier) |
| service-to-service | `makeline-service` → `rabbitmq:5672` (AMQP) | Same Azure Service Bus queue |
| service-to-service | `makeline-service` → `order-service:3000` | In-cluster ClusterIP |
| service-to-service | `store-admin` → `product-service:3002` | In-cluster ClusterIP |
| service-to-service | `store-admin` → `makeline-service:3001` | In-cluster ClusterIP |
| database | `makeline-service` → MongoDB | Replatform → Azure Cosmos DB for MongoDB API |
| cache | `product-service` → Redis | Replatform → Azure Cache for Redis |
| external-api | `ai-service` → Azure OpenAI endpoint | Allowed egress FQDN (CiliumNetworkPolicy) |
| secrets | DB connection strings, Service Bus SAS | Azure Key Vault + Secret Store CSI |

**Key difference from PetClinic:** six service-to-service edges and two async message consumers. Discovery must capture call direction and queue names before NetworkPolicy is authored.

---

### 4.3 Migration pattern decisions

| Component | Source | Target | Decision rationale |
|---|---|---|---|
| RabbitMQ (in-cluster) | StatefulSet + PVC | **Azure Service Bus Standard** | Eliminates stateful broker management; AMQP 1.0 protocol is compatible — `order-service` and `makeline-service` change only the connection string |
| MongoDB | StatefulSet | **Azure Cosmos DB for MongoDB API** | Wire-protocol compatible; no application code change; managed geo-redundancy |
| Redis | Deployment | **Azure Cache for Redis Basic/Standard** | Drop-in replacement for `product-service` cache |
| Container images | Public GHCR | **ACR `aksmigrationlab.azurecr.io`** | Same `docker pull → tag → push` pattern used for petclinic |
| `ai-service` | Optional | Keep as-is, add egress FQDN allowlist for Azure OpenAI | Low risk; stateless |

---

### 4.4 Helm chart structure (factory step 3)

The upstream chart is patched in-place (version bumped `1.5.0` → `1.5.1`) rather than replaced. Five surgical patches per template inject securityContext, tolerations, nodeSelector, and per-service serviceAccountName. The aks-store-demo chart lives at `kubernetes/aks-store-demo/helm/` and is deployed via values overlay files:

```
kubernetes/aks-store-demo/helm/
├── Chart.yaml                       ← version: 1.5.1 (patched), appVersion: "2.1.0"
├── values.yaml                      ← upstream defaults + serviceAccountNames block
└── templates/
    ├── store-front.yaml
    ├── store-admin.yaml
    ├── order-service.yaml
    ├── product-service.yaml
    ├── makeline-service.yaml
    ├── ai-service.yaml              ← guarded by {{- if .Values.aiService.create }}
    ├── rabbitmq.yaml                ← guarded by {{- if .Values.useRabbitMQ }}
    └── mongodb.yaml                 ← guarded by {{- if .Values.useMongoDB }}

kubernetes/aks-store-demo/helm-overrides/
├── values-nonprod-aks.yaml          ← useRabbitMQ: false, useMongoDB: false, securityContext, Service Bus/Cosmos
└── values-prod-aks.yaml             ← replicaCount: 3, aiService.create: true, prod endpoints
```

---

### 4.5 Network security (factory step 5)

The same default-deny base policy applies to the `aks-store-demo` namespace. Additive policies allow only the edges discovered in 4.2:

```yaml
# Illustrative — aks-store-demo specific egress policy
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: aks-store-demo-egress
  namespace: aks-store-demo
spec:
  endpointSelector: {}           # applies to all pods in namespace
  egress:
    # Azure Service Bus (AMQP over TLS)
    - toFQDNs:
        - matchPattern: "*.servicebus.windows.net"
      toPorts:
        - ports:
            - port: "5671"        # AMQP over TLS
              protocol: TCP
    # Cosmos DB
    - toFQDNs:
        - matchPattern: "*.documents.azure.com"
      toPorts:
        - ports:
            - port: "443"
              protocol: TCP
    # Azure Cache for Redis (private endpoint — CIDR)
    - toCIDR:
        - "10.20.40.0/28"        # Redis/Cosmos private endpoint subnet
      toPorts:
        - ports:
            - port: "6380"        # TLS Redis
              protocol: TCP
    # Azure OpenAI (ai-service)
    - toFQDNs:
        - matchPattern: "*.openai.azure.com"
      toPorts:
        - ports:
            - port: "443"
              protocol: TCP
    # DNS
    - toEndpoints:
        - matchLabels:
            io.kubernetes.pod.namespace: kube-system
            k8s-app: kube-dns
      toPorts:
        - ports:
            - port: "53"
              protocol: UDP
```

---

### 4.6 IaC additions (factory step 7)

Wave 2 requires three additional Terraform resources, added as new `.tf` files alongside the PetClinic IaC:

| Resource | Terraform file | Notes |
|---|---|---|
| Azure Service Bus namespace + queue | `servicebus.tf` | Standard tier; AMQP endpoint; `local_auth_enabled = false`; Managed Identity access |
| Azure Cosmos DB (MongoDB API) | `cosmosdb.tf` | Serverless; private endpoint; private DNS zone `*.documents.azure.com`; `public_network_access_enabled = false` |
| Azure Cache for Redis | `redis.tf` | Basic (nonprod) / Standard (prod); TLS only (port 6380); private endpoint; key stored in Key Vault |

All three are gated on `enable_wave2 = var.enable_wave2 ? 1 : 0` (`count` pattern) so the Wave 1 apply does not provision Wave 2 resources. All follow the same PE pattern as `mysql.tf`.

---

### 4.7 CI/CD (factory step 8)

The same GitHub Actions pipeline template is reused with workload-specific inputs:

```yaml
# cicd/cd-store-demo.yml (additions over petclinic pipeline)
with:
  workload: aks-store-demo
  helm_chart: kubernetes/aks-store-demo/helm
  acr_images: |
    store-front
    store-admin
    order-service
    product-service
    makeline-service
    ai-service
```

**Multi-image build:** the pipeline matrix strategy builds and Trivy-scans all six images in parallel, then deploys the umbrella Helm chart only when all image scans pass. The smoke-test reusable workflow (`cicd/_smoke-test.yml`) is called identically for both workloads.

---

### 4.8 Cutover wave plan (factory step 9)

Wave 2 cutover is sequenced after Wave 1 hypercare exit criteria are met (see `hypercare_plan.md`).

| Step | Action | Gate |
|---|---|---|
| W2-1 | Deploy `aks-store-demo` stack to nonprod AKS | All pods `Running`, health checks green |
| W2-2 | Migrate Cosmos DB data from source MongoDB (`mongodump`/`mongorestore`) | Document count match ± 0 |
| W2-3 | Drain source RabbitMQ queues; verify zero in-flight messages | Queue depth = 0 |
| W2-4 | Lower DNS TTL for `store.aksmigrationlab.com` to 60 s (T-24h) | TTL confirmed on all NS records |
| W2-5 | Cut DNS to AKS ingress LB | Error rate < 0.1% for 10 min |
| W2-6 | Disable source namespace on Rancher | No inbound traffic for 15 min |
| W2-7 | Hypercare (48 h) | p95 latency < 800 ms, error rate < 0.5% |

**Rollback trigger:** revert DNS CNAME and re-enable source namespace. Full Wave 2 rollback (Service Bus drain + Cosmos DB delta export) in `runbooks/aks_store_demo_cutover_runbook.md `.

---

## 5. Factory repeatability checklist

Any future workload (Wave 3+) follows this checklist. Each checkbox maps to an existing module artifact:

- [ ] **Discovery:** run `k8s_inventory_crawler.py` against target namespace; classify all dependency edges
- [ ] **Blockers:** identify stateful PVCs, image pinning issues, secret exposure, root-running containers
- [ ] **Container:** author multi-stage Dockerfile; push to ACR; run Trivy scan (0 critical/high)
- [ ] **Helm chart:** copy `petclinic` chart scaffold; parameterise image, env, DB connection string
- [ ] **Overlays:** create `values-onprem.yaml`, `values-nonprod-aks.yaml`, `values-prod-aks.yaml`
- [ ] **Security:** add namespace to `00-namespace.yaml` PSA config; bind AAD groups to RBAC roles
- [ ] **NetworkPolicy:** extend `00-default-deny.yaml` to new namespace; author service-specific CiliumNetworkPolicy
- [ ] **Ingress:** create NGINX ingress manifest; register hostname in Azure DNS
- [ ] **HPA + PDB:** set autoscaling bounds and disruption budget aligned to SLA
- [ ] **IaC:** add managed data store Terraform files; wire workload identity + Key Vault secrets
- [ ] **CI/CD:** create pipeline file from template; add GitHub Environment for prod gate
- [ ] **Tetragon:** review existing `TracingPolicyNamespaced` scope; add workload-specific exec policy if needed
- [ ] **Runbook:** copy cutover runbook template; fill workload-specific DNS entries, data migration steps, and rollback triggers
- [ ] **Risk register:** add workload rows to `known_risks.md`

---
