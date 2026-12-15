#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

source "${ROOT_DIR}/monitoring/prometheus/chart-version.env"
source "${ROOT_DIR}/monitoring/blackbox/chart-version.env"

KUBE=(kubectl --context "${MONITORING_CONTEXT}")

echo "=== Complete observability installation ==="

if [[ "${MONITORING_CONTEXT}" != "${BLACKBOX_CONTEXT}" ||
      "${MONITORING_NAMESPACE}" != "${BLACKBOX_NAMESPACE}" ]]; then
    echo "ERROR: Monitoring and Blackbox configuration mismatch." >&2
    exit 1
fi

echo
echo "=== Checking application prerequisites ==="

"${KUBE[@]}" get --raw='/readyz'
echo

"${KUBE[@]}" -n production get deployment nginx
"${KUBE[@]}" -n production get service nginx
"${KUBE[@]}" -n traefik get service traefik

"${KUBE[@]}" -n helm-validation get pods \
    -l app.kubernetes.io/instance=nginx-lab

METRICS_POLICY="${ROOT_DIR}/security/network-policies/allow-nginx-metrics-ingress.yaml"

test -f "${METRICS_POLICY}"

echo
echo "=== Installing core monitoring stack ==="

"${ROOT_DIR}/scripts/install-monitoring.sh"

echo
echo "=== Waiting for monitoring CRDs ==="

"${KUBE[@]}" wait --for=condition=Established \
    crd/podmonitors.monitoring.coreos.com \
    crd/prometheusrules.monitoring.coreos.com \
    crd/probes.monitoring.coreos.com \
    --timeout=120s

echo
echo "=== Installing alert webhook ==="

"${KUBE[@]}" apply \
    -k "${ROOT_DIR}/monitoring/alerting/webhook"

"${KUBE[@]}" -n "${MONITORING_NAMESPACE}" \
    rollout status deployment/alert-webhook \
    --timeout=300s

echo
echo "=== Applying application metrics policy ==="

"${KUBE[@]}" apply -f "${METRICS_POLICY}"

echo
echo "=== Installing Blackbox Exporter ==="

"${ROOT_DIR}/scripts/install-blackbox.sh"

echo
echo "=== Installing PodMonitors ==="

"${KUBE[@]}" apply \
    -k "${ROOT_DIR}/monitoring/prometheus/podmonitors"

echo
echo "=== Installing Grafana dashboards ==="

"${KUBE[@]}" apply \
    -k "${ROOT_DIR}/monitoring/prometheus/dashboards"

echo
echo "=== Installing application alert rules ==="

"${KUBE[@]}" apply \
    -k "${ROOT_DIR}/monitoring/prometheus/rules"

echo
echo "=== Waiting for monitoring workloads ==="

"${KUBE[@]}" -n "${MONITORING_NAMESPACE}" \
    rollout status \
    statefulset/prometheus-monitoring-kube-prometheus-prometheus \
    --timeout=300s

"${KUBE[@]}" -n "${MONITORING_NAMESPACE}" \
    rollout status \
    statefulset/alertmanager-monitoring-kube-prometheus-alertmanager \
    --timeout=300s

echo
echo "=== Installation summary ==="

"${KUBE[@]}" -n "${MONITORING_NAMESPACE}" \
    get pods,pvc,podmonitors,probes,prometheusrules

echo
echo "PASS: Complete observability stack applied."
echo "Run the monitoring health validation next."
