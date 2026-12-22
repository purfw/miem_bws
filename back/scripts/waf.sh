#!/usr/bin/env bash
# Режим лимита запросов WAF (не больше 10 запросов в минуту с одного адреса).
#
#   waf.sh status      показать действующий режим
#   waf.sh mode auth   лимит на вход, регистрацию и сброс пароля (по умолчанию)
#   waf.sh mode all    лимит на все запросы к сайту
#   waf.sh init        создать файл режима, если его нет
#
# В режиме all обычная страница сайта исчерпывает лимит за одно открытие,
# поэтому он предназначен для демонстрации. Стенд: COMPOSE_PROJECT=confhub-lab.
set -euo pipefail
cd "$(dirname "$0")/.."

PROJECT="${COMPOSE_PROJECT:-confhub}"
[[ "$PROJECT" =~ ^[a-zA-Z0-9_-]+$ ]] || { echo "Unsafe compose project" >&2; exit 2; }
if [[ "$PROJECT" == confhub-lab ]]; then default_dir=./waf-state-lab; else default_dir=./waf-state; fi
directory="${CONFHUB_WAF_DIR:-$default_dir}"
file="$directory/rate-scope.conf"

current() { sed -n 's/.*confhub_rate_scope=\([a-z]*\).*/\1/p' "$file" 2>/dev/null; }
write() {
    mkdir -p "$directory"
    chmod 755 "$directory"
    printf 'SecAction "id:10100,phase:1,pass,nolog,t:none,setvar:tx.confhub_rate_scope=%s"\n' "$1" > "$directory/.rate-scope.new"
    chmod 644 "$directory/.rate-scope.new"
    mv "$directory/.rate-scope.new" "$file"
}

case "${1:-}" in
    init)
        [[ -n "$(current)" ]] || write auth
        ;;
    status)
        echo "WAF rate limit scope: $(current || true)"
        ;;
    mode)
        [[ "${2:-}" == auth || "${2:-}" == all ]] || { echo "Usage: waf.sh mode auth|all" >&2; exit 2; }
        previous="$(current || true)"
        write "$2"
        container="${PROJECT}-waf-1"
        if [[ "$(docker inspect -f '{{.State.Running}}' "$container" 2>/dev/null || true)" == true ]]; then
            if ! docker exec "$container" nginx -t >/dev/null 2>&1; then
                write "${previous:-auth}"
                echo "WAF rejected the configuration; the previous mode is kept" >&2
                exit 1
            fi
            docker exec "$container" nginx -s reload >/dev/null 2>&1
        else
            echo "WAF is not running; the mode applies on start"
        fi
        echo "WAF rate limit scope: $2"
        ;;
    *) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2 ;;
esac
