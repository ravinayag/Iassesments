# Known Risks & Limitations

Honest risk register for the Rancher→AKS migration of the petclinic stack. Each risk lists likelihood, impact, the mitigation already designed in, and residual exposure. Stated openly because surfacing risk is part of production migration thinking the design.

Likelihood/Impact scale: Low / Medium / High.

---

## 1. Data & cutover

| # | Risk | L | I | Mitigation (designed in) | Residual |
|---|---|---|---|---|---|
| 1.1 | **Post-write rollback** — once AKS writes to Azure MySQL, a DNS revert loses those writes | Med | High | Write-freeze + row-count verify at cutover; delta-capture/replay path; fix-forward criteria (`rollback_plan.md` 3.3) | Reverse reconciliation is manual; large/complex deltas may force fix-forward |
| 1.2 | **Data migration drift** between dump and final cutover | Med | High | Azure DMS continuous sync option; final delta + row-count check before traffic switch | Brief write-freeze window required for clean cutover |
| 1.3 | **On-prem decommissioned too early**, removing rollback target | Low | High | Hard gate: keep on-prem warm ≥7d; decommission only after hypercare exit criteria | Process discipline dependent |

---

## 2. Network & DNS

| # | Risk | L | I | Mitigation | Residual |
|---|---|---|---|---|---|
| 2.1 | **`toFQDNs` depends on DNS interception** — apps using hardcoded IPs or DoH bypass Cilium FQDN policy | Med | Med | App uses FQDNs; Azure Firewall FQDN rule as second layer; allow-DNS policy mandatory | Cannot enforce FQDN intent on IP-literal traffic |
| 2.2 | **Private DNS zone link missing/misconfigured** → DB FQDN won't resolve to PE; app *and* Cilium FQDN both break | Low | High | Zone + VNet link provisioned in IaC (Module 7); validated pre-cutover | Single dependency; verify in smoke tests |
| 2.3 | **DB CIDR drift** — NetworkPolicy hardcodes `10.20.30.0/28`; if the PE subnet changes, egress breaks | Low | Med | CIDR centralised in fixture + IaC var; documented as a sync point | Manual sync between TF var and NetworkPolicy |
| 2.4 | **Firewall bootstrap rules** — with UDR, missing `*.azurecr.io`/`mcr.microsoft.com` allow rules block cluster startup | Med | High | Bootstrap FQDNs explicitly allowed in firewall rule collection | Easy to miss when extending egress rules |
| 2.5 | **SNAT exhaustion / egress cost** — firewall+UDR adds cost; LB SNAT can exhaust at scale | Low | Med | NAT-gateway alternative documented; firewall sized Standard | Cost tradeoff for the security benefit |

---

## 3. Runtime security (Tetragon / Cilium)

| # | Risk | L | I | Mitigation | Residual |
|---|---|---|---|---|---|
| 3.1 | **TracingPolicy syntax/kprobe args are Tetragon-version-sensitive** (esp. `commit_creds`, `sys_execve`) | Med | Med | Observe-first rollout; validate on installed version before `Sigkill` | Must re-verify on Tetragon upgrades |
| 3.2 | **`Sigkill` enforcement false positives** could kill legitimate processes | Low | High | Ship rules in observe mode; distroless image has no shell so shell-exec baseline = 0 | Requires baseline period before enforcing |
| 3.3 | **Tetragon agent privilege** — DaemonSet runs privileged for eBPF | — | Low | Expected/by-design; isolated to security namespace; documented | Inherent to eBPF tooling |

---

## 4. Platform & IaC

| # | Risk | L | I | Mitigation | Residual |
|---|---|---|---|---|---|
| 4.1 | **MySQL `public_network_access_enabled` is provider-computed** — can't be set declaratively to `false` | Med | Med | Private Endpoint enforces the network path; flag hardened via `az`/`azapi` post-step | Resource flag and network path are separate concerns |
| 4.2 | **Private cluster reachability** — hosted CI can't reach the API server | High | Med | Deploy via `az aks command invoke`; ephemeral ARC runner alternative | command-invoke needs RG Contributor + run-command enabled |
| 4.3 | **`terraform validate` ≠ deployable** — won't catch region capacity, globally-unique name collisions (ACR/KV), quota | Med | Med | Names parameterised; `plan` against a real subscription before apply | Only surfaces on apply |
| 4.4 | **Globally-unique resource names** (ACR `aksmigrationlab`, Key Vault) may already be taken | Med | Low | Prefix variable; adjust on collision | Apply-time failure if taken |

---

## 5. Discovery & scope

| # | Risk | L | I | Mitigation | Residual |
|---|---|---|---|---|---|
| 5.1 | **Provenance detection is best-effort** — Kustomize / `kubectl create` workloads leave no runtime marker (`unknown/kustomize`) | Med | Med | Flagged honestly in collection script; manual reconstruction from live dump | Source-of-truth for those workloads needs manual confirmation |
| 5.2 | Petclinic (Wave 1) and aks-store-demo (Wave 2) are both fully built with production-grade artifacts | — | — | Wave 1 + Wave 2 factory pattern demonstrated end-to-end | Real estate may have additional dependency fan-out beyond these two |
| 5.3 | Wave 2 uses Azure Service Bus (ADR-13 closed; see `migration_decisions.md`) | — | — | Service Bus chosen; egress rule in `40-cilium-egress.yaml`, Terraform in `servicebus.tf` | — |

---

## 6. Wave 2 risks — aks-store-demo (Azure Service Bus + Cosmos DB + Redis)

Wave 2 introduces three managed services simultaneously and a multi-service dependency chain. These risks are distinct from Wave 1.

| # | Risk | L | I | Mitigation | Residual |
|---|---|---|---|---|---|
| 6.1 | **Service Bus dead-letter queue buildup** — if `makeline-service` is down at cutover, orders accumulate in the active queue; after `max_delivery_count: 5` retries they move to dead-letter and are not retried automatically | Med | High | `dead_lettering_on_message_expiration: true` in Terraform; monitor `deadLetterMessageCount` alert in hypercare; cutover runbook 4.2 requires queue depth = 0 before switch | Dead-lettered messages require manual replay or reprocessing |
| 6.2 | **MongoDB → Cosmos DB migration data loss** — `mongodump`/`mongorestore` window between dump and cutover allows new writes to diverge | Med | High | Document count verification required before cutover (`aks_store_demo_cutover_runbook.md 2.2`); brief write-freeze on on-prem before final sync | Unreplayable writes during freeze window (minimised, not eliminated) |
| 6.3 | **Cosmos DB serverless cost spike** — serverless billing is per-RU; a hot-path query or missing index causes unbounded cost | Low | Med | Azure Monitor billing alert; Cosmos DB RU consumption panel in hypercare dashboard; makeline-service query reviewed (indexed on `orderId`) | Serverless has no throughput cap — production spike needs provisioned throughput if sustained |
| 6.4 | **Redis private endpoint DNS resolution** — `product-service` resolves Redis via private DNS zone `privatelink.redis.cache.windows.net`; if the VNet link is missing the FQDN resolves to the public IP, and the firewall blocks it | Low | Med | Private DNS zone + VNet link provisioned in `redis.tf`; pre-cutover connectivity test: `nc -zv <redis>.redis.cache.windows.net 6380` from pod | Single IaC dependency; verify in smoke test before traffic switch |
| 6.5 | **Multi-service rollback complexity** — unlike petclinic (one DB), rolling back aks-store-demo requires rewiring 3 managed services (SB, Cosmos DB, Redis) back to in-cluster equivalents simultaneously | Med | High | Full rollback procedure in `aks_store_demo_cutover_runbook.md 5.3`; fix-forward is explicitly preferred when delta is unresolvable | Parallel re-wiring of 3 services under incident pressure is high operational risk |
| 6.6 | **AMQP 1.0 wire compatibility** — `order-service` and `makeline-service` use AMQP 1.0 (Azure Service Bus); on-prem used AMQP 0-9-1 (RabbitMQ). Azure SDK handles the difference but any un-upgraded SDK version breaks silently | Low | High | Both services use the `@azure/service-bus` SDK (AMQP 1.0 native); verified in Dockerfile build; CI Trivy scan catches stale SDK deps | Must re-verify on SDK upgrades |
| 6.7 | **Workload identity per-service OIDC** — each of the 3 Wave 2 service accounts (order-service, makeline-service, ai-service) needs its own federated credential. A missing or wrong `client-id` annotation causes a silent token exchange failure | Med | Med | All 3 SAs defined in `10-rbac.yaml` with `azure.workload.identity/client-id` annotation; `service_mesh_map.md 4.5` has token validation commands | Client IDs are Terraform outputs — must be kept in sync with helm values at each deploy |

---

## 7. Assessment-scope caveats (no live deployment)

| # | Note |
|---|---|
| 6.1 | No workloads are deployed; artifacts are validated (`helm lint`, `kubeconform`, `terraform validate`, `actionlint`, `docker build`, `trivy`) but not run against a live cluster. |
| 6.2 | Evidence is documented as *expected* command output per module rather than captured live screenshots  |
| 6.3 | Fixture values (hostnames, IPs, partner names, subscription IDs) are fictional but internally consistent across all artifacts  |

---

## 8. Top risks to watch (if this went live)

**Wave 1 — petclinic:**
1. **Post-write rollback (1.1)** — the genuine hard problem; mitigated by write-freeze + fix-forward criteria, not eliminated.
2. **Private DNS / FQDN chain (2.2, 2.1)** — a single misconfig silently breaks DB access *and* egress policy.
3. **Firewall bootstrap rules (2.4)** — easy to omit, blocks the whole cluster.
4. **Tetragon enforcement false positives (3.2)** — why every rule ships observe-first.

**Wave 2 — aks-store-demo (additional):**
5. **Service Bus dead-letter buildup (6.1)** — orders silently stranded; monitor `deadLetterMessageCount` from minute one of hypercare.
6. **Multi-service rollback (6.5)** — rewiring 3 managed services under incident pressure; fix-forward is explicitly preferred.
7. **Per-service OIDC client-id drift (6.7)** — Terraform outputs must be re-applied to helm values after any identity change.