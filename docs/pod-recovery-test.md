### Automated test results

The recovery script deleted one of the three running Nginx pods and checked the number of ready, non-terminating replicas at approximately one-second intervals.

| Metric | Observed result |
|---|---|
| Desired replicas | 3 |
| Remaining ready replicas | 2 |
| Final ready replicas | 3 |
| Replica recovery time | 6 seconds |
| Deleted pod suffix | 29j85 |
| Replacement pod suffix | csdnx |
| Previous pod IP | 10.244.1.3 |
| Replacement pod IP | 10.244.2.4 |
| Previous node | production-lab-worker2 |
| Replacement node | production-lab-worker |
| Final container restarts | 0 |

The number of ready replicas remained at two during the first five seconds. At the six-second observation, all three replicas were ready.

The replacement pod was scheduled on a different worker node from the deleted pod.

This test confirms that the ReplicaSet restored the desired number of replicas under the conditions of this experiment.

The measured recovery time is approximate and represents a single automated test run. HTTP request continuity was not measured.
