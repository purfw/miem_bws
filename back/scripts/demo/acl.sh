#!/usr/bin/env bash
# Этап 7. ACL: доступ только с заданных адресов и запрет заданных адресов.
#
# Адрес посетителя шлюз берёт из X-Real-IP, который ставит прокси хоста; сценарий
# подставляет его сам. Адреса 198.51.100.0/24 и 203.0.113.0/24 — для примеров.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
require_lab
export COMPOSE_PROJECT="$PROJECT"
acl="$(dirname "$0")/../acl.py"
blocked=198.51.100.7
partner=203.0.113.0/24

cleanup() {
    "$acl" mode open >/dev/null
    "$acl" remove deny "$blocked" >/dev/null 2>&1 || true
    "$acl" remove allow "$partner" >/dev/null 2>&1 || true
}
trap cleanup EXIT

show() {
    sleep 1
    for address in "$blocked" 203.0.113.20 192.0.2.50; do
        echo "  HTTP $(code_from "$address" /api/v1/conferences)  каталог, посетитель ${address}"
    done
}

step "1. Без ограничений"
"$acl" list | sed 's/^/  /'
show

step "2. Не с заданных адресов: ${blocked} запрещён"
"$acl" deny "$blocked" | sed 's/^/  /'
show

step "3. Только с заданных адресов: разрешена сеть ${partner}"
"$acl" allow "$partner" >/dev/null
"$acl" mode allow-only | sed 's/^/  /'
show

step "4. Консоль администратора открыта только внутренним адресам"
"$acl" mode open >/dev/null
sleep 1
echo "  HTTP $(code_from 192.0.2.50 /admin/)  /admin/, внешний адрес: запрещено ACL"
echo "  HTTP $(code_from 172.16.0.10 /admin/)  /admin/, внутренний адрес: ACL пропустил (502: на стенде консоль не запущена)"

step "5. Отказы в журнале шлюза"
docker logs --since 1m "$(container nginx)" 2>/dev/null | grep -E '"acl":"[a-z]' | tail -3 | sed 's/^/  /'
