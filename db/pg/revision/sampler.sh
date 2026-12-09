#!/bin/bash
# Counter sampler of the steady-state check (EDBT 2027 revision, see revision/README.md).
# Runs inside the PostgreSQL container.
#
#   sampler.sh loop <bench>   one SAMPLE line every 10 s until /tmp/reva-sampler.stop exists
#   sampler.sh once <bench>   one SAMPLE line, then exit
#
# Every line has the form `SAMPLE <epoch_microseconds> key=value key=value ...`. The script
# never fails the run. A query that errors (the benchmark tables do not exist before the
# build) only drops its keys from that line.
#
# Keys (PostgreSQL 18.6 functions and statistics views, checked on the pinned image):
#   wal_lsn                     pg_current_wal_lsn() in bytes
#   redo_lsn, checkpoint_age    redo start of the last checkpoint (pg_control_checkpoint())
#                               and the WAL bytes written since, which a crash would replay
#   wal_records, wal_fpi, wal_bytes, wal_buffers_full              pg_stat_wal
#   ckpt_num_timed, ckpt_num_requested, ckpt_num_done, ckpt_write_time_ms,
#   ckpt_sync_time_ms, ckpt_buffers_written                        pg_stat_checkpointer
#   bgw_buffers_clean, bgw_maxwritten_clean, bgw_buffers_alloc     pg_stat_bgwriter
#   backend_writes              relation writes by client backends (pg_stat_io)
#   dead_tuples, live_tuples, autovacuum_count, autoanalyze_count  pg_stat_user_tables
#   new_orders                  SUM(d_next_o_id) over the district table (TPC-C and
#                               CH-benCHmark), the cumulative New-Order count
#
# The last two lines are per database. HammerDB builds TPC-C in the database postgres and
# BenchBase its workloads in benchbase, so they are read from the database of the benchmark.
# Until that database exists their keys are missing from the line.

MODE="${1:-loop}"
BENCH="${2:-tpcc}"
INTERVAL=10
STOP=/tmp/reva-sampler.stop
MAX_SECONDS=14400

case "$BENCH" in
    tpcc) DB=postgres; DISTRICT=district ;;
    chbenchmark) DB=benchbase; DISTRICT=district ;;
    *) DB=benchbase; DISTRICT= ;;
esac

counters() {
    local args=()
    if [ -n "$DISTRICT" ]; then
        args=(-c "select 'new_orders='||sum(d_next_o_id) from $DISTRICT")
    fi
    timeout 8 psql -U postgres -d postgres -AtX \
        -c "select unnest(array['wal_lsn='||pg_wal_lsn_diff(pg_current_wal_lsn(), '0/0'),
                                'redo_lsn='||pg_wal_lsn_diff(redo_lsn, '0/0'),
                                'checkpoint_age='||pg_wal_lsn_diff(pg_current_wal_lsn(), redo_lsn)])
              from pg_control_checkpoint()" \
        -c "select unnest(array['wal_records='||wal_records, 'wal_fpi='||wal_fpi, 'wal_bytes='||wal_bytes,
                                'wal_buffers_full='||wal_buffers_full]) from pg_stat_wal" \
        -c "select unnest(array['ckpt_num_timed='||num_timed, 'ckpt_num_requested='||num_requested,
                                'ckpt_num_done='||num_done, 'ckpt_write_time_ms='||write_time,
                                'ckpt_sync_time_ms='||sync_time, 'ckpt_buffers_written='||buffers_written])
              from pg_stat_checkpointer" \
        -c "select unnest(array['bgw_buffers_clean='||buffers_clean, 'bgw_maxwritten_clean='||maxwritten_clean,
                                'bgw_buffers_alloc='||buffers_alloc]) from pg_stat_bgwriter" \
        -c "select 'backend_writes='||coalesce(sum(writes), 0) from pg_stat_io
             where backend_type = 'client backend' and object = 'relation'"
    timeout 4 psql -U postgres -d "$DB" -AtX \
        -c "select unnest(array['dead_tuples='||coalesce(sum(n_dead_tup), 0), 'live_tuples='||coalesce(sum(n_live_tup), 0),
                                'autovacuum_count='||coalesce(sum(autovacuum_count), 0),
                                'autoanalyze_count='||coalesce(sum(autoanalyze_count), 0)]) from pg_stat_user_tables" \
        "${args[@]}"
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

echo "SAMPLER START engine=pg bench=$BENCH interval_s=$INTERVAL"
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
