#!/usr/bin/env bash
# Этап 6. Балансировка между репликами и отказ одной из них.
#
# Шлюз отправляет запросы в HAProxy, тот распределяет их между тремя репликами
# conference-svc. Одну реплику убиваем: запросы продолжают обслуживать остальные.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
require_lab
cd "$(dirname "$0")/../.."

victim=conference-svc-2
trap 'docker start "$(container "$victim")" >/dev/null' EXIT

show() { balancer_state | awk '{ printf "  %-14s %-14s %-8s запросов %s\n", $1, $2, $3, $4 }'; }
# Отправляет N запросов к каталогу и считает ответы по кодам.
burst() {
    for _ in $(seq 1 "$1"); do code_from "$(visitor)" /api/v1/conferences; echo; done \
        | sort | uniq -c | awk '{ print "  HTTP " $2 ": " $1 }'
}

step "1. Реплики за HAProxy"
show

step "2. 60 запросов GET /api/v1/conferences"
burst 60
show

step "3. Отказ реплики ${victim} (SIGKILL) и ещё 60 запросов сразу после него"
docker kill -s KILL "$(container "$victim")" >/dev/null
burst 60
sleep 6
show

step "4. Реплика запущена и возвращается в балансировку"
docker start "$(container "$victim")" >/dev/null
for _ in $(seq 1 45); do
    [[ "$(balancer_state | awk '$2 == "conference-2" { print $3 }')" == UP ]] && break
    sleep 1
done
burst 60
show
