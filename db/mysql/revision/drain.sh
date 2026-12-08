#!/bin/bash
# Drain step of the steady-state check (EDBT 2027 revision, see revision/README.md).
# Runs inside the MySQL container right after the measured window and forces the writes
# that InnoDB deferred during it, so that their energy lands in this phase.
#
# innodb_max_dirty_pages_pct_lwm and innodb_max_dirty_pages_pct are set to 0, which makes
# the page cleaners flush every dirty page. innodb_io_capacity and innodb_io_capacity_max
# are set to 20000 for the drain, the same value at every level and for MySQL and MariaDB.
# The level's own flush rate is no fair device here. MariaDB ships 200 pages per second, and
# a T1 run with its 6 GB pool still had 106100 of 158516 dirty pages after 20 minutes (local
# run 19d053fb of 2026-12-07). PostgreSQL, Oracle and SQL Server drain with a manual
# checkpoint, which is not throttled either.
#
# The step waits until the dirty page count, the current LSN and the checkpoint age are at
# rest: unchanged over 5 polls one second apart with no dirty page left, or unchanged over
# 15 polls whatever the count. It then restores the four settings of the level.
#
# It prints the counters before and after, the seconds it took and DRAIN DONE. After 20
# minutes it prints DRAIN TIMEOUT instead. It always exits 0, because a failed step would
# discard the whole run. At the end it stops the sampler after one last sample.

BENCH="${1:-tpcc}"
LIMIT=1200
DRAIN_IO=20000
HERE="$(dirname "$0")"
STOP=/tmp/reva-sampler.stop
SAMPLES=/tmp/reva-samples.log

q() { MYSQL_PWD=mysql timeout 30 mysql -uroot -N -B -e "$1" 2>&1; }

state() {
    q "SELECT CONCAT(d.variable_value, ' ', c.variable_value, ' ',
              CAST(c.variable_value AS SIGNED) - CAST(k.variable_value AS SIGNED))
         FROM performance_schema.global_status d, performance_schema.global_status c,
              performance_schema.global_status k
        WHERE d.variable_name = 'Innodb_buffer_pool_pages_dirty'
          AND c.variable_name = 'Innodb_redo_log_current_lsn'
          AND k.variable_name = 'Innodb_redo_log_checkpoint_lsn'"
}

echo "=== DRAIN (MySQL InnoDB: flush all dirty pages, wait for the checkpoint) ==="
echo "DRAIN BEFORE $(bash "$HERE/sampler.sh" once "$BENCH" | cut -d' ' -f2-)"
pct=$(q 'SELECT @@GLOBAL.innodb_max_dirty_pages_pct')
lwm=$(q 'SELECT @@GLOBAL.innodb_max_dirty_pages_pct_lwm')
io=$(q 'SELECT @@GLOBAL.innodb_io_capacity')
iomax=$(q 'SELECT @@GLOBAL.innodb_io_capacity_max')
settings() {
    q "SELECT CONCAT('innodb_max_dirty_pages_pct=', @@GLOBAL.innodb_max_dirty_pages_pct, ' innodb_max_dirty_pages_pct_lwm=', @@GLOBAL.innodb_max_dirty_pages_pct_lwm, ' innodb_io_capacity=', @@GLOBAL.innodb_io_capacity, ' innodb_io_capacity_max=', @@GLOBAL.innodb_io_capacity_max)"
}
echo "DRAIN LEVEL innodb_max_dirty_pages_pct=$pct innodb_max_dirty_pages_pct_lwm=$lwm innodb_io_capacity=$io innodb_io_capacity_max=$iomax"
# The maximum goes up first, because innodb_io_capacity cannot exceed it.
q "SET GLOBAL innodb_io_capacity_max = $DRAIN_IO; SET GLOBAL innodb_io_capacity = $DRAIN_IO"
q 'SET GLOBAL innodb_max_dirty_pages_pct_lwm = 0; SET GLOBAL innodb_max_dirty_pages_pct = 0'
echo "DRAIN SET $(settings)"

t0=$(date +%s%N)
status=TIMEOUT
prev=''
same=0
polls=0
while :; do
    st=$(state)
    read -r dirty lsn age <<< "$st"
    if [ -n "$st" ] && [ "$st" = "$prev" ]; then same=$((same + 1)); else same=0; fi
    prev=$st
    polls=$((polls + 1))
    elapsed=$((($(date +%s%N) - t0) / 1000000000))
    if [ $((polls % 10)) -eq 0 ]; then
        echo "DRAIN PROGRESS t_s=$elapsed dirty_pages=$dirty lsn=$lsn checkpoint_age=$age"
    fi
    if [ "$dirty" = 0 ] && [ $same -ge 4 ]; then status=DONE; break; fi
    if [ $same -ge 14 ]; then status=DONE; break; fi
    if [ $elapsed -ge $LIMIT ]; then break; fi
    sleep 1
done
ms=$((($(date +%s%N) - t0) / 1000000))

echo "DRAIN AFTER $(bash "$HERE/sampler.sh" once "$BENCH" | cut -d' ' -f2-)"
echo "DRAIN REST dirty_pages=$dirty lsn=$lsn checkpoint_age=$age"
q "SET GLOBAL innodb_max_dirty_pages_pct = $pct; SET GLOBAL innodb_max_dirty_pages_pct_lwm = $lwm"
# The capacity goes down first, because the maximum cannot fall below it.
q "SET GLOBAL innodb_io_capacity = $io; SET GLOBAL innodb_io_capacity_max = $iomax"
echo "DRAIN RESTORED $(settings)"
printf 'DRAIN SECONDS=%d.%03d\n' $((ms / 1000)) $((ms % 1000))
echo "DRAIN $status"

touch "$STOP"
for _ in $(seq 1 30); do
    grep -q '^SAMPLER STOPPED' "$SAMPLES" 2>/dev/null && break
    sleep 1
done
grep -q '^SAMPLER STOPPED' "$SAMPLES" 2>/dev/null && echo 'SAMPLER STOPPED after its last sample' || echo 'SAMPLER DID NOT CONFIRM THE STOP'
exit 0
