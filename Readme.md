# ConfHub

Платформа для научных конференций: каталог и поиск конференций, регистрация
участников, подача и рецензирование заявок на доклады, уведомления. Проект
курса «Безопасность вычислительных систем».

## Компоненты

| Компонент | Технология | Назначение |
| --- | --- | --- |
| `front` | React, Vite, nginx | Веб-интерфейс |
| `nginx` | nginx | Шлюз: статика и маршрутизация `/api/v1` |
| `identity-svc` | Go | Учётные записи, вход, JWT, роли |
| `conference-svc` | Go | Конференции, расписание, регистрации, поиск |
| `application-svc` | Go | Заявки на доклады, файлы, документы участия |
| `engagement-svc` | Go | Уведомления, почта, журнал действий |
| `django-admin` | Python, Django | Консоль администратора |
| PostgreSQL 16 | Patroni + etcd | База данных, отдельная схема на сервис |
| Redis | два экземпляра | Кеш каталога; сессии и токены |
| NATS JetStream | кластер из 3 узлов | Брокер событий между сервисами |
| MinIO, Elasticsearch | | Файлы заявок; полнотекстовый поиск |
| HAProxy | | Балансировка между репликами `identity-svc` и `conference-svc` |
| ModSecurity + OWASP CRS | nginx | WAF перед шлюзом |
| Prometheus, Grafana, Loki, Jaeger | | Метрики, журналы, трассировка |
| Graylog, Vector | OpenSearch, MongoDB | Сбор журналов, события безопасности и сбоев |

Сервисы общаются событиями через NATS (шаблон outbox) и по внутреннему API с
взаимной проверкой сертификатов (mTLS).

## Поиск и рекомендации

Поиск по каталогу находит конференцию по любому слову из названия, описания,
тем, города, имён организаторов и докладчиков, названий секций и докладов.
Слово можно ввести не целиком («нейро» находит «нейронауки») и в любой форме
(«геномике» находит «Геномика»); допускаются опечатки, «ё» и «е» не
различаются. Без Elasticsearch работает запасной поиск PostgreSQL.

Рекомендации (`/api/v1/home/recommendations` на главной и
`/api/v1/conferences/{id}/similar` на странице конференции) ранжируют
предстоящие конференции по совпадению тем, близости описаний, участникам
похожих мероприятий, городу и популярности; у каждой карточки указана причина
рекомендации. Пользователь без истории и гость получают популярные
конференции. Подробности — в `back/services/conference-svc/internal/recommend`.

## Запуск

Локально, для разработки:

```bash
cd back
make secrets
make up            # http://localhost:8080
```

На сервере:

```bash
cd back
PUBLIC_HOST=<адрес> ./scripts/deploy.sh               # один узел БД и брокера
CONFHUB_HA=1 PUBLIC_HOST=<адрес> ./scripts/deploy.sh  # с отказоустойчивым контуром
```

Реплики за HAProxy, WAF и экспортёры метрик включаются флагами
([docs/DEPLOY.md](docs/DEPLOY.md#дополнительные-контуры)).

Стенд для демонстрации отказов, рядом с рабочим и независимо от него:

```bash
cd back
sudo ./scripts/lab.sh up       # http://127.0.0.1:18081
```

## Документация

| Тема | Файл |
| --- | --- |
| Развёртывание | [docs/DEPLOY.md](docs/DEPLOY.md) |
| Сегменты сети и межсетевой экран | [docs/NETWORK.md](docs/NETWORK.md) |
| Реплики, HAProxy, нагрузочный тест | [docs/SCALING.md](docs/SCALING.md) |
| Роли, ACL, WAF | [docs/SECURITY.md](docs/SECURITY.md) |
| Замена и отзыв сертификатов | [docs/CERTIFICATES.md](docs/CERTIFICATES.md) |
| Отказоустойчивость, копии, MTBF/MTTR/SLO | [docs/RELIABILITY.md](docs/RELIABILITY.md) |
| Схема базы данных | [back/db/schema.sql](back/db/schema.sql) |
| API | Swagger UI на `/docs`; схемы строятся из роутеров сервисов: `/api/v1/openapi/{identity,conference,application,engagement}.json` |
| Мониторинг | [monitoring/README.md](monitoring/README.md) |
| Сбор журналов (Graylog) | [siem/README.md](siem/README.md) |

## Сценарии для защиты

Каждый сценарий — готовый скрипт в `back/scripts/demo/` (или команда
`back/scripts/firewall.sh`); запускаются из каталога `back/`. Скрипты, которые
только читают состояние, показываются на рабочем стенде. Сценарии отказов
выполняются на стенде `confhub-lab`, чтобы не ронять рабочий.

| Этап | Что показать | Команда |
| --- | --- | --- |
| 2 | Контейнеры, БД, кеш, брокер, ответы сервисов | `COMPOSE_PROJECT=confhub ./scripts/demo/stack-status.sh` |
| 3 | insert, select, update, delete через приложение | `sudo ./scripts/demo/database-crud.sh` |
| 3 | Запись в кеш и чтение из кеша | `COMPOSE_PROJECT=confhub ./scripts/demo/cache.sh` |
| 3 | Публикация и потребление сообщения | `sudo ./scripts/demo/broker.sh` |
| 4 | Сегменты сети и их изоляция | `sudo COMPOSE_PROJECT=confhub ./scripts/demo/segments.sh` |
| 4 | Все правила межсетевого экрана | `sudo ./scripts/firewall.sh rules` (вывод nft: `show`) |
| 4 | Разрешённое проходит, запрещённое нет | `sudo ./scripts/firewall.sh test --summary` (по строке на соединение: `test`) |
| 4 | Ошибки при снятии нужного правила | `sudo ./scripts/demo/firewall-revoke.sh` |
| 5 | Состояние кластеров PostgreSQL, etcd, NATS | `COMPOSE_PROJECT=confhub ./scripts/demo/ha-status.sh` |
| 5 | Отказ лидера PostgreSQL | `sudo ./scripts/demo/postgres-failover.sh` |
| 5 | Отказ узла брокера | `sudo ./scripts/demo/nats-failover.sh` |
| 5 | Резервная копия и восстановление | `sudo ./scripts/demo/backup-restore.sh` |
| 6 | Балансировка HAProxy, отказ реплики | `sudo ./scripts/demo/balancing.sh` |
| 6 | Нагрузочный тест | `sudo RATE=100 ./scripts/demo/load-test.sh` |
| 7 | Создание пользователей и права по ролям | `sudo ./scripts/demo/rbac.sh` |
| 7 | Доступ с заданных адресов и запрет адресов | `sudo ./scripts/demo/acl.sh` |
| 7 | Отзыв и замена сертификата | `sudo ./scripts/demo/certificate-revoke.sh` |
| 8 | Правила WAF, 10 запросов в минуту | `sudo ./scripts/demo/waf.sh` |
| 9 | Метрики компонентов и приложения | `./scripts/demo/metrics.sh` |
| 10 | Сбой и нештатная ситуация в Graylog | `sudo ./scripts/demo/siem-alerts.sh` |

Для этапа 9 нужен мониторинг стенда
(`sudo CONFHUB_PROJECT=confhub-lab ../monitoring/manage_monitoring.sh start`), для
этапа 10 — Graylog (`sudo ../siem/siem.sh setup`, затем `start`).

Сценарии без `COMPOSE_PROJECT=confhub` работают со стендом `confhub-lab`. Сценарии,
которые меняют данные или ломают узлы, на рабочем проекте не запускаются.
