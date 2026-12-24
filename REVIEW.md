# Runtime implementation review

This working tree is based on [0f9a7b0](https://github.com/herrtenma/tomodachi-life-ios/tree/0f9a7b064d277ae4608a6bafee928ab299fe445a). It is a sparse checkout. The port patch payload, modules and launcher music are absent. No IPA or release pack was built.

## Changes

| Area | Implementation | Remaining verification |
|---|---|---|
| Input | [Controls](runtime/src/ios/controls.m) adds both sticks, clicks, 16-button remapping, sensitivity, inversion, dead zones, live readings and gamepad selection. [HID](runtime/src/services/hid.c) samples both sticks together. | Test pairing, rapid taps and interruptions on actual hardware. |
| Touch | Movable overlay with two sticks, 16 buttons and Auto, Off and Always modes. The in-game ellipsis opens controls and an FPS toggle. | Check small phones, iPad, rotation and simultaneous touch gestures. |
| Tuning | [Performance & Mods](runtime/src/ios/performance.m) uses existing runtime switches for scheduling, texture budget, audio latency and a 30 or experimental 60 FPS target. The suggested preset uses memory, thermal state and Low Power Mode. | Measure frame pacing, simulation speed, audio sync and temperature under load. |
| Mods | Version-checked settings profiles with import, activation and deletion. See [format and example](README.md#controls-and-performance). | Test the Files picker and persistence on iOS. Arbitrary code and asset replacement are outside this importer. |
| Saves | [Importer](runtime/src/save_import.m) checks CRC32 and dates, stages regular files, requires nonempty Mii.sav, Player.sav and Map.sav, and uses an atomic directory swap. The old save stays in a UUID-named backup. iOS copies off the main thread. | Run the Mac fixture. Test disk-full and interruption before and after swapping on a disposable slot. No save format conversion is attempted. |
| Filesystem | [File service](runtime/src/services/fs.c) reports read, directory, size and flush failures. File flush invokes fsync. | Test real save workloads and read failures. |
| Audio | [Output](runtime/src/audio_out.c) bounds latency, chunks large writes and switches to clock pacing after 500 ms without progress. It attempts a restart if the audio unit is stopped. | Test interruptions and audio route changes. Audio can be discarded until output resumes. |
| Text | [Fonts](runtime/src/services/pl.c) preserve printable ASCII outlines shared by controller icons in the selected format 4 map. [Textures](runtime/src/gfx_textures.m) verify the 4096×4096 atlas against staged pixels on first use each submission. Glyph draws snapshot vertex and index ranges up to 64 KiB each. | Repeat the affected dialogue and check frame time. In `nxrt.log`, `font-check` reports cached face coverage and `refreshing changed glyph atlas` indicates a change without a tracked fault. For a diagnostic run set `NXRT_GLYPH_READBACK=1` in `env.txt` beside the log and relaunch. Remove it afterward to avoid extra GPU transfers. A `glyph-check` match verifies upload only. Guest rasterization and draw coordinates still need separate verification. |
| Build | SDK discovery, shader dependency checks, versioned shader and UI caches, and a modification time in the asset stamp. Handled watchpoints no longer write a fatal crash marker. | Build with Apple SDKs. Check a warm cache and replacement of a same-size ROM. |

## Version boundary

Only 1.0.0 has a matching [runtime profile](runtime/src/game_profile.h). The pack builder checks the title, version and main module identity against the manifest. This checks build metadata and does not detect installed updates. An additional version needs a matching module layout, verified offsets, a compatible port payload, packager support and save compatibility tests. Version switching, update installation and migration are pending.

## Tests

Run from the repository root on macOS with command line tools installed.

```sh
cc -std=c11 -Wall -Wextra -Werror runtime/tests/pad_test.c -lm -o /tmp/nx-pad && /tmp/nx-pad
cc -std=c11 -Wall -Wextra -Werror runtime/tests/audio_test.c -o /tmp/nx-audio && /tmp/nx-audio
python3 runtime/tests/test_runtime.py
```

Windows verification passed the portable C tests under MSVC with warnings as errors and the Python profile test. The Mac-only save test was skipped. Parsing the Objective-C sources checks syntax only. No Apple frameworks or physical gamepads were exercised.

## Controller acceptance checks

Test an Xbox pad, DualSense, Switch Pro Controller and a mobile controller where available. These are test targets.

1. Connect before launch and reconnect mid-session. Check prompts and confirm the overlay returns on disconnect.
2. Unplug while moving and holding a button. Verify movement and pending taps stop.
3. In Always mode, release an overlay button while holding the same physical button. Confirm it stays held.
4. Move with the left stick and rotate with two fingers. Confirm each input controls only its own stick.
5. Swap confirm and cancel, relaunch and check the live tester. Check the preset reset.
6. Background the app, disconnect, then foreground it. Verify no stale input and that the quick menu still opens.
