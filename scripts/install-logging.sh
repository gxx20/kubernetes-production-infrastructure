#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

cd "$ROOT_DIR"

source logging/loki/chart-version.env
source logging/alloy/chart-version.env

CONTEXT="$LOKI_CONTEXT"

if [[ "$LOKI_CONTEXT" != "$ALLOY_CONTEXT" ]]; then
    echo "ERROR: Kubernetes context mismatch."
    exit 1
fi

if [[ "$LOKI_NAMESPACE" != "$ALLOY_NAMESPACE" ]]; then
    echo "ERROR: Logging namespace mismatch."
    exit 1
fi

echo "=== Checking required tools ==="

for tool in kubectl helm python3; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "ERROR: Required tool not found: $tool"
        exit 1
    fi
done

python3 -c 'import yaml'

echo "=== Kubernetes readiness ==="

kubectl --context "$CONTEXT" get --raw='/readyz'

echo
echo "=== Checking required namespaces ==="

for namespace in production helm-validation traefik monitoring; do
    kubectl --context "$CONTEXT" get namespace "$namespace"
done

kubectl --context "$CONTEXT" \
    -n monitoring get deployment monitoring-grafana

echo "=== Preparing Helm repositories ==="

helm repo add grafana-community \
    https://grafana-community.github.io/helm-charts \
    --force-update

helm repo add grafana \
    https://grafana.github.io/helm-charts \
    --force-update

helm repo update grafana-community grafana

echo "=== Creating logging namespace ==="

kubectl --context "$CONTEXT" \
    apply -f logging/namespace.yaml

echo "=== Applying Loki network policies ==="

kubectl --context "$CONTEXT" apply \
    -f logging/default-deny.yaml \
    -f logging/loki/networkpolicy.yaml

echo "=== Installing Loki ==="

helm upgrade --install "$LOKI_RELEASE" "$LOKI_CHART" \
    --kube-context "$CONTEXT" \
    --namespace "$LOKI_NAMESPACE" \
    --version "$LOKI_CHART_VERSION" \
    --values logging/loki/values.yaml \
    --reset-values \
    --rollback-on-failure \
    --wait \
    --timeout 5m

echo "=== Applying Alloy RBAC ==="

kubectl --context "$CONTEXT" \
    apply -f logging/alloy/rbac.yaml

echo "=== Generating Alloy network policy ==="

python3 - "$CONTEXT" <<'PY'
import json
import subprocess
import sys
import yaml
import ipaddress

from pathlib import Path

context = sys.argv[1]

def get_json(*args):
    return json.loads(subprocess.check_output(
        ["kubectl", "--context", context, *args, "-o", "json"],
        text=True
    ))

service = get_json(
    "-n", "default", "get", "service", "kubernetes"
)

slices = get_json(
    "-n", "default", "get", "endpointslices",
    "-l", "kubernetes.io/service-name=kubernetes"
)

policy = yaml.safe_load(
    Path("logging/alloy/networkpolicy.yaml").read_text()
)

rules = [
    rule for rule in policy["spec"]["egress"]
    if not any("ipBlock" in peer for peer in rule.get("to", []))
]

def add_rule(address, port):
    ip = ipaddress.ip_address(address)
    cidr = f"{ip}/{ip.max_prefixlen}"

    rules.append({
        "to": [{"ipBlock": {"cidr": cidr}}],
        "ports": [{"protocol": "TCP", "port": port}]
    })

service_ip = service["spec"]["clusterIP"]

https_ports = [
    port["port"]
    for port in service["spec"]["ports"]
    if port.get("name") == "https"
    and port.get("protocol", "TCP") == "TCP"
]

if not https_ports:
    raise SystemExit("ERROR: Kubernetes HTTPS service port not found.")

for port in https_ports:
    add_rule(service_ip, port)
    print(f"Authorized API service: {service_ip}:{port}")

endpoints = set()

for item in slices["items"]:
    for endpoint in item["endpoints"]:
        if endpoint.get("conditions", {}).get("ready") is False:
            continue

        for address in endpoint["addresses"]:
            for port in item["ports"]:
                if port.get("name") == "https":
                    endpoints.add((address, port["port"]))

if not endpoints:
    raise SystemExit("ERROR: No ready Kubernetes API endpoints.")

for address, port in sorted(endpoints):
    add_rule(address, port)
    print(f"Authorized API endpoint: {address}:{port}")

policy["spec"]["egress"] = rules

subprocess.run(
    ["kubectl", "--context", context, "apply", "-f", "-"],
    input=yaml.safe_dump(policy, sort_keys=False),
    text=True,
    check=True
)

print("PASS: Dynamic API network policy applied.")
PY

echo "=== Installing Alloy ==="

helm upgrade --install "$ALLOY_RELEASE" "$ALLOY_CHART" \
    --kube-context "$CONTEXT" \
    --namespace "$ALLOY_NAMESPACE" \
    --version "$ALLOY_CHART_VERSION" \
    --values logging/alloy/values.yaml \
    --set-file alloy.configMap.content=logging/alloy/config.alloy \
    --reset-values \
    --skip-crds \
    --rollback-on-failure \
    --wait \
    --timeout 5m

echo "=== Provisioning Grafana resources ==="

kubectl --context "$CONTEXT" \
    apply -k logging/grafana/

echo "=== Checking workloads ==="

kubectl --context "$CONTEXT" \
    -n "$LOKI_NAMESPACE" \
    rollout status statefulset/loki --timeout=300s

kubectl --context "$CONTEXT" \
    -n "$ALLOY_NAMESPACE" \
    rollout status deployment/alloy --timeout=300s

kubectl --context "$CONTEXT" \
    -n "$LOKI_NAMESPACE" get pods,pvc,networkpolicy

echo "PASS: Logging infrastructure installed."
