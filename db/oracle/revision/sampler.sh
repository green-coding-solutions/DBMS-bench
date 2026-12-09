#!/bin/bash
# Counter sampler of the steady-state check (EDBT 2027 revision, see revision/README.md).
# Runs inside the Oracle Database Free container.
#
#   sampler.sh loop <bench>   one SAMPLE line every 10 s until /tmp/reva-sampler.stop exists
#   sampler.sh once <bench>   one SAMPLE line, then exit
#
# Every line has the form `SAMPLE <epoch_microseconds> key=value key=value ...`. The script
# never fails the run. While the configuration step restarts the instance, or before the
# build, the failing queries only drop their keys from that line.
#
# Keys (Oracle AI Database 26ai Free 23.26.3, checked on the pinned image). From v$sysstat,
# with the statistic name lower-cased and blanks replaced by underscores:
#   redo_size, redo_writes, redo_blocks_written, redo_log_space_requests, user_commits
#   physical_writes, physical_write_bytes, physical_writes_from_cache,
#   physical_writes_non_checkpoint, dbwr_checkpoint_buffers_written, dbwr_checkpoints,
#   background_checkpoints_started, background_checkpoints_completed
# From v$database and v$instance_recovery:
#   current_scn, checkpoint_scn       current SCN and the SCN of the last checkpoint
#   actual_redo_blks, target_redo_blks   redo blocks a crash recovery would apply now and
#                                     the target, the checkpoint age of Oracle
#   new_orders                        SUM(d_next_o_id) over tpcc.district (TPC-C) or
#                                     benchbase.district (CH-benCHmark) in FREEPDB1, the
#                                     cumulative New-Order count

MODE="${1:-loop}"
BENCH="${2:-tpcc}"
INTERVAL=10
STOP=/tmp/reva-sampler.stop
MAX_SECONDS=14400

case "$BENCH" in
    tpcc) DISTRICT=tpcc.district ;;
    chbenchmark) DISTRICT=benchbase.district ;;
    *) DISTRICT= ;;
esac

counters() {
    local neworders=''
    if [ -n "$DISTRICT" ]; then
        neworders="alter session set container = FREEPDB1;
select 'new_orders='||sum(d_next_o_id) from $DISTRICT;"
    fi
    timeout 8 sqlplus -s -L / as sysdba <<EOF
set pagesize 0 linesize 300 feedback off heading off verify off echo off
select replace(lower(name), ' ', '_')||'='||value from v\$sysstat
 where name in ('redo size', 'redo writes', 'redo blocks written', 'redo log space requests', 'user commits',
                'physical writes', 'physical write bytes', 'physical writes from cache',
                'physical writes non checkpoint', 'DBWR checkpoint buffers written', 'DBWR checkpoints',
                'background checkpoints started', 'background checkpoints completed');
select 'current_scn='||current_scn||chr(10)||'checkpoint_scn='||checkpoint_change# from v\$database;
select 'actual_redo_blks='||actual_redo_blks||chr(10)||'target_redo_blks='||target_redo_blks from v\$instance_recovery;
$neworders
exit
EOF
}

sample() {
    local ts kv
    ts=$(date +%s%6N)
    kv=$(counters 2>/dev/null | grep -E '^[a-z0-9_]+=[0-9]+(\.[0-9]+)?$' | tr '\n' ' ')
    echo "SAMPLE $ts ${kv% }"
}

if [ "$MODE" = once ]; then
    sample
    exit 0
fi

echo "SAMPLER START engine=oracle bench=$BENCH interval_s=$INTERVAL"
start=$(date +%s)
n=0
while :; do
    sample
    if [ -e "$STOP" ]; then
        echo "SAMPLER STOPPED"
        exit 0
    fi
    now=$(date +%s)
    if [ $((now - start)) -ge $MAX_SECONDS ]; then
        echo "SAMPLER STOPPED max_seconds=$MAX_SECONDS"
        exit 0
    fi
    n=$((n + 1))
    if [ $((start + n * INTERVAL)) -le "$now" ]; then
        n=$(((now - start) / INTERVAL + 1))
    fi
    while [ "$(date +%s)" -lt $((start + n * INTERVAL)) ] && [ ! -e "$STOP" ]; do
        sleep 1
    done
done
