# Repository guidance

## Build and verification

- Use **Zig 0.16.0**; older Zig APIs are not interchangeable. The GUI targets Linux and requires system GLFW and libmpv development libraries discoverable through `pkg-config`, plus an OpenGL 3.3 display to run.
- `zig build` installs `zig-out/bin/ulog_syncer`; `zig build -Doptimize=ReleaseSafe` checks the release-safe build. Run with `zig build run -- [options] [video-folder-or-log-path]`.
- `zig build test` runs six test roots: `src/args.zig`, `src/playback.zig`, `src/telemetry_tests.zig`, `src/shortcuts.zig`, `src/folder.zig`, and `src/sync_name.zig`; the telemetry root also imports `src/ulog_tests.zig` and horizon geometry tests. The shortcuts root links glfw3, mpv and libc, so the full step needs the GUI dev libraries through pkg-config (the nix devshell provides them; `build.zig` sets `link_libc` for that root only). The other five roots are pure and run with plain `zig test` using synthetic fixtures: no display or files from `data/` are needed.
- Focused test: `zig test src/telemetry_tests.zig --test-filter 'failed replacement'` (replace the filter as needed). Use the telemetry test root rather than a nested module to keep imports within the module root; args/playback can be tested directly.
- Formatting check: `zig fmt --check build.zig src` (recursive, including nested telemetry modules).
- Native ULog: `zig build check-ulog -- --list <log.ulg>` inspects the catalog; `zig build check-ulog -- --validate <log.ulg>` extracts default streams and verifies lookup. Override with `--sticks-instance 1` or `--attitude-instance none` (all seven kind names work; `ground_speed` and `flight_mode` retain underscores). These instance flags belong to the checker, not the GUI CLI.
- GUI smoke test: `zig build run -- --smoke-test [video-path]`. Requires a display with an OpenGL 3.3 context (a virtual Xvfb display qualifies; see "Headless GUI verification"); exits after at least 60 UI frames, also requiring 10 video render calls when given media, with a 15-second timeout. It does not validate pixels or interactions; use the README manual checklist for those.

## Headless GUI verification (Xvfb, nix shell)

- When the host lacks GLFW/libmpv development packages, use the flake devshell: `nix develop` provides Zig 0.16.0 with glfw3/mpv visible to pkg-config. `zig build`, `-Doptimize=ReleaseSafe`, and all six test roots pass there.
- A virtual display is enough for the GUI: Xvfb's GLX with Mesa llvmpipe exposes an OpenGL 4.5 core context, above the app's 3.3 requirement. Start `Xvfb :97 -screen 0 1280x720x24 -nolisten tcp`, then run with `DISPLAY=:97`.
- Executables built inside the devshell run on nix glibc (2.44), whose loader never consults the host `/etc/ld.so.cache`. nix libglvnd then finds no GLX vendor: it searches `/run/opengl-driver/lib` (a NixOS path that does not exist on other distros) and the nix store contains no `libGLX_mesa.so.0`. Symptom: GLFW fails window creation with `GLX: No GLXFBConfigs returned` even though the X server offers valid FBConfigs.
- Fix: build Mesa from the same nixpkgs revision pinned in `flake.lock` and put it first on the loader path inside the devshell:
  `nix build github:NixOS/nixpkgs/a7868a727837f3c09cee2ce0ca671c76b1589fed#mesa --out-link /tmp/nixmesa`, then `export LD_LIBRARY_PATH=/tmp/nixmesa/lib:$LD_LIBRARY_PATH` before running the executable. Reuse the pinned revision: a Mesa built against the devshell's glibc is required.
- Never add host library directories (for example `/usr/lib/x86_64-linux-gnu`) to `LD_LIBRARY_PATH` for devshell-built binaries: they require GLIBC 2.43/2.44 symbols, and the older host glibc aborts startup with version errors.
- This route forces llvmpipe software rendering: acceptable for the smoke test and screenshots, not for performance work. On NixOS or a desktop with working drivers, the README's nixGL route applies instead.
- Screenshot capture when ImageMagick is unavailable: `DISPLAY=:97 xwd -root -silent > shot.xwd`, then convert with any stdlib tool. The XWD format here is a 100-byte big-endian header, 12-byte color entries with empty names, then 32bpp ZPixmap rows; a small pure-Python (zlib-only) converter suffices. Verify the image shows the app, not a blank screen.

## Build quirks

- `build.zig` deliberately compiles the pinned cimgui dependency's GLFW backend against **system GLFW**. Do not enable the dependency's source-GLFW backend to fix the harmless `Unspecified platform backend` warning.
- Keep the GUI executable's LLVM/LLD flags: they work around unsupported `.sframe` relocations in newer Linux CRT objects.
- ImGui C bindings/backends come from the pinned dependency in `build.zig.zon`; no local binding regeneration is required.

## Execution and extension boundaries

- `src/main.zig` owns the GL context and lifecycle. mpv event polling and video rendering run on the main GL thread; playback position comes from mpv notifications, not a separate application timer.
- `--ulog <path>` inspects and imports compatible, populated **instance 0** streams before the first UI frame; it never substitutes another instance. It fails startup if no selected stream is usable. GUI inspection alone changes pending discovery, not active telemetry. A positional `.ulg` file is a startup log under the same strict rule and is never handed to mpv; an explicit `--ulog` takes precedence over it.
- Videos open paused. `--start <seconds>` seeks once after mpv reports loaded/seekable media; it does not change the telemetry offset or prove synchronization. `outside_range` at video position zero can mean a loaded stream starts after the common origin, not that startup import failed. Loaded counts are visible above the collapsible ULog catalog.
- Sync file names: `<video stem>__<ulog stem>__off<+|->S.mmms<ext>` (`src/sync_name.zig`, pure). Ctrl+S / the Telemetry tab button renames the loaded video explicitly via a non-replacing rename; mpv keeps the open file, and `Ui.video_path`, the path field and the folder snapshot follow the new name. Every video load goes through `Ui.openVideo`, which imports `<ulog stem>.ulg` (beside the video, then the folder's logs) under the strict instance-0 rules unless that stem is already active, then sets the encoded offset. While the `--ulog` log is active it is never replaced; the offset applies only if its stem matches. Failures keep telemetry/offset and only set a message.
- Without a loaded video, browsing is telemetry-only: the UI review cursor (scrubber, seek keys, graph click/drag) is the position source, spanning the loaded telemetry range; the offset applies on top of it. Loading a video returns the position source to mpv; telemetry source changes reset the review cursor to zero.
- For a local visual check when the ignored files exist: `zig build run -- --ulog data/log_14_2026-4-27-15-30-16.ulg --start 30 data/PXL_20260427_132735069.mp4`. At 30 seconds all seven indicators have data; do not assume these private `data/` fixtures exist in other checkouts or that offset zero is verified synchronization.
- `src/ulog.zig` / `src/ulog/` own framing, catalogs, schema layouts and decoding; PX4 profiles belong in `src/telemetry/importers/px4_ulog.zig`. Scan callbacks only borrow payloads during the callback; catalog metadata is arena-owned. Inspection/extraction are synchronous separate passes: use closed, stable logs (inode/size/mtime checked), not files still being recorded.
- Keep PX4 details in `src/telemetry/importers/`, coordinated by `log_source.zig`. `session.zig` depends only on normalized `types.zig` and `lookup.zig`; new formats should return owned `types.Stream(T)` values, not add parser dependencies to playback/overlay code.
- Stream samples and path must use the session allocator. `Session.replace` and `replaceSources` take ownership **only on success**; on failure the caller frees rejected candidates, and existing sources/offset remain intact. Whole-log replacement validates all candidates before commit and clears absent streams. Successful replacement or unload recomputes the common origin and resets offset to zero.
- `log_source.zig` keeps pending catalog/selection separate from active provenance. Failed inspection/import preserves old state; unload clears single-log provenance without discarding pending discovery.
- Preserve original integer microsecond timestamps, nonempty sorted samples (duplicates allowed), axes -1..1, throttle 0..1, and indicated airspeed in m/s. Retain invalid samples with `valid = false` rather than dropping them.
- Telemetry target is `video position + offset` relative to the earliest loaded sample; with no loaded video it is the review cursor plus offset. Positive offset means later telemetry. Lookup holds the latest sample (last duplicate wins), never interpolates, and independently rejects out-of-range, invalid, or stale data (default age limit 500 ms).
- Native ULog supports seven kinds. Do not infer legacy stick `x/y/z/r` names or raw `input_rc` calibration. Attitude is w/x/y/z quaternion; altitude is AMSL, ground speed is horizontal, battery remaining is normalized 0..1. PX4 field/type contracts and limits are detailed in `README.md`; `spec.md` and `ULOG_IMPLEMENTATION_PLAN.md` are not executable import contracts.

## Commits

- Never add co-author or generated-by trailers (for example `Co-Authored-By` or `Generated by`) to commit messages. Commit messages are authored solely under the user's identity.
