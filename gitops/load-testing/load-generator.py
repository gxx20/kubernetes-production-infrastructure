#!/usr/bin/env python3

"""Generate bounded HTTP traffic for HPA validation."""

import argparse
import concurrent.futures
import http.client
import threading
import time

HOST = "gitops-nginx.gitops-validation.svc.cluster.local"
PORT = 80

parser = argparse.ArgumentParser()

parser.add_argument("--workers", type=int, default=10)
parser.add_argument("--duration", type=int, default=60)

args = parser.parse_args()

if not 1 <= args.workers <= 100:
    parser.error("Workers must be between 1 and 100.")

if not 1 <= args.duration <= 180:
    parser.error("Duration must be between 1 and 180 seconds.")

lock = threading.Lock()

stats = {
    "success": 0,
    "http_errors": 0,
    "connection_errors": 0,
}

deadline = time.monotonic() + args.duration


def worker():
    connection = None
    local = dict.fromkeys(stats, 0)

    try:
        while time.monotonic() < deadline:
            try:
                if connection is None:
                    connection = http.client.HTTPConnection(
                        HOST, PORT, timeout=3
                    )

                connection.request("GET", "/")
                response = connection.getresponse()
                response.read()

                if response.status == 200:
                    local["success"] += 1
                else:
                    local["http_errors"] += 1

            except (OSError, http.client.HTTPException):
                local["connection_errors"] += 1

                if connection:
                    connection.close()

                connection = None
                time.sleep(0.1)

    finally:
        if connection:
            connection.close()

        with lock:
            for key, value in local.items():
                stats[key] += value


print("=== HPA HTTP load test ===", flush=True)
print("Target:", HOST, flush=True)
print("Workers:", args.workers, flush=True)
print("Duration:", args.duration, flush=True)

started = time.monotonic()

with concurrent.futures.ThreadPoolExecutor(
    max_workers=args.workers
) as executor:
    futures = [
        executor.submit(worker)
        for _ in range(args.workers)
    ]

    for future in futures:
        future.result()

elapsed = time.monotonic() - started
total = sum(stats.values())

print("\n=== Load test results ===")
print("Total requests:", total)
print("HTTP 200:", stats["success"])
print("HTTP errors:", stats["http_errors"])
print("Connection errors:", stats["connection_errors"])
print("Duration:", round(elapsed, 2), "seconds")
print("Requests per second:", round(total / elapsed, 2))
print("Success rate:", round(
    100 * stats["success"] / max(total, 1), 4
), "%")

if not total or stats["http_errors"] or stats["connection_errors"]:
    raise SystemExit(1)
