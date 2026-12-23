#!/usr/bin/env python3
"""Настройка Graylog через REST API. Повторный запуск обновляет те же объекты.

  provision.py            вход GELF, уведомление, события «сбой» и «нештатная ситуация»
  provision.py events     события за последние 15 минут
  provision.py count      число сообщений по компонентам за последние 15 минут

Адрес и пароль читаются из siem/.env (создаёт siem.sh setup).
"""

import base64
import json
import sys
import time
import urllib.error
import urllib.request
import uuid
from pathlib import Path

API = "http://127.0.0.1:9010/api"
ENV_FILE = Path(__file__).resolve().parent / ".env"
WEBHOOK = "http://alert-bot:8080/graylog"
MINUTE = 60_000

INPUT = {
    "title": "ConfHub GELF TCP",
    "type": "org.graylog2.inputs.gelf.tcp.GELFTCPInput",
    "global": True,
    "configuration": {
        "bind_address": "0.0.0.0",
        "port": 12201,
        "use_null_delimiter": True,
        "max_message_size": 2097152,
        "recv_buffer_size": 1048576,
        "number_worker_threads": 2,
        "tls_enable": False,
        "tcp_keepalive": True,
        "decompress_size_limit": 8388608,
    },
}
NOTIFICATION = {
    "title": "ConfHub Telegram",
    "description": "alert-bot пересылает событие в Telegram",
    "config": {
        "type": "http-notification-v1",
        "url": WEBHOOK,
        "api_key_as_header": False,
        "api_key": "",
        "skip_tls_verification": False,
    },
}


def event(title, description, category, priority, threshold, window, every, grace):
    """Событие: за окно window найдено не меньше threshold сообщений категории."""
    return {
        "title": title,
        "description": description,
        "priority": priority,
        "alert": True,
        "config": {
            "type": "aggregation-v1",
            "query": f"category:{category}",
            "query_parameters": [],
            "filters": [],
            "streams": [],
            "group_by": [],
            "series": [{"type": "count", "id": "count()", "field": None}],
            "conditions": {
                "expression": {
                    "expr": ">=",
                    "left": {"expr": "number-ref", "ref": "count()"},
                    "right": {"expr": "number", "value": threshold},
                }
            },
            "search_within_ms": window,
            "execute_every_ms": every,
            "event_limit": 0,
        },
        "field_spec": {},
        "key_spec": [],
        "notification_settings": {"grace_period_ms": grace, "backlog_size": 5},
    }


EVENTS = (
    event(
        "Сбой: компонент ConfHub недоступен",
        "HAProxy вывел реплику из балансировки либо шлюз ответил 502, 503 или 504",
        "outage",
        3,
        1,
        MINUTE,
        MINUTE // 2,
        5 * MINUTE,
    ),
    event(
        "Нештатная ситуация: подозрительные запросы",
        "10 и более блокировок WAF, неудачных входов, отказов ACL или межсетевого экрана за 5 минут",
        "intrusion",
        2,
        10,
        5 * MINUTE,
        MINUTE,
        10 * MINUTE,
    ),
)


class ApiError(Exception):
    pass


def password():
    for line in ENV_FILE.read_text().splitlines():
        if line.startswith("GRAYLOG_ADMIN_PASSWORD="):
            return line.split("=", 1)[1]
    raise ApiError("GRAYLOG_ADMIN_PASSWORD is not set; run ./siem.sh setup")


def call(method, path, body=None):
    token = base64.b64encode(f"admin:{password()}".encode()).decode()
    request = urllib.request.Request(
        API + path,
        method=method,
        data=None if body is None else json.dumps(body).encode(),
        headers={
            "Authorization": f"Basic {token}",
            "Accept": "application/json",
            "Content-Type": "application/json",
            "X-Requested-By": "confhub-provision",
        },
    )
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            data = response.read()
    except urllib.error.HTTPError as error:
        detail = error.read().decode(errors="replace")[:600]
        raise ApiError(f"{method} {path}: HTTP {error.code} {detail}") from error
    return json.loads(data) if data.strip() else None


def wait_ready(timeout=300):
    deadline = time.monotonic() + timeout
    while True:
        try:
            return call("GET", "/system")
        except (OSError, ApiError) as error:
            if "HTTP 401" in str(error) or time.monotonic() > deadline:
                raise ApiError(f"Graylog is not ready: {error}") from error
            time.sleep(5)


def find(items, title):
    return next((item for item in items if item["title"] == title), None)


def ensure_input():
    if find(call("GET", "/system/inputs")["inputs"], INPUT["title"]) is None:
        call("POST", "/system/inputs", INPUT)


def ensure_allowed_url():
    allowed = call("GET", "/system/urlwhitelist")
    if any(entry["value"] == WEBHOOK for entry in allowed["entries"]):
        return
    allowed["entries"].append(
        {"id": str(uuid.uuid4()), "type": "literal", "title": NOTIFICATION["title"], "value": WEBHOOK}
    )
    call("PUT", "/system/urlwhitelist", allowed)


def upsert(path, key, body):
    """Создаёт объект или обновляет одноимённый; возвращает его id."""
    listing = f"{path}?per_page=100"
    current = find(call("GET", listing)[key], body["title"])
    if current is None:
        call("POST", path, body)
        current = find(call("GET", listing)[key], body["title"])
    else:
        call("PUT", f"{path}/{current['id']}", {**body, "id": current["id"]})
    return current["id"]


def provision():
    wait_ready()
    ensure_input()
    ensure_allowed_url()
    notification = upsert("/events/notifications", "notifications", NOTIFICATION)
    for definition in EVENTS:
        upsert(
            "/events/definitions",
            "event_definitions",
            {**definition, "notifications": [{"notification_id": notification}]},
        )
    print("Graylog: input, notification and 2 event definitions are ready")


def show_events():
    found = call(
        "POST",
        "/events/search",
        {
            "query": "",
            "page": 1,
            "per_page": 20,
            "filter": {"alerts": "include"},
            "timerange": {"type": "relative", "range": 900},
        },
    )["events"]
    for item in found:
        value = item["event"]
        print(f"{value['timestamp']}  приоритет {value['priority']}  {value['message']}")
    if not found:
        print("Событий нет")


def show_count():
    result = call(
        "POST",
        "/search/aggregate",
        {
            "query": "*",
            "timerange": {"type": "relative", "range": 900},
            "group_by": [{"field": "service", "limit": 50}],
            "metrics": [{"function": "count"}],
        },
    )
    for service, count in result["datarows"]:
        print(f"  {service:<26} {int(count)}")


def main():
    commands = {(): provision, ("events",): show_events, ("count",): show_count}
    command = commands.get(tuple(sys.argv[1:]))
    if command is None:
        sys.exit(__doc__)
    try:
        command()
    except (ApiError, OSError) as error:
        sys.exit(str(error))


if __name__ == "__main__":
    main()
