#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RULE_DIR="${ROOT_DIR}/monitoring/prometheus/rules"

PROMTOOL_IMAGE="${PROMTOOL_IMAGE:-quay.io/prometheus/prometheus@sha256:733d21052814f68f8d65a336342f7f6e946a9c0575cf5a61da8a5f81dec9dba7}"

PYTHON_BIN="${PYTHON_BIN:-${ROOT_DIR}/.venv/bin/python}"

echo "=== Prometheus rule validation ==="

command -v docker >/dev/null || {
    echo "ERROR: Docker is required." >&2
    exit 1
}

if ! command -v "${PYTHON_BIN}" >/dev/null 2>&1; then
    echo "ERROR: Python environment not found." >&2
    exit 1
fi

"${PYTHON_BIN}" -c 'import yaml' || {
    echo "ERROR: Install the pinned test dependencies." >&2
    exit 1
}

WORK_DIR="$(mktemp -d)"

trap 'rm -rf "${WORK_DIR}"' EXIT

chmod 755 "${WORK_DIR}"

echo
echo "=== Extracting Prometheus rules ==="

"${PYTHON_BIN}" - \
    "${RULE_DIR}/application-alerts.yaml" \
    "${WORK_DIR}/application-rules.yaml" <<'PY'
import sys
from pathlib import Path
import yaml

source = Path(sys.argv[1])
destination = Path(sys.argv[2])

resource = yaml.safe_load(source.read_text())

if resource.get("kind") != "PrometheusRule":
    raise ValueError("Expected a PrometheusRule resource")

groups = resource["spec"]["groups"]

rules = [
    rule
    for group in groups
    for rule in group["rules"]
]

if not rules:
    raise ValueError("No rules found")

destination.write_text(
    yaml.safe_dump(
        {"groups": groups},
        sort_keys=False
    )
)

destination.chmod(0o644)

print("Groups:", len(groups))
print("Rules:", len(rules))
PY

cp "${RULE_DIR}/tests/application-alerts.test.yaml" \
    "${WORK_DIR}/application-alerts.test.yaml"

chmod 644 "${WORK_DIR}/application-alerts.test.yaml"

echo
echo "=== Validating test image ==="

docker image inspect "${PROMTOOL_IMAGE}" \
    >/dev/null 2>&1 ||
    docker pull "${PROMTOOL_IMAGE}"

PROMTOOL=(
    docker run --rm
    --network none
    --read-only
    --tmpfs "/tmp:rw,noexec,nosuid,size=128m"
    --cap-drop ALL
    --security-opt no-new-privileges:true
    --entrypoint /bin/promtool
    -v "${WORK_DIR}:/tests:ro"
    -w /tests
    "${PROMTOOL_IMAGE}"
)

echo
echo "=== Checking rule syntax ==="

"${PROMTOOL[@]}" \
    check rules application-rules.yaml

echo
echo "=== Running unit tests ==="

"${PROMTOOL[@]}" \
    test rules application-alerts.test.yaml

echo
echo "=== Test coverage summary ==="

"${PYTHON_BIN}" - \
    "${WORK_DIR}/application-alerts.test.yaml" <<'PY'
import sys
from pathlib import Path
import yaml

document = yaml.safe_load(
    Path(sys.argv[1]).read_text()
)

tests = document["tests"]

assertions = sum(
    len(test.get("alert_rule_test", []))
    for test in tests
)

print("Scenarios passed:", len(tests))
print("Alert assertions passed:", assertions)
PY

echo
echo "PASS: Prometheus rule validation completed."
