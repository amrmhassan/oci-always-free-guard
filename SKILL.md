---
name: oci-always-free-guard
description: Use when someone wants to keep an Oracle Cloud (OCI) Always Free VM from being reclaimed as idle or lost with its data, or asks whether tricks like RAM fillers, stress scripts or upgrading to Pay As You Go actually work.
---

# Keep an Oracle Cloud Always Free VM from being taken

Goal: the VM stays up and costs nothing, and if Oracle ever takes it anyway,
nothing is lost and it can be rebuilt elsewhere in under an hour.

Work read-only first. Change nothing on a server or an account until the owner
approves that specific change. Never type the owner's passwords or MFA codes,
and never print or paste secrets.

## 1. Know the actual rules (re-check the links, they change)

1. **Idle reclamation** (official: https://docs.oracle.com/iaas/Content/FreeTier/resourceref.htm):
   an Always Free VM is idle if, over a 7-day period, **all** of these hold:
   CPU 95th percentile < 20%, network < 20%, memory < 20%. The memory rule
   applies to **A1 (Arm) shapes only**. One metric at or above 20% is enough
   to not be idle. On a 12 GB A1 VM, 20% is about 2.4 GB.
2. **How Oracle measures**: the Oracle Cloud Agent's monitoring plugin
   (namespace `oci_computeagent`, metrics `CpuUtilization`,
   `MemoryUtilization`, `NetworksBytesIn/Out`). Oracle does not publish the
   memory formula; observed in practice it tracks
   `(MemTotal - MemAvailable) / MemTotal`, not the stricter "used minus
   cache" figure that `sar` shows. Always confirm in the Console metrics.
   If the agent or its monitoring plugin is off, Oracle has no memory metric.
3. **Reclaimed means stopped**, per Oracle's notices; restarting an A1 VM later
   can fail with "out of host capacity". Treat it as a real outage.
4. **Abandoned accounts** (Free Tier FAQ, https://www.oracle.com/cloud/free/faq/):
   accounts idle 30+ days may be suspended or terminated. Sign in now and then.
5. **Pay As You Go (PAYG)**: Always Free resources stay free after upgrading
   (documented). That PAYG ends idle reclamation is **not written in the
   docs**, but Oracle's reclamation notices say they apply to Always Free
   customers, and that matches what PAYG users report. It is the clean fix.
6. **Limits change without notice**: in June 2026 Oracle cut Always Free A1
   from 4 OCPU / 24 GB to 2 OCPU / 12 GB (docs now say 1,500 OCPU-hours and
   9,000 GB-hours a month). Free block storage is 200 GB total, boot volumes
   included; 5 volume backups.

## 2. Check the current state (read-only)

1. On the VM: `scripts/check-status.sh` (shape, memory as Oracle sees it,
   CPU p95 history from sysstat, cloud agent, keeper, backups, disk).
2. In the OCI Console, read:
   1. Account type (Billing > Upgrade and Manage Payment): Free Tier or PAYG.
   2. Monitoring > Metrics Explorer, namespace `oci_computeagent`, last 7
      days: `CpuUtilization[1h].percentile(0.95)`,
      `MemoryUtilization[1h].mean()`, `NetworksBytesIn[1h].rate()`.
   3. Block storage total vs 200 GB; anything that is not Always Free.
   4. Budgets, quotas, Cost Analysis, announcements.
   5. Identity: MFA on, bypass codes saved, recovery email set.
3. Report to the owner what is true, the real numbers, and the risks, before
   proposing changes. Use `docs/console-checklist.md`.

## 3. Protect it, in this order

1. **Off-server backups first.** This is the only thing that saves the data if
   the VM or account is lost for any reason. Use `backup/pg-backup.sh`
   (nightly, read-only `pg_dump`, `age`-encrypted, uploaded to a private
   bucket with a token scoped to that one bucket, verified by download,
   7 daily + 4 weekly). Keep the age private key off the VM, in two places.
   Prove it with `backup/restore-test.sh` into a throwaway offline container.
   Also back up config: compose files, reverse proxy, env files, secrets.
2. **Upgrade to PAYG** (owner does this; it needs their card). Then at once:
   a **budget alert** at a small amount and, if wanted, **compartment quotas**
   that block paid shapes. Stay inside the free limits (A1 2 OCPU / 12 GB,
   200 GB storage).
3. **Account hygiene** (owner): MFA with saved bypass codes, recovery email,
   sign in at least monthly.
4. **Only if staying on Free Tier**: keep real workload, or run
   `ram-keeper/` to hold total memory around 25%. It is a margin, not a
   guarantee: it relies on an undocumented metric formula and on a rule
   Oracle can change. It never takes memory from real services (it only fills
   the gap up to the target, releases within seconds under pressure, and
   systemd caps it at 20% with OOM priority). Avoid CPU burners such as
   `stress-ng` loops: they waste the shared host and are easy to flag.
5. **Rebuild plan**: write down how to bring the stack up on another VPS from
   the backups (provision, restore DBs, restore config, switch DNS).

## 4. Rules while doing this

1. Production must not go down: no restarts of real services, dumps are
   read-only, everything runs at low priority.
2. Ask before every change on the server or the account, and before creating
   any key or token. Scope keys to one bucket, never admin.
3. Keep private details (IPs, tenancy names, bucket names, keys) out of any
   shared file or repo.
