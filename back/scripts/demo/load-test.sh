#!/usr/bin/env bash
# Этап 6. Нагрузочный тест: k6 создаёт заданный поток запросов к каталогу.
#
#   RATE=100 DURATION=30s ./scripts/demo/load-test.sh
#
# Тест пройден, если ошибок меньше 1 %, 95 % ответов быстрее 500 мс и k6
# выдержал заданный темп. После теста видно, как запросы распределил HAProxy.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
require_lab
cd "$(dirname "$0")/../.."   # каталог back

rate="${RATE:-100}"
duration="${DURATION:-30s}"
[[ "$rate" =~ ^[1-9][0-9]*$ && "$duration" =~ ^[0-9]+[sm]$ ]] || { echo "RATE is a number, DURATION is like 30s or 2m" >&2; exit 2; }
if grep -qs 'scope=all' waf-state-lab/rate-scope.conf; then
    echo "WAF limits every request (waf.sh mode all); switch to: COMPOSE_PROJECT=${PROJECT} ./scripts/waf.sh mode auth" >&2
    exit 1
fi

step "1. Состояние до теста"
before="$(balancer_state)"
awk '{ printf "  %-14s %-14s %s\n", $1, $2, $3 }' <<<"$before"

step "2. k6: ${rate} запросов в секунду, ${duration} после разгона"
result=0
docker run --rm --network host -v "$PWD/loadtest:/scripts:ro" \
    -e GATEWAY="$GATEWAY" -e RATE="$rate" -e DURATION="$duration" \
    grafana/k6:1.8.3 run --quiet /scripts/catalog.js || result=$?

step "3. Распределение запросов между репликами за время теста"
join -j 1 <(awk '{ print $1 "/" $2, $4 }' <<<"$before" | sort) <(balancer_state | awk '{ print $1 "/" $2, $4 }' | sort) \
    | awk '{ printf "  %-30s %d\n", $1, $3 - $2 }'

echo
if (( result == 0 )); then echo "Итог: все пороги выполнены."; else echo "Итог: пороги не выполнены (код k6 ${result})."; fi
exit "$result"
