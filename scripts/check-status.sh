#!/usr/bin/env bash
# check-status.sh: read-only health check of an OCI VM against the Always Free
# idle-reclamation rule. Changes nothing. Run on the VM (sudo optional).
#
# Rule (docs.oracle.com/iaas/Content/FreeTier/resourceref.htm): an Always Free
# VM is "idle" if, over 7 days, ALL of these are true:
#   CPU p95 < 20%, network < 20%, memory < 20% (memory rule: A1 shapes only).
# Oracle measures with the Oracle Cloud Agent (namespace oci_computeagent).
# Its MemoryUtilization tracks roughly (MemTotal - MemAvailable) / MemTotal,
# so that is the number printed here. Confirm it in the OCI Console.
set -uo pipefail

hr() { printf '\n== %s\n' "$1"; }
ok() { printf '  [ok]   %s\n' "$*"; }
warn() { printf '  [WARN] %s\n' "$*"; }
info() { printf '  %s\n' "$*"; }

hr "Instance"
meta=$(curl -sf --noproxy '*' -m 3 -H 'Authorization: Bearer Oracle' http://169.254.169.254/opc/v2/instance/ 2>/dev/null || true)
if [[ $meta == \{* ]] && command -v python3 >/dev/null; then
  printf '%s' "$meta" | python3 -c '
import json, sys
d = json.load(sys.stdin)
sc = d.get("shapeConfig") or {}
print("  shape:", d.get("shape"), "| ocpus:", sc.get("ocpus"), "| memory GB:", sc.get("memoryInGBs"))
print("  region:", d.get("canonicalRegionName") or d.get("region"), "| created:", d.get("timeCreated"))
ac = d.get("agentConfig") or {}
print("  agent monitoringDisabled:", ac.get("monitoringDisabled"))
'
  shape=$(printf '%s' "$meta" | python3 -c 'import json,sys;print(json.load(sys.stdin).get("shape",""))')
else
  warn "OCI metadata not reachable (not on OCI, or blocked)"
  shape=""
fi

hr "Memory (what Oracle's MemoryUtilization roughly reports)"
total=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
avail=$(awk '/^MemAvailable:/{print $2}' /proc/meminfo)
used_pct=$(awk -v t="$total" -v a="$avail" 'BEGIN{printf "%.1f", 100*(t-a)/t}')
info "used (MemTotal-MemAvailable): ${used_pct}% of $((total / 1024)) MB"
if [[ $shape == *A1* ]]; then
  if awk -v u="$used_pct" 'BEGIN{exit !(u >= 25)}'; then ok "memory is above 25% (safe margin over 20%)"
  elif awk -v u="$used_pct" 'BEGIN{exit !(u >= 20)}'; then warn "memory is between 20% and 25%: thin margin"
  else warn "memory is under 20%: on its own it does not protect this A1 VM"; fi
else
  info "memory rule only applies to A1 shapes"
fi

hr "CPU and network history (sysstat, if installed)"
if command -v sar >/dev/null; then
  for f in $(ls -1t /var/log/sysstat/sa[0-9]* 2>/dev/null | head -7); do
    p95=$(LC_ALL=C sar -u -f "$f" 2>/dev/null | awk '$NF ~ /^[0-9.]+$/ && $1 != "Average:" {print 100-$NF}' | sort -n \
      | awk '{a[NR]=$1} END{if(NR) printf "%.1f", a[int(NR*0.95)>0?int(NR*0.95):1]}')
    [[ -n $p95 ]] && info "$(basename "$f"): CPU p95 ${p95}%"
  done
  info "network (avg kB/s, all interfaces, today):"
  LC_ALL=C sar -n DEV 2>/dev/null | awk '/^Average:/ && $2 != "lo" && $2 != "IFACE" {printf "    %s rx %s tx %s\n", $2, $5, $6}'
  info "CPU p95 and network under 20% are normal for small apps: they count as idle."
else
  info "sysstat not installed (apt install sysstat) - check CPU in the OCI Console instead"
fi

hr "Oracle Cloud Agent (sends the metrics Oracle uses)"
if snap list oracle-cloud-agent >/dev/null 2>&1 || systemctl list-units --no-pager 2>/dev/null | grep -qi oracle-cloud-agent; then
  ok "oracle-cloud-agent present"
  if pgrep -f gomon >/dev/null; then ok "gomon (metrics plugin) running"
  else warn "gomon not running: Oracle may get no memory metric"; fi
else
  warn "oracle-cloud-agent not found: Oracle cannot see memory; only CPU/network count"
fi

hr "RAM keeper"
if systemctl list-unit-files oci-ram-keeper.service >/dev/null 2>&1 && systemctl is-active --quiet oci-ram-keeper; then
  ok "oci-ram-keeper active, holding $(systemctl show oci-ram-keeper -p MemoryCurrent --value | awk '{printf "%d MB", $1/1048576}')"
else
  info "oci-ram-keeper not running (fine if the account is Pay As You Go or memory is already > 25%)"
fi

hr "Off-server backup"
if systemctl list-timers --all --no-pager 2>/dev/null | grep -q pg-backup; then
  systemctl list-timers --all --no-pager | grep pg-backup | sed 's/^/  /'
  [[ -r /var/lib/pg-backup/last-status.json ]] && info "last: $(cat /var/lib/pg-backup/last-status.json)"
else
  warn "no pg-backup timer: if the VM is reclaimed or the account suspended, local data is gone"
fi

hr "Disk"
df -h / | sed 's/^/  /'

hr "Do in the OCI Console (cannot be checked from inside the VM)"
  info "1. Account type: Pay As You Go (reclaim notices target Always Free accounts; Always Free resources stay free)."
info "2. Budget with an alert at a small amount (e.g. 1 USD) and, if wanted, compartment quotas."
info "3. Metrics: oci_computeagent MemoryUtilization and CpuUtilization over 7 days."
info "4. MFA on, plus saved bypass codes; sign in at least once a month."
info "5. Free block storage is 200 GB total (boot volumes count): stay under it."
