#!/usr/bin/env python3
"""oci-ram-keeper: keep total RAM usage above a floor so the Oracle Always Free
A1 instance is never seen as idle (OCI reclaims A1 instances when 7-day memory
utilisation stays under 20%, together with low CPU and network).

Design (safe by construction):
  * Only ever fills the gap between what other services use and TARGET_PCT.
    If other services already use >= TARGET_PCT it holds nothing.
  * Never holds more than CAP_PCT of RAM (systemd MemoryMax is the hard wall).
  * Shrinks immediately (every POLL_SEC) when others need memory or when the
    kernel reports memory pressure; grows slowly (GROW_STEP_MB per GROW_SEC).
  * Memory is anonymous mmap chunks: munmap returns it to the kernel at once.
  * Runs forever by default. If END_DATE (YYYY-MM-DD) is set, it releases
    everything after that date and exits 0 (systemd won't restart it).
Config comes from environment (see /etc/default/oci-ram-keeper).
"""
import datetime as dt
import mmap
import os
import signal
import sys
import time

MB = 1024 * 1024
PAGE = mmap.PAGESIZE


def env_float(name, default):
    try:
        return float(os.environ.get(name, default))
    except ValueError:
        return float(default)


TARGET_PCT = env_float("TARGET_PCT", 25)      # total usage (others + keeper) to hold
FLOOR_PCT = env_float("FLOOR_PCT", 25)        # informational: the % you want to stay above
CAP_PCT = env_float("CAP_PCT", 18)            # soft cap; systemd MemoryMax=20% is the hard one
MIN_AVAIL_PCT = env_float("MIN_AVAIL_PCT", 35)  # if MemAvailable < this %, release
PSI_RELEASE = env_float("PSI_RELEASE", 5.0)   # memory "some avg10" % that triggers full release
CHUNK_MB = int(env_float("CHUNK_MB", 64))
GROW_STEP_MB = int(env_float("GROW_STEP_MB", 256))
POLL_SEC = env_float("POLL_SEC", 10)
GROW_SEC = env_float("GROW_SEC", 60)
LOG_SEC = env_float("LOG_SEC", 900)
END_DATE = os.environ.get("END_DATE", "").strip()  # empty = never stop

chunks = []
running = True


def log(msg):
    print(msg, flush=True)


def meminfo():
    vals = {}
    with open("/proc/meminfo") as f:
        for line in f:
            k, v = line.split(":", 1)
            vals[k] = int(v.split()[0]) * 1024
    return vals["MemTotal"], vals["MemAvailable"]


def psi_some_avg10():
    try:
        with open("/proc/pressure/memory") as f:
            for line in f:
                if line.startswith("some"):
                    for part in line.split():
                        if part.startswith("avg10="):
                            return float(part[6:])
    except OSError:
        pass
    return 0.0


def held():
    return len(chunks) * CHUNK_MB * MB


def grow_one():
    m = mmap.mmap(-1, CHUNK_MB * MB, flags=mmap.MAP_PRIVATE | mmap.MAP_ANONYMOUS)
    # touch every page so it is really resident (counts as used memory)
    for off in range(0, CHUNK_MB * MB, PAGE):
        m[off] = 1
    chunks.append(m)


def shrink_one():
    chunks.pop().close()


def release_all():
    while chunks:
        shrink_one()


def past_end():
    if not END_DATE:
        return False
    try:
        end = dt.date.fromisoformat(END_DATE)
    except ValueError:
        return False
    return dt.date.today() > end


def stop(*_):
    global running
    running = False


def main():
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    try:
        os.nice(19)
    except OSError:
        pass
    log(f"start target={TARGET_PCT}% floor={FLOOR_PCT}% cap={CAP_PCT}% "
        f"min_avail={MIN_AVAIL_PCT}% end={END_DATE or 'never'}")
    last_grow = 0.0
    last_log = 0.0
    while running:
        if past_end():
            release_all()
            log(f"end date {END_DATE} passed, released memory, exiting")
            return 0
        total, avail = meminfo()
        mine = held()
        used = total - avail
        others = max(used - mine, 0)
        cap = int(total * CAP_PCT / 100)
        want = int(total * TARGET_PCT / 100) - others
        want = max(0, min(want, cap))
        now = time.monotonic()
        psi = psi_some_avg10()

        if psi >= PSI_RELEASE or avail < total * MIN_AVAIL_PCT / 100:
            # others need memory: give everything back right away
            if chunks:
                release_all()
                log(f"release-all psi={psi} avail={avail // MB}MB")
        elif mine >= want + CHUNK_MB * MB:
            # others grew: shrink right away, keep just enough to reach target
            while chunks and held() - CHUNK_MB * MB >= want:
                shrink_one()
            log(f"shrink mine={held() // MB}MB others={others // MB}MB")
        elif mine < want and now - last_grow >= GROW_SEC:
            step = 0
            while held() < want and step < GROW_STEP_MB:
                grow_one()
                step += CHUNK_MB
            last_grow = now

        if now - last_log >= LOG_SEC:
            total, avail = meminfo()
            log(f"used={100 * (total - avail) / total:.1f}% "
                f"mine={held() // MB}MB others={others // MB}MB psi={psi}")
            last_log = now
        time.sleep(POLL_SEC)
    release_all()
    log("stopped, released memory")
    return 0


if __name__ == "__main__":
    sys.exit(main())
