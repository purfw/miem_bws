# Сертификаты: замена и отзыв

| Сертификат | Кто выпускает | Срок | Замена |
| --- | --- | --- | --- |
| Сайт (443) | Let's Encrypt, профиль `shortlived` | 6 дней | `confhub-certbot-renew.timer`, дважды в сутки |
| Внутренние (mTLS, 8443) | собственный CA, `back/secrets/mtls` | 90 дней | `confhub-service-keys.timer`, за 30 дней до конца срока |
| Внутренний CA | сам себя | 5 лет | вручную |

Весь внешний трафик идёт по TLS 1.3: порт 80 только перенаправляет на 443.

## Внутренние сертификаты

```bash
cd back
sudo ./scripts/certs.sh status                              # сроки и отзыв
sudo ./scripts/certs.sh renew conference-svc                # плановая замена
sudo ./scripts/certs.sh revoke conference-svc keyCompromise # отзыв и выпуск нового
```

`revoke` вносит сертификат в список отозванных (CRL), выпускает новый и
перезапускает контейнеры, которые им пользуются. Go-сервисы перечитывают CRL при
каждом соединении, поэтому отозванный сертификат перестаёт работать сразу. Без CRL
или с CRL, подписанным чужим ключом, внутренние соединения отклоняются.

Сертификат `operations` используют консоль администратора и служебные скрипты,
остальные — одноимённый сервис и его реплики. Старые пары хранятся в
`secrets/mtls/archive`; после утечки ключа удалите их вручную.

Демонстрация: `sudo ./scripts/demo/certificate-revoke.sh`.

### Замена внутреннего CA

Нужна при утечке `secrets/mtls/ca.key`. Сервисы не доступны друг другу, пока не
перезапущены все.

1. Перенести `secrets/mtls` в защищённое место: `mv secrets/mtls secrets/mtls-old`.
2. Выполнить `deploy.sh` с обычными флагами: он создаст CA, сертификаты и CRL.
3. Пересоздать `identity-svc`, `conference-svc`, `application-svc`,
   `engagement-svc`, `django-admin` и реплики: `docker compose … up -d --force-recreate`.
4. Проверить `scripts/certs.sh status`, затем удалить `secrets/mtls-old`.

## Сертификат сайта

Команды certbot выполняются в том же контейнере, что и продление:

```bash
certbot() {
  docker run --rm -it -v /etc/letsencrypt:/etc/letsencrypt -v /var/lib/letsencrypt:/var/lib/letsencrypt \
    -v /var/www/letsencrypt:/var/www/letsencrypt certbot/certbot:v5.7.0 "$@"
}
```

Досрочная замена с новым ключом:

```bash
certbot renew --cert-name 91.132.58.253 --force-renewal --new-key
nginx -t && systemctl reload nginx
```

Отзыв при утечке ключа. Сначала выпускается новый сертификат, чтобы сайт не
остался без TLS:

1. Сохранить старый сертификат: `cp -L /etc/letsencrypt/live/91.132.58.253/cert.pem /etc/letsencrypt/revoked.pem`
   и ключ: `cp -L /etc/letsencrypt/live/91.132.58.253/privkey.pem /etc/letsencrypt/revoked.key`.
2. Выпустить новый с новым ключом (команды выше) и перезагрузить nginx.
3. Отозвать старый:

   ```bash
   certbot revoke --cert-path /etc/letsencrypt/revoked.pem --key-path /etc/letsencrypt/revoked.key \
     --reason keycompromise --no-delete-after-revoke
   ```

4. Удалить обе копии и проверить дату выпуска:

   ```bash
   openssl s_client -connect 91.132.58.253:443 </dev/null 2>/dev/null | openssl x509 -noout -dates -serial
   ```

Если Let's Encrypt недоступен, временно используется самоподписанный сертификат из
`back/secrets/certs`.
