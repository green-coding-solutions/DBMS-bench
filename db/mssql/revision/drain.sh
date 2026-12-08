#!/bin/bash
# Drain step of the steady-state check (EDBT 2027 revision, see revision/README.md).
# Runs inside the SQL Server container right after the measured window and forces the
# writes that SQL Server deferred during it, so that their energy lands in this phase.
#
# CHECKPOINT in the benchmark database writes every dirty page of that database. The
# level's own settings (the recovery interval of T2 included) stay untouched. The step
# prints the counters before and after, the seconds it took and DRAIN DONE. After 20
# minutes it prints DRAIN TIMEOUT instead. It always exits 0, because a failed step would
# discard the whole run. At the end it stops the sampler after one last sample.

BENCH="${1:-tpcc}"
LIMIT=1200
HERE="$(dirname "$0")"
STOP=/tmp/reva-sampler.stop
SAMPLES=/tmp/reva-samples.log
case "$BENCH" in
    tpcc) DB=tpcc ;;
    *) DB=benchbase ;;
esac

echo "=== DRAIN (SQL Server: CHECKPOINT in database $DB) ==="
echo "DRAIN BEFORE $(bash "$HERE/sampler.sh" once "$BENCH" | cut -d' ' -f2-)"
t0=$(date +%s%N)
timeout "$LIMIT" /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P Hammerdb_2024 -C -b -l 30 -d "$DB" -Q 'CHECKPOINT' 2>&1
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
