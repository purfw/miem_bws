#!/usr/bin/env bash
# Этап 8. WAF: проверка правил.
#
#   1. Не больше 10 запросов в минуту с одного адреса
#   2. Внедрение SQL и XSS (OWASP CRS)
#   3. Служебные файлы, сканеры, загрузка исполняемых файлов
set -euo pipefail
source "$(dirname "$0")/lib.sh"
require_lab
export COMPOSE_PROJECT="$PROJECT"
mode="$(dirname "$0")/../waf.sh"
trap '"$mode" mode auth >/dev/null' EXIT

# Счётчик обнуляется в начале минуты: серия должна уложиться в одну.
same_minute() {
    local second
    second=$((10#$(date +%S)))
    if (( second > 45 )); then sleep $((61 - second)); fi
}
login() { code_from "$1" /api/v1/auth/login -X POST -H 'Content-Type: application/json' -d '{"email":"nobody@demo.example.com","password":"wrong"}'; }
series() { for _ in $(seq 1 12); do "$@"; echo; done | uniq -c | awk '{ print "  HTTP " $2 ": " $1 " раз" }'; }

"$mode" mode auth >/dev/null
sleep 1

step "1. Лимит: 12 попыток входа подряд с одного адреса"
same_minute
address="$(visitor)"
series login "$address"
echo "  HTTP $(login "$(visitor)")  тот же запрос с другого адреса"

step "2. Режим all: 12 обычных запросов к каталогу с одного адреса"
"$mode" mode all | sed 's/^/  /'
sleep 1
same_minute
series code_from "$(visitor)" /api/v1/conferences
"$mode" mode auth | sed 's/^/  /'
sleep 1

step "3. Внедрение SQL и XSS"
echo "  HTTP $(code_from "$(visitor)" '/api/v1/search?q=security')  обычный поиск"
echo "  HTTP $(code_from "$(visitor)" "/api/v1/search?q=1%27%20UNION%20SELECT%20password%20FROM%20users--")  q=1' UNION SELECT password FROM users--"
echo "  HTTP $(code_from "$(visitor)" '/api/v1/search?q=%3Cscript%3Ealert(1)%3C/script%3E')  q=<script>alert(1)</script>"

step "4. Служебные файлы, сканеры, загрузка программ"
echo "  HTTP $(code_from "$(visitor)" /.env)  GET /.env"
echo "  HTTP $(code_from "$(visitor)" /.git/config)  GET /.git/config"
echo "  HTTP $(code_from "$(visitor)" / -A 'sqlmap/1.8')  User-Agent: sqlmap/1.8"
echo "  HTTP $(code_from "$(visitor)" /api/v1/files/ -F 'file=demo;filename=shell.php')  загрузка shell.php"
echo "  HTTP $(code_from "$(visitor)" /)  главная страница"

step "5. Сработавшие правила в журнале WAF"
docker logs --since 5m "$(container waf)" 2>/dev/null | python3 -c '
import collections, json, sys
rules = collections.Counter()
for line in sys.stdin:
    try:
        record = json.loads(line)
    except ValueError:
        continue
    for message in (record.get("transaction") or {}).get("messages") or []:
        rules[(message["details"]["ruleId"], message["message"])] += 1
for (rule, text), count in sorted(rules.items()):
    print("  %-7s %3d  %s" % (rule, count, text))
'
