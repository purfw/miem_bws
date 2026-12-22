#!/usr/bin/env python3
"""Доступ к шлюзу ConfHub по IP-адресам (ACL).

  acl.py init                       создать файлы ACL, если их нет
  acl.py list                       показать действующие списки
  acl.py deny <адрес|сеть>          не обрабатывать запросы с адреса
  acl.py allow <адрес|сеть>         добавить адрес в список разрешённых
  acl.py admin <адрес|сеть>         разрешить адресу консоль /admin/
  acl.py remove <список> <адрес>    убрать запись из deny, allow или admin
  acl.py mode open|allow-only       open: пускать всех, кроме deny;
                                    allow-only: только allow и admin

Списки хранятся в acl/lists.json (CONFHUB_ACL_DIR), из них строится
acl/rules.conf для nginx. После изменения шлюз проверяет конфигурацию и
перечитывает её без перезапуска; при ошибке возвращаются прежние списки.
Стенд: COMPOSE_PROJECT=confhub-lab.
"""

import ipaddress
import json
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROJECT = os.getenv("COMPOSE_PROJECT", "confhub")
DIRECTORY = ROOT / os.getenv(
    "CONFHUB_ACL_DIR", "acl-lab" if PROJECT == "confhub-lab" else "acl"
)
LISTS = ("deny", "allow", "admin")
# Через SSH-туннель администратор приходит с адреса моста Docker.
DEFAULTS = {
    "mode": "open",
    "deny": [],
    "allow": [],
    "admin": ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"],
}
LOOPBACK = (ipaddress.ip_network("127.0.0.0/8"), ipaddress.ip_network("::1/128"))


class AclError(Exception):
    pass


def network(value):
    try:
        return ipaddress.ip_network(value, strict=False)
    except ValueError as error:
        raise AclError(f"Неверный адрес или сеть: {value}") from error


def validate(lists):
    if lists["mode"] not in ("open", "allow-only"):
        raise AclError("Режим: open или allow-only")
    if lists["mode"] == "allow-only" and not lists["allow"]:
        raise AclError(
            "Список allow пуст: режим allow-only закрыл бы сайт для всех посетителей"
        )
    for value in lists["deny"]:
        denied = network(value)
        if any(denied.version == own.version and denied.overlaps(own) for own in LOOPBACK):
            raise AclError(f"{value} включает loopback: перестанет работать проверка шлюза")
    for name in LISTS:
        for value in lists[name]:
            network(value)


def geo(variable, values):
    lines = [f"geo ${variable} {{", "    default 0;"]
    lines += [f"    {value} 1;" for value in dict.fromkeys(values)]
    return "\n".join(lines + ["}"])


def render(lists):
    loopback = [str(item) for item in LOOPBACK]
    only = "1" if lists["mode"] == "allow-only" else "0"
    return "\n\n".join(
        (
            "# Создан scripts/acl.py из lists.json; правки вручную будут потеряны.",
            geo("acl_denied", lists["deny"]),
            geo("acl_allowed", loopback + lists["admin"] + lists["allow"]),
            geo("acl_admin", loopback + lists["admin"]),
            "# Запрет важнее разрешения. Пустое значение: запрос обрабатывается.\n"
            f'map "$acl_denied:{only}:$acl_allowed" $acl_reason {{\n'
            '    default "";\n'
            '    ~^1: "denied-address";\n'
            '    "0:1:0" "not-in-allow-list";\n'
            "}",
        )
    ) + "\n"


def load():
    path = DIRECTORY / "lists.json"
    if not path.exists():
        return json.loads(json.dumps(DEFAULTS))
    return {**DEFAULTS, **json.loads(path.read_text())}


def write(path, text):
    temporary = path.with_name(f".{path.name}.tmp")
    temporary.write_text(text)
    temporary.chmod(0o644)
    temporary.replace(path)


def save(lists):
    validate(lists)
    DIRECTORY.mkdir(parents=True, exist_ok=True)
    write(DIRECTORY / "lists.json", json.dumps(lists, indent=2) + "\n")
    write(DIRECTORY / "rules.conf", render(lists))


def reload_gateway():
    """Возвращает False, если шлюз не запущен: правила применятся при старте."""
    container = f"{PROJECT}-nginx-1"
    state = subprocess.run(
        ["docker", "inspect", "-f", "{{.State.Running}}", container],
        capture_output=True,
        text=True,
    )
    if state.returncode != 0 or state.stdout.strip() != "true":
        return False
    for command in (["nginx", "-t"], ["nginx", "-s", "reload"]):
        result = subprocess.run(
            ["docker", "exec", container, *command], capture_output=True, text=True
        )
        if result.returncode != 0:
            raise AclError(f"Шлюз отклонил правила: {result.stderr.strip()}")
    return True


def change(lists, command, arguments):
    if command == "mode" and len(arguments) == 1:
        lists["mode"] = arguments[0]
    elif command in LISTS and len(arguments) == 1:
        value = str(network(arguments[0]))
        if value not in lists[command]:
            lists[command].append(value)
    elif command == "remove" and len(arguments) == 2 and arguments[0] in LISTS:
        value = str(network(arguments[1]))
        if value not in lists[arguments[0]]:
            raise AclError(f"{value} нет в списке {arguments[0]}")
        lists[arguments[0]].remove(value)
    else:
        raise AclError(__doc__.strip())
    return lists


def show(lists):
    print(f"Режим: {lists['mode']}")
    for name in LISTS:
        print(f"{name}: {', '.join(lists[name]) or '-'}")


def main(arguments):
    command, *rest = arguments or ["help"]
    if command == "list" and not rest:
        show(load())
        return
    if command == "init" and not rest:
        # Пересобирает rules.conf, чтобы обновление скрипта попало в шлюз.
        save(load())
        return
    previous = load()
    lists = change(json.loads(json.dumps(previous)), command, rest)
    save(lists)
    try:
        applied = reload_gateway()
    except AclError:
        save(previous)
        raise
    show(lists)
    print("Применено." if applied else "Сохранено; шлюз не запущен.")


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except AclError as error:
        sys.exit(str(error))
