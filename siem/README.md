# Сбор журналов: Graylog

Отдельный Compose-проект `confhub-siem`.

| Компонент | Назначение |
| --- | --- |
| Vector | читает журналы контейнеров Docker, ядра (экран) и SSH, приводит к общим полям |
| Graylog | поиск, события, уведомления: `http://127.0.0.1:9010/` |
| OpenSearch, MongoDB | хранение сообщений и настроек Graylog |
| alert-bot | отправка событий в Telegram |

В Graylog попадают журналы всех контейнеров проектов `confhub`, `confhub-lab` и
`monitoring`: сервисы, шлюз, WAF, HAProxy, PostgreSQL, etcd, NATS, Redis, MinIO,
Elasticsearch, экспортёры. Токены в строках запросов и тела запросов не
передаются.

## Запуск

Нужно около 4 ГБ свободной памяти и постоянный журнал systemd (`/var/log/journal`).

```bash
cd siem
sudo ./siem.sh setup     # .env со случайными паролями; Telegram берётся из monitoring/.env
sudo ./siem.sh start     # запуск и настройка через API
sudo ./siem.sh status    # число сообщений по компонентам
```

Логин `admin`, пароль — `GRAYLOG_ADMIN_PASSWORD` в `siem/.env`. С компьютера
администратора: `ssh -L 9010:127.0.0.1:9010 root@<адрес-сервера>`.

## Поля сообщений

`project`, `service`, `level` (3 ошибка, 4 предупреждение, 6 информация),
`client_ip`, `path`, `http_status`, `category`. Примеры поиска:

```
service:waf AND category:intrusion
service:nginx AND http_status:>=500
level:3 AND NOT service:elasticsearch
```

## События

| Событие | Условие | Приоритет |
| --- | --- | --- |
| Сбой: компонент ConfHub недоступен | `category:outage` за минуту: HAProxy вывел реплику или шлюз ответил 502, 503, 504 | 3 |
| Нештатная ситуация: подозрительные запросы | не меньше 10 `category:intrusion` за 5 минут: блокировки WAF, неудачные входы, отказы ACL и экрана | 2 |

Категории назначает `vector/parse.vrl`, события создаёт `provision.py`; повторный
запуск обновляет их. Плановый перезапуск сервисов тоже вызывает событие «Сбой».

Демонстрация: `cd ../back && sudo ./scripts/demo/siem-alerts.sh`.

## Ограничения

* Сокет Docker, подключённый к Vector, даёт полный доступ к Docker. Vector не
  открывает портов.
* Graylog работает на том же сервере: при его остановке журналы не собираются.
