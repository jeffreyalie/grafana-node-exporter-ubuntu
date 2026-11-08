#!/bin/bash
# Managed by Ansible. Writes one set of metrics per GPU in Prometheus text format.
# Atomic write (tmp + mv) so node_exporter never reads a half-written file.
# On nvidia-smi failure the file is removed, so the metrics disappear instead of going stale.
set -u
OUT="${OUT:-/var/lib/prometheus/node-exporter/nvidia_gpu.prom}"
NVSMI="${NVSMI:-/usr/bin/nvidia-smi}"
TMP="${OUT}.tmp"

if ! raw=$("$NVSMI" --query-gpu=index,utilization.gpu,memory.used,memory.total,temperature.gpu \
              --format=csv,noheader,nounits 2>/dev/null) || [ -z "$raw" ]; then
  rm -f "$OUT" "$TMP"
  exit 1
fi

printf '%s\n' "$raw" | awk -F', *' '
function isnum(v) { return v ~ /^[0-9]+(\.[0-9]+)?$/ }
{ n++; idx[n]=$1; util[n]=$2; mu[n]=$3; mt[n]=$4; temp[n]=$5 }
END {
  print "# HELP node_nvidia_gpu_utilization_percent GPU utilisation in percent"
  print "# TYPE node_nvidia_gpu_utilization_percent gauge"
  for (i=1; i<=n; i++) if (isnum(util[i])) printf "node_nvidia_gpu_utilization_percent{gpu=\"%s\"} %s\n", idx[i], util[i]
  print "# HELP node_nvidia_gpu_memory_used_bytes GPU memory in use"
  print "# TYPE node_nvidia_gpu_memory_used_bytes gauge"
  for (i=1; i<=n; i++) if (isnum(mu[i])) printf "node_nvidia_gpu_memory_used_bytes{gpu=\"%s\"} %d\n", idx[i], mu[i]*1048576
  print "# HELP node_nvidia_gpu_memory_total_bytes GPU memory total"
  print "# TYPE node_nvidia_gpu_memory_total_bytes gauge"
  for (i=1; i<=n; i++) if (isnum(mt[i])) printf "node_nvidia_gpu_memory_total_bytes{gpu=\"%s\"} %d\n", idx[i], mt[i]*1048576
  print "# HELP node_nvidia_gpu_temperature_celsius GPU temperature in degrees Celsius"
  print "# TYPE node_nvidia_gpu_temperature_celsius gauge"
  for (i=1; i<=n; i++) if (isnum(temp[i])) printf "node_nvidia_gpu_temperature_celsius{gpu=\"%s\"} %s\n", idx[i], temp[i]
}' > "$TMP" && mv "$TMP" "$OUT"
