#!/usr/bin/env python3
"""
k8s_inventory_crawler.py  —  ADDM-style Kubernetes workload discovery crawler
Module 1: Rancher/K3s -> AKS migration assessment.

Parses a directory of Kubernetes YAML manifests OR a `kubectl get ... -o yaml`
dump (via stdin) and produces:
    - workload_inventory.json   (full structured inventory)
    - workload_inventory.csv    (flat, one row per workload)
    - dependency_edges.csv      (classified dependency graph edges)

Dependency classes detected:
    ingress | service-to-service | database | message-queue |
    filesystem | external-api | secrets

Source fixture (single source of truth — keep in sync with README §2):
    source host    : petclinic.onprem.local
    source registry: registry.onprem.local
    target host    : petclinic.aksmigrationlab.com
    target registry: aksmigrationlab.azurecr.io
    approved egress: partner-api.aksmigrationlab.com:443
    denied  egress : blocked.example.com:443
    database       : mysql.petclinic.svc.cluster.local:3306  ->
                     petclinic-mysql.privatelink.mysql.database.azure.com:3306

Usage:
    # From a directory of manifests
    python k8s_inventory_crawler.py --input ./sample-manifests --outdir .

    # From a live-cluster dump
    kubectl get deploy,sts,ds,svc,ingress,cm,secret,pvc,sa,netpol \
        -A -o yaml | python k8s_inventory_crawler.py --stdin --outdir .

Dependencies:
    pip install pyyaml
"""

from __future__ import annotations

import argparse
import csv
import json
import re
import sys
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional

try:
    import yaml
except ImportError:
    sys.stderr.write("ERROR: PyYAML is required. Run: pip install pyyaml\n")
    sys.exit(2)


# --------------------------------------------------------------------------- #
# Heuristics for dependency classification
# --------------------------------------------------------------------------- #

WORKLOAD_KINDS = {"Deployment", "StatefulSet", "DaemonSet", "ReplicaSet", "Job", "CronJob"}

DB_HINTS = re.compile(
    r"(jdbc|mysql|postgres|postgresql|mariadb|mongodb|oracle|sqlserver|"
    r"datasource|db_host|database_url|db_url|_db_|\bdb\b)",
    re.IGNORECASE,
)
DB_PORTS = {3306: "MySQL", 5432: "PostgreSQL", 1433: "SQLServer", 27017: "MongoDB", 1521: "Oracle"}

MQ_HINTS = re.compile(r"(rabbitmq|amqp|kafka|broker|servicebus|nats|redis_stream)", re.IGNORECASE)
MQ_PORTS = {5672: "AMQP/RabbitMQ", 9092: "Kafka", 4222: "NATS"}

SECRET_HINTS = re.compile(r"(password|passwd|secret|token|api[_-]?key|credential|private[_-]?key)", re.IGNORECASE)

URL_RE = re.compile(r"https?://([a-zA-Z0-9._\-]+)(?::(\d+))?", re.IGNORECASE)
# host:port without scheme, e.g. mysql.petclinic.svc.cluster.local:3306
HOSTPORT_RE = re.compile(r"\b([a-zA-Z0-9][a-zA-Z0-9._\-]*\.[a-zA-Z0-9._\-]+):(\d{2,5})\b")

INTERNAL_SUFFIXES = (".svc", ".svc.cluster.local", ".cluster.local", ".onprem.local")


# --------------------------------------------------------------------------- #
# Loading
# --------------------------------------------------------------------------- #

def load_documents(args: argparse.Namespace) -> List[Dict[str, Any]]:
    """Load all YAML docs from --stdin or --input directory. Flattens List items."""
    raw_docs: List[Dict[str, Any]] = []

    def ingest(stream: str) -> None:
        for doc in yaml.safe_load_all(stream):
            if not isinstance(doc, dict):
                continue
            if doc.get("kind") == "List" and isinstance(doc.get("items"), list):
                for item in doc["items"]:
                    if isinstance(item, dict):
                        raw_docs.append(item)
            else:
                raw_docs.append(doc)

    if args.stdin:
        ingest(sys.stdin.read())
    else:
        root = Path(args.input)
        if not root.exists():
            sys.stderr.write(f"ERROR: input path not found: {root}\n")
            sys.exit(2)
        files = sorted(root.rglob("*.y*ml")) if root.is_dir() else [root]
        for f in files:
            try:
                ingest(f.read_text(encoding="utf-8"))
            except Exception as exc:  # noqa: BLE001
                sys.stderr.write(f"WARN: skipping {f}: {exc}\n")
    return raw_docs


# --------------------------------------------------------------------------- #
# Extraction helpers
# --------------------------------------------------------------------------- #

def pod_template(doc: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    """Return the pod spec for any workload kind, handling CronJob nesting."""
    spec = doc.get("spec", {}) or {}
    if doc.get("kind") == "CronJob":
        spec = (spec.get("jobTemplate", {}) or {}).get("spec", {}) or {}
    tmpl = (spec.get("template", {}) or {}).get("spec", {}) or {}
    return tmpl or None


def extract_containers(podspec: Dict[str, Any]) -> List[Dict[str, Any]]:
    out = []
    for c in (podspec.get("containers", []) or []) + (podspec.get("initContainers", []) or []):
        out.append(c)
    return out


def env_pairs(container: Dict[str, Any]) -> List[Dict[str, Any]]:
    """Return env entries as {name, value, from_secret, from_configmap}."""
    pairs = []
    for e in container.get("env", []) or []:
        name = e.get("name", "")
        value = e.get("value")
        vf = e.get("valueFrom", {}) or {}
        from_secret = "secretKeyRef" in vf
        from_cm = "configMapKeyRef" in vf
        pairs.append(
            {
                "name": name,
                "value": value,
                "from_secret": from_secret,
                "from_configmap": from_cm,
                "ref": (
                    vf.get("secretKeyRef", {}).get("name")
                    if from_secret
                    else vf.get("configMapKeyRef", {}).get("name")
                    if from_cm
                    else None
                ),
            }
        )
    return pairs


def classify_endpoint(host: str) -> str:
    """internal (in-cluster / onprem) vs external."""
    h = host.lower()
    if any(h.endswith(s) or s.strip(".") in h for s in INTERNAL_SUFFIXES):
        return "internal"
    if "." not in h:  # bare service name
        return "internal"
    return "external"


# --------------------------------------------------------------------------- #
# Per-document processing
# --------------------------------------------------------------------------- #

def process_workload(doc: Dict[str, Any]) -> Dict[str, Any]:
    meta = doc.get("metadata", {}) or {}
    ns = meta.get("namespace", "default")
    name = meta.get("name", "<unknown>")
    podspec = pod_template(doc) or {}
    containers = extract_containers(podspec)

    images, ports, env_all, cm_refs, secret_refs = [], [], [], set(), set()
    probes = {"liveness": False, "readiness": False}
    runs_as_root = None
    pod_sc = podspec.get("securityContext", {}) or {}

    for c in containers:
        if c.get("image"):
            images.append(c["image"])
        for p in c.get("ports", []) or []:
            if p.get("containerPort"):
                ports.append(int(p["containerPort"]))
        env_all.extend(env_pairs(c))
        if c.get("livenessProbe"):
            probes["liveness"] = True
        if c.get("readinessProbe"):
            probes["readiness"] = True
        c_sc = c.get("securityContext", {}) or {}
        run_as_non_root = c_sc.get("runAsNonRoot", pod_sc.get("runAsNonRoot"))
        run_as_user = c_sc.get("runAsUser", pod_sc.get("runAsUser"))
        if run_as_non_root is True or (isinstance(run_as_user, int) and run_as_user != 0):
            runs_as_root = False
        elif run_as_non_root is False or run_as_user == 0:
            runs_as_root = True

    for ref in (e["ref"] for e in env_all if e["from_secret"] and e["ref"]):
        secret_refs.add(ref)
    for ref in (e["ref"] for e in env_all if e["from_configmap"] and e["ref"]):
        cm_refs.add(ref)
    for v in podspec.get("volumes", []) or []:
        if v.get("secret"):
            secret_refs.add(v["secret"].get("secretName", ""))
        if v.get("configMap"):
            cm_refs.add(v["configMap"].get("name", ""))

    pvcs = [
        v["persistentVolumeClaim"]["claimName"]
        for v in podspec.get("volumes", []) or []
        if v.get("persistentVolumeClaim")
    ]

    return {
        "kind": doc.get("kind"),
        "namespace": ns,
        "name": name,
        "images": images,
        "ports": sorted(set(ports)),
        "service_account": podspec.get("serviceAccountName", "default"),
        "env": env_all,
        "configmap_refs": sorted(cm_refs - {""}),
        "secret_refs": sorted(secret_refs - {""}),
        "pvcs": pvcs,
        "probes": probes,
        "runs_as_root": runs_as_root,
        "replicas": (doc.get("spec", {}) or {}).get("replicas"),
    }


def process_ingress(doc: Dict[str, Any]) -> List[Dict[str, Any]]:
    meta = doc.get("metadata", {}) or {}
    ns = meta.get("namespace", "default")
    spec = doc.get("spec", {}) or {}
    ic = spec.get("ingressClassName") or (meta.get("annotations", {}) or {}).get(
        "kubernetes.io/ingress.class", ""
    )
    tls_hosts = {h for t in spec.get("tls", []) or [] for h in (t.get("hosts", []) or [])}
    rules = []
    for r in spec.get("rules", []) or []:
        host = r.get("host", "*")
        for p in ((r.get("http", {}) or {}).get("paths", []) or []):
            backend = p.get("backend", {}) or {}
            svc = backend.get("service", {}) or backend
            rules.append(
                {
                    "namespace": ns,
                    "host": host,
                    "path": p.get("path", "/"),
                    "service": svc.get("name", backend.get("serviceName", "?")),
                    "ingress_class": ic or "default",
                    "tls": host in tls_hosts,
                }
            )
    return rules


def derive_dependencies(workloads: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    """Walk env values + ports to emit classified dependency edges."""
    edges: List[Dict[str, Any]] = []

    for w in workloads:
        src = f"{w['namespace']}/{w['name']}"

        # secrets
        for s in w["secret_refs"]:
            edges.append({"source": src, "target": s, "class": "secrets",
                          "detail": "secret reference", "scope": "internal"})

        # filesystem
        for pvc in w["pvcs"]:
            edges.append({"source": src, "target": pvc, "class": "filesystem",
                          "detail": "PVC mount", "scope": "internal"})

        # port-based DB / MQ hints on the workload's own listening ports are weak;
        # the strong signal is env values -> walk them.
        for e in w["env"]:
            blob = f"{e['name']}={e['value'] or ''}"

            # explicit host:port or URL in the value
            found_endpoints = []
            for m in URL_RE.finditer(e["value"] or ""):
                found_endpoints.append((m.group(1), m.group(2)))
            for m in HOSTPORT_RE.finditer(e["value"] or ""):
                found_endpoints.append((m.group(1), m.group(2)))

            for host, port in found_endpoints:
                port_i = int(port) if port else None
                scope = classify_endpoint(host)
                if port_i in DB_PORTS or DB_HINTS.search(blob):
                    klass, detail = "database", f"{DB_PORTS.get(port_i, 'DB')} via {e['name']}"
                elif port_i in MQ_PORTS or MQ_HINTS.search(blob):
                    klass, detail = "message-queue", f"{MQ_PORTS.get(port_i, 'MQ')} via {e['name']}"
                elif scope == "external":
                    klass, detail = "external-api", f"egress via {e['name']}"
                else:
                    klass, detail = "service-to-service", f"in-cluster via {e['name']}"
                edges.append({"source": src,
                              "target": f"{host}:{port}" if port else host,
                              "class": klass, "detail": detail, "scope": scope})

            # value-less DB hint (e.g. SPRING_DATASOURCE_URL templated elsewhere)
            if not found_endpoints and DB_HINTS.search(e["name"]):
                edges.append({"source": src, "target": "<managed-database>",
                              "class": "database",
                              "detail": f"datasource env {e['name']} (value externalized)",
                              "scope": "external"})

    return edges


# --------------------------------------------------------------------------- #
# Output
# --------------------------------------------------------------------------- #

def write_outputs(workloads, ingress_rules, edges, outdir: Path) -> None:
    outdir.mkdir(parents=True, exist_ok=True)

    inventory = {
        "summary": {
            "workloads": len(workloads),
            "namespaces": sorted({w["namespace"] for w in workloads}),
            "ingress_rules": len(ingress_rules),
            "dependency_edges": len(edges),
            "blockers": _blockers(workloads),
        },
        "workloads": workloads,
        "ingress": ingress_rules,
        "dependencies": edges,
    }

    (outdir / "workload_inventory.json").write_text(
        json.dumps(inventory, indent=2, default=str), encoding="utf-8"
    )

    # Flat workload CSV
    with (outdir / "workload_inventory.csv").open("w", newline="", encoding="utf-8") as fh:
        wr = csv.writer(fh)
        wr.writerow(["namespace", "kind", "name", "images", "ports", "service_account",
                     "configmaps", "secrets", "pvcs", "liveness", "readiness",
                     "runs_as_root", "replicas"])
        for w in workloads:
            wr.writerow([
                w["namespace"], w["kind"], w["name"], ";".join(w["images"]),
                ";".join(map(str, w["ports"])), w["service_account"],
                ";".join(w["configmap_refs"]), ";".join(w["secret_refs"]),
                ";".join(w["pvcs"]), w["probes"]["liveness"], w["probes"]["readiness"],
                w["runs_as_root"], w["replicas"],
            ])

    # Dependency edge CSV
    with (outdir / "dependency_edges.csv").open("w", newline="", encoding="utf-8") as fh:
        wr = csv.writer(fh)
        wr.writerow(["source", "class", "target", "scope", "detail"])
        for e in edges:
            wr.writerow([e["source"], e["class"], e["target"], e["scope"], e["detail"]])


def _blockers(workloads: List[Dict[str, Any]]) -> List[Dict[str, str]]:
    """Flag common migration blockers for the readiness report (Task 1.4)."""
    blockers = []
    for w in workloads:
        wid = f"{w['namespace']}/{w['name']}"
        if w["runs_as_root"] is True:
            blockers.append({"workload": wid, "blocker": "runs as root",
                             "remediation": "set runAsNonRoot + non-zero runAsUser", "risk": "high"})
        if w["runs_as_root"] is None:
            blockers.append({"workload": wid, "blocker": "securityContext unset",
                             "remediation": "define pod/container securityContext", "risk": "medium"})
        if not w["probes"]["readiness"] or not w["probes"]["liveness"]:
            blockers.append({"workload": wid, "blocker": "missing health probes",
                             "remediation": "add liveness + readiness probes", "risk": "medium"})
        if w["pvcs"]:
            blockers.append({"workload": wid, "blocker": f"stateful volumes {w['pvcs']}",
                             "remediation": "map to Azure managed disk/files or PaaS", "risk": "high"})
        for img in w["images"]:
            if img.startswith("registry.onprem.local") or ":latest" in img or ":" not in img.split("/")[-1]:
                blockers.append({"workload": wid, "blocker": f"image '{img}' not ACR/pinned",
                                 "remediation": "retag to aksmigrationlab.azurecr.io with semver", "risk": "medium"})
    return blockers


# --------------------------------------------------------------------------- #
# Main
# --------------------------------------------------------------------------- #

def main() -> None:
    ap = argparse.ArgumentParser(description="ADDM-style K8s discovery crawler for Rancher->AKS migration.")
    src = ap.add_mutually_exclusive_group(required=True)
    src.add_argument("--input", help="Directory (or single file) of Kubernetes YAML manifests.")
    src.add_argument("--stdin", action="store_true", help="Read a kubectl YAML dump from stdin.")
    ap.add_argument("--outdir", default=".", help="Directory to write inventory outputs.")
    args = ap.parse_args()

    docs = load_documents(args)
    if not docs:
        sys.stderr.write("ERROR: no Kubernetes documents parsed.\n")
        sys.exit(1)

    workloads, ingress_rules = [], []
    for doc in docs:
        kind = doc.get("kind")
        if kind in WORKLOAD_KINDS:
            workloads.append(process_workload(doc))
        elif kind == "Ingress":
            ingress_rules.extend(process_ingress(doc))

    # ingress edges
    edges = derive_dependencies(workloads)
    for r in ingress_rules:
        edges.append({"source": f"ingress/{r['ingress_class']}",
                      "target": f"{r['namespace']}/{r['service']}",
                      "class": "ingress",
                      "detail": f"{r['host']}{r['path']} (tls={r['tls']})",
                      "scope": "external"})

    write_outputs(workloads, ingress_rules, edges, Path(args.outdir))

    print(f"Parsed {len(docs)} documents -> "
          f"{len(workloads)} workloads, {len(ingress_rules)} ingress rules, "
          f"{len(edges)} dependency edges.")
    print(f"Wrote workload_inventory.json/csv and dependency_edges.csv to {args.outdir}")
    blk = _blockers(workloads)
    if blk:
        print(f"\n{len(blk)} migration blocker(s) flagged (see inventory.summary.blockers):")
        for b in blk[:10]:
            print(f"  [{b['risk']:>6}] {b['workload']}: {b['blocker']}")


if __name__ == "__main__":
    main()