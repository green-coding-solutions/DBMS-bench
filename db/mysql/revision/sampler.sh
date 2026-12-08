#!/bin/bash
# Counter sampler of the steady-state check (EDBT 2027 revision, see revision/README.md).
# Runs inside the MySQL container.
#
#   sampler.sh loop <bench>   one SAMPLE line every 10 s until /tmp/reva-sampler.stop exists
#   sampler.sh once <bench>   one SAMPLE line, then exit
#
# Every line has the form `SAMPLE <epoch_microseconds> key=value key=value ...`. The script
# never fails the run. A query that errors (the benchmark tables do not exist before the
# build) only drops its keys from that line.
#
# Keys (lower-cased MySQL 26.7 status variable names, checked on the pinned image):
#   innodb_redo_log_current_lsn, innodb_redo_log_checkpoint_lsn,
#   innodb_redo_log_flushed_to_disk_lsn   redo position, checkpoint and flush position
#   innodb_redo_log_logical_size          redo bytes between checkpoint and current LSN
#   checkpoint_age                        current LSN minus checkpoint LSN
#   innodb_os_log_written, innodb_log_writes   redo bytes and redo write requests
#   innodb_buffer_pool_pages_dirty, innodb_buffer_pool_bytes_dirty   deferred page writes
#   innodb_buffer_pool_pages_flushed, innodb_pages_written, innodb_dblwr_pages_written,
#   innodb_data_written                   page and data file writes done so far
#   history_list_length                   undo records not yet purged (innodb_metrics)
#   new_orders                            SUM(d_next_o_id) over the district table (TPC-C,
#                                         CH-benCHmark), the cumulative New-Order count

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
        neworders="SELECT CONCAT('new_orders=', SUM(d_next_o_id)) FROM $DISTRICT;"
    fi
    MYSQL_PWD=mysql timeout 8 mysql -uroot -N -B --force -e "
SELECT CONCAT(LOWER(variable_name), '=', variable_value) FROM performance_schema.global_status
 WHERE variable_name IN ('Innodb_redo_log_current_lsn', 'Innodb_redo_log_checkpoint_lsn',
  'Innodb_redo_log_flushed_to_disk_lsn', 'Innodb_redo_log_logical_size', 'Innodb_os_log_written',
  'Innodb_log_writes', 'Innodb_buffer_pool_pages_dirty', 'Innodb_buffer_pool_bytes_dirty',
  'Innodb_buffer_pool_pages_flushed', 'Innodb_pages_written', 'Innodb_dblwr_pages_written',
  'Innodb_data_written');
SELECT CONCAT('checkpoint_age=', CAST(c.variable_value AS SIGNED) - CAST(k.variable_value AS SIGNED))
  FROM performance_schema.global_status c, performance_schema.global_status k
 WHERE c.variable_name = 'Innodb_redo_log_current_lsn' AND k.variable_name = 'Innodb_redo_log_checkpoint_lsn';
SELECT CONCAT('history_list_length=', count) FROM information_schema.innodb_metrics WHERE name = 'trx_rseg_history_len';
$neworders"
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

echo "SAMPLER START engine=mysql bench=$BENCH interval_s=$INTERVAL"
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
