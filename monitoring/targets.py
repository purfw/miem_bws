#!/usr/bin/env python3
"""Составляет список целей Prometheus по контейнерам проекта ConfHub.

  targets.py [проект]     записать prometheus/targets/confhub.json

Наборы компонентов у стендов разные (HA, реплики, WAF, экспортёры включаются
отдельно). В список попадают только созданные контейнеры, в том числе
остановленные: их отказ виден как up == 0. Prometheus перечитывает файл сам.
Четыре API и мониторинг хоста описаны в prometheus.yml и сюда не входят.
"""

import json
import re
import subprocess
import sys
from pathlib import Path

OUTPUT = Path(__file__).resolve().parent / "prometheus" / "targets" / "confhub.json"
# Контейнер compose -> job, порт метрик, путь.
TARGETS = {
    "identity-svc-2": ("identity-svc", 8081, "/metrics"),
    "conference-svc-2": ("conference-svc", 8082, "/metrics"),
    "conference-svc-3": ("conference-svc", 8082, "/metrics"),
    "haproxy": ("haproxy", 8405, "/metrics"),
    "nginx-exporter": ("nginx", 9113, "/metrics"),
    "waf-exporter": ("waf", 9113, "/metrics"),
    "postgres-exporter": ("postgres", 9187, "/metrics"),
    "postgres-exporter-2": ("postgres", 9187, "/metrics"),
    "elasticsearch-exporter": ("elasticsearch", 9114, "/metrics"),
    "nats-exporter": ("nats", 7777, "/metrics"),
}
# Собственные метрики компонентов, порт которых открывают overlay экспортёров.
NATIVE = {
    "minio": ("minio", 9000, "/minio/v2/metrics/cluster"),
    "etcd-1": ("etcd", 2381, "/metrics"),
    "etcd-2": ("etcd", 2381, "/metrics"),
    "etcd-3": ("etcd", 2381, "/metrics"),
}


def entry(address, job, instance, path, **labels):
    return {
        "targets": [address],
        "labels": {"job": job, "instance": instance, "__metrics_path__": path, **labels},
    }


def build(services):
    known = dict(TARGETS)
    # Без экспортёров порт метрик etcd и анонимный доступ к метрикам MinIO закрыты.
    if "postgres-exporter" in services:
        known.update(NATIVE)
    result = [
        entry(f"{service}:{port}", job, service, path)
        for service, (job, port, path) in known.items()
        if service in services
    ]
    if "redis-exporter" in services:
        result += [
            entry(
                "redis-exporter:9121",
                "redis",
                redis,
                "/scrape",
                __param_target=f"redis://{redis}:6379",
            )
            for redis in ("redis", "redis-state")
        ]
    return result


def containers(project):
    output = subprocess.run(
        [
            "docker", "ps", "-a",
            "--filter", f"label=com.docker.compose.project={project}",
            "--format", '{{.Label "com.docker.compose.service"}}',
        ],
        check=True,
        capture_output=True,
        text=True,
    ).stdout
    return set(output.split())


def main():
    project = sys.argv[1] if len(sys.argv) > 1 else "confhub"
    if len(sys.argv) > 2 or not re.fullmatch(r"[a-zA-Z0-9_-]+", project):
        sys.exit(__doc__)
    targets = build(containers(project))
    OUTPUT.parent.mkdir(exist_ok=True)
    temporary = OUTPUT.with_suffix(".tmp")
    temporary.write_text(json.dumps(targets, indent=2) + "\n")
    temporary.chmod(0o644)
    temporary.replace(OUTPUT)
    print(f"Prometheus targets for {project}: {len(targets)}")


if __name__ == "__main__":
    main()
