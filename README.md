# oci-always-free-guard

A Claude skill plus small tools for keeping an **Oracle Cloud Always Free VM**
from being reclaimed as idle, and for making sure nothing is lost if it is.

Read [`SKILL.md`](SKILL.md) first: it has the official rules with links, how
Oracle actually measures, the order of protections and the safety rules.

## The honest summary

1. Oracle marks an Always Free VM idle when, over 7 days, CPU p95, network
   **and** memory (A1 shapes only) are all under 20%
   ([docs](https://docs.oracle.com/iaas/Content/FreeTier/resourceref.htm)).
   Small web apps are almost always under 20% CPU and network, so on A1 the
   memory figure is what keeps them alive.
2. **Upgrading to Pay As You Go is the clean fix.** Always Free resources stay
   free after the upgrade (documented). That PAYG stops idle reclamation is
   not stated in the docs, but Oracle's reclaim notices target Always Free
   customers. Add a budget alert right after upgrading.
3. A RAM keeper (included) only **adds margin** on Free Tier. It depends on an
   undocumented metric formula and a rule Oracle can change at any time, as it
   did in June 2026 when it halved the A1 allowance without announcement.
4. The real guarantee is an **off-server, tested backup** so you can rebuild
   anywhere. That is included too.

## What is in here

| Path | What it does |
| --- | --- |
| `SKILL.md` | The skill: rules, checks, protection order, safety rules |
| `scripts/check-status.sh` | Read-only check on the VM: shape, memory as Oracle sees it, CPU p95 history, cloud agent, keeper, backups |
| `ram-keeper/` | systemd service that holds total RAM near a target (default 25%), capped, releases instantly under pressure |
| `backup/pg-backup.sh` | Nightly read-only `pg_dump` of PostgreSQL in Docker + roles + config, `age`-encrypted, uploaded with rclone, verified, 7 daily + 4 weekly |
| `backup/restore-test.sh` | Restores a bundle into a throwaway offline container and compares every table's row count |
| `docs/console-checklist.md` | What to read and set in the OCI Console |

## Install

RAM keeper (only if you stay on Free Tier):

```bash
sudo install -D -m 755 ram-keeper/oci-ram-keeper.py /opt/oci-ram-keeper/oci-ram-keeper.py
sudo install -m 644 ram-keeper/oci-ram-keeper.default /etc/default/oci-ram-keeper
sudo install -m 644 ram-keeper/oci-ram-keeper.service /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now oci-ram-keeper
```

Backup:

```bash
sudo apt-get install -y age rclone
sudo install -D -m 755 backup/pg-backup.sh /opt/pg-backup/pg-backup.sh
sudo install -m 644 backup/pg-backup.default.example /etc/default/pg-backup   # then edit it
sudo ./backup/write-remote-env.sh    # paste endpoint, key id, secret (bucket-scoped token)
sudo install -m 644 backup/pg-backup.service backup/pg-backup.timer /etc/systemd/system/
sudo PG_BACKUP_CONFIG=/etc/default/pg-backup /opt/pg-backup/pg-backup.sh --dry-run
sudo systemctl daemon-reload && sudo systemctl start pg-backup && cat /var/lib/pg-backup/last-status.json
sudo systemctl enable --now pg-backup.timer
```

Then download one bundle to your own machine and run
`backup/restore-test.sh bundle.tar.age ~/.config/age/identity.txt postgres:17-alpine`.

Status:

```bash
bash scripts/check-status.sh
```

## Using it as a Claude skill

Copy this folder into your skills directory (for Claude Code:
`~/.claude/skills/oci-always-free-guard/`), or upload `SKILL.md` as a skill.

## License

MIT
