# oci-ram-keeper

Holds total RAM usage near `TARGET_PCT` (default 25%) so an Always Free A1 VM
is not seen as idle by Oracle's memory rule. Margin only: see the main README.

How it stays safe:
1. It only fills the gap between what other services use and `TARGET_PCT`;
   if they already use more, it holds nothing.
2. Its own soft cap is `CAP_PCT` (18%); systemd `MemoryMax=20%` is the hard
   wall, `MemorySwapMax=0`, `OOMScoreAdjust=1000` (killed first), `Nice=19`,
   idle IO, `CPUQuota=10%`, no network, dynamic user.
3. It polls every 10 s and gives memory back at once when others grow, when
   `MemAvailable` drops under `MIN_AVAIL_PCT`, or when memory pressure (PSI)
   appears; it grows at most 256 MB per minute.
4. `END_DATE` (YYYY-MM-DD) makes it release everything and exit after that
   date; empty means it runs until you stop it.

Commands:
- `systemctl status oci-ram-keeper`
- `journalctl -u oci-ram-keeper | tail` (a summary line every 15 minutes)
- `systemctl show oci-ram-keeper -p MemoryCurrent`
- Stop for good: `sudo systemctl disable --now oci-ram-keeper`
