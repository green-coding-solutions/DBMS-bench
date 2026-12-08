#!/bin/bash
# Counter sampler of the steady-state check (EDBT 2027 revision, see revision/README.md).
# Runs inside the SQL Server container.
#
#   sampler.sh loop <bench>   one SAMPLE line every 10 s until /tmp/reva-sampler.stop exists
#   sampler.sh once <bench>   one SAMPLE line, then exit
#
# Every line has the form `SAMPLE <epoch_microseconds> key=value key=value ...`. The script
# never fails the run. Keys of the benchmark database are left out until it exists.
#
# Keys (SQL Server 2025 performance counters and DMVs, checked on the pinned image). The
# counters named "/sec" are cumulative in sys.dm_os_performance_counters (cntr_type
# 272696576), the key drops the "/sec":
#   checkpoint_pages, background_writer_pages, lazy_writes, page_writes, page_reads,
#   database_pages             SQLServer:Buffer Manager
#   log_flushes, log_bytes_flushed, log_flush_write_time_ms, log_flush_waits
#                              SQLServer:Databases of the benchmark database
#   log_since_last_checkpoint_kb, active_log_size_kb, total_log_size_kb
#                              sys.dm_db_log_stats of the benchmark database, the redo that
#                              is not yet covered by a checkpoint
#   new_orders                 SUM(d_next_o_id) over the district table (TPC-C), the
#                              cumulative New-Order count

MODE="${1:-loop}"
BENCH="${2:-tpcc}"
INTERVAL=10
STOP=/tmp/reva-sampler.stop
MAX_SECONDS=14400

case "$BENCH" in
    tpcc) DB=tpcc; DISTRICT=tpcc.dbo.district ;;
    *) DB=benchbase; DISTRICT=benchbase.dbo.district ;;
esac
[ "$BENCH" = ycsb ] && DISTRICT=

counters() {
    local neworders=''
    if [ -n "$DISTRICT" ]; then
        neworders="IF OBJECT_ID('$DISTRICT') IS NOT NULL EXEC('SELECT ''new_orders='' + CAST(SUM(CAST(d_next_o_id AS bigint)) AS varchar(30)) FROM $DISTRICT');"
    fi
    timeout 8 /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P Hammerdb_2024 -C -l 5 -h -1 -W -Q "SET NOCOUNT ON;
SELECT REPLACE(REPLACE(REPLACE(LOWER(RTRIM(counter_name)), '/sec', ''), ' (ms)', '_ms'), ' ', '_') + '=' + CAST(cntr_value AS varchar(30))
  FROM sys.dm_os_performance_counters
 WHERE object_name LIKE '%Buffer Manager%'
   AND counter_name IN ('Checkpoint pages/sec', 'Background writer pages/sec', 'Lazy writes/sec',
                        'Page writes/sec', 'Page reads/sec', 'Database pages');
SELECT REPLACE(REPLACE(REPLACE(LOWER(RTRIM(counter_name)), '/sec', ''), ' (ms)', '_ms'), ' ', '_') + '=' + CAST(cntr_value AS varchar(30))
  FROM sys.dm_os_performance_counters
 WHERE object_name LIKE '%:Databases%' AND RTRIM(instance_name) = '$DB'
   AND counter_name IN ('Log Flushes/sec', 'Log Bytes Flushed/sec', 'Log Flush Write Time (ms)', 'Log Flush Waits/sec');
IF DB_ID('$DB') IS NOT NULL
  SELECT 'log_since_last_checkpoint_kb=' + CAST(CAST(log_since_last_checkpoint_mb * 1024 AS bigint) AS varchar(30)) + CHAR(10)
       + 'active_log_size_kb=' + CAST(CAST(active_log_size_mb * 1024 AS bigint) AS varchar(30)) + CHAR(10)
       + 'total_log_size_kb=' + CAST(CAST(total_log_size_mb * 1024 AS bigint) AS varchar(30))
    FROM sys.dm_db_log_stats(DB_ID('$DB'));
$neworders"
}

sample() {
    local ts kv
    ts=$(date +%s%6N)
    kv=$(counters 2>/dev/null | tr -d '\r' | grep -E '^[a-z0-9_]+=[0-9]+(\.[0-9]+)?$' | tr '\n' ' ')
    echo "SAMPLE $ts ${kv% }"
}

if [ "$MODE" = once ]; then
    sample
    exit 0
fi

echo "SAMPLER START engine=mssql bench=$BENCH interval_s=$INTERVAL"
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
