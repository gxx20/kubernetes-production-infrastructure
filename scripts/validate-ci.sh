#!/usr/bin/env bash

set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

echo "=== YAML and JSON validation ==="

python3 <<'PY'
import json
import subprocess
from pathlib import Path

import yaml

files = subprocess.check_output(
    ["git", "ls-files", "*.yaml", "*.yml", "*.json"],
    text=True
).splitlines()

count = 0

for name in files:
    path = Path(name)

    if path.parts[0] == "charts" and "templates" in path.parts:
        continue

    content = path.read_text()

    if path.suffix == ".json":
        json.loads(content)
    else:
        list(yaml.safe_load_all(content))

    count += 1

print(f"PASS: {count} YAML and JSON files validated.")
PY

echo "=== Python validation ==="

ruff check --select E9,F63,F7,F82,F401 .

echo "=== Bash validation ==="

while IFS= read -r file; do
    bash -n "$file"
done < <(git ls-files '*.sh')

echo "PASS: Bash syntax"

echo "=== Helm validation ==="

helm lint charts/secure-nginx/

helm template nginx-ci charts/secure-nginx/ >/dev/null

echo "=== Kustomize validation ==="

while IFS= read -r file; do
    directory="$(dirname "$file")"
    kubectl kustomize "$directory" >/dev/null
    echo "PASS: $directory"
done < <(git ls-files '*kustomization.yaml')

echo "PASS: All CI checks completed."
