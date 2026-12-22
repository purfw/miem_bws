#!/usr/bin/env bash
# Создаёт роль confhub_monitor для postgres-exporter: системная роль pg_monitor
# открывает статистику сервера, доступа к таблицам приложения у неё нет.
#   pg-monitor-role.sh .env.prod|.env.lab
set -euo pipefail
cd "$(dirname "$0")/.."

env_file="${1:?Usage: pg-monitor-role.sh ENV_FILE}"
PG_MONITOR_PASSWORD="$(sed -n 's/^PG_MONITOR_PASSWORD=//p' "$env_file" | tail -n 1)"
[[ -n "$PG_MONITOR_PASSWORD" ]] || { echo "PG_MONITOR_PASSWORD is not set in $env_file" >&2; exit 1; }
export PG_MONITOR_PASSWORD

# Пароль передаётся через окружение, а не в аргументах процесса.
docker exec -i -e PG_MONITOR_PASSWORD "$(bash scripts/pg-leader.sh)" \
    psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres <<'SQL'
\getenv monitor_password PG_MONITOR_PASSWORD
SELECT 'CREATE ROLE confhub_monitor' WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'confhub_monitor') \gexec
ALTER ROLE confhub_monitor WITH LOGIN PASSWORD :'monitor_password' CONNECTION LIMIT 5;
GRANT pg_monitor TO confhub_monitor;
SQL
echo "PostgreSQL role confhub_monitor is ready"
