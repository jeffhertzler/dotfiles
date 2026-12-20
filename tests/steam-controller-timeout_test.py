import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

script = Path(__file__).resolve().parents[1] / "dot_local/bin/steam-controller-timeout.py"
spec = importlib.util.spec_from_file_location("controller_timeout", script)
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)


def reply(seconds):
    return bytes([1, 0x89, 3, 50]) + seconds.to_bytes(2, "little")


class TimeoutTest(unittest.TestCase):
    def setUp(self):
        self.preference = guard.Preference()
        self.preference.select(1, 60)

    def test_read_preference(self):
        for value in (b"5", b"10", b"15", b"30", b"120", b"9999", b"60"):
            data = b'\t"CSettingsPanelGameController.Timeout"\t\t"' + value + b'"\r\n'
            self.assertEqual(guard.saved_minutes(data), int(value))
        for invalid in (b"", data + data, data.replace(b"60", b"600"), data.replace(b"60", b"bad")):
            self.assertIsNone(guard.saved_minutes(invalid))

    def test_single_target(self):
        puck = dict(serial_number="chosen", product_string="Steam Controller Puck",
                    interface_number=2, usage_page=0xFF00, usage=1, path="A")
        others = [dict(puck, interface_number=6), dict(puck, serial_number="other"),
                  dict(puck, usage_page=1), dict(puck, product_string="other")]
        self.assertIsNone(guard.puck_path(others, "chosen"))
        self.assertIsNone(guard.puck_path([puck, puck], "chosen"))
        self.assertEqual(guard.puck_path(others + [puck], "chosen"), "A")

    @patch.object(guard.time, "sleep", lambda _: None)
    def test_restore_and_verify(self):
        device = Mock()
        device.send_feature_report.return_value = 65
        device.get_feature_report.side_effect = [
            OSError(), reply(900), reply(3600)]
        self.assertEqual(guard.restore(device, self.preference), (900, 3600))
        reports = [c.args[0] for c in device.send_feature_report.call_args_list]
        self.assertEqual(reports, [guard.GET_TIMEOUT.ljust(65, b"\0"),
                                   bytes.fromhex("01 87 03 32 10 0e").ljust(65, b"\0"),
                                   guard.GET_TIMEOUT.ljust(65, b"\0")])

    @patch.object(guard.time, "sleep", lambda _: None)
    def test_no_write_on_unexpected_or_missing_value(self):
        for data in (b"", reply(900)[:5], bytes.fromhex("01 89 03 31 84 03"),
                     reply(3600), reply(1800), reply(0)):
            device = Mock()
            device.get_feature_report.return_value = data
            guard.restore(device, self.preference)
            device.send_feature_report.assert_called_once_with(guard.GET_TIMEOUT.ljust(65, b"\0"))

    @patch.object(guard.time, "sleep", lambda _: None)
    def test_changed_preferences_and_default(self):
        for minutes in (60, 5, 10, 15, 30, 120):
            device = Mock()
            device.send_feature_report.return_value = 65
            device.get_feature_report.side_effect = [reply(900), reply(minutes * 60)]
            self.preference.select(1, minutes)
            self.assertEqual(guard.restore(device, self.preference), (900, minutes * 60))
            writes = [c.args[0] for c in device.send_feature_report.call_args_list if c.args[0][1] == 0x87]
            self.assertEqual([int.from_bytes(w[4:6], "little") for w in writes],
                             [] if minutes == 15 else [minutes * 60])

    def test_never_requires_observation_and_is_scoped(self):
        p = self.preference
        p.select(1, guard.NEVER)
        self.assertIsNone(p.target(3600))
        self.assertIsNone(p.target(900))
        self.assertEqual(p.target(0), 0)
        self.assertEqual(p.target(900), 0)
        p.select(2, guard.NEVER)
        self.assertIsNone(p.target(900))
        p.select(2, 30)
        self.assertEqual(p.target(900), 1800)

    def test_follow_log(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "controller_ui.txt"
            path.write_bytes(b"old\n")
            cursor, event = guard.changes(path, None)
            self.assertTrue(event)
            for line, expected in [
                    (b"[time] Loaded Config for app\n", False),
                    (b"[time] Lizard Mode: Reverting to def", False),
                    (b"ault M/KB Configuration\n", True),
                    (b"[time] Lizard Mode: Restoring app mapping\n", True),
                    (b"[time] Controller 3 connected, configuring it now...\n", True),
                    (b"", False)]:
                with path.open("ab") as f:
                    f.write(line)
                cursor, event = guard.changes(path, cursor)
                self.assertEqual(event, expected)
            path.write_bytes(b"new\n")
            self.assertTrue(guard.changes(path, cursor)[1])


if __name__ == "__main__":
    unittest.main()
