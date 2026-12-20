"""Executa apenas o migrador DNSTT embutido; nao executa a instalacao."""
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import unittest


INSTALLER = (Path(__file__).resolve().parents[1] / "install.sh").read_text(encoding="utf-8")
FUNCTION = INSTALLER.split("normalize_dnstt_config() {", 1)[1].split("\nensure_proxy_json_config()", 1)[0]
MIGRATION = FUNCTION.split("python3 -c '\n", 1)[1].rsplit("\n' \"$PROXY_JSON_FILE\"", 1)[0]


class DNSTTInstallerTests(unittest.TestCase):
    def migrate(self, path):
        subprocess.run([sys.executable, "-c", MIGRATION, str(path)], check=True, capture_output=True)

    def test_numeric_ports_preserve_settings_permissions_and_backup(self):
        for value in ("53", " 5300 ", 53):
            with self.subTest(value=value), tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / "config.json"
                original = {"token": "test", "unknown": {"preserve": True}, "dnstt": {
                    "enable": True, "domain": "j.example", "udp": value, "privkey_file": "/existing.key"}}
                path.write_text(json.dumps(original), encoding="utf-8")
                os.chmod(path, 0o600)
                self.migrate(path)
                expected = json.loads(json.dumps(original))
                expected["dnstt"]["udp"] = ":" + str(int(value))
                self.assertEqual(json.loads(path.read_text()), expected)
                backup = Path(str(path) + ".dnstt-udp.bak")
                self.assertEqual(json.loads(backup.read_text()), original)
                self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
                before = path.read_bytes()
                self.migrate(path)
                self.assertEqual(path.read_bytes(), before)
                self.assertEqual(json.loads(backup.read_text()), original)

    def test_custom_addresses_and_invalid_values_are_not_replaced(self):
        for value in (":53", "127.0.0.1:5300", "[::]:53", "65536", "0", True):
            with self.subTest(value=value), tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / "config.json"
                path.write_text(json.dumps({"dnstt": {"udp": value}}))
                before = path.read_bytes()
                self.migrate(path)
                self.assertEqual(path.read_bytes(), before)
                self.assertFalse(Path(str(path) + ".dnstt-udp.bak").exists())

    def test_legacy_flat_field_is_migrated(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "config.json"
            path.write_text('{"dnstt_udp":"53"}')
            self.migrate(path)
            self.assertEqual(json.loads(path.read_text()), {"dnstt_udp": ":53"})

    def test_install_and_update_both_call_migration(self):
        ensure = INSTALLER.split("ensure_proxy_json_config() {", 1)[1].split("\nmigrate_flags_to_json_config()", 1)[0]
        update = INSTALLER.split("migrate_flags_to_json_config() {", 1)[1].split("\ngenerate_standalone_unified_service()", 1)[0]
        self.assertIn("\n  normalize_dnstt_config", ensure)
        self.assertIn("\n  normalize_dnstt_config", update)


if __name__ == "__main__":
    unittest.main()
