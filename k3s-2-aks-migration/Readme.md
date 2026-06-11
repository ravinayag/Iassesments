# Rancher → AKS Migration — Hands-On Assessment Submission

**Candidate:** Ravindran
**Role:** Kubernetes Engineer — Rancher to Managed Kubernetes Migration
**Primary workload:** `spring-projects/spring-petclinic` (Java/Spring Boot monolith)
**Secondary workload:** `Azure-Samples/aks-store-demo` (Microservice Architecture)
**Submission format:** Design + implementation artifacts (scripts, manifests, IaC, runbooks) with documented execution steps. Per agreement with the interview team, workloads are **not deployed live**; every artifact is production-correct and accompanied by exact run commands and expected results.

---

## 1. How to read this submission

This repository is a **repeatable migration package**, not a single demo. It is structured so a reader can:

1. Understand the source environment and the workload inventory (`/migration-assessment/discovery`).
2. Inspect the hardened container build (`/docker`).
3. Read production-grade Kubernetes (`Helm`) manifests and environment overlays (`/kubernetes`).
4. Review the CI/CD release automation (`/cicd`) and Terafom aks infrastructure-as-code (`/iac`).
5. Follow the cutover, rollback, and hypercare runbooks (`/runbooks`).
6. Read the architecture, risk documents (`/docs`).


 No environment is currently deployed — neither on-premises nor on AKS. Instead of screenshots from a live cluster, each module provides the exact commands you would run, along with the expected output those commands produce. This gives everything needed to verify the work: run the command on a real cluster and confirm the output matches. The documentation is written so it can be picked up and executed as-is once the environment is available.

---

## 2. Reference Scenario Fixture (single source of truth)


**Migration pattern for petclinic/aks-store-demo:** `replatform` (containerize + externalize config + managed DB), database moves `rehost → managed PaaS`.


| Element | On-Prem (Rancher / K3s source) | AKS (target) |
|---|---|---|
| Workload | Spring PetClinic monolith, Store-demo micro service | same |
| Namespace | `petclinic`, `aks-store-demo` | `petclinic`, `aks-store-demo` |
| Public hostname | `petclinic.onprem.local`, `store.onprem.local` | `petclinic.aksmigrationlab.com`, `store.aksmigrationlab.com`  |
| Ingress class (primary) | `nginx` | `nginx` (AKS app routing) |
| Ingress class (comparison) | `haproxy` | `haproxy` |
| Container registry | Harbor `registry.onprem.local` | ACR `aksmigrationlab.azurecr.io` |
| Image | `registry.onprem.local/petclinic:1.0.0`, `aksmigrationlab.azurecr.io/aks-store-demo/store-admin`, `aksmigrationlab.azurecr.io/aks-store-demo/ai-service`, `ghcr.io/azure-samples/aks-store-demo/makeline-service` | `aksmigrationlab.azurecr.io/petclinic:1.0.0` `aksmigrationlab.azurecr.io/aks-store-demo/store-admin`, `aksmigrationlab.azurecr.io/aks-store-demo/ai-service`, `ghcr.io/azure-samples/aks-store-demo/makeline-service`,   |
| Database | self-managed MySQL `mysql.petclinic.svc.cluster.local:3306`, `mongodb:27017` | Azure Database for MySQL Flexible Server `petclinic-mysql.privatelink.mysql.database.azure.com:3306`, `privatelink.mongo.cosmos.azure.com`,`privatelink.redis.cache.windows.net` |
| Approved partner API (egress allow) | `partner-api.aksmigrationlab.com:443` | same |
| Denied egress (negative test) | `blocked.exdomain.com:443` | same |
| Secrets backend | Kubernetes Secrets | Azure Key Vault + Secret Store CSI / workload identity |
| CNI | (source: default) | Azure CNI **powered by Cilium** |
| Node pools | n/a | `system` (taints) + `user` (workloads), autoscaling |

---

## 3. Repository Structure

```
/candidate-repo
├── README.md                          ← this file (index )
├── migration-assessment/
│   └── discovery/
│       ├── k8s_inventory_crawler.py    ← Module 1: ADDM-style crawler
│       ├── workload_inventory.json    ( NA - Since no LAB environment)
│       ├── workload_inventory.csv    ( NA - Since no LAB environment)      
│       ├── dependency_summary.md     ( NA  - Since no LAB environment)
│       ├── network_flows.csv       ( NA  - Since no LAB environment)
│       └── migration_waves.csv     ( NA - Since no LAB environment)
├── docker/petclinic                           ← Module 2:
│    |     ├── Dockerfile                      ← multi-stage, non-root
│    |     └── docker-compose.onprem.yml
     └────/aks-store-demo/
           ├── store-front/Dockerfile       ← nginx:non-root; npm ci
           ├── store-admin/Dockerfile       ← same pattern, port 8081
           ├── order-service/Dockerfile     ← multi-stage (was single-stage upstream); node user UID 1000
           ├── makeline-service/Dockerfile  ← CGO_ENABLED=0 -trimpath -s -w → distroless:nonroot
           ├── product-service/Dockerfile   ← musl static binary → distroless:nonroot (no apt-get)
           ├── ai-service/Dockerfile        ← venv isolation; appuser UID 1000
           ├── docker-compose.prod.yml      ← ACR images + Azure managed services; no RabbitMQ/MongoDB
           ├── docker-compose.local.yml     ← builds from source + local RabbitMQ/MongoDB + simulators
           └── .env.example                 ← secrets template for prod compose
├── kubernetes/petclinic
│   |           ├── base/                           ← Module 3: ns, sa, deploy, svc, cm, secret-tmpl
│   |           ├── ingress/                        ← Module 4: nginx + haproxy
│   |           ├── network/                        ← Module 5: default-deny + CiliumNetworkPolicy
│   |           ├── security/                       ← podSecurity, RBAC, securityContext
│   |           ├── hpa-pdb/                        ← HPA + PodDisruptionBudget
│   |           ├── tetragon/                       ← Module 6: TracingPolicy
│   |           └── helm/                           ← onprem / nonprod-aks / prod-aks overlays
|   └────────/aks-store-demo
|               ├── base/                           ← Module 3: ns, sa, deploy, svc, cm, secret-tmpl
|               ├── ingress/                        ← Module 4: nginx + haproxy
|               ├── network/                        ← Module 5: default-deny + CiliumNetworkPolicy
|               ├── security/                       ← podSecurity, RBAC, securityContext
|               ├── hpa-pdb/                        ← HPA + PodDisruptionBudget
|               ├── tetragon/                       ← Module 6: TracingPolicy
|               └── helm/                           ← onprem / nonprod-aks / prod-aks overlays
├── cicd/
│   └── github-actions-aks.yml          ← Module 8: build → scan → push → deploy (gated)
├── iac/
│   └── terraform/  (or bicep/)         ← Module 7: AKS + Cilium + ACR + Key Vault
├── runbooks/
│   ├── rancher_to_aks_cutover_runbook.md   ← Module 9
│   ├── rollback_plan.md
│   └── hypercare_plan.md
└── docs/
    ├── architecture.md
    ├── test_evidence.md      ( NA - Since no LAB environment)
    ├── known_risks.md
    └── migration_factory.md               
```

---


## 4. Migration Approach (the narrative)

1. **Discover** — crawl the source Rancher/K3s cluster, classify every dependency (ingress, service-to-service, database, partner API, secrets), and identify blockers.
2. **Group into waves** — petclinic is wave 1 (low dependency fan-out, single managed DB) to prove the factory before riskier workloads.
3. **Replatform** — harden the container, externalize all config to ConfigMaps/Secrets/Key Vault, point at managed MySQL.
4. **Secure by default** — default-deny NetworkPolicy, explicit Cilium egress allowlist (managed DB + partner FQDN only), non-root pods, Pod Security.
5. **Observe** — Tetragon TracingPolicy watches process exec + outbound connections; events feed hypercare triage.
6. **Automate** — GitHub Actions builds, scans (Trivy), pushes to ACR, deploys via Helm with a manual production gate and a one-command rollback.
7. **Cut over** — DNS TTL lowered ahead of time, blue/green with validation gates, documented rollback at every step.
8. **Hypercare** — dashboards, escalation rules, ownership model for the first stabilization window.

---

## 5. Validate without deploying - example

| Artifact | Validation command | Proves |
|---|---|---|
| Crawler | `python3 k8s_inventory_crawler.py --input ./sample-manifests`  **or** execute `./collect_source_state.sh --outdir ./collects_source` and `python3 k8s_inventory_crawler.py --input ./collects_source/raw --outdir ./discovery`| Collect and Parses YAML, emits correct JSON/CSV's |
| Dockerfile | `docker build -t petclinic:1.0.0 -f docker/Dockerfile .` | Multi-stage build succeeds, non-root |
| K8s manifests | `kubectl apply --dry-run=client -k kubernetes/base/...` / `kubeconform` | Schema-valid, no secrets committed |
| Helm | `helm template . --values values-prod-aks.yaml \| kubeconform` | Renders cleanly per overlay |
| Terraform | `terraform init && terraform validate && terraform plan` | Valid AKS+Cilium+ACR plan |
| CI/CD | `actionlint github-actions-aks.yml` | Workflow syntax valid, gates present |

---

## 6. Assumptions & Scope Boundaries

- No live Azure subscription is consumed; AKS IaC is `validate`/`plan`-clean and defended by design.
- Primary workload (petclinic) is fully built out. Multi-service migration (AKS Store Demo) is addressed conceptually in `migration_factory.md` to show repeatability.
- Tetragon and Cilium are specified with exact install commands and policy manifests; event capture is described as expected output rather than live telemetry.
- All hostnames, IPs, and partner names are fictional but internally consistent.