# AKS Store Demo — Service Communication Map

**Environment:** Production AKS (`aks-store-demo` namespace)
**Companion docs:** `runbooks/aks_store_demo_cutover_runbook.md`, `kubernetes/aks-store-demo/network/`

---

## 1. Service dependency graph

> **Note on networking:** This deployment uses **Cilium CNI** (eBPF network policy + Hubble
> observability + Tetragon runtime security). There is **no service mesh** (no Istio/Linkerd
> sidecars, no mTLS control plane). Inter-service traffic is plain HTTP/AMQP, secured at the
> network layer by `NetworkPolicy` and `CiliumNetworkPolicy` objects.

```
  EXTERNAL TRAFFIC
  ─────────────────────────────────────────────────────
  store.aksmigrationlab.com          store-admin.aksmigrationlab.com
  (public, 50 RPS limit)             (VPN-only, 203.0.113.0/24)
         │ HTTPS 443                         │ HTTPS 443
         ▼                                   ▼
  ┌─────────────────────────────────────────────────────┐
  │               NGINX Ingress Controller               │
  │         (namespace: ingress-nginx)                   │
  └────────────────┬────────────────────────────────────┘
                   │                         │
       HTTP :8080  │                         │ HTTP :8081
                   ▼                         ▼
          ┌──────────────┐           ┌──────────────┐
          │  store-front │           │  store-admin │
          │  (Vue.js)    │           │  (Vue.js)    │
          └──────┬───────┘           └──────┬───────┘
                 │                          │
    POST :3000   │    GET :3002             │ GET :3002    GET :3001
                 │    ┌─────────────────────┤─────────────────────┐
                 │    │                     │                     │
                 ▼    ▼                     ▼                     ▼
       ┌──────────────────┐        ┌─────────────────┐  ┌─────────────────────┐
       │  order-service   │        │ product-service │  │  makeline-service   │
       │  (Node.js :3000) │        │  (Rust :3002)   │  │  (Go :3001)         │
       └────────┬─────────┘        └────────┬────────┘  └──────────┬──────────┘
                │                           │ HTTP :5001           │
                │ ENQUEUE                   ▼                      │ DEQUEUE
                │ AMQP 1.0 :5671   ┌──────────────────┐            │ AMQP 1.0 :5671
                │ (TLS, workload   │   ai-service     │            │ (TLS, workload
                │  identity auth)  │ (Python :5001)   │            │  identity auth)
                │                  │ [prod only]      │            │
                ▼                  └──────────────────┘            │
  ┌─────────────────────────────┐                                  │
  │    Azure Service Bus        │◄─────────────────────────────────┘
  │    orders queue             │
  │    (managed, Wave 2)        │
  └─────────────────────────────┘
       │ ← makeline-service dequeues from here (AMQP subscriber)
       │   after dequeue, writes fulfilled order to Cosmos DB
       │
  (dequeue is PULL-based: makeline-service subscribes to the queue,
   Service Bus delivers the message, makeline-service ACKs after write)
       │
       │ WRITE (after processing)
       ▼
  ┌────────────────────────────────┐     ┌──────────────────────────────┐
  │  Cosmos DB (MongoDB API)       │     │  Azure Cache for Redis       │
  │  orderdb.orders collection     │     │  (product-service cache)     │
  │  (managed, private endpoint)   │     │  TCP :6380 TLS               │
  └────────────────────────────────┘     └──────────────────────────────┘
                                                    ▲
                                                    │ GET/SET :6380
                                          product-service reads/writes
                                          product catalogue cache here

  ─────────────────────────────────────────────────────
  EGRESS (all pods via Azure Firewall + CiliumNetworkPolicy FQDN rules)
  ─────────────────────────────────────────────────────
  ai-service          → *.openai.azure.com        :443
  order-service       → *.servicebus.windows.net  :5671
  makeline-service    → *.servicebus.windows.net  :5671
  makeline-service    → *.mongo.cosmos.azure.com  :10255
  product-service     → Redis private endpoint    :6380  (CIDR 10.20.40.0/28)
  All pods            → kube-dns                  :53
```

### Dequeue flow explained

The queue is **not a push from Service Bus to makeline-service** — it is a **pull (subscribe)**:

1. `order-service` **enqueues** a new order message to the `orders` queue (AMQP SEND).
2. `makeline-service` runs a **persistent AMQP subscriber** — it holds an open connection to Service Bus and receives messages as they arrive (AMQP RECEIVE + SETTLE).
3. After successfully writing the order to Cosmos DB, makeline-service sends an **AMQP ACK (Complete)** back to Service Bus — the message is then deleted from the queue.
4. If the Cosmos DB write fails, makeline-service sends **AMQP ABANDON** — Service Bus redelivers up to `max_delivery_count: 5` times, then moves the message to the **dead-letter queue**.

This means: if makeline-service is down or Cosmos DB is unreachable, orders accumulate in the active queue (not lost). Monitor `activeMessageCount` and `deadLetterMessageCount` as described in 3 Edge 9/10.

---

## 2. Service-to-service edge table

Every row is one allowed traffic edge. Each row maps to a specific `NetworkPolicy` object in `kubernetes/aks-store-demo/network/`.

| # | Source | Destination | Port/Protocol | Governing NetworkPolicy | Direction |
|---|---|---|---|---|---|
| 1 | NGINX ingress namespace | `store-front` | TCP 8080 | `30-allow-ingress-controller.yaml` | Ingress |
| 2 | NGINX ingress namespace | `store-admin` | TCP 8081 | `30-allow-ingress-controller.yaml` | Ingress |
| 3 | `store-front` | `order-service` | TCP 3000 | `20-allow-intra-namespace.yaml` | Egress |
| 4 | `store-front` | `product-service` | TCP 3002 | `20-allow-intra-namespace.yaml` | Egress |
| 5 | `store-admin` | `product-service` | TCP 3002 | `20-allow-intra-namespace.yaml` | Egress |
| 6 | `store-admin` | `makeline-service` | TCP 3001 | `20-allow-intra-namespace.yaml` | Egress |
| 7 | `product-service` | `ai-service` | TCP 5001 | `20-allow-intra-namespace.yaml` | Egress |
| 8 | `order-service` | Azure Service Bus | TCP 5671 (AMQP/TLS) | `40-cilium-egress.yaml` (FQDN) | Egress |
| 9 | `makeline-service` | Azure Service Bus | TCP 5671 (AMQP/TLS) | `40-cilium-egress.yaml` (FQDN) | Egress |
| 10 | `makeline-service` | Cosmos DB | TCP 10255 (MongoDB API) | `40-cilium-egress.yaml` (FQDN) | Egress |
| 11 | `product-service` | Azure Redis | TCP 6380 (TLS) | `40-cilium-egress.yaml` (CIDR) | Egress |
| 12 | `ai-service` | Azure OpenAI | TCP 443 (HTTPS) | `40-cilium-egress.yaml` (FQDN) | Egress |
| 13 | All pods | kube-dns | UDP/TCP 53 | `10-allow-dns.yaml` | Egress |
| 14 | Azure Monitor agent | All pods (metrics scrape) | TCP 9090 (Prometheus) | Controlled by monitoring namespace policy | Ingress |

---

## 3. Service startup dependency order

Services must be **ready** (health check passing) before dependent services start. Kubernetes `spec.initContainers` or readinessProbe enforces this, but during initial deploy watch this sequence:

```
1. product-service   (no upstream dependencies)
2. ai-service        (no upstream in-namespace; waits for OpenAI externally)
3. order-service     (waits for Service Bus external)
4. makeline-service  (waits for Service Bus + Cosmos DB external)
5. store-front       (waits for product-service + order-service)
6. store-admin       (waits for product-service + makeline-service)
```

If deploying all at once via Helm (`--atomic`), Kubernetes will retry until all pods are ready. The `readinessProbe` on each service prevents traffic routing until the upstream connections (Service Bus, Cosmos DB) are established.

**Watch rollout:**
```bash
kubectl rollout status deployment/product-service -n aks-store-demo --timeout=120s
kubectl rollout status deployment/order-service   -n aks-store-demo --timeout=120s
kubectl rollout status deployment/store-front     -n aks-store-demo --timeout=180s
```
---


## 4. Debugging toolkit

### 4.1 Validate all NetworkPolicy edges (post-deploy check)
```bash
NS=aks-store-demo

# Test store-front → order-service (edge 3)
kubectl exec -n $NS -it deploy/store-front -- \
  wget -q -O- http://order-service:3000/health && echo "OK" || echo "BLOCKED"

# Test store-front → product-service (edge 4)
kubectl exec -n $NS -it deploy/store-front -- \
  wget -q -O- http://product-service:3002/health && echo "OK" || echo "BLOCKED"

# Test store-admin → makeline-service (edge 6)
kubectl exec -n $NS -it deploy/store-admin -- \
  wget -q -O- http://makeline-service:3001/health && echo "OK" || echo "BLOCKED"

# Test product-service → ai-service (edge 7)
kubectl exec -n $NS -it deploy/product-service -- \
  wget -q -O- http://ai-service:5001/health && echo "OK" || echo "BLOCKED"
```

### 4.2 Hubble flow inspection (Cilium)
```bash
# Watch all flows in namespace — see DROPs and FORWARDED in real time
hubble observe --namespace $NS --follow

# Isolate drops only
hubble observe --namespace $NS --verdict DROPPED --follow

# Show flows from a specific pod
hubble observe --namespace $NS --from-pod $NS/order-service-xxxxx --follow

# Check egress to Service Bus FQDN
hubble observe --namespace $NS --to-fqdn "*.servicebus.windows.net" --follow
```

### 4.3 Check NetworkPolicy coverage (which policies apply to a pod)
```bash
# List all NetworkPolicies and their podSelectors
kubectl get networkpolicy -n $NS -o wide

# Describe a specific policy
kubectl describe networkpolicy allow-intra-namespace-traffic -n $NS

# Check if a pod has all expected policies applied (via Cilium)
kubectl exec -n kube-system -it ds/cilium -- \
  cilium endpoint list | grep $NS
```

### 4.4 Managed service connectivity tests
```bash
# Service Bus AMQP reachability from within order-service pod
kubectl exec -n $NS -it deploy/order-service -- \
  nc -zv aksmigrationlab-prod-sb.servicebus.windows.net 5671 \
  && echo "SB reachable" || echo "SB BLOCKED"

# Cosmos DB reachability from makeline-service
kubectl exec -n $NS -it deploy/makeline-service -- \
  nc -zv <cosmos-account>.mongo.cosmos.azure.com 10255 \
  && echo "Cosmos reachable" || echo "Cosmos BLOCKED"

# Azure OpenAI reachability from ai-service
kubectl exec -n $NS -it deploy/ai-service -- \
  wget -q -O- https://aksmigrationlab-openai.openai.azure.com/ \
  && echo "OpenAI reachable" || echo "OpenAI BLOCKED"
```

### 4.5 Workload identity token validation
```bash
# Verify OIDC projected token is mounted
kubectl exec -n $NS -it deploy/order-service -- \
  ls /var/run/secrets/azure/tokens/azure-identity-token

# Verify token audience (should be api://AzureADTokenExchange)
kubectl exec -n $NS -it deploy/order-service -- \
  cat /var/run/secrets/azure/tokens/azure-identity-token \
  | cut -d. -f2 | base64 -d 2>/dev/null | jq .aud
```

---

## 5. Health endpoint reference

| Service | Health endpoint | Expected response |
|---|---|---|
| store-front | `GET :8080/health` | HTTP 200 |
| store-admin | `GET :8081/health` | HTTP 200 |
| order-service | `GET :3000/health` | HTTP 200 `{"status":"ok"}` |
| makeline-service | `GET :3001/health` | HTTP 200 |
| product-service | `GET :3002/health` | HTTP 200 |
| ai-service | `GET :5001/health` | HTTP 200 `{"status":"ok"}` |

---


