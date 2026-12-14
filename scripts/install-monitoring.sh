#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_DIR="$ROOT_DIR/monitoring/prometheus"

source "$CONFIG_DIR/chart-version.env"

KUBE_CONTEXT="$MONITORING_CONTEXT"
NAMESPACE="$MONITORING_NAMESPACE"
RELEASE="$MONITORING_RELEASE"
CHART="$MONITORING_CHART"
VERSION="$MONITORING_CHART_VERSION"

SECRET_NAME="monitoring-grafana-admin"

KUBE=(kubectl --context "$KUBE_CONTEXT")
HELM=(helm --kube-context "$KUBE_CONTEXT")

echo "=== Kubernetes monitoring installation ==="
echo "Context: $KUBE_CONTEXT"
echo "Namespace: $NAMESPACE"
echo "Release: $RELEASE"
echo "Chart: $CHART"
echo "Chart version: $VERSION"

echo
echo "=== Checking required tools ==="

for tool in kubectl helm openssl python3; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "ERROR: Required tool not found: $tool"
        exit 1
    fi

    echo "PASS: $tool is available."
done

echo
echo "=== Checking cluster availability ==="

"${KUBE[@]}" get --raw='/readyz'
echo

"${KUBE[@]}" wait \
    --for=condition=Ready \
    nodes --all \
    --timeout=120s

"${KUBE[@]}" get storageclass standard >/dev/null

echo "PASS: Cluster and storage class are available."

echo
echo "=== Configuring monitoring namespace ==="

"${KUBE[@]}" apply \
    -f "$CONFIG_DIR/namespace.yaml"

echo
echo "=== Configuring Grafana credentials ==="

EXISTING_SECRET="$(
    "${KUBE[@]}" -n "$NAMESPACE" \
        get secret "$SECRET_NAME" \
        --ignore-not-found \
        -o name
)"

if [[ -n "$EXISTING_SECRET" ]]; then
    echo "Existing Grafana credentials preserved."
else
    umask 077

    TEMP_DIR="$(mktemp -d)"
    trap 'rm -rf "$TEMP_DIR"' EXIT

    printf '%s' 'admin' > "$TEMP_DIR/admin-user"

    openssl rand -hex 24 |
        tr -d '\n' > "$TEMP_DIR/admin-password"

    "${KUBE[@]}" -n "$NAMESPACE" \
        create secret generic "$SECRET_NAME" \
        --from-file=admin-user="$TEMP_DIR/admin-user" \
        --from-file=admin-password="$TEMP_DIR/admin-password"

    rm -rf "$TEMP_DIR"
    trap - EXIT

    echo "PASS: Grafana credentials created."
fi

"${KUBE[@]}" -n "$NAMESPACE" \
    get secret "$SECRET_NAME" -o json |
python3 -c '
import json
import sys

secret = json.load(sys.stdin)
data = secret.get("data", {})

if not all(data.get(key) for key in
           ("admin-user", "admin-password")):
    raise SystemExit("ERROR: Missing Grafana credentials.")

print("PASS: Grafana credential keys validated.")
'

echo
echo "=== Configuring Helm repository ==="

helm repo add prometheus-community \
    https://prometheus-community.github.io/helm-charts \
    --force-update

helm repo update prometheus-community

echo
echo "=== Validating pinned chart ==="

helm show chart "$CHART" \
    --version "$VERSION" >/dev/null

echo "PASS: Required chart version is available."

echo
echo "=== Deploying monitoring stack ==="

"${HELM[@]}" upgrade --install "$RELEASE" "$CHART" \
    --namespace "$NAMESPACE" \
    --version "$VERSION" \
    --values "$CONFIG_DIR/values.yaml" \
    --reset-values \
    --wait \
    --wait-for-jobs \
    --timeout 15m

echo
echo "=== Waiting for monitoring workloads ==="

"${KUBE[@]}" -n "$NAMESPACE" \
    rollout status deployment/monitoring-grafana \
    --timeout=300s

"${KUBE[@]}" -n "$NAMESPACE" \
    rollout status deployment/monitoring-kube-state-metrics \
    --timeout=300s

"${KUBE[@]}" -n "$NAMESPACE" \
    rollout status deployment/monitoring-kube-prometheus-operator \
    --timeout=300s

"${KUBE[@]}" -n "$NAMESPACE" \
    rollout status daemonset/monitoring-prometheus-node-exporter \
    --timeout=300s

echo
echo "=== Helm release status ==="

"${HELM[@]}" list \
    --namespace "$NAMESPACE"

echo
echo "=== Monitoring workloads and storage ==="

"${KUBE[@]}" -n "$NAMESPACE" \
    get deployments,statefulsets,daemonsets,pods,services,pvc

echo
echo "=== Monitoring custom resources ==="

"${KUBE[@]}" -n "$NAMESPACE" \
    get prometheus,alertmanager,servicemonitors,prometheusrules

echo
echo "Monitoring installation completed."
echo "Prometheus and Alertmanager readiness require final validation."
