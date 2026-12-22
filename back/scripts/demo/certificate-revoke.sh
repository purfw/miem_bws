#!/usr/bin/env bash
# Этап 7. Отзыв и замена внутреннего сертификата (mTLS).
#
# Клиентский сертификат operations считаем скомпрометированным: отзываем его и
# выпускаем новый. Сервисы перестают принимать старый сертификат сразу, без
# перезапуска. Замена публичного сертификата сайта: docs/CERTIFICATES.md.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
require_lab
export COMPOSE_PROJECT="$PROJECT"
cd "$(dirname "$0")/../.."   # каталог back
umask 077

certs=secrets-lab/mtls
old="$(mktemp -d)"
trap 'rm -f -- "$old/cert.pem" "$old/key.pem"; rmdir "$old"' EXIT
cp "$certs/operations/cert.pem" "$certs/operations/key.pem" "$old/"
address="$(docker inspect -f "{{(index .NetworkSettings.Networks \"${PROJECT}_app\").IPAddress}}" "$(container identity-svc)")"

# Запрос без HMAC-подписи: 401 означает, что TLS-соединение установлено.
connect() {
    local code
    code="$(curl -s -m 5 -o /dev/null -w '%{http_code}' --cacert "$certs/ca.pem" --cert "$1/cert.pem" --key "$1/key.pem" \
        --resolve "identity-svc:8443:${address}" https://identity-svc:8443/internal/users/00000000-0000-4000-8000-000000000001)" || true
    if [[ "$code" == 000 ]]; then echo "соединение отклонено"; else echo "TLS установлен, HTTP ${code}"; fi
}

step "1. Действующие сертификаты"
./scripts/certs.sh status | sed 's/^/  /'
echo "  сертификат operations: $(connect "$old")"

step "2. Отзыв и выпуск нового"
./scripts/certs.sh revoke operations keyCompromise | sed 's/^/  /'

step "3. После отзыва"
echo "  старый сертификат: $(connect "$old")"
echo "  новый сертификат:  $(connect "$certs/operations")"

step "4. Список отозванных сертификатов (CRL)"
openssl crl -in "$certs/crl/crl.pem" -noout -text | grep -E 'Issuer|Last Update|Next Update|Serial Number|Revocation Date|Key Compromise' | sed 's/^ */  /'
