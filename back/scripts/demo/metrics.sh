#!/usr/bin/env bash
# Этап 9. Метрики компонентов и собственные метрики приложения в Prometheus.
# Мониторинг для стенда: CONFHUB_PROJECT=confhub-lab monitoring/manage_monitoring.sh start
# Сценарий только читает метрики: COMPOSE_PROJECT=confhub ./scripts/demo/metrics.sh
set -euo pipefail
source "$(dirname "$0")/lib.sh"
prometheus="${PROMETHEUS_URL:-http://127.0.0.1:9090}"

query() {
    curl -fsS -m 10 -G "$prometheus/api/v1/query" --data-urlencode "query=$1" | python3 -c '
import json, sys
for row in json.load(sys.stdin)["data"]["result"]:
    labels = [str(row["metric"][name]) for name in sys.argv[2:] if name in row["metric"]]
    print("  %-44s %s" % (" ".join(labels) or sys.argv[1], round(float(row["value"][1]), 3)))
' "$@"
}

step "1. Источники метрик (1 — отвечает, 0 — нет)"
query 'up' job instance | sort

step "2. Встроенные метрики компонентов"
echo "  Linux, свободная память, байт";           query 'node_memory_MemAvailable_bytes'
echo "  PostgreSQL, соединения";                  query 'sum by (instance) (pg_stat_database_numbackends)' instance
echo "  Redis, занято памяти, байт";              query 'redis_memory_used_bytes' instance
echo "  HAProxy, реплик в работе";                query 'haproxy_backend_active_servers' proxy
echo "  nginx и WAF, принято запросов";           query 'nginx_http_requests_total' job
echo "  NATS, принято сообщений";                 query 'gnatsd_varz_in_msgs' server_id
echo "  etcd, есть лидер";                        query 'etcd_server_has_leader' instance
echo "  Elasticsearch, активных шардов";          query 'elasticsearch_cluster_health_active_shards'

step "3. Собственные метрики приложения"
echo "  http_requests_total, запросов по сервисам"; query 'sum by (service) (http_requests_total)' service
echo "  http_request_duration_seconds, p95 за 5 минут, с"
query 'histogram_quantile(0.95, sum by (service, le) (rate(http_request_duration_seconds_bucket[5m])))' service
echo "  confhub_queue_items, элементов в очередях"; query 'max by (service, queue, status) (confhub_queue_items)' service queue status
