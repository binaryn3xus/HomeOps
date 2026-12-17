# Sitrep and Network Diagnostics

## Kubernetes access without kubeconfig

Use the mounted service account without exposing its token:

```bash
SA=/var/run/secrets/kubernetes.io/serviceaccount
token=$(<"$SA/token")
K=(kubectl \
  --server="https://${KUBERNETES_SERVICE_HOST}:${KUBERNETES_SERVICE_PORT_HTTPS}" \
  --token="$token" \
  --certificate-authority="$SA/ca.crt")
```

Start with:

```bash
${K[@]} get --raw '/readyz?verbose'
${K[@]} get nodes -o wide
${K[@]} get pods -A
${K[@]} get events -A -o json
${K[@]} top nodes
```

Programmatically count pod phases, unready containers, controller replica mismatches, and restart totals. Avoid eyeballing large listings.

## Layered cluster checks

### Talos

```bash
talosctl config info
talosctl health \
  --nodes <one-control-plane> \
  --control-plane-nodes <cp1,cp2,cp3> \
  --worker-nodes <workers> \
  --wait-timeout 120s
talosctl get services
talosctl etcd members
talosctl --nodes <node> etcd status
```

`talosctl health` requires one target node for the server-side check while the complete control-plane and worker lists are passed separately.

### etcd commit and WAL latency

Treat `etcdHighCommitDurations` and WAL fsync alerts as storage-path investigations, not automatically as etcd database problems.

1. Read both Alertmanager and Prometheus alert state. Alertmanager can show nothing while Prometheus has restarted the rule's `for` timer in `pending` state:

```bash
${K[@]} get --raw \
  '/api/v1/namespaces/observability/services/http:kube-prometheus-stack-prometheus:9090/proxy/api/v1/alerts'
```

2. Compare all etcd members with instant and range queries. Identify repeated intervals above the rule threshold rather than reporting only the notification's sample:

```promql
histogram_quantile(0.99,
  rate(etcd_disk_backend_commit_duration_seconds_bucket{job="kube-etcd"}[5m]))

histogram_quantile(0.99,
  rate(etcd_disk_wal_fsync_duration_seconds_bucket{job="kube-etcd"}[5m]))

etcd_server_has_leader{job="kube-etcd"}
etcd_server_is_leader{job="kube-etcd"}
etcd_server_proposals_pending{job="kube-etcd"}
etcd_mvcc_db_total_size_in_bytes{job="kube-etcd"}
etcd_mvcc_db_total_size_in_use_in_bytes{job="kube-etcd"}
```

3. Confirm member health and map the etcd directory through Talos volumes to the physical device:

```bash
talosctl --nodes <node> etcd status
talosctl --nodes <node> get services
talosctl --nodes <node> get volumestatus -o yaml
```

Do not assume the Talos `STATE` partition holds etcd. Trace the `ETCD` volume's parent and the filesystem mounted at `/var` or the configured data path.

4. Correlate the same timeline with node-exporter disk telemetry for that exact device:

```promql
rate(node_disk_io_time_seconds_total{device="<device>"}[5m])

rate(node_disk_write_time_seconds_total{device="<device>"}[5m])
/
rate(node_disk_writes_completed_total{device="<device>"}[5m])

rate(node_disk_io_time_weighted_seconds_total{device="<device>"}[5m])
rate(node_disk_writes_completed_total{device="<device>"}[5m])
rate(node_disk_written_bytes_total{device="<device>"}[5m])
avg by (kubernetes_node) (rate(node_cpu_seconds_total{mode="iowait"}[5m]))
```

High mean write latency and queue depth at modest bandwidth indicate a latency-bound device rather than simple throughput saturation. Compare sibling control-plane nodes so a single-node hardware or cooling problem is visible.

5. Inspect filesystem headroom and NVMe SMART data. Prefer an existing authorized privileged storage pod that already exposes the host block devices instead of creating a new privileged diagnostic pod solely for SMART:

```bash
smartctl -a /dev/<device>
```

Read every temperature sensor, not only the composite temperature. Compare sensor values with the warning and critical thresholds, thermal transition counts, accumulated warning-temperature time, percentage used, media errors, and error-log entries. A drive can pass SMART with zero media errors while controller or NAND temperature is at the throttling threshold.

Interpretation:

- **All members slow:** investigate cluster-wide write pressure, shared storage, or control-plane-wide contention.
- **One member slow with matching device latency/queue spikes:** prioritize that node's storage path.
- **Modest throughput plus high latency and a sensor near its warning threshold:** thermal throttling is strongly supported; inspect heatsink contact, thermal pads, dust, and directed airflow before replacing hardware.
- **Small database, ample filesystem space, a healthy leader, and zero pending proposals:** database bloat, capacity exhaustion, and active quorum failure are unlikely.
- **Alert resolved but the generator is above threshold or pending again:** the incident is recurring; do not declare recovery or silence the rule.

Do not run self-tests, cordon/drain, reboot, or shut down the member without approval. After cooling or workload remediation, require sustained generator values below threshold across multiple evaluation windows.

### Ceph through the Rook toolbox

```bash
${K[@]} -n rook-ceph exec deploy/rook-ceph-tools -- ceph status
${K[@]} -n rook-ceph exec deploy/rook-ceph-tools -- ceph health detail
${K[@]} -n rook-ceph exec deploy/rook-ceph-tools -- ceph df detail
${K[@]} -n rook-ceph exec deploy/rook-ceph-tools -- ceph osd df tree
```

Report quorum, manager standby, OSD up/in counts, PG state, raw usage, per-OSD balance, and muted warnings separately. Confirm PV/PVC binding independently; `HEALTH_OK` does not prove every Kubernetes claim is usable.

### Alerts and operators

Query Prometheus `/api/v1/alerts` and Alertmanager `/api/v2/alerts` through the Kubernetes service proxy. Check Flux Kustomizations, HelmReleases, certificates, database clusters, and relevant CR status conditions. Exclude intentional watchdog alerts from operational incident counts.

Use the service proxy so diagnosis does not depend on ingress or local port-forwards:

```bash
${K[@]} get --raw \
  '/api/v1/namespaces/observability/services/http:kube-prometheus-stack-alertmanager:9093/proxy/api/v2/alerts?active=true&silenced=false&inhibited=false'

${K[@]} get --raw \
  '/api/v1/namespaces/observability/services/http:kube-prometheus-stack-prometheus:9090/proxy/api/v1/alerts'
```

Map every non-watchdog alert to its generator expression and owning Kubernetes resource. After remediation, allow at least one rule-evaluation interval, query Prometheus for the source metric, and then query Alertmanager again; a healthy resource and a cleared notification are separate facts.

For alerts that repeatedly fire and resolve around a scheduled Job, use Prometheus `query_range` for the exact generator metric and correlate sample timestamps with Job start/finish times. If the series exists only while the Job mounts the PVC, alert resolution after pod exit means kubelet stopped exporting that volume series; it does not prove free space increased. Inspect the rule's threshold and `for` duration so a short mount can be distinguished from genuine recovery.

### Kopiur capacity alerts and snapshot failure remediation

Discover the installed resource names before assuming the plural form; Kopiur exposes useful short names such as `kopiasnap`, `kopiasp`, and `kopiasched`:

```bash
${K[@]} api-resources | grep -i kopiur
${K[@]} -n <namespace> get kopiasnap <failed-snapshot> -o yaml
${K[@]} -n <namespace> get kopiasp <policy> -o yaml
${K[@]} -n <namespace> describe job <failed-snapshot>
```

Use this order:

1. Read policy conditions, the latest successful snapshot timestamp, schedule, recent Snapshot phases, and mover Job duration before deciding whether the alert represents a failed backup or capacity pressure during otherwise successful work. For failures, also read `status.failure`, `status.logTail`, staging details, and the mover Job description; Kopiur preserves the useful failure tail on the Snapshot even when TTL cleanup has already removed failed pods.
2. For a full-cache alert or `no space left on device`, inspect the policy's mover cache PVC, its StorageClass expansion capability, and actual mounted usage:

```bash
${K[@]} -n <namespace> get pvc kopiur-cache-<policy> -o yaml
${K[@]} get storageclass <cache-storage-class> -o yaml
```

Confirm no mover currently mounts the RWO claim, then mount it read-only in a short-lived inspection pod scheduled through the PVC's node affinity. Run `df -h`, `df -i`, bounded `du` against cache and log directories, and file counts for log-retention clues; remove the diagnostic pod and verify deletion. Do not infer filesystem free space from the PVC request alone, and distinguish byte exhaustion from inode exhaustion.

3. When `allowVolumeExpansion: true` and the backing node has headroom, size the cache from the measured working set plus operational headroom, not from the protected PVC or repository size. Account separately for cache/index metadata, logs, and temporary index writes; if logs are a material fraction, investigate their retention as well as expanding the volume. Trace the rendered policy field back through the component template and Flux substitutions before editing Git: cache size and protected-volume or verification-scratch size may use similarly named but independent variables, and an unset cache-specific variable can silently select a default. Increase the policy's cache capacity and the PVC request. After Flux applies, compare the policy capacity, PVC request, PVC allocated resources, and PVC capacity independently; some controllers update the policy but do not mutate an existing cache PVC. With approval, patch a stale PVC request to the already-rendered desired value. Wait for `FileSystemResizePending`, then mount the claim normally in a no-op diagnostic pod to trigger node-side filesystem expansion without modifying application data. Require `status.allocatedResources.storage`, `status.capacity.storage`, mounted `df`, and the Prometheus free-space metric while mounted to reflect the new size; alert absence while unmounted is not sufficient.
4. Create a replacement Snapshot that references the same policy and wait for `status.phase: Succeeded`. Record the resulting Kopia snapshot ID and confirm the policy's `lastSuccessfulSnapshot` advanced. Explain capacity changes as working-space headroom rather than implying that backup-repository storage grew.
5. Query controller metrics directly and verify success/failure state instead of assuming a manual retry reset every controller counter:

```promql
kopiur_snapshotpolicy_last_backup_success{namespace="<namespace>",policy="<policy>"}
kopiur_snapshot_consecutive_failures{namespace="<namespace>",name="<schedule>"}
```

6. Preserve the failed Snapshot as history unless retention policy says otherwise, but delete the retained failed Job after evidence is captured if `KubeJobFailed` remains active. The terminal Snapshot owns the useful diagnosis; the failed Job otherwise continues exporting a failure metric.
7. Re-query Alertmanager and require that only intentional alerts such as `Watchdog` remain before declaring recovery.
8. Compare live policy/PVC capacity with the rendered component field, Flux Kustomization substitutions, and source manifest. Verify the exact variable that controls the mover cache rather than relying on a similarly named application-PVC or verification-scratch variable. A live expansion clears the incident, but the Git value must be updated separately to keep desired state truthful; never describe an uncommitted cluster patch as a permanent GitOps fix.

## GitOps rollout verification

### Pre-merge manifest and PR validation

Work from a clean branch or isolated worktree based on the current default branch. After the smallest focused edit, render the exact Flux Kustomization locally and enable strict substitution:

```bash
flux build kustomization <name> \
  --namespace <namespace> \
  --path ./path/to/app \
  --kustomization-file ./path/to/ks.yaml \
  --dry-run \
  --strict-substitute
```

Parse or inspect the rendered resource and assert the exact target field equals the intended value; command success alone does not prove the edited substitution controls that field. Then run `git diff --check` and the repository's same Flux/Kustomize validation command used by CI. Match repository-pinned tool versions when practical so local validation and CI exercise the same renderer behavior.

After pushing, create a focused PR that explains the observed live condition, variable or field mapping, expected reconciliation effect, and operational risk. Read the PR back to verify base branch, head branch, changed-file set, and commit count, then watch all remote checks to terminal success. Do not report a PR as verified while checks are merely queued or pending.

### Post-merge rollout verification

Verify in this order:

```bash
${K[@]} -n flux-system get gitrepository <source> -o yaml
${K[@]} -n <namespace> get kustomization <app> -o yaml
${K[@]} -n <namespace> rollout status deployment/<app> --timeout=120s
${K[@]} -n <namespace> get deployment <app> -o yaml
${K[@]} -n <namespace> get pods -l app.kubernetes.io/name=<app> -o wide
```

Decision points:

- Source revision changed, target revision old: reconciliation or dependency is pending.
- Target revision current, Deployment generation unchanged: desired manifest may not differ.
- Deployment generation current, rollout incomplete: inspect scheduling, mounts, image pull, and probes.
- Rollout complete: verify the new pod's live probes, resources, restart count, and endpoint response.

## Probe failure diagnosis

Collect:

- Deployment probe definitions and `terminationGracePeriodSeconds`
- Pod events and last termination reason/exit code
- Previous container logs with timestamps
- Probe failure counters from kubelet metrics
- CPU usage, CFS throttling, memory working set, and restart counter
- Scheduled jobs and snapshots within several minutes of each failure

Interpretation:

- Liveness event followed by graceful shutdown log and SIGKILL at the grace-period boundary: kubelet-driven restart, not automatically OOM.
- Memory far below limit plus reason `Error`: OOM is unlikely.
- Probe failures recurring at a consistent minute after a backup schedule: investigate backup I/O and cleanup contention.
- High throttled-period ratio near failures: increase or remove the CPU limit before merely inflating memory.

Use readiness for rapid traffic removal and liveness for sustained failure. Do not alias identical aggressive probe timing when the application health endpoint can become slow under legitimate load.

## UniFi read-only investigation

### Telemetry-first path

Use the Unpoller service proxy:

```bash
${K[@]} get --raw \
  '/api/v1/namespaces/observability/services/http:unpoller:80/proxy/metrics'
```

Inspect exact metrics for:

- `unpoller_device_info`
- `unpoller_device_uplink_speed_mbps`
- `unpoller_device_uplink_max_speed_mbps`
- `unpoller_device_port_port_speed_bps`
- port errors and drops
- device and site disconnected/pending counts
- WAN state and latency

Use Prometheus `query_range` to establish whether a speed changed or has been stable for days.

### Deeper controller state

Inspect the Unpoller Deployment for its controller URL and secret reference. If authorized to read the secret, decode credentials only in process memory, authenticate to the UniFi OS login endpoint, retain cookies/CSRF token in memory, and query read-only Network endpoints such as:

```text
/proxy/network/api/s/default/stat/device
/proxy/network/v2/api/site/default/topology
/proxy/network/v2/api/site/default/ports/port-anomalies
```

Never print usernames, passwords, cookies, CSRF tokens, or raw secret data. Print only sanitized fields: device name/model, uplink peer and remote port, speed, max speed, duplex, autonegotiation, overrides, errors, drops, anomalies, and topology relation.

## Remote hardware identification and inventory

Use this order when the user wants physical-machine details without opening a rack:

1. Search the infrastructure repository and service documentation for workload hostnames, management addresses, Tailnet names, backup targets, PiKVM labels, and known MAC addresses.
2. Correlate the candidate with UniFi telemetry: IP, MAC, friendly name, VLAN, switch, and switch port. If the device is offline and absent from an instant Prometheus query, use the Prometheus series API over a historical window with an exact MAC matcher; historical labels often retain the last IP and topology identity.
3. Verify reachability of the management and SSH ports without changing power or network state.
4. Use an existing authorized SSH path where available. If a Kubernetes Secret already supplies the key for backups or automation, materialize it only to scratch storage with mode `0600`, delete it with a shell `trap`, and never print the key or password.
5. On the verified target, collect identifiers and inventory:

```bash
for field in \
  system-manufacturer \
  system-product-name \
  baseboard-manufacturer \
  baseboard-product-name \
  baseboard-version
do
  printf '%-30s ' "$field:"
  dmidecode -s "$field"
done

lsblk -d -o NAME,SIZE,ROTA,TRAN,MODEL
lspci -nn
dmidecode --type slot
```

Readable sysfs DMI fields under `/sys/class/dmi/id/` are a non-root fallback for board and system identity. `lsblk` describes installed devices, not empty M.2 sockets; use the exact board/system identifier to consult the manufacturer manual for slot count, lane sharing, boot support, and SATA-port disablement.

Treat contradictions as an identity failure, not an exotic hardware configuration. If the reachable workload host reports a different board, CPU family, or disk set than expected, preserve the useful discovery but continue asset correlation until the intended machine is identified.

## Hardware upgrade decision gate

Before recommending storage or memory purchases:

1. Enumerate all installed devices and available slots on the verified target.
2. Check SMART/NVMe health and measure workload latency or utilization during the reported problem.
3. Separate steady-state game performance from slower install, validation, backup, and restore operations.
4. Present a no-purchase path first when existing hardware can be tested safely.
5. Check current market pricing before naming a capacity or product as the default recommendation.

Recommend an upgrade as a measured remedy or explicit future optimization, not as a prerequisite inferred from rotational media alone.

## 100 Mbps decision table

- **`max_speed=100`, speed=100:** likely device capability.
- **`max_speed=1000`, forced speed/override=100:** configuration issue.
- **`max_speed=1000`, autonegotiation on at both ends, speed=100, no errors:** first suspect missing cable pairs, termination, keystone, coupler, or patch panel.
- **Same result after known-good direct cable and alternate upstream port:** suspect the endpoint port/PHY.
- **High CRC/error counters:** physical signal or cable fault is strongly supported.
- **No errors:** does not clear the cable; a clean two-pair link can negotiate and operate normally at 100 Mbps.

Safe isolation order:

1. Replace the shortest patch cable.
2. Bypass structured cabling and couplers with a direct known-good cable.
3. Move to another known-good upstream gigabit port.
4. If separately powered, test another endpoint port.
5. Only then consider forcing speed, bouncing the port, cable diagnostics, or replacing hardware—with explicit approval because the link may drop.
