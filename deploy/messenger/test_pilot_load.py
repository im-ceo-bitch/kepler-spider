"""Small deterministic checks independent of the optional process exercise."""
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import pilot_load as load


class PilotLoadTests(unittest.TestCase):
    def test_monitor_publishes_only_known_error_codes(self):
        pilot = load.pilot
        raw = json.dumps(dict(ok=False, service="relay", error="relay_delivery",
                              private="internal")).encode()
        self.assertEqual(pilot.probe_failure(raw, "relay"), "relay_delivery")
        for invalid in (b"", raw * 30, b"private", b'["internal"]',
                        raw.replace(b'relay_delivery', b'private'), raw.replace(b'false', b'true'),
                        raw.replace(b'"relay_delivery"', b'["private"]')):
            self.assertEqual(pilot.probe_failure(invalid, "relay"), "probe_failed")
        self.assertEqual(pilot.probe_failure(raw, "mailbox"), "probe_failed")

    def test_monitor_does_not_promote_partial_success(self):
        pilot = load.pilot
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            pilot.write(base / "check.json", dict(gateway=1, relay_port=2, mail_port=3,
                                                 relay="private", mailbox="private", push=False))
            outputs = [subprocess.CalledProcessError(1, ["private"],
                       output=b'{"ok":false,"service":"relay","error":"relay_connection"}'),
                       '{"ok":true,"service":"relay","elapsed_ms":false}',
                       '{"ok":true,"service":"mailbox","elapsed_ms":16}']
            with patch.object(pilot, "run", side_effect=outputs), patch.object(pilot, "verified_height", return_value=4):
                report = pilot.monitor(base, base, live=False)
            self.assertFalse(report["ok"])
            self.assertFalse(report["checks"]["relay_tcp"])
            self.assertFalse(report["checks"]["relay_quic"])
            self.assertEqual(report["relay_tcp_error"], "relay_connection")
            self.assertEqual(report["relay_quic_error"], "probe_invalid")
            self.assertTrue(report["checks"]["mailbox"])
            self.assertNotIn("private", (base / "status.json").read_text())

    def test_nearest_rank_and_failure_denominators(self):
        samples = [i * 1_000_000 for i in range(20, 0, -1)] + [None]
        self.assertEqual(load.stats(samples), dict(attempts=21, passed=20, failed=1,
                                                   p50_ms=10, p95_ms=19, max_ms=20))
        self.assertIsNone(load.stats([None])["p95_ms"])

    def test_a_failed_lane_is_counted_despite_success_of_its_peer(self):
        def fail():
            raise TimeoutError()

        actions = [lambda: None] * len(load.LANES)
        actions[load.LANES.index("mailbox")] = fail
        with ThreadPoolExecutor(max_workers=len(actions)) as workers:
            result = load.summarize(load.sample(workers, actions))
        self.assertEqual(result["mailbox"]["failed"], 1)
        self.assertEqual(result["mailbox"]["passed"], 1)
        self.assertEqual(sum(s["attempts"] for s in result.values()), len(actions))

    def test_tombstones_are_scoped_and_survive_the_restart(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp).resolve() / "mailbox.sqlite"
            conn = sqlite3.connect(db)
            try:
                conn.executescript("""
                    CREATE TABLE mailboxes(id, writer, lease);
                    CREATE TABLE packets(mailbox, id, body);
                    INSERT INTO mailboxes VALUES (1, 5, 100), (2, 7, 100);
                    INSERT INTO packets VALUES (1, 11, NULL), (2, 22, NULL);
                """)
                leases, previous = load.mailbox_state(db)
                self.assertEqual(load.audit_boxes(leases, db, 1, set()), previous)
                for sql in ("UPDATE mailboxes SET writer=0",
                            "UPDATE packets SET id=id+10",
                            "UPDATE packets SET mailbox=1",
                            "UPDATE packets SET body=1"):
                    with self.subTest(change=sql):
                        conn.execute(sql)
                        conn.commit()
                        with self.assertRaises(RuntimeError):
                            load.audit_boxes(leases, db, 1, previous)
                        conn.executescript("""
                            DELETE FROM mailboxes;
                            DELETE FROM packets;
                            INSERT INTO mailboxes VALUES (1, 5, 100), (2, 7, 100);
                            INSERT INTO packets VALUES (1, 11, NULL), (2, 22, NULL);
                        """)
            finally:
                conn.close()

    def test_failed_setup_has_no_paths_or_claim_of_success(self):
        with tempfile.TemporaryDirectory() as tmp:
            outcome = subprocess.run([sys.executable, "-I", "-B", load.__file__, "--bin-dir", tmp],
                                     capture_output=True, timeout=10)
            self.assertEqual(outcome.returncode, 1)
            self.assertEqual(outcome.stderr, b"")
            self.assertNotIn(tmp.encode(), outcome.stdout)
            result = json.loads(outcome.stdout)
            self.assertFalse(result["ok"])
            self.assertFalse(result["production_ready"])
            self.assertEqual(result["step"], "setup")

    def test_refuse_unbounded_work(self):
        for count in (0, -1, load.MAX_ROUNDS + 1):
            with self.assertRaises(RuntimeError):
                load.execute(None, None, count, {})


if __name__ == "__main__":
    unittest.main()
