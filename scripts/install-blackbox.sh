#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_DIR="${ROOT_DIR}/monitoring/blackbox"

source "${CONFIG_DIR}/chart-version.env"

KUBE=(
    kubectl
    --context "${BLACKBOX_CONTEXT}"
)

HELM=(
    helm
    --kube-context "${BLACKBOX_CONTEXT}"
    --namespace "${BLACKBOX_NAMESPACE}"
)

echo "=== Blackbox Exporter installation ==="
echo "Context: ${BLACKBOX_CONTEXT}"
echo "Namespace: ${BLACKBOX_NAMESPACE}"
echo "Chart: ${BLACKBOX_CHART}"
echo "Chart version: ${BLACKBOX_CHART_VERSION}"

for tool in kubectl helm; do
    command -v "${tool}" >/dev/null || {
        echo "ERROR: Missing required tool: ${tool}" >&2
        exit 1
    }
done

echo
echo "=== Checking cluster availability ==="

"${KUBE[@]}" get --raw='/readyz'
echo

"${KUBE[@]}" get namespace "${BLACKBOX_NAMESPACE}"
"${KUBE[@]}" get namespace production

echo
echo "=== Checking required CRDs ==="

"${KUBE[@]}" get crd \
    probes.monitoring.coreos.com \
    servicemonitors.monitoring.coreos.com

"${KUBE[@]}" \
    -n "${BLACKBOX_NAMESPACE}" \
    get prometheus monitoring-kube-prometheus-prometheus

echo
echo "=== Preparing Helm repository ==="

helm repo add prometheus-community \
    https://prometheus-community.github.io/helm-charts \
    --force-update

helm repo update prometheus-community

echo
echo "=== Applying network restrictions ==="

"${KUBE[@]}" apply \
    -f "${CONFIG_DIR}/networkpolicy.yaml" \
    -f "${CONFIG_DIR}/allow-nginx-probe-ingress.yaml"

echo
echo "=== Installing Blackbox Exporter ==="

"${HELM[@]}" upgrade --install \
    "${BLACKBOX_RELEASE}" \
    "${BLACKBOX_CHART}" \
    --version "${BLACKBOX_CHART_VERSION}" \
    --values "${CONFIG_DIR}/values.yaml" \
    --reset-values \
    --wait \
    --timeout 5m

echo
echo "=== Validating deployment ==="

"${KUBE[@]}" \
    -n "${BLACKBOX_NAMESPACE}" \
    rollout status deployment/blackbox-exporter \
    --timeout=300s

echo
echo "=== Applying HTTP probes ==="

"${KUBE[@]}" apply \
    -k "${CONFIG_DIR}/probes"

echo
echo "=== Installation summary ==="

"${HELM[@]}" status "${BLACKBOX_RELEASE}"

"${KUBE[@]}" \
    -n "${BLACKBOX_NAMESPACE}" \
    get deployment,service,servicemonitor \
    -l app.kubernetes.io/instance=blackbox

"${KUBE[@]}" \
    -n "${BLACKBOX_NAMESPACE}" \
    get probes

echo
echo "PASS: Blackbox Exporter installation completed."
echo "NOTE: Prometheus scrape and probe health require separate validation."
