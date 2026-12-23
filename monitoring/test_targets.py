"""python3 -m unittest monitoring/test_targets.py"""

import re
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT))
import targets


class TargetsTest(unittest.TestCase):
    def test_base_stack_has_no_optional_targets(self):
        self.assertEqual(targets.build({"identity-svc", "redis", "minio", "etcd-1"}), [])

    def test_both_redis_are_scraped_through_one_exporter(self):
        found = targets.build({"redis-exporter"})
        self.assertEqual([item["labels"]["instance"] for item in found], ["redis", "redis-state"])
        self.assertEqual(found[1]["labels"]["__param_target"], "redis://redis-state:6379")

    def test_every_target_is_defined_in_compose(self):
        compose = "\n".join(
            path.read_text() for path in (ROOT.parent / "back").glob("docker-compose*.yml")
        )
        for service in targets.TARGETS | targets.NATIVE:
            self.assertRegex(compose, rf"(?m)^  {re.escape(service)}:$")

    def test_every_port_is_open_in_the_firewall(self):
        policy = (ROOT.parent / "back/firewall/policy.conf").read_text()
        groups = {
            line.split()[1]: line.split()[2:]
            for line in policy.splitlines()
            if line.startswith("group ")
        }
        opened = set()
        for line in policy.splitlines():
            fields = line.split()
            if fields[:1] == ["allow"] and fields[2] == "@mon":
                name = fields[3]
                for service in groups[name[1:]] if name.startswith("@") else [name]:
                    opened |= {(service, int(port)) for port in fields[5].split(",")}
        for service, (_, port, _) in (targets.TARGETS | targets.NATIVE).items():
            self.assertIn((service, port), opened)
        self.assertIn(("redis-exporter", 9121), opened)


if __name__ == "__main__":
    unittest.main()
