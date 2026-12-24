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


class GlyphAtlas(unittest.TestCase):
    @unittest.skipUnless(shutil.which("cc") or shutil.which("cl"), "requires a C compiler")
    def test_unflushed_write_between_submits(self):
        src = (ROOT / "runtime/src/gfx_textures.m").read_text(encoding="utf8")
        meta = src[src.rindex("typedef struct {", 0, src.index("} TexMeta;")):src.index("static uint64_t g_reuploads")]
        hashes = src[src.index("static uint64_t content_hash(uintptr_t lo, uintptr_t hi) {"):src.index("// Upload what the pool holds")]
        check = src[src.index("static int storage_changed(TexMeta *m) {"):src.index("// Diagnostics: cache state")]
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "atlas.c"
            path.write_text(r"""
#include <stdint.h>
#include <assert.h>
#include <stddef.h>
#ifdef _MSC_VER
#define __atomic_load_n(p, order) (*(p))
#define __atomic_fetch_add(p, n, order) (*(p) += (n))
#endif
#define nx_log(...) ((void)0)
#define nonzero(p, n) 0
#define wp_edge_hash(m) 0
static struct { int dirty; unsigned version; } g_wp[1];
volatile int g_gfx_frame = 7;
""" + meta + hashes + check + r"""
int main(void) {
    static uint64_t pool[4096][513];
    TexMeta m = {0};
    m.lo = (uintptr_t)pool;
    m.glyph_stride = sizeof(pool[0]);
    m.state = TEX_UPLOADED;
    m.sync_hash = 1;
    m.frame_hashed = g_gfx_frame;
    m.hash = glyph_hash(m.lo, m.glyph_stride);
    pool[2][512] = 1; // padding only
    gfx_texture_begin_submit();
    assert(!storage_changed(&m));
    pool[4095][511] = 1;
    gfx_texture_begin_submit();
    assert(storage_changed(&m));
    m.hash = glyph_hash(m.lo, m.glyph_stride);
    gfx_texture_begin_submit();
    assert(!storage_changed(&m));
    pool[4095][511] = 0;
    gfx_texture_begin_submit();
    assert(storage_changed(&m));
    m.state = TEX_GPU;
    gfx_texture_begin_submit();
    assert(!storage_changed(&m));
    return 0;
}
""", encoding="utf8")
            exe = Path(tmp) / "atlas.exe"
            args = (["cc", path, "-o", exe] if shutil.which("cc") else
                    ["cl", "/nologo", "/std:c11", "/utf-8", path, "/Fe:" + str(exe)])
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
            nested = Path("Ugc/Island 1/item.bin")
            (source / nested).parent.mkdir(parents=True)
            (source / nested).write_bytes(b"nested")
            (source / ".DS_Store").write_bytes(b"ignored")
            subprocess.run([tool, source, slot], check=True)
            current = slot / "save/Mii.sav"
            self.assertEqual(current.read_bytes(), b"original")
            self.assertEqual((slot / "save" / nested).read_bytes(), b"nested")
            self.assertFalse((slot / "save/.DS_Store").exists())
            link = source / "external"
            link.symlink_to(current)
            self.assertNotEqual(subprocess.run([tool, source, slot]).returncode, 0)
            self.assertEqual(current.read_bytes(), b"original")
            link.unlink()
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
