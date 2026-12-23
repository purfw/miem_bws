// Нагрузочный тест каталога через шлюз: список, поиск, главная страница.
// Запуск: scripts/demo/load-test.sh (k6 в контейнере, устанавливать ничего не нужно).
import http from 'k6/http';
import { check } from 'k6';

const base = __ENV.GATEWAY || 'http://127.0.0.1:18081';
const rate = Number(__ENV.RATE || 100);
const hold = __ENV.DURATION || '30s';

export const options = {
  scenarios: {
    catalog: {
      executor: 'ramping-arrival-rate',
      startRate: Math.max(1, Math.floor(rate / 10)),
      timeUnit: '1s',
      preAllocatedVUs: rate,
      maxVUs: rate * 4,
      stages: [
        { target: rate, duration: '10s' },
        { target: rate, duration: hold },
        { target: 0, duration: '5s' },
      ],
    },
  },
  thresholds: {
    http_req_failed: ['rate<0.01'],
    http_req_duration: ['p(95)<500'],
    dropped_iterations: ['count<10'],
  },
  summaryTrendStats: ['avg', 'med', 'p(95)', 'p(99)', 'max'],
};

const paths = [
  '/api/v1/conferences',
  '/api/v1/conferences?page=1',
  '/api/v1/search?q=security',
  '/api/v1/home/recommendations',
];

// Лимиты шлюза считаются по адресу посетителя, поэтому каждый запрос приходит от
// имени одного из 131 тысячи адресов 198.18.0.0/15 (сеть для тестов
// производительности, RFC 2544). Заголовок принимается только через loopback.
function visitor() {
  const octet = () => Math.floor(Math.random() * 254) + 1;
  return `198.${18 + Math.floor(Math.random() * 2)}.${octet()}.${octet()}`;
}

export default function () {
  const path = paths[Math.floor(Math.random() * paths.length)];
  const response = http.get(base + path, {
    headers: { 'X-Real-IP': visitor() },
    tags: { name: path.split('?')[0] },
    timeout: '10s',
  });
  check(response, { 'status 200': (r) => r.status === 200 });
}
