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


class ButtonGlyphs(unittest.TestCase):
    @unittest.skipUnless(shutil.which("cc") or shutil.which("cl"), "requires a C compiler")
    def test_shared_outline(self):
        # Compile the production parser independently of the Apple IPC service.
        source = (ROOT / "runtime/src/services/pl.c").read_text(encoding="utf8")
        helpers = source[source.index("static uint32_t be32"):source.index("int nx_hide_button_glyphs")]
        parser = source[source.index("int nx_blank_button_glyphs"):source.index("// Only supply")]
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "glyph.c"
            path.write_text("#include <stdint.h>\n#include <string.h>\n#include <assert.h>\n" +
                            helpers + parser + r"""
static void put(unsigned char *p, unsigned v) { p[0] = v >> 8; p[1] = v; }
int main(void) {
    unsigned char f[256] = {0};
    put(f + 4, 4);
    unsigned offsets[] = {76, 140, 196, 208}, lengths[] = {64, 54, 8, 36};
    for (int i = 0; i < 4; i++) {
        unsigned char *r = f + 12 + 16*i;
        memcpy(r, "cmapheadlocaglyf" + 4*i, 4);
        put(r + 10, offsets[i]); put(r + 14, lengths[i]);
    }
    unsigned char *m = f + 76, *s = m + 12;
    put(m+2, 1); put(m+4, 3); put(m+6, 1); put(m+10, 12);
    put(s, 4); put(s+2, 40); put(s+6, 6);
    // 'e' and E0A0 share glyph 1. E0A1 has its own glyph 2.
    put(s+14, 'e'); put(s+16, 0xe0a1); put(s+18, 0xffff);
    put(s+22, 'e'); put(s+24, 0xe0a0); put(s+26, 0xffff);
    put(s+28, 1u-'e'); put(s+30, 1u-0xe0a0); put(s+32, 1);
    for (int i = 0; i < 4; i++) put(f+196+2*i, 6*i);
    memset(f+208, 7, 36);
    assert(nx_blank_button_glyphs(f, sizeof f) == 1);
    for (int i = 0; i < 12; i++) assert(f[220+i] == 7 && f[232+i] == 0);
    put(s+36, 0xfffe);
    assert(nx_blank_button_glyphs(f, sizeof f) == 0);
    put(m+10, 63);
    assert(nx_blank_button_glyphs(f, sizeof f) == 0);
    return 0;
}
""")
            exe = Path(tmp) / "glyph.exe"
            args = (["cc", path, "-o", exe] if shutil.which("cc") else
                    ["cl", "/nologo", "/std:c11", path, "/Fe:" + str(exe)])
            subprocess.run(args, cwd=tmp, check=True)
            subprocess.run([exe], cwd=tmp, check=True)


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
