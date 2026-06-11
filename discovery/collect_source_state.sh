#!/usr/bin/env bash
# =============================================================================
# collect_source_state.sh  —  Module 1, Task 1.1/1.2 (pre-crawler)
#
# When there is NO source manifest repo (the common brownfield case), this
# script harvests the live Rancher/K3s cluster into YAML that the
# k8s_inventory_crawler.py can parse, AND it determines HOW each workload was
# deployed so you know where the real source-of-truth lives:
#
#     helm              -> source lives in a chart; capture `helm get manifest/values`
#     kubectl-apply     -> source is the last-applied manifest annotation
#     rancher-fleet     -> source lives in a GitOps repo (Fleet)
#     rancher-catalog   -> deployed via legacy Rancher app/catalog
#     unknown/kustomize  -> no runtime marker; treat as imperative or kustomize
#
# Output layout (feeds the crawler):
#     <outdir>/
#       raw/all-workloads.yaml        kubectl dump of deploy/sts/ds/cronjob/job
#       raw/all-config.yaml           svc/ingress/cm/pvc/sa/netpol (+ redacted secrets)
#       helm/<ns>__<release>.manifest.yaml   clean rendered source per Helm release
#       helm/<ns>__<release>.values.yaml     effective values per Helm release
#       provenance.csv                deployment method per workload
#       collection_summary.md         human-readable discovery summary
#
# Then run:
#     python k8s_inventory_crawler.py --input <outdir>/raw --outdir ./discovery
#
# Requirements: kubectl (context already pointed at SOURCE cluster), jq.
#               helm is optional but recommended.
#
# Safety: secret VALUES are redacted by default (keys are preserved so the
#         crawler still maps secret references). Pass --include-secret-values
#         only in an isolated lab.
# =============================================================================
set -euo pipefail

# --------------------------- configuration ---------------------------------- #
OUTDIR="./source-state"
NAMESPACES=""                 # empty = all namespaces (-A); else comma list
REDACT_SECRETS="true"
WORKLOAD_KINDS="deployments,statefulsets,daemonsets,cronjobs,jobs,replicasets"
CONFIG_KINDS="services,ingresses,configmaps,persistentvolumeclaims,serviceaccounts,networkpolicies"

usage() {
  cat <<EOF
Usage: $0 [--outdir DIR] [--namespaces ns1,ns2] [--include-secret-values]

  --outdir DIR              output directory (default: ./source-state)
  --namespaces ns1,ns2      restrict to these namespaces (default: all)
  --include-secret-values   do NOT redact Secret data (lab use only)
EOF
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --outdir) OUTDIR="$2"; shift 2;;
    --namespaces) NAMESPACES="$2"; shift 2;;
    --include-secret-values) REDACT_SECRETS="false"; shift;;
    -h|--help) usage;;
    *) echo "Unknown arg: $1"; usage;;
  esac
done

# --------------------------- preflight -------------------------------------- #
command -v kubectl >/dev/null 2>&1 || { echo "FATAL: kubectl not found"; exit 2; }
command -v jq      >/dev/null 2>&1 || { echo "FATAL: jq not found";      exit 2; }
HELM_OK="false"
command -v helm >/dev/null 2>&1 && HELM_OK="true" || echo "WARN: helm not found - Helm source capture skipped"

CTX="$(kubectl config current-context 2>/dev/null || echo unknown)"
echo ">> Collecting from context: ${CTX}"
echo ">> Output dir: ${OUTDIR}"
mkdir -p "${OUTDIR}/raw" "${OUTDIR}/helm"

# namespace selector for kubectl
if [[ -n "${NAMESPACES}" ]]; then
  NS_FLAGS=()
  IFS=',' read -ra _ns <<< "${NAMESPACES}"
  # we collect per-namespace below; keep list for loops
else
  _ns=()  # populated from cluster
fi
if [[ ${#_ns[@]} -eq 0 ]]; then
  mapfile -t _ns < <(kubectl get ns -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' \
      | grep -Ev '^(kube-system|kube-public|kube-node-lease|cattle-system|fleet-system)$' || true)
fi
echo ">> Namespaces in scope: ${_ns[*]}"

# --------------------------- 1) raw workload + config dump ------------------ #
# A single -A dump is simplest for the crawler (it handles kind:List).
echo ">> Dumping workloads -> raw/all-workloads.yaml"
kubectl get ${WORKLOAD_KINDS} -A -o yaml > "${OUTDIR}/raw/all-workloads.yaml"

echo ">> Dumping config objects -> raw/all-config.yaml"
# secrets handled separately so we can redact
NON_SECRET_CONFIG="${CONFIG_KINDS}"
kubectl get ${NON_SECRET_CONFIG} -A -o yaml > "${OUTDIR}/raw/all-config.yaml"

echo ">> Dumping secrets (redact=${REDACT_SECRETS}) -> raw/secrets.yaml"
if [[ "${REDACT_SECRETS}" == "true" ]]; then
  kubectl get secrets -A -o json \
    | jq '(.items[] | select(.data != null) | .data) |= with_entries(.value = "REDACTED")' \
    | kubectl create -f - --dry-run=client -o yaml 2>/dev/null \
    > "${OUTDIR}/raw/secrets.yaml" || \
    kubectl get secrets -A -o json \
      | jq '(.items[] | select(.data != null) | .data) |= with_entries(.value="REDACTED")' \
      > "${OUTDIR}/raw/secrets.yaml"
else
  kubectl get secrets -A -o yaml > "${OUTDIR}/raw/secrets.yaml"
fi

# --------------------------- 2) Helm source capture ------------------------- #
if [[ "${HELM_OK}" == "true" ]]; then
  echo ">> Enumerating Helm releases"
  helm list -A -o json > "${OUTDIR}/helm/_releases.json" || echo "[]" > "${OUTDIR}/helm/_releases.json"
  jq -r '.[] | "\(.namespace) \(.name)"' "${OUTDIR}/helm/_releases.json" | while read -r ns rel; do
    [[ -z "${ns}" ]] && continue
    echo "   - helm release ${ns}/${rel}: capturing manifest + values"
    helm get manifest "${rel}" -n "${ns}" > "${OUTDIR}/helm/${ns}__${rel}.manifest.yaml" 2>/dev/null || true
    helm get values  "${rel}" -n "${ns}" -a > "${OUTDIR}/helm/${ns}__${rel}.values.yaml"  2>/dev/null || true
  done
fi

# --------------------------- 3) provenance detection ------------------------ #
# Decide, per workload, HOW it was deployed using runtime labels/annotations.
echo ">> Detecting deployment method per workload -> provenance.csv"
echo "namespace,kind,name,method,helm_release,source_of_truth" > "${OUTDIR}/provenance.csv"

kubectl get ${WORKLOAD_KINDS} -A -o json | jq -r '
  .items[] |
  {
    ns:   .metadata.namespace,
    kind: .kind,
    name: .metadata.name,
    helm_release: (.metadata.annotations["meta.helm.sh/release-name"] // ""),
    managed_by:   (.metadata.labels["app.kubernetes.io/managed-by"] // ""),
    last_applied: (if (.metadata.annotations["kubectl.kubernetes.io/last-applied-configuration"]) then "yes" else "" end),
    fleet:        (.metadata.annotations["objectset.rio.cattle.io/id"] // .metadata.labels["objectset.rio.cattle.io/hash"] // ""),
    rancher_app:  (.metadata.labels["io.cattle.field/appId"] // "")
  } |
  (
    if   (.helm_release != "" or .managed_by == "Helm") then ["helm", .helm_release, "helm chart (helm get manifest/values)"]
    elif (.fleet != "")        then ["rancher-fleet", "", "Fleet GitOps repo"]
    elif (.rancher_app != "")  then ["rancher-catalog", "", "Rancher catalog/app"]
    elif (.last_applied == "yes") then ["kubectl-apply", "", "last-applied-configuration annotation"]
    else ["unknown/kustomize", "", "no runtime marker - imperative or kustomize"]
    end
  ) as $m |
  [.ns, .kind, .name, $m[0], $m[1], $m[2]] | @csv
' >> "${OUTDIR}/provenance.csv"

# --------------------------- 4) summary ------------------------------------- #
echo ">> Writing collection_summary.md"
TOTAL=$(($(wc -l < "${OUTDIR}/provenance.csv") - 1))
{
  echo "# Source State Collection Summary"
  echo
  echo "- Cluster context: \`${CTX}\`"
  echo "- Collected: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "- Workloads discovered: ${TOTAL}"
  echo "- Secret values redacted: ${REDACT_SECRETS}"
  echo
  echo "## Deployment method breakdown"
  echo
  echo "| Method | Count |"
  echo "|---|---|"
  tail -n +2 "${OUTDIR}/provenance.csv" | awk -F',' '{gsub(/"/,"",$4); print $4}' \
    | sort | uniq -c | awk '{printf "| %s | %s |\n", $2, $1}'
  echo
  echo "## What this means for migration"
  echo
  echo "- **helm**: rehost the chart; re-point image registry to \`aksmigrationlab.azurecr.io\` and DB to Azure MySQL via values overlay."
  echo "- **kubectl-apply**: reconstruct manifests from the dump in \`raw/\`; bring under Helm/Kustomize for AKS."
  echo "- **rancher-fleet**: locate the Fleet Git repo - that is the real source of truth, not the cluster."
  echo "- **rancher-catalog / unknown**: highest risk - no clean source; rebuild manifests from \`raw/\` and validate against running pods."
  echo
  echo "## Next step"
  echo
  echo '```'
  echo "python k8s_inventory_crawler.py --input ${OUTDIR}/raw --outdir ./discovery"
  echo '```'
} > "${OUTDIR}/collection_summary.md"

echo
echo ">> DONE. Review ${OUTDIR}/provenance.csv and ${OUTDIR}/collection_summary.md"
echo ">> Feed the crawler:  python k8s_inventory_crawler.py --input ${OUTDIR}/raw --outdir ./discovery"