# Target Architecture — PetClinic on AKS

Consolidated design for the Rancher→AKS migration of the petclinic stack (wave 1). Per-module detail lives in the module docs; this is the single architecture reference and design-rationale summary.

**Fixture:** see README §2. Target `aksmigrationlab.com`, ACR `aksmigrationlab.azurecr.io`, managed MySQL behind a private endpoint.

---

## 1. Flow architecture diagram

![Petclinic flow diag](./arch-diag-petclinic.png)


---

## 2. Layered design summary

| Layer | Choice | Module |
|---|---|---|
| Container | Multi-stage build, **distroless nonroot**, Actuator probes | 2 |
| Packaging | **Helm** chart, 3 overlays (onprem/nonprod/prod) | 3 |
| Pod security | PSA `restricted`, readOnlyRootFS, drop ALL caps, seccomp RuntimeDefault | 3 |
| Identity/secrets | **Workload identity** + Key Vault + Secret Store CSI (no secrets in cluster) | 3,7 |
| Ingress | **NGINX** primary (HAProxy alternative), cert-manager DNS-01 | 4 |
| Network (in/out) | Default-deny + **CiliumNetworkPolicy** FQDN egress | 5 |
| Egress (cluster) | `userDefinedRouting` → **Azure Firewall** FQDN allowlist | 5,7 |
| Runtime security | **Tetragon** eBPF detection + enforcement | 6 |
| Cluster | AKS, **Azure CNI powered by Cilium** (overlay), system+user pools | 7 |
| Data | **Azure MySQL Flexible Server** + Private Endpoint (in-cluster DB retired) | 7,9 |
| CI/CD | **GitHub Actions** OIDC, build→Trivy→ACR→Helm, prod gate, rollback | 8 |
| Observability | Azure Monitor + Managed Prometheus/Grafana + Hubble + Tetragon | 6,7,9 |

---

## 3. Key design decisions & rationale

**Private cluster.** API server has no public endpoint — reduces attack surface. Consequence: CI deploys via `az aks command invoke` (runs inside the cluster network); a hosted runner can't reach the API directly. Tradeoff accepted for security posture.

**Azure CNI powered by Cilium, overlay mode.** Single dataplane for routing *and* policy (incl. FQDN). Overlay means pods draw from `pod_cidr` (10.244.0.0/16), not the node subnet — so the AKS subnet stays a `/24` even at max autoscale (vs a `/22`+ with legacy non-overlay CNI). Subnet sizing is a direct consequence of this choice.

**Defense in depth on egress.** The approved partner FQDN is allowed at **two independent layers**: Cilium `toFQDNs` (pod identity) and Azure Firewall application rule (network). Either alone is a single point of failure; both means a policy miss at one layer is still caught at the other.

**MySQL: retire in-cluster, replatform to managed PaaS.** The StatefulSet + PVC is eliminated; data moves to Azure MySQL Flexible Server reached over a **Private Endpoint** (traffic never leaves the VNet, never egresses). Managed backups + PITR give a recovery point independent of the cluster — and make the namespace genuinely stateless (enforced by `persistentvolumeclaims: 0` in the quota).

**Secrets never live in the cluster as values.** The chart references an existing secret (`createSecret: false` on AKS) sourced from Key Vault via the CSI driver, accessed by workload identity. No password is ever committed, and the app ServiceAccount holds no API token (`automountServiceAccountToken: false`).

**Distroless + K8s probes (not Docker HEALTHCHECK).** No shell = smaller CVE surface and no exec-based attack path; health is enforced by Actuator `liveness`/`readiness` httpGet probes. This single choice ripples through compose, the egress tests, and CI — all of which use ephemeral helper pods instead of `exec`-ing the app.

**Helm over Kustomize.** Same five-value AKS migration overlay (registry, ingress class, hostname, TLS, DB endpoint) expressed as values files; chart reuse across three environments with no duplication. (Weighted identically in the rubric; chosen for templating + release/rollback ergonomics.)

---

## 4. Network & subnet design

| Subnet | CIDR | Purpose | Sizing rationale |
|---|---|---|---|
| `snet-aks` | 10.20.0.0/24 | nodes + ILB | overlay → pods not on node subnet, /24 ample |
| `AzureFirewallSubnet` | 10.20.1.0/26 | Azure Firewall | /26 is the Azure minimum (literal name required) |
| `snet-mysql-pe` | 10.20.30.0/28 | MySQL Private Endpoint | small; **CIDR matches the Module 5 NetworkPolicy** |
| pod overlay | 10.244.0.0/16 | pod IPs | overlay-managed |
| services | 10.96.0.0/16 | ClusterIP range | — |

**DNS:** private DNS zone `privatelink.mysql.database.azure.com` linked to the VNet resolves the DB FQDN to the PE private IP. Without this link, both the app and Cilium `toFQDNs` break — a documented hard dependency (`known_risks.md`).

**Ingress IP:** with `userDefinedRouting`, the recommended pattern is an internal ingress LB fronted by Front Door/App Gateway; egress (including image pulls via `*.azurecr.io`/`mcr.microsoft.com`) routes through the firewall, which must explicitly allow bootstrap traffic or the cluster won't start.

---

## 5. Security architecture (preventive + detective)

| Control | Type | Layer |
|---|---|---|
| PSA `restricted`, securityContext | Preventive | Pod admission |
| Least-privilege RBAC (AAD groups) | Preventive | API authz |
| Workload identity + Key Vault CSI | Preventive | Secrets |
| Default-deny + Cilium FQDN egress | Preventive | Network (pod) |
| Azure Firewall FQDN rules | Preventive | Network |
| Tetragon TracingPolicies (exec, egress, privesc, binaries) | Detective→Enforcing | Runtime (eBPF) |
| Hubble flows / Cilium drops | Detective | Network observability |

The pairing is the security story: Cilium/Firewall **prevent**; Tetragon **detects** what actually runs; observe-mode Tetragon findings **tune** the preventive allowlist.

---

## 6. Operational support boundaries

| Owns | Component |
|---|---|
| Microsoft | AKS control plane, managed MySQL engine + backups, ACR/Key Vault platform |
| Platform team | node pools, workloads, Helm releases, policy, ingress, CI/CD |
| App owner | application behaviour, business validation |
| Security | Tetragon/Cilium policy, runtime incidents |
| DBA | schema, data, reconciliation, PITR restore |



---
