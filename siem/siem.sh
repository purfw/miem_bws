#!/usr/bin/env bash
# Сбор журналов в Graylog.
#
#   siem.sh setup      создать .env со случайными паролями
#   siem.sh start      запустить и настроить (вход, события, уведомления)
#   siem.sh stop       остановить, данные сохраняются
#   siem.sh status     контейнеры и число сообщений по компонентам
#   siem.sh events     события за последние 15 минут
set -euo pipefail
cd "$(dirname "$0")"

COMPOSE=(docker compose -f docker-compose.yml)
need_env() { [[ -f .env ]] || { echo "Run ./siem.sh setup first" >&2; exit 1; }; }

case "${1:-}" in
    setup)
        if [[ -f .env ]]; then echo ".env exists; passwords were kept"; exit 0; fi
        password="$(openssl rand -hex 16)"
        # Бот и чат те же, что у мониторинга, если он уже настроен.
        telegram="$(grep -E '^TELEGRAM_(BOT_TOKEN|CHAT_ID)=' ../monitoring/.env 2>/dev/null || printf 'TELEGRAM_BOT_TOKEN=\nTELEGRAM_CHAT_ID=\n')"
        ( umask 077; cat > .env <<ENV
GRAYLOG_PASSWORD_SECRET=$(openssl rand -hex 48)
GRAYLOG_ADMIN_PASSWORD=${password}
GRAYLOG_ROOT_PASSWORD_SHA2=$(printf '%s' "$password" | openssl dgst -sha256 -r | cut -d' ' -f1)
${telegram}
ENV
        )
        echo "Created siem/.env; the admin password is in GRAYLOG_ADMIN_PASSWORD"
        ;;
    start)
        need_env
        "${COMPOSE[@]}" up -d --build
        python3 provision.py
        echo "Graylog: http://127.0.0.1:9010/ (login admin)"
        ;;
    stop) need_env; "${COMPOSE[@]}" down ;;
    status) need_env; "${COMPOSE[@]}" ps; python3 provision.py count ;;
    events) need_env; python3 provision.py events ;;
    *) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2 ;;
esac
