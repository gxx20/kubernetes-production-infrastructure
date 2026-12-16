#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

cd "$ROOT_DIR"

source autoscaling/metrics-server/chart-version.env

CONTEXT="$METRICS_SERVER_CONTEXT"
NAMESPACE="$METRICS_SERVER_NAMESPACE"

KUBE=(kubectl --context "$CONTEXT")

echo "=== Checking required tools ==="

for tool in kubectl helm docker python3; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "ERROR: Required tool not found: $tool"
        exit 1
    fi
done

python3 -c 'import yaml'

echo "=== Kubernetes readiness ==="

"${KUBE[@]}" get --raw='/readyz'
echo

"${KUBE[@]}" wait \
    --for=condition=Ready nodes --all \
    --timeout=120s

echo "=== Checking prerequisites ==="

"${KUBE[@]}" get namespace production monitoring

"${KUBE[@]}" -n production get deployment nginx

"${KUBE[@]}" -n production get service nginx

"${KUBE[@]}" -n monitoring get deployment monitoring-grafana

echo "=== Validating Kubelet TLS ==="

if ! python3 scripts/check-kubelet-tls.py "$CONTEXT"; then
    echo "ERROR: Kubelet serving certificate validation failed."
    echo "Review pending serving CSRs before continuing."
    "${KUBE[@]}" get csr
    exit 1
fi

echo "=== Preparing Helm repository ==="

helm repo add metrics-server \
    https://kubernetes-sigs.github.io/metrics-server/ \
    --force-update

helm repo update metrics-server

echo "=== Creating Metrics Server namespace ==="

"${KUBE[@]}" apply \
    -f autoscaling/metrics-server/namespace.yaml

echo "=== Applying dynamic network policies ==="

python3 scripts/generate-metrics-server-policy.py "$CONTEXT" |
    "${KUBE[@]}" apply --dry-run=server -f -

python3 scripts/generate-metrics-server-policy.py "$CONTEXT" |
    "${KUBE[@]}" apply -f -

echo "=== Installing Metrics Server ==="

helm upgrade --install \
    "$METRICS_SERVER_RELEASE" \
    "$METRICS_SERVER_CHART" \
    --kube-context "$CONTEXT" \
    --namespace "$NAMESPACE" \
    --version "$METRICS_SERVER_CHART_VERSION" \
    --values autoscaling/metrics-server/values.yaml \
    --reset-values \
    --rollback-on-failure \
    --wait \
    --timeout 5m

echo "=== Checking Metrics Server deployment ==="

"${KUBE[@]}" -n "$NAMESPACE" \
    rollout status deployment/metrics-server \
    --timeout=300s

echo "=== Checking aggregated Metrics API ==="

"${KUBE[@]}" wait \
    --for=condition=Available \
    apiservice/v1beta1.metrics.k8s.io \
    --timeout=180s

echo "=== Waiting for resource metrics ==="

METRICS_READY=false

for attempt in $(seq 1 12); do
    if "${KUBE[@]}" top nodes &&
       "${KUBE[@]}" -n production top pods --containers; then
        METRICS_READY=true
        break
    fi

    echo "Waiting for metrics: attempt $attempt/12"
    sleep 10
done

if [[ "$METRICS_READY" != "true" ]]; then
    echo "ERROR: Resource metrics unavailable."
    exit 1
fi

echo "=== Applying Horizontal Pod Autoscaler ==="

"${KUBE[@]}" apply \
    -f autoscaling/hpa/nginx.yaml

"${KUBE[@]}" -n production wait \
    --for=condition=AbleToScale \
    hpa/nginx-hpa \
    --timeout=180s

"${KUBE[@]}" -n production wait \
    --for=condition=ScalingActive \
    hpa/nginx-hpa \
    --timeout=180s

echo "=== Provisioning autoscaling dashboard ==="

"${KUBE[@]}" apply -k autoscaling/grafana/

echo "=== Installation summary ==="

"${KUBE[@]}" -n "$NAMESPACE" get pods,svc,networkpolicy

"${KUBE[@]}" get apiservice v1beta1.metrics.k8s.io

"${KUBE[@]}" -n production get hpa nginx-hpa

echo "PASS: Autoscaling infrastructure installed."
