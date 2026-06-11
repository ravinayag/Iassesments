# Dependency Summary — PetClinic Workload (Module 1, Task 1.3)

**Source cluster:** Rancher/K3s on-prem
**Namespace:** `petclinic`
**Generated from:** `k8s_inventory_crawler.py` → `dependency_edges.csv`, cross-checked against `provenance.csv`
**Fixture:** see README §2. Target domain `aksmigrationlab.com`, ACR `aksmigrationlab.azurecr.io`.

This document classifies every dependency the crawler discovered into the seven required classes (ingress, service-to-service, database, message-queue, filesystem, external-api, secrets), states the migration treatment for each, and lists blockers carried into the wave plan.

---

## 1. Workloads in scope

| Workload | Kind | Provenance | Migration pattern |
|---|---|---|---|
| `petclinic-web` | Deployment | helm / kubectl-apply | **replatform** (containerized, externalize config) |
| `petclinic-worker` | Deployment | helm / kubectl-apply | **replatform** |
| `petclinic-nightly-report` | CronJob | kubectl-apply | **replatform** |
| `mysql` | StatefulSet | kubectl-apply | **replatform → retire in-cluster DB** (move to Azure MySQL Flexible Server) |

---

## 2. Dependency classification

| Class | Source → Target | Port/Proto | Scope | Target-state treatment |
|---|---|---|---|---|
| **ingress** | `nginx` → `petclinic/petclinic-web` (source host `petclinic.onprem.local`) | HTTPS 443→8080 | external | NGINX ingress on AKS; host cut over to `petclinic.aksmigrationlab.com`, TLS via cert-manager/Key Vault |
| **database** | `petclinic-web` → `mysql:3306` | TCP 3306 | internal | Re-point to `petclinic-mysql.privatelink.mysql.database.azure.com:3306` (PaaS) |
| **database** | `petclinic-worker` → `mysql:3306` | TCP 3306 | internal | same managed endpoint |
| **database** | `petclinic-nightly-report` → `mysql:3306` | TCP 3306 | internal | same managed endpoint |
| **message-queue** | `petclinic-worker` → `rabbitmq:5672` | TCP 5672 (AMQP) | internal | Keep in-cluster RabbitMQ on AKS *or* replatform to Azure Service Bus (decision in `migration_decisions.md`) |
| **external-api** | `petclinic-web` → `partner-api.aksmigrationlab.com` | TCP 443 | external | **Allowed egress** — explicit FQDN in CiliumNetworkPolicy (Module 5) |
| **external-api** | `petclinic-nightly-report` → `partner-api.aksmigrationlab.com` | TCP 443 | external | same allowlist entry |
| **filesystem** | `mysql` → PVC `mysql-data` (10Gi RWO) | — | internal | Eliminated by move to managed MySQL; no PVC on AKS |
| **secrets** | `petclinic-web`, `-worker`, `mysql`, `-report` → `petclinic-db-secret` | — | internal | Migrate to Azure Key Vault + Secret Store CSI / workload identity |
| **service-to-service** | none beyond DB/MQ above | — | — | n/a (monolith; no microservice mesh) |

> Honest note: petclinic has no pure service-to-service calls beyond its DB and queue. That is expected for a monolith and is itself a finding — it keeps wave 1 low-risk.

---

## 3. Dependency diagram (source state)

> This shows the **on-prem source** topology (host `petclinic.onprem.local`, in-cluster MySQL with PVC). The target-state equivalent is described below the diagram.

```mermaid
flowchart LR
    user([External user]) -->|HTTPS petclinic.onprem.local| ing[NGINX Ingress]
    ing --> web[petclinic-web]

    web -->|TCP 3306| db[(mysql StatefulSet + PVC)]
    worker[petclinic-worker] -->|TCP 3306| db
    report[petclinic-nightly-report CronJob] -->|TCP 3306| db

    worker -->|AMQP 5672| mq[(rabbitmq)]

    web -->|HTTPS 443 ALLOWED| partner[partner-api.aksmigrationlab.com]
    report -->|HTTPS 443 ALLOWED| partner

    web -. secretRef .-> sec[[petclinic-db-secret]]
    worker -. secretRef .-> sec
    db -. secretRef .-> sec
    report -. secretRef .-> sec

    classDef ext fill:#fde,stroke:#933;
    classDef store fill:#eef,stroke:#339;
    class partner,user ext;
    class db,mq,sec store;
```

Target-state equivalent: ingress host becomes `petclinic.aksmigrationlab.com`, the `mysql` node collapses into the managed Azure endpoint (no PVC), and `petclinic-db-secret` is sourced from Key Vault.

---

## 4. Migration blockers (Task 1.4)

| Workload | Blocker | Risk | Remediation |
|---|---|---|---|
| `mysql` | Stateful PVC `mysql-data` (10Gi) | **high** | Replatform to Azure MySQL Flexible Server; migrate data via dump/restore or DMS |
| `mysql` | `securityContext` unset (may run as root) | medium | Eliminated by retiring in-cluster DB; n/a post-migration |
| `petclinic-worker` | Image tag `:latest` | medium | Pin to semver, retag to `aksmigrationlab.azurecr.io/petclinic-worker:1.0.0` |
| all images | Sourced from `registry.onprem.local` | medium | Re-host images in ACR `aksmigrationlab.azurecr.io`; update pull secrets/identity |
| `petclinic-db-secret` | Plaintext secret on source cluster | medium | Move to Key Vault; never commit values (crawler redacts by default) |

---

## 5. Egress allowlist derived for Module 5

From the external-api and database edges, the approved outbound set is:

| Destination | Port | Justification |
|---|---|---|
| `petclinic-mysql.privatelink.mysql.database.azure.com` | 3306 | application database (managed) |
| `partner-api.aksmigrationlab.com` | 443 | approved partner billing/report API |
| (in-cluster) `rabbitmq.petclinic.svc` | 5672 | message queue, if kept in-cluster |

Everything else (e.g. `blocked.example.com:443`) is **denied** by default — this is the negative test in the egress matrix.

---

## 6. Feeds into

- `network_flows.csv` — the flow matrix (allowed/denied) for the Cilium policy.
- `migration_waves.csv` — petclinic is **wave 1** (single managed DB, no service mesh, low fan-out).
- `kubernetes/network/` (Module 5) — the allowlist above becomes the CiliumNetworkPolicy egress rules.