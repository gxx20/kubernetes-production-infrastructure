#!/usr/bin/env python3

"""Validate Kubernetes Secret encryption at rest."""

import argparse
import base64
import collections
import json
import re
import subprocess
import sys


CONTEXT = "kind-encryption-lab"
ETCD_POD = "etcd-encryption-lab-control-plane"

PASSED = 0


def run(*args):
    result = subprocess.run(
        args,
        capture_output=True,
        timeout=60,
    )

    if result.returncode != 0:
        raise RuntimeError(
            f"Command failed: {args[0]} "
            f"(exit status {result.returncode})"
        )

    return result.stdout


def kubectl(*args):
    return run(
        "kubectl",
        "--context", CONTEXT,
        "--request-timeout=30s",
        *args,
    )


def check(condition, message):
    global PASSED

    if not condition:
        raise RuntimeError(message)

    PASSED += 1
    print(f"PASS: {message}")


def get_api_inventory():
    result = json.loads(kubectl(
        "get", "secrets", "-A", "-o", "json"
    ))

    return {
        "/registry/secrets/"
        + item["metadata"]["namespace"]
        + "/"
        + item["metadata"]["name"]
        for item in result["items"]
    }


def get_etcd_records():
    result = json.loads(kubectl(
        "-n", "kube-system",
        "exec", ETCD_POD,
        "--",
        "etcdctl",
        "--endpoints=https://127.0.0.1:2379",
        "--cacert=/etc/kubernetes/pki/etcd/ca.crt",
        "--cert=/etc/kubernetes/pki/etcd/server.crt",
        "--key=/etc/kubernetes/pki/etcd/server.key",
        "get", "/registry/secrets/",
        "--prefix",
        "-w", "json",
    ))

    return {
        base64.b64decode(item["key"]).decode():
        base64.b64decode(item["value"])
        for item in result.get("kvs", [])
    }


def detect_encryption(value):
    match = re.match(
        rb"^k8s:enc:(aescbc|aesgcm|secretbox):"
        rb"(v[0-9]+):([^:]+):",
        value,
    )

    if not match:
        return None

    return tuple(
        part.decode() for part in match.groups()
    )


def main():
    parser = argparse.ArgumentParser(
        description="Validate encryption at rest."
    )

    parser.add_argument(
        "--expected-provider",
        choices=["secretbox", "aescbc", "aesgcm"],
        default="secretbox",
    )

    parser.add_argument(
        "--expected-key",
        required=True,
    )

    args = parser.parse_args()

    print("T1: API server readiness")

    check(
        kubectl("get", "--raw=/readyz").strip() == b"ok",
        "Experimental API server is ready.",
    )

    print("\nT2: Secret inventory")

    inventory = get_api_inventory()
    records = get_etcd_records()

    check(
        bool(inventory),
        "Secret inventory is not empty.",
    )

    check(
        inventory == set(records),
        "API and etcd inventories match.",
    )

    print(f"Secret count: {len(records)}")

    print("\nT3: Storage encryption validation")

    counts = collections.Counter()
    unexpected = []

    for path, value in sorted(records.items()):
        encryption = detect_encryption(value)

        if encryption is None:
            unexpected.append(path)
            print(f"FAIL: Unrecognized storage format: {path}")
            continue

        provider, version, key = encryption
        counts[(provider, version, key)] += 1

        if (
            provider != args.expected_provider
            or key != args.expected_key
            or version != "v1"
        ):
            unexpected.append(path)
            print(f"FAIL: Unexpected encryption: {path}")
            continue

        check(
            True,
            f"{path}: {provider}:{version}:{key}",
        )

    print("\nEncryption distribution")

    for (provider, version, key), count in sorted(
        counts.items()
    ):
        print(f"{provider}:{version}:{key}: {count}")

    check(
        not unexpected,
        "All Secrets use the expected encryption format.",
    )

    print("\nT4: Final API server health")

    check(
        kubectl("get", "--raw=/readyz").strip() == b"ok",
        "Experimental API server remains ready.",
    )

    print("\nEncryption validation summary")
    print(f"Expected provider: {args.expected_provider}")
    print(f"Expected key: {args.expected_key}")
    print(f"Validated Secrets: {len(records)}")
    print(f"Successful checks: {PASSED}")
    print("Failed checks: 0")
    print("Result: PASS")


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print(f"\nFAIL: {error}", file=sys.stderr)
        print(f"Successful checks: {PASSED}")
        print("Result: FAIL")
        sys.exit(1)
