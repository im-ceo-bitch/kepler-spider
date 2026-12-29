"""Synthetic records only. These tests do not constitute phone measurements."""
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import app_store_distribution as store
import spyder_device_quality as q


def sha(text):
    return hashlib.sha256(text.encode()).hexdigest()


def fixture():
    doc = q.plan()
    doc.update(version="1.1", build_number="71", source_manifest_sha256=sha("source"),
               network_sha256=sha("network"))
    for model, hz in zip(q.MODELS, (60, 120)):
        phone = doc["phones"][model]
        phone.update(physical=True, capture_sha256=sha(model), frames_us=[1_000_000 // hz] * (hz * 11),
                     chat_open_us=[100000] * 20)
        for row in phone["sent"]:
            label = row["id"]
            case = q.MATRIX[label]
            elapsed = 200000
            row.update(route="relay" if case == "relay" else "direct", display_us=50000, e2ee=True)
            if case == "locked":
                row.update(push_us=120000, unlock_us=1_000_000, route="mailbox")
                elapsed = 1_500_000
            if case == "offline":
                row.update(offline_us=q.DAY, route="mailbox")
                elapsed = q.DAY + 250000
            if "reconnect_us" in row:
                row["reconnect_us"] = 2_000_000
                elapsed = 2_400_000
            row["ack_us"] = elapsed + 50000
            phone["received"].append(dict(id=label, visible_us=elapsed))
            phone["persisted_after_restart"].append(label)
    return doc


class PhoneQuality(unittest.TestCase):
    def setUp(self):
        self.doc = fixture()
        self.a, self.b = self.doc["phones"].values()
        self.expected = {k: self.doc[k] for k in q.BINDINGS}

    def raw(self):
        return json.dumps(self.doc).encode()

    def result(self):
        return q.evaluate(self.raw(), self.expected)

    def test_exact_boundaries_and_independent_devices(self):
        result = self.result()
        self.assertTrue(result["measurement_thresholds_met"])
        self.assertFalse(result["production_ready"])
        self.assertTrue(result["bound_to_candidate"])
        self.assertFalse(q.evaluate(self.raw())["bound_to_candidate"])
        self.b["physical"] = False
        with self.assertRaises(q.Invalid):
            self.result()

    def test_unfilled_schedule_and_duplicate_json_keys(self):
        with self.assertRaises(q.Invalid):
            q.evaluate(json.dumps(q.plan()).encode())
        with self.assertRaises(q.Invalid):
            q.evaluate(self.raw().replace(b'"schema": 1', b'"schema": 1,"schema": 1'))

    def test_conflicting_inputs_and_evidence_reuse(self):
        for key in self.expected:
            with self.subTest(key=key), self.assertRaises(q.Invalid):
                q.evaluate(self.raw(), dict(self.expected, **{key: "other"}))
        self.b["capture_sha256"] = self.a["capture_sha256"]
        with self.assertRaises(q.Invalid):
            self.result()

    def test_missing_data_and_duplicate_rows_cannot_cancel(self):
        self.b["received"][0] = self.b["received"][1]
        self.b["persisted_after_restart"][-1] = self.b["persisted_after_restart"][0]
        result = self.result()
        self.assertFalse(result["measurement_thresholds_met"])
        a, b = result["by_sender"].values()
        self.assertEqual((a["missing"], a["duplicates"], a["lost_after_restart"],
                          a["duplicates_after_restart"]), (1, 1, 1, 1))
        self.assertEqual(b["failed"], [])

    def test_late_tail_does_not_hide_behind_other_routes(self):
        for row in self.b["received"][:5]:
            row["visible_us"] = 1_000_001
        self.assertTrue(self.result()["measurement_thresholds_met"])
        self.b["received"][5]["visible_us"] = 1_000_001
        a = self.result()["by_sender"][q.MODELS[0]]
        self.assertEqual(a["failed"], ["delivery.wifi_direct"])
        self.assertEqual(a["online_and_faults"]["wifi_direct"]["median_ms"], 200)

    def test_median_and_receive_clock(self):
        for row in self.a["received"][100:151]:
            row["visible_us"] = 200001
        b = self.result()["by_sender"][q.MODELS[1]]
        self.assertEqual(b["failed"], ["delivery.mobile_direct"])
        self.assertLess(b["online_and_faults"]["mobile_direct"]["p95_ms"], 1000)

    def test_reconnect_ui_lock_offline_encryption_and_frame_pacing(self):
        self.a["chat_open_us"][0] += 1
        self.a["frames_us"][0] = 120000
        self.a["sent"][0].update(e2ee=False, display_us=50001, ack_us=None)
        self.a["sent"][-1].update(offline_us=q.DAY - 1, route="direct")
        next(row for row in self.a["sent"] if "push_us" in row)["push_us"] = None
        next(row for row in self.a["sent"] if "reconnect_us" in row)["reconnect_us"] += 1
        self.assertEqual(set(self.result()["by_sender"][q.MODELS[0]]["failed"]),
                         {"chat_open", "scroll", "e2ee", "local_display", "unconfirmed",
                          "offline", "route.offline", "locked_push", "reconnect"})

    def test_no_accidental_export_of_content_or_invalid_timings(self):
        self.a["sent"][0]["text"] = "never logged"
        with self.assertRaises(q.Invalid):
            self.result()
        self.a["sent"][0].pop("text")
        for value in (True, -1, 0, 0.25, float("nan"), "20", None, q.DAY * 9):
            self.a["sent"][0]["display_us"] = value
            with self.assertRaises(q.Invalid):
                self.result()

    def test_missing_ack_without_receiver_loss(self):
        self.a["sent"][5]["ack_us"] = None
        self.assertFalse(self.result()["measurement_thresholds_met"])

    def test_wrong_refresh_rate_and_independent_schedules(self):
        self.a["frames_us"] = list(self.b["frames_us"])
        self.a["sent"][5]["ack_us"] = None
        result = self.result()["by_sender"]
        self.assertEqual(result[q.MODELS[0]]["failed"], ["scroll", "unconfirmed"])
        self.assertEqual(result[q.MODELS[1]]["failed"], [])

    def test_bind_to_operator_review_and_preserve_nonrelease_gate(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            with self.assertRaises(store.Blocked):
                store.device_quality(path, self.expected)
            evidence = path / "devices.json"
            evidence.write_bytes(self.raw())
            inputs = self.expected.copy()
            store.device_quality(path, inputs)
            self.assertEqual(inputs["device_quality_sha256"], hashlib.sha256(self.raw()).hexdigest())
            with self.assertRaises(store.Blocked):
                store.device_quality(path, dict(inputs, build_number="72"))
            self.b["received"].clear()
            evidence.write_bytes(self.raw())
            with self.assertRaises(store.Blocked):
                store.device_quality(path, self.expected)
            evidence.rename(path / "target")
            evidence.symlink_to(path / "target")
            with self.assertRaises(store.Blocked):
                store.device_quality(path, self.expected)


if __name__ == "__main__":
    unittest.main()
