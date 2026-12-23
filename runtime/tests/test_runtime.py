"""Run with python runtime/tests/test_runtime.py. Save tests require macOS."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[2]


class Profiles(unittest.TestCase):
    def test_pack_profile(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            for name in ("modules.json", "layout.json", "nxport.in.json"):
                shutil.copy(ROOT / "port" / name, work)
            output = work / "result.json"
            command = [sys.executable, ROOT / "port/mknxport.py", work, "test", output]
            subprocess.run(command, check=True)
            game = json.loads(output.read_text())["game"]
            mod = json.loads((ROOT / "ios/60fps.json").read_text())
            self.assertEqual((game["title_id"], game["display_version"]),
                             (mod["titleId"], mod["version"]))
            self.assertEqual(mod["settings"], {"fps": 60})
            for filename, key in (("nxport.in.json", "version"), ("nxport.in.json", "display_version"),
                                  ("nxport.in.json", "title_id"), ("modules.json", "input_sha256")):
                path = work / filename
                original = path.read_text()
                value = json.loads(original)
                target = value["game"] if isinstance(value, dict) else next(m for m in value if m["name"] == "main")
                target[key] = 1 if key == "version" else "unknown"
                path.write_text(json.dumps(value))
                result = subprocess.run(command, capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Unsupported game profile", result.stderr)
                path.write_text(original)


@unittest.skipUnless(sys.platform == "darwin", "requires Apple Foundation and renamex_np")
class SaveImport(unittest.TestCase):
    def test_import(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            tool = root / "saveimport"
            subprocess.run(["xcrun", "clang", "-fobjc-arc", "-Iruntime/src", "tools/saveimport/main.m",
                            "runtime/src/save_import.m", "-framework", "Foundation", "-lz", "-o", tool],
                           cwd=ROOT, check=True)
            slot = root / "slot"
            source = root / "source"
            source.mkdir()
            for name in ("Mii.sav", "Player.sav", "Map.sav"):
                (source / name).write_bytes(b"original")
            subprocess.run([tool, source, slot], check=True)
            current = slot / "save/Mii.sav"
            self.assertEqual(current.read_bytes(), b"original")
            (source / "Map.sav").unlink()
            self.assertNotEqual(subprocess.run([tool, source, slot]).returncode, 0)
            self.assertEqual(current.read_bytes(), b"original")
            archive = root / "island.zip"
            with zipfile.ZipFile(archive, "w") as z:
                for year in (2024, 2022):
                    for name in ("Mii.sav", "Player.sav", "Map.sav"):
                        entry = zipfile.ZipInfo(f"{year}/{name}", (year, 1, 1, 0, 0, 0))
                        z.writestr(entry, f"island-{year}".encode())
            bad = root / "damaged.zip"
            bad.write_bytes(archive.read_bytes().replace(b"island-2024", b"island-0000", 1))
            self.assertNotEqual(subprocess.run([tool, bad, slot]).returncode, 0)
            self.assertEqual(current.read_bytes(), b"original")
            subprocess.run([tool, archive, slot], check=True)
            self.assertEqual(current.read_bytes(), b"island-2024")
            backups = list(slot.glob("save-before-import-*/Mii.sav"))
            self.assertEqual([p.read_bytes() for p in backups], [b"original"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
