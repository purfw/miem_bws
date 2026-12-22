# Мониторинг ConfHub

Отдельный Compose-проект `monitoring`: метрики, журналы, алерты в Telegram и
обёртки для резервного копирования. Запускается после основного проекта
`confhub` и подключается к его сегменту `confhub_app`.

## Компоненты

| Сервис | Порт на хосте | Назначение |
| --- | --- | --- |
| Prometheus | 127.0.0.1:9090 | Сбор метрик и правила алертов (`prometheus/alerts.yml`) |
| Alertmanager | 127.0.0.1:9093 | Группировка алертов, отправка в `alert-bot` |
| alert-bot | 127.0.0.1:8082 | Пересылка алертов Alertmanager в Telegram |
| Grafana | 127.0.0.1:3000 | Дашборды; источники данных и дашборды загружаются из `grafana/provisioning` |
| Loki | 127.0.0.1:3100 | Хранение журналов |
| Promtail | — | Сбор журналов Docker-контейнеров в Loki |
| Node Exporter | 127.0.0.1:9100 | Метрики хоста |
| cAdvisor | 127.0.0.1:8081 | Метрики контейнеров |

Все порты опубликованы только на loopback. С компьютера администратора
интерфейсы открываются через SSH-туннель, например для Grafana:

```bash
ssh -L 3000:127.0.0.1:3000 root@<адрес-сервера>
```

Prometheus опрашивает `/metrics` четырёх API (`identity-svc`,
`conference-svc`, `application-svc`, `engagement-svc`) по сегменту
`confhub_app`. Его адрес в этом сегменте статический, а доступ к портам
метрик разрешён правилами `back/firewall/policy.conf`.

### Метрики компонентов

Включаются вместе с экспортёрами основного проекта (`CONFHUB_EXPORTERS=1`, на стенде
всегда).

| Компонент | Источник |
| --- | --- |
| Linux, контейнеры | node-exporter, cAdvisor |
| PostgreSQL (оба узла) | postgres-exporter, роль `confhub_monitor` без доступа к данным |
| Redis (кеш и сессии) | redis-exporter |
| NATS (три узла) | nats-exporter |
| Elasticsearch | elasticsearch-exporter |
| nginx, WAF | nginx-exporter, waf-exporter (`stub_status`) |
| HAProxy, etcd, MinIO | собственные метрики |

Собственные метрики приложения: `http_requests_total`,
`http_request_duration_seconds`, `confhub_queue_items`,
`confhub_queue_oldest_age_seconds`, `confhub_queue_collection_success`.

`manage_monitoring.sh start` записывает в `prometheus/targets/` только те компоненты,
которые есть в проекте. После изменения состава выполните
`manage_monitoring.sh targets`. Prometheus стенда:

```bash
sudo CONFHUB_PROJECT=confhub-lab ./manage_monitoring.sh start
sudo COMPOSE_PROJECT=confhub-lab ../back/scripts/firewall.sh apply
sudo ../back/scripts/demo/metrics.sh
```

Мониторинг один на сервер: он наблюдает либо рабочий проект, либо стенд.

## Настройка и запуск

```bash
cd /srv/confhub/monitoring
./manage_monitoring.sh setup     # создаёт .env из .env.example
$EDITOR .env                     # GRAFANA_PASSWORD, TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID
./manage_monitoring.sh start
```

| Переменная | Назначение |
| --- | --- |
| `GRAFANA_USER`, `GRAFANA_PASSWORD` | Учётная запись администратора Grafana; без пароля стек не запустится |
| `TELEGRAM_BOT_TOKEN` | Токен бота от @BotFather |
| `TELEGRAM_CHAT_ID` | Чат, куда бот пишет алерты (бот должен получить в нём `/start`) |
| `APPLICATION_NETWORK` | Сеть основного проекта, по умолчанию `confhub_app` |

## Команды

```bash
./manage_monitoring.sh start | stop | restart | status
./manage_monitoring.sh logs [сервис]
./manage_monitoring.sh logs-follow [сервис]
./manage_monitoring.sh backup
./manage_monitoring.sh list-backups
./manage_monitoring.sh restore --check     /srv/confhub-backups/confhub-<timestamp>.tar.gz.age
./manage_monitoring.sh restore --verify-db /srv/confhub-backups/confhub-<timestamp>.tar.gz.age
```

`backup` и `restore` — обёртки над `back/scripts/backup.sh` и
`back/scripts/restore.sh`. Регулярную копию делает `confhub-backup.timer`
(ежедневно в 03:00 МСК), его устанавливает `back/scripts/deploy.sh`. Формат
архивов, шифрование и срок хранения описаны в
[docs/RELIABILITY.md](../docs/RELIABILITY.md).

## Алерты

| Группа | Алерты |
| --- | --- |
| Контейнеры | `ContainerDown`, `ContainerRestartLoop`, `HighCPUUsage`, `HighMemoryUsage` |
| Хост | `HighSystemCPU`, `HighSystemMemory`, `HighDiskUsage` (свободно < 20 %), `DiskAlmostFull` (< 10 %) |
| Сервисы | `TargetDown`, `HighRequestLatency` (p95 > 5 с) |
| Очереди (outbox, почта, выдача ролей) | `QueueCollectionFailed`, `QueueItemParked`, `QueueDeliveryStalled` |
| Компоненты | `PostgresDown`, `PostgresReplicationLag`, `PostgresConnectionsHigh`, `RedisDown`, `RedisStateMemoryHigh`, `BalancerServerDown`, `BalancerBackendDown`, `EtcdNoLeader`, `ElasticsearchRed`, `GatewayDown` |
| Журналы | `LokiNotIngesting`, `LokiDroppedEntries` |

Алерты уровня `critical` отправляются сразу и повторяются раз в час,
`warning` — с задержкой 30 с и повтором раз в 4 часа. При активном
`critical` одноимённый `warning` для того же экземпляра подавляется.

## Дашборды

| Дашборд | Содержание |
| --- | --- |
| Container & System Metrics | Хост и контейнеры: CPU, память, диск, сеть |
| Application Services Dashboard | Состояние, CPU и память четырёх API; их журналы и ошибки из Loki |
| ConfHub infrastructure | HAProxy, шлюз, WAF, PostgreSQL, Redis, NATS, etcd, Elasticsearch, MinIO |
| ConfHub HTTP and delivery | Запросы в секунду, p95 длительности, незавершённые элементы очередей и возраст самого старого |

## Журналы

Promtail читает журналы Docker-контейнеров и отправляет их в Loki.
Loki хранит журналы 14 дней (compactor с `retention_period`).
Размер json-журналов Docker ограничивает сам Docker: в `back/docker-compose*.yml`
и `docker-compose.monitoring.yml` задано `max-size: 50m`, `max-file: 5`
(действует для пересозданных контейнеров). Прежнее правило logrotate
`/etc/logrotate.d/confhub` команда `setup` удаляет, когда у всех запущенных
контейнеров включена ротация Docker.

## Диагностика

* Состояние целей Prometheus: `curl -s http://127.0.0.1:9090/api/v1/targets`.
  Если API в состоянии `down`, проверьте, что основной проект запущен и
  правила экрана применены (`sudo back/scripts/firewall.sh test --summary`).
* Алерты не приходят в Telegram: `curl -s http://127.0.0.1:8082/health`
  показывает, заданы ли токен и чат; журнал — `docker logs alert-bot`.
