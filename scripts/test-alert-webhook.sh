#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

IMAGE="docker.io/library/python:3.13-alpine@sha256:b47659d21a60135f52f162f9a9234784dcef99bdbaf6cd57c8486bfd0eddb29d"

echo "=== Alert webhook validation ==="

command -v docker >/dev/null || {
    echo "ERROR: Docker is required." >&2
    exit 1
}

docker image inspect "${IMAGE}" >/dev/null 2>&1 ||
    docker pull "${IMAGE}"

docker run --rm \
    --network none \
    --user 10001:10001 \
    --read-only \
    --cap-drop ALL \
    --security-opt no-new-privileges:true \
    --memory 64m \
    --cpus 0.1 \
    -v "${ROOT_DIR}/monitoring/alerting:/app:ro" \
    -w /app \
    "${IMAGE}" \
    python -B -m unittest discover \
    -s tests -p 'test_*.py' -v

echo
echo "PASS: Hardened webhook tests completed."
