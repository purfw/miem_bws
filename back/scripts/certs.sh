#!/usr/bin/env bash
# Внутренние сертификаты mTLS: состояние, плановая замена, отзыв.
#
#   certs.sh status                   сроки действия и отзыв по каждому сервису
#   certs.sh renew  <сервис>          выпустить новый сертификат досрочно
#   certs.sh revoke <сервис> [причина] отозвать сертификат и выпустить новый
#   certs.sh crl                      перевыпустить список отозванных (CRL)
#
# Сервис: identity-svc, conference-svc, application-svc, engagement-svc или
# operations (консоль администратора и служебные скрипты). Причина отзыва:
# keyCompromise (по умолчанию), superseded, cessationOfOperation, unspecified.
#
# Для стенда: COMPOSE_PROJECT=confhub-lab. Публичный сертификат сайта и порядок
# действий при утечке ключей описаны в docs/CERTIFICATES.md.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."

PROJECT="${COMPOSE_PROJECT:-confhub}"
[[ "$PROJECT" =~ ^[a-zA-Z0-9_-]+$ ]] || { echo "Unsafe compose project" >&2; exit 2; }
if [[ "$PROJECT" == confhub-lab ]]; then default_root=secrets-lab/mtls; else default_root=secrets/mtls; fi
export MTLS_CERT_ROOT="${MTLS_CERT_ROOT:-$default_root}"
root="$MTLS_CERT_ROOT"
db="$root/crl-db"
NAMES=(identity-svc conference-svc application-svc engagement-svc operations)

usage() { sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
known() { [[ " ${NAMES[*]} " == *" $1 "* ]] || usage; }
serial() { openssl x509 -noout -serial -in "$1" | cut -d= -f2; }
revoked() { [[ -f "$db/index.txt" ]] && awk -F'\t' -v s="$1" '$1 == "R" && $4 == s { found = 1 } END { exit !found }' "$db/index.txt"; }

prepare_db() {
    [[ -f "$root/ca.key" && -f "$root/ca.pem" ]] || { echo "Internal CA not found in $root; run scripts/mtls.sh" >&2; exit 1; }
    mkdir -p "$db" "$root/crl"
    chmod 755 "$root/crl"
    [[ -f "$db/index.txt" ]] || : > "$db/index.txt"
    [[ -f "$db/crlnumber" ]] || echo 01 > "$db/crlnumber"
    cat > "$db/openssl.cnf" <<CNF
[ca]
default_ca = confhub
[confhub]
database = $db/index.txt
crlnumber = $db/crlnumber
certificate = $root/ca.pem
private_key = $root/ca.key
default_md = sha256
default_crl_days = 365
unique_subject = no
crl_extensions = crl_ext
[crl_ext]
authorityKeyIdentifier = keyid
CNF
}

# Файл заменяется целиком: сервисы видят либо старый список, либо новый.
publish_crl() {
    prepare_db
    openssl ca -config "$db/openssl.cnf" -gencrl -out "$root/crl/.crl.pem.new" 2>/dev/null
    openssl crl -in "$root/crl/.crl.pem.new" -CAfile "$root/ca.pem" -noout 2>/dev/null
    chmod 644 "$root/crl/.crl.pem.new"
    mv "$root/crl/.crl.pem.new" "$root/crl/crl.pem"
}

# Убирает текущую пару в архив; mtls.sh выпускает новую на пустое место.
reissue() {
    local name="$1" archive
    archive="$root/archive/$name-$(serial "$root/$name/cert.pem")"
    mkdir -p "$archive"
    mv "$root/$name/cert.pem" "$root/$name/key.pem" "$archive/"
    bash scripts/mtls.sh
}

# Сертификат читается при старте процесса, поэтому контейнеры перезапускаются.
restart_users() {
    local service="$1" container
    local -a containers=()
    [[ "$service" != operations ]] || service=django-admin
    command -v docker >/dev/null || { echo "Docker not found; restart ${service} manually"; return 0; }
    while read -r container; do
        if [[ "$container" =~ ^${PROJECT}-${service}(-[0-9]+)?-1$ ]]; then containers+=("$container"); fi
    done < <(docker ps --filter "label=com.docker.compose.project=${PROJECT}" --format '{{.Names}}' 2>/dev/null)
    if (( ${#containers[@]} == 0 )); then echo "No running containers use this certificate."; return 0; fi
    for container in "${containers[@]}"; do
        docker restart "$container" >/dev/null
        echo "Restarted $container"
    done
}

case "${1:-}" in
    status)
        [[ $# -eq 1 ]] || usage
        printf '%-16s %-34s %-26s %s\n' service serial expires state
        for name in "${NAMES[@]}"; do
            cert="$root/$name/cert.pem"
            [[ -f "$cert" ]] || { printf '%-16s %s\n' "$name" missing; continue; }
            number="$(serial "$cert")"
            state=valid
            openssl x509 -checkend 2592000 -noout -in "$cert" >/dev/null || state="expires within 30 days"
            openssl x509 -checkend 0 -noout -in "$cert" >/dev/null || state=expired
            if revoked "$number"; then state=revoked; fi
            printf '%-16s %-34s %-26s %s\n' "$name" "$number" "$(openssl x509 -noout -enddate -in "$cert" | cut -d= -f2)" "$state"
        done
        if [[ -f "$db/index.txt" ]]; then echo "Revoked certificates: $(grep -c '^R' "$db/index.txt" || true)"; fi
        ;;
    crl)
        [[ $# -eq 1 ]] || usage
        publish_crl
        ;;
    renew)
        [[ $# -eq 2 ]] || usage
        known "$2"
        reissue "$2"
        restart_users "$2"
        ;;
    revoke)
        [[ $# -eq 2 || $# -eq 3 ]] || usage
        known "$2"
        reason="${3:-keyCompromise}"
        [[ "$reason" =~ ^(keyCompromise|superseded|cessationOfOperation|unspecified)$ ]] || usage
        prepare_db
        number="$(serial "$root/$2/cert.pem")"
        openssl ca -config "$db/openssl.cnf" -revoke "$root/$2/cert.pem" -crl_reason "$reason" 2>/dev/null
        # mtls.sh внутри reissue публикует новый CRL.
        reissue "$2"
        echo "Certificate $number of $2 revoked ($reason)"
        restart_users "$2"
        ;;
    *) usage ;;
esac
