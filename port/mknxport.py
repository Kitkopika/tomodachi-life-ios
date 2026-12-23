"""nxport.json for the port pack (ios/Makefile `make pack`): nxport.in.json + the port version + per module what
modules.json (mkpack.py) and layout.json say. Format: see nx-packager's docs/PORT_PACKS.md.

usage: mknxport.py <port dir> <port version> <out nxport.json>"""
import json
import os
import sys
from pathlib import Path
import re

port, version, out = sys.argv[1:]
m = json.load(open(os.path.join(port, "nxport.in.json")))
layout = {e["name"]: e for e in json.load(open(os.path.join(port, "layout.json")))}
# Do not label a runtime containing build-specific offsets as compatible with another game.
profile = (Path(__file__).resolve().parents[1] / "runtime/src/game_profile.h").read_text()
defines = dict(re.findall(r'^#define (NX_\w+) (".*?"|\d+)$', profile, re.M))
modules = json.loads((Path(port) / "modules.json").read_text())
main = next(entry for entry in modules if entry["name"] == "main")
for key, value in (("NX_TITLE_ID", m["game"]["title_id"]),
                   ("NX_GAME_VERSION", m["game"]["display_version"]),
                   ("NX_TITLE_VERSION", m["game"]["version"]),
                   ("NX_MAIN_INPUT", main["input_sha256"])):
    if json.loads(defines[key]) != value:
        sys.exit(f"Unsupported game profile: {key} differs from the compiled runtime")
m["port_version"] = version
m["app"]["ipa_name"] = f"{m['port_name']}-{version}.ipa"
m["modules"] = []
for e in modules:
    lay = layout[e["name"]]
    e.update(image_size=lay["image_size"], text_size=lay["text_size"],
             hooks=[{"offset": h["offset"], "size": 16} for h in lay["hooks"]])
    m["modules"].append(e)
json.dump(m, open(out, "w"), indent=1)
