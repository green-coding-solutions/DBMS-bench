#!/bin/bash
# Drain step of the steady-state check (EDBT 2027 revision, see revision/README.md).
# Runs inside the Oracle Database Free container right after the measured window and
# forces the writes that Oracle deferred during it, so that their energy lands in this phase.
#
# ALTER SYSTEM CHECKPOINT makes the database writer write every dirty buffer. The level's
# own settings stay untouched. The step prints the counters before and after, the seconds
# it took and DRAIN DONE. After 20 minutes it prints DRAIN TIMEOUT instead. It always exits
# 0, because a failed step would discard the whole run. At the end it stops the sampler
# after one last sample.

BENCH="${1:-tpcc}"
LIMIT=1200
HERE="$(dirname "$0")"
STOP=/tmp/reva-sampler.stop
SAMPLES=/tmp/reva-samples.log

echo "=== DRAIN (Oracle: ALTER SYSTEM CHECKPOINT) ==="
echo "DRAIN BEFORE $(bash "$HERE/sampler.sh" once "$BENCH" | cut -d' ' -f2-)"
t0=$(date +%s%N)
timeout "$LIMIT" sqlplus -s -L / as sysdba <<'EOF' 2>&1
WHENEVER SQLERROR EXIT 1
ALTER SYSTEM CHECKPOINT;
exit
EOF
rc=$?
ms=$((($(date +%s%N) - t0) / 1000000))
case $rc in
    0) status=DONE ;;
    124) status=TIMEOUT ;;
    *) status="FAILED rc=$rc" ;;
esac
echo "DRAIN AFTER $(bash "$HERE/sampler.sh" once "$BENCH" | cut -d' ' -f2-)"
printf 'DRAIN SECONDS=%d.%03d\n' $((ms / 1000)) $((ms % 1000))
echo "DRAIN $status"

touch "$STOP"
for _ in $(seq 1 30); do
    grep -q '^SAMPLER STOPPED' "$SAMPLES" 2>/dev/null && break
    sleep 1
done
grep -q '^SAMPLER STOPPED' "$SAMPLES" 2>/dev/null && echo 'SAMPLER STOPPED after its last sample' || echo 'SAMPLER DID NOT CONFIRM THE STOP'
exit 0
