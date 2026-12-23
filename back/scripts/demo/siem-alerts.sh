#!/usr/bin/env bash
# Этап 10. Два события Graylog: сбой и нештатная ситуация.
#
# Сбой: убиваем реплику conference-svc, HAProxy выводит её из балансировки.
# Нештатная ситуация: серия неудачных входов с одного адреса.
# Graylog должен быть запущен: siem/siem.sh setup && siem/siem.sh start
set -euo pipefail
source "$(dirname "$0")/lib.sh"
require_lab
siem="$(dirname "$0")/../../../siem/siem.sh"
victim=conference-svc-3
trap 'docker start "$(container "$victim")" >/dev/null' EXIT

step "1. Журналы поступают от компонентов (сообщений за 15 минут)"
"$siem" status | grep '^  '

step "2. Сбой: реплика ${victim} убита"
docker kill -s KILL "$(container "$victim")" >/dev/null
echo "  $(stamp)  контейнер $(container "$victim") остановлен"

step "3. Нештатная ситуация: 15 неудачных входов с одного адреса"
address="$(visitor)"
for _ in $(seq 1 15); do
    code_from "$address" /api/v1/auth/login -X POST -H 'Content-Type: application/json' \
        -d '{"email":"nobody@demo.example.com","password":"wrong"}'
    echo
done | sort | uniq -c | awk '{ print "  HTTP " $2 ": " $1 " раз" }'

step "4. События Graylog (проверка раз в минуту)"
for _ in $(seq 1 18); do
    events="$("$siem" events)"
    if grep -q 'Сбой' <<<"$events" && grep -q 'Нештатная' <<<"$events"; then break; fi
    sleep 10
done
sed 's/^/  /' <<<"$events"
echo "  Те же события отправлены в Telegram (siem/.env); журнал: docker logs confhub-siem-alert-bot-1"
