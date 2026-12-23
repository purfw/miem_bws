#!/usr/bin/env bash
# Этап 7. RBAC: создание пользователей и права по ролям.
#
# Роли платформы: user, organizer_member, verified_organizer, admin. Роль меняет
# администратор через консоль; здесь тот же внутренний API вызывается напрямую.
# Роли сотрудников консоли показывает scripts/admin-auth.sh list .env.prod.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
require_lab
export COMPOSE_PROJECT="$PROJECT"
internal="$(dirname "$0")/../internal-call.py"
api="${GATEWAY}/api/v1"
address="$(visitor)"
run="$(date +%s)"
password="Demo-$(openssl rand -hex 12)-Aa1!"

request() { curl -s -m 10 -H "X-Real-IP: ${address}" -H 'Content-Type: application/json' "$@"; }
status() { request -o /dev/null -w '%{http_code}' "$@"; }
register() {
    status -X POST "$api/auth/register" \
        -d "{\"email\":\"$1\",\"password\":\"$password\",\"first_name\":\"Демо\",\"last_name\":\"Пользователь\"}"
}
login() {
    request -X POST "$api/auth/login" -d "{\"email\":\"$1\",\"password\":\"$password\"}" \
        | python3 -c 'import json, sys; print(json.load(sys.stdin)["access_token"])'
}
user_field() { pg_sql -c "SELECT $2 FROM identity_svc.users WHERE email='$1'"; }
set_role() {
    printf '{"role":"%s","changed_by":"00000000-0000-4000-8000-000000000001"}' "$2" \
        | python3 "$internal" PATCH "https://identity-svc:8443/internal/users/$(user_field "$1" id)/role"
}
create_conference() {
    status -X POST "$api/conferences" ${1:+-H "Authorization: Bearer $1"} -d "{
        \"title\":\"Демо RBAC ${run}\",\"slug\":\"demo-rbac-${run}\",\"format\":\"online\",
        \"start_date\":\"2027-06-10\",\"end_date\":\"2027-06-11\",\"topics\":[\"security\"]}"
}

organizer="rbac-organizer-${run}@demo.example.com"
visitor_user="rbac-user-${run}@demo.example.com"

step "1. Создание пользователей"
for email in "$organizer" "$visitor_user"; do
    echo "  HTTP $(register "$email")  ${email}, роль: $(user_field "$email" role)"
done

step "2. Создать конференцию может только verified_organizer или admin"
echo "  HTTP $(create_conference)  без входа"
echo "  HTTP $(create_conference "$(login "$organizer")")  роль user"

step "3. Администратор назначает роль verified_organizer"
set_role "$organizer" verified_organizer
echo "  роль ${organizer}: $(user_field "$organizer" role)"
token="$(login "$organizer")"
echo "  HTTP $(create_conference "$token")  создание конференции с новой ролью"

step "4. Права внутри роли: чужую конференцию изменить нельзя"
id="$(pg_sql -c "SELECT id FROM conference_svc.conferences WHERE slug='demo-rbac-${run}'")"
other="$(login "$visitor_user")"
echo "  HTTP $(status -X PATCH "$api/conferences/$id" -H "Authorization: Bearer $other" -d '{"title":"Чужая правка"}')  другой пользователь"
echo "  HTTP $(status -X PATCH "$api/conferences/$id" -H "Authorization: Bearer $token" -d '{"title":"Правка владельца"}')  владелец"

step "5. Роль отозвана"
set_role "$organizer" user
echo "  HTTP $(status -X PATCH "$api/conferences/$id" -H "Authorization: Bearer $(login "$organizer")" -d '{"title":"После отзыва"}')  бывший организатор"
