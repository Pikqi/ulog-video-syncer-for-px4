# Ulog Syncer

A resizable GLFW/OpenGL window with libmpv video playback, Dear ImGui controls,
and synchronized telemetry imported directly from ULog,
written in Zig.

## Requirements

- **Zig 0.17.1**
- Linux with a working graphical session and OpenGL 3.3-capable graphics driver
- GLFW development headers/library (3.3 or newer) and `pkg-config`
- libmpv development headers/library with the OpenGL render API
- Git and network access for the initial Zig dependency fetch
- For `--export` only: `ffmpeg` with the `libx264` encoder on `PATH`

For example, on Debian/Ubuntu:

```sh
sudo apt install libglfw3-dev libgl1-mesa-dev libmpv-dev pkg-config git
```

On Arch Linux:

```sh
sudo pacman -S glfw mesa mpv pkgconf git
```

Dear ImGui, its generated C bindings, and its OpenGL backend come from
`tiawl/cimgui.zig`, pinned to commit `0fd23eb` of its `stable` branch (Dear ImGui
1.93.0, the last one declaring `minimum_zig_version` 0.17.0). The matching GLFW
backend is compiled into this executable against **system GLFW**; GLFW is not
built from source. ImGui uses its own OpenGL loader, while the application's
three GL functions are loaded through `glfwGetProcAddress`. Zig code sees the
GLFW, mpv and ImGui headers (`src/c.h`) through a `c` module generated at build
time by the official `translate-c` package (pinned to its `zig-0.17.x` branch),
since Zig 0.17 removed `@cImport`. No binding regeneration or dependency
updates are needed to build.

The dependency prints `Unspecified platform backend` during builds because its
built-in source-GLFW option is intentionally unused. This is harmless: the build
adds the matching GLFW backend itself.

The executable uses Zig's LLVM backend and LLD to support newer Linux CRT
`.sframe` relocations. Other operating systems and cross-compilation are not
validated in this milestone.

### Nix development shell

On Linux (x86_64 or aarch64), the flake provides **Zig 0.17.1**, `pkg-config`,
Git, GLFW, libmpv, OpenGL libraries, GDB, LLDB, and `ffmpeg-headless` (ffmpeg
and ffprobe with libx264, needed only by `--export`). `flake.lock` pins the package
set; no system development packages are needed.

```sh
nix develop
zig build
zig build test
zig build run -- "/path/to/video.mp4"
```

If flakes are not enabled in your Nix configuration, enter with
`nix --extra-experimental-features 'nix-command flakes' develop` instead.
For a single command without an interactive shell:

```sh
nix develop --command zig build -Doptimize=ReleaseSafe
```

The shell makes runtime libraries available to the executable and debuggers.
Running the GUI still needs an existing graphical session with OpenGL 3.3;
the shell does not create a display server or install a host graphics driver.
On **non-NixOS Linux**, if GLFW cannot create an OpenGL context or Mesa reports
driver-loading errors, use [nixGL](https://github.com/nix-community/nixGL) inside
the shell to bridge the Nix libraries to the host graphics driver:

```sh
nix run --impure github:nix-community/nixGL -- ./zig-out/bin/ulog_syncer "/path/to/video.mp4"
```

nixGL's automatic driver selection requires `--impure` (especially for NVIDIA).
On NixOS, normally run the executable directly in the shell.

For debugging, build in the default **Debug** mode, then launch either debugger
from the shell so it inherits the library paths:

```sh
zig build -Doptimize=Debug
gdb --args ./zig-out/bin/ulog_syncer --ulog flight.ulg video.mp4
# Alternatively:
lldb -- ./zig-out/bin/ulog_syncer --ulog flight.ulg video.mp4
```

At the debugger prompt, use `run`, `bt` for a backtrace, and
`break src/main.zig:LINE` (GDB) or `breakpoint set --file main.zig --line LINE`
(LLDB) for a source breakpoint. If nixGL is needed, wrap the debugger instead of
the executable, for example `nix run --impure github:nix-community/nixGL -- gdb
--args ./zig-out/bin/ulog_syncer video.mp4`.

## Build and run

```sh
zig build
zig build run
zig build run -- "/path/to/video.mp4"
zig build run -- "/path/to/flight-folder"
zig build run -- flight.ulg
zig build run -- --ulog flight.ulg
zig build run -- --ulog flight.ulg --start 30 video.mp4
zig build run -- --export out.mp4 --from 30 --to 35 video__log__off+18.000s.mp4
```

The installed executable is `zig-out/bin/ulog_syncer`. Usage:

```
ulog_syncer [--smoke-test] [--start seconds] [--ulog path] [--] [video-folder-or-log-path]
ulog_syncer --export out.mp4 [--offset seconds] [--from seconds] [--to seconds] [--ulog path] [--] video
```

The positional argument can also be a **folder**. Folder mode scans only its
immediate files (not subfolders), sorts filenames lexicographically, and opens
the first video paused while importing the first `.ulg` log. Separate **Videos**
left/right arrow buttons in the **Playback** tab's Video section and **ULogs**
buttons in its Telemetry section select previous/next files, wrapping at either end. Each row
shows the selected filename and its position in the list; the folder path stays
visible above the tabs.
Video and log selection are independent: changing video does not change the log
or telemetry offset; a successful log import replaces telemetry and resets the
offset. Keyboard Left/Right still seek within the current video.

Video extensions (case-insensitive): `.mp4`, `.mov`, `.mkv`, `.avi`, `.webm`,
`.m4v`, `.mpg`, `.mpeg`, `.mts`, `.m2ts`, `.ts`, `.ogv`, `.3gp`.
Log extension matching is also case-insensitive. Lists are a startup snapshot;
restart to discover newly added files. Empty or video-only/log-only folders are
allowed; unavailable navigation buttons are disabled. A bad folder log displays
an error without discarding existing telemetry, so you can select another log.
An explicit `--ulog` overrides the initial folder log and still fails startup if
that explicit import fails. `--start` applies only to the initially opened video
and requires the folder to contain a recognized video.

The positional argument can also be a single `.ulg` file (case-insensitive
extension). It is imported like an explicit `--ulog` — startup also fails when
that import fails — and is never handed to the video player; an explicit
`--ulog` takes precedence over it.

### Saving and loading the offset in the video file name

Once the offset is found, **Save offset to file name** (in the
**Playback** tab, below the offset controls) or Ctrl+S renames the loaded
video so its name records the active ULog and the offset:

```
<original video stem>__<ulog stem>__off<+|-><seconds, 3 decimals>s<ext>
PXL_20260427_132735069__log_14_2026-4-27-15-30-16__off+12.345s.mp4
```

The rename happens only on that explicit action and never overwrites an
existing file. A name that already carries such a suffix has it replaced, not
appended to. The offset is stored rounded to milliseconds. The playing file
stays open in mpv; the path field and the folder's **Videos** list follow the
new name, so stepping through videos keeps working. A ULog whose name is
empty, contains `__`, or starts or ends with `_` cannot be encoded; the button
is disabled with the reason shown beneath it, and the result of each rename is
shown under the button.

Every video load (startup path, folder arrows, **Open**) parses the name. With
a well-formed suffix, `<ulog stem>.ulg` is looked up next to the video, then
among the scanned folder's logs, and imported under the usual strict
instance-0 rules (skipped when a log with that stem is already active); the
encoded offset is then applied. While the log given by `--ulog` is active it
always wins: the filename's offset applies only when its ULog stem matches. A
missing or failing ULog keeps the current telemetry and offset; the reason is
shown in the **Playback** tab and logged at startup. Names without a valid
suffix load exactly as before.

### Exporting a video with the telemetry HUD

`--export` renders the video with a telemetry HUD burned in and writes an MP4,
without opening the GUI:

```sh
nix develop -c zig build run -- --export /tmp/flight.mp4 --from 30 --to 35 \
  "PXL_20260427_132735069__log_14_2026-4-27-15-30-16__off+18.000s.mp4"
```

- **Offset.** It comes from the video name saved with Ctrl+S (the name's ULog
  is imported as usual), or from `--offset S`, which overrides the name. If
  neither applies (a plain name, or `--ulog` names another log than the
  suffix), the export refuses to start: offset zero is not proof of
  synchronization. Pass `--offset 0` to export unsynchronized on purpose.
  Telemetry is required: without a loaded ULog the export fails.
- **Range.** `--from`/`--to` are video times in seconds; frames with
  `from <= pts < to` are exported (hr-seek accepts a frame up to 5 ms before
  `from`). Defaults are the start and the end of the video; `--to` past the end
  is clamped, `--from` at or past the end is an error.
- **Input.** A single video file. A folder or a `.ulg` positional argument is
  rejected.
- **Output.** H.264 (libx264, CRF 18, preset medium), yuv420p, BT.709 tv
  range, tagged as such; the source audio is copied, aligned with the first
  exported frame. The output frame rate is the source's average frame rate
  and every source frame in the range is written once (1:1), so a 5 s range
  of a 29.796 fps video gives 149 frames. The size is the video's display
  size (rotation applied), rounded down to even numbers. `+faststart` puts the
  index at the front.
- **Never overwrites.** An existing output file, a missing output directory,
  a missing `ffmpeg` or an `ffmpeg` without libx264 fail before anything is
  rendered. The container must accept the copied audio without transcoding
  (MP4 with AAC, as phones record, works).
- **Progress** is logged every 2 s with an ETA. **Ctrl-C** (or SIGTERM) stops
  cleanly: the frames written so far are finalized into a shorter, playable
  file that is kept and named in the log; a second Ctrl-C exits at once. If
  ffmpeg fails, the incomplete output is deleted.
- **Exit codes:** 0 success, 1 error, 130 interrupted.
- **Speed.** Frames are stepped one by one through mpv and read back from an
  offscreen framebuffer; a GL context is still needed (a hidden window, or a
  virtual X display). With Mesa's llvmpipe software renderer 1080p exports at
  roughly 8–12 frames per second.

The HUD shows the flight mode and arming state (top left), log time
`T+mm:ss.s` (top center), battery percentage, bar, voltage and current (top
right), a GPS minimap below the battery panel, indicated airspeed and ground
speed in m/s (left), height above home with the AMSL altitude below it (right),
an artificial horizon with heading (bottom center) and both sticks in Mode 2,
side by side (bottom left). It scales with the
output height. A stream missing from the log hides its element; data that is
stale, invalid or outside the log's range shows `—`. The minimap draws the
whole valid flight path, north up, with the same local projection as the GUI's
"Flight path (local view)" (no coordinates, no map tiles); the part already
flown is orange, the rest faint white, and a yellow dot marks the current
position. Invalid samples break the line; the panel is hidden without a
position stream or valid samples, and the dot is left out while the current
sample is unavailable. Vibration (diagnostics) is not shown. Text uses DejaVu Sans Bold, embedded in the
executable; see [Third-party licenses](#third-party-licenses).

### Exporting from the GUI

The **Export** tab lists the video, ULog, offset and output file name that
will be used (full paths on hover) above an **Export video with HUD** button,
so the command line is not needed. It runs the same
export as `--export` (whole video, same HUD and output format) in a separate
process of the same executable, so the GUI stays responsive while it runs.

- **Available** with a loaded video and an active single ULog; otherwise the
  button is disabled and the reason is shown beside it.
  Only one export runs at a time.
- **What is exported:** the loaded video, the active ULog and the offset
  currently shown in the GUI, whether or not it was saved in the file name
  (the GUI passes `--ulog` and `--offset` explicitly). The ULog is re-imported
  by the export with the same default instance-0 selection the GUI uses.
- **Output name:** `<ULog stem>.mp4` in the video's folder. If that exists,
  the first free `<ULog stem>-2.mp4`, `-3.mp4`, ... (up to `-999`) is used;
  the loaded video's own name is always skipped. Nothing is ever
  overwritten. The name that will be used is shown under the button and is
  picked again right before the export starts.
- **While it runs:** a progress bar with frames, percentage, speed and ETA,
  and a **Cancel export** button. Cancel stops it like Ctrl-C on the command
  line: the frames written so far are kept as a shorter, playable file.
  Quitting the GUI during an export does the same (it waits up to 5 s for the
  partial file to be finalized, then kills the export).
- **Outcome:** shown under the button until the next export or **Dismiss**:
  "Exported N frames to <path>", "Cancelled, partial output kept: <path>", or
  an error in red with the export's own `error:` lines (for example ffmpeg
  missing from `PATH`) and the exit code. **Export log** expands the last 20
  lines the export printed, including ffmpeg's messages. A one-line status
  below the tabs (above **Quit**) shows a running, finished or failed export
  from every tab.
- The export process inherits the GUI's environment: `ffmpeg` with libx264
  must be on the GUI's `PATH`, and it needs the same display/GL access.

### Browsing without a video

A video is optional. Opened without one — `--ulog`, a positional `.ulg`, or a
(log-only) folder — the application is a telemetry browser: once telemetry is
imported, the video transport controls in the **Playback** tab are hidden and a
telemetry **Position** scrubber appears in place of video seeking.
It spans the combined loaded telemetry range, the **Instruments** window, flight-path marker
and graph cursor follow it live, and Left/Right (5 s), Shift+Left/Right (30 s),
Home, the −5 s/+5 s buttons, and click/drag on any graph move it. The offset
still applies on top of this position exactly as it does for video. Loading a
video returns the position source to the video; telemetry source changes reset
the review position to zero (mirroring the offset reset).

`--start <seconds>` opens the video paused at that review position (finite,
nonnegative seconds; requires a video). It does not change the telemetry offset
or establish synchronization. ULog telemetry is inspected and imported before
the first UI frame; the **Playback** tab shows the active log's name, and
hovering it shows its full path and per-stream sample counts.

### Keyboard shortcuts and UI scale

Space toggles playback; Left/Right seek 5 s; Shift+Left/Right seek 30 s; Home
seeks to the start; G toggles the graphs panel; F toggles it fullscreen (the
panel, normally pinned to the bottom 45% of the window, fills the whole window
until F is pressed again); Ctrl+S saves the ULog and offset into the video
file name. Without a loaded video the seek
keys move the telemetry review position instead. Shortcuts work even while an
ImGui window holds keyboard focus; they are suppressed only while typing in a
text input field. Press `?` (Shift+/) to show or hide the in-app shortcut list,
which is generated from the binding table itself.

`-` and `+`/`=` shrink and grow the **whole UI** in 0.25x steps within
0.5x..3.0x; `0` resets to 1.00x. Fonts, style metrics, floating window sizes
and graph geometry all rescale together, and the row beside **Show graphs** in
the **Display** tab shows the current scale with matching buttons. Playback
speed control moved
from `-`/`=` to `[` and `]` to free the plus/minus keys for scaling; the
**Speed** combo box is unchanged.

### Telemetry graphs

The **Telemetry graphs** panel opens with Altitude Estimate, Roll Angle, Pitch
Angle, Airspeed / Ground Speed, Manual Control Inputs, Vibration Metrics and
Power selected (the default set lives in `src/telemetry/graphs.zig`); graphs whose
fields are not logged are skipped. **Choose graphs** lists every family; its
**Filter graphs** box is a case-insensitive substring match on the graph title.

## Native ULog telemetry

```sh
zig build run -- --ulog flight.ulg video.mp4
zig build check-ulog -- --list flight.ulg
zig build check-ulog -- --validate flight.ulg
# Explicit selection; "none" disables a stream:
zig build check-ulog -- --validate flight.ulg --sticks-instance 1 --airspeed-instance none
```

The application reads ULog files directly. Startup imports compatible **instance 0** only, never substitutes
another instance, and fails if no supported stream is usable. A missing
optional/default topic is nonfatal when another stream is usable.

In the Telemetry section of the GUI's **Playback** tab, enter a **ULog path**
and choose **Open** (or step through a folder's logs with the **ULogs** arrows).
The GUI imports the same default instance-0 streams as startup; to list a
log's topics or try other instances use `zig build check-ulog` (above).
A failed import retains all active streams and offset. A successful import
replaces the entire stream set atomically, clears streams the new log lacks,
and resets the offset once. The earliest selected sample is the origin; the
ULog header timestamp is metadata only.

All profiles require scalar `uint64_t timestamp`:

| Indicator | PX4 topic | Required fields / interpretation |
| --- | --- | --- |
| Sticks | `manual_control_setpoint` | `float roll`, `float pitch`, `float yaw`, `float throttle`, `bool valid`; axes -1..1, throttle normalized from -1..1 to 0..1 |
| Airspeed | `airspeed_validated` | `float indicated_airspeed_m_s`, `bool airspeed_sensor_measurement_valid`; indicated airspeed in m/s |
| Attitude | `vehicle_attitude` | `float[4] q` in w/x/y/z order; roll, pitch, yaw displayed in degrees |
| Altitude | `vehicle_global_position` | `float alt`; metres above mean sea level. Relative height = `alt` minus the latest valid `home_position.alt` (`float alt`, `bool valid_alt`; PX4 sets home at arming and refreshes it at takeoff/landing); without home position, minus the altitude at the latest `vehicle_status` arming. Neither topic is required; without a reference only AMSL is shown |
| Ground speed | `vehicle_local_position` | `float vx`, `float vy`, `bool v_xy_valid`; horizontal speed `sqrt(vx² + vy²)` in m/s |
| Battery | `battery_status` | `float voltage_v`, `float current_a`, `float remaining`, `bool connected`; V, A, and charge percentage |
| Flight mode | `vehicle_status` | `uint8_t nav_state`, `uint8_t arming_state`; PX4 mode name and armed state, with raw numeric codes |

Non-finite values, invalid velocity, disconnected batteries, negative/unknown
battery measurements or charge outside 0..1 produce invalid samples, not dropped
records. Quaternions must be finite and unit-length within a 0.01 squared-norm
tolerance; small norm errors are normalized, zero/malformed quaternions are invalid.
Negative AMSL altitude is valid. Unknown/custom mode codes remain visible numerically.
All indicators use the same offset and independent 500 ms freshness/range checks;
low-rate status or battery topics can therefore show stale data between updates.
Select battery/topic instances explicitly when instance 0 is not the desired source.
Attitude also has a graphical artificial horizon: blue sky, brown ground, a fixed
yellow aircraft reference, a 10-degree pitch ladder, and bank ticks at 0, ±10,
±20, ±30, ±45, and ±60 degrees. Nose-up pitch moves the horizon down; right bank
rotates it counterclockwise. Yaw remains a numeric readout, not horizon rotation.
Unavailable/invalid/stale attitude shows a crossed-out instrument, never a fake
level horizon. This is a log-review visualization, not a flight-certified instrument.
For a manual graphical check, confirm level flight puts the horizon through the
aircraft reference, positive pitch adds sky below the reference, right roll tilts
the horizon up on the right, and seeking to missing/stale data crosses it out.
`check-ulog --validate` checks all selected streams and accepts
`--attitude-instance`, `--altitude-instance`, `--ground_speed-instance`,
`--battery-instance`, and `--flight_mode-instance` (number or `none`) in addition
to the existing instance flags.

Reordering,
extra fields, primitive/fixed-array/nested types, forward references, and internal
padding are supported. Nested layouts retain padding; only final top-level
padding may be omitted. Renamed older PX4 stick fields (`x/y/z/r`) and raw RC
channels are deliberately not inferred. Invalid/non-finite measurements remain
on the timeline. Duplicate timestamps are retained; decreasing selected timestamps
fail. Stick and airspeed normalization follows the native ULog field contracts.

The reader validates framing, required metadata lengths, schema conflicts, active
subscriptions/removals and orphan data IDs. Unknown compatible record types and
versions warn. Unknown incompatibility flags fail; `DATA_APPENDED` fails explicitly.
An incomplete final record is discarded with a warning; partial file headers fail.
There is no middle-corruption recovery. Unresolvable unrelated layouts stay visible
with status, while malformed grammar or known-layout payload corruption fails.
Missing flag records are accepted as all-zero flags with a warning: this matches
pyulog's default behavior and was checked on its public version-0 `test/sample.ulg`.

Inspection and extraction are sequential buffered passes, each with one reusable
65,535-byte payload buffer. Extraction rebuilds schemas and subscriptions rather
than trusting cached IDs. Inode, size and modification time are checked against
inspection and before/after scanning. These checks are not cryptographic: use
**closed, stable logs**, not files currently being recorded. Scanning is synchronous
and blocks the UI; background loading, progress and cancellation are not implemented.

Configurable defaults in `src/ulog/types.zig`: 4 GiB scanned bytes, 4,096 schemas,
8 MiB owned strings, 65,536 fields, nesting depth 32, 16,384 subscription events,
8,192 topic rows, 64 warning categories (repeats aggregated), two million samples
per selected stream, and 256 MiB combined selected sample bytes. Sample-byte limits
count sample content; growing array capacity/allocator overhead can use additional
bounded memory. No per-record index or general decoded value tree is retained.
The 4 GiB ceiling is provisional headroom, not a claim of large-log validation;
available public fixtures span 0.9–4.1 MB. Private logs are not committed.

### Offline reference verification

Public fixtures from `https://github.com/PX4/pyulog/tree/main/test` used for
catalog comparison: `sample.ulg`, `sample_log_small.ulg`, and `sample_px4_events.ulg`.
All populated topic-instance counts matched pyulog; native discovery additionally
retains 28, 2, and 15 zero-record subscriptions respectively. The small fixture
uses the current airspeed profile but older incompatible stick names; the events
fixture has a current-profile stick sample. Larger representative flight-log
performance, private firmware-log comparisons and manual GUI checks remain local
verification tasks. Synthetic tests cover exact timestamps, validity, and normalized values. A ReleaseSafe headless process measured approximately 7 ms
for listing the 4.1 MB legacy fixture, 5 ms for inspection plus extraction/lookup
of the 0.9 MB small fixture, and 8 ms for the 1.6 MB events fixture, with about
13 MiB peak RSS (Linux `wait4`, including process overhead; small warm-cache runs,
not representative large-log benchmarks). Synthetic tests cover reordered fields and exact timestamps
beyond float integer precision, and allocation-failure cleanup.

## Synchronization and verification

Original integer microsecond timestamps are retained. The earliest first sample
among loaded streams is their shared origin. Telemetry is queried at
`video position + offset` — or, with no loaded video, at the review position
plus offset; a positive offset displays later telemetry.
Numeric offset entry and ±0.01 s / ±1 s buttons work while paused.
Changing or unloading a source resets the offset to zero; failed imports leave
previously loaded data and the offset intact.

Lookup holds the latest sample without interpolation; the last duplicate wins.
Outside each stream's range, for invalid/non-finite measurements, or when the
held sample is more than 500 ms old, that value shows `--` in the
**Instruments** window (hover it for the reason); kinds absent from the log are
hidden. Every indicator has independent availability. The compact window shows
both sticks (Mode 2: left yaw/throttle, right roll/pitch) beside the artificial
horizon, the current values in a grid, the GPS flight path, and a collapsed
flight summary; it sizes itself to its content.

```sh
zig build -Doptimize=ReleaseSafe
zig build test
zig build check-ulog -- --validate flight.ulg
zig build run -- --smoke-test
zig build run -- --smoke-test "/path/to/video.mp4"
zig fmt --check build.zig src
```

`--smoke-test` requires a display and real GL context. It renders at least 60 UI
frames and, with media, at least 10 video render calls. It fails on mpv errors or
after 15 seconds; it checks lifecycle, not pixels or interactions.

## Manual smoke-test checklist

- Open a log without compatible telemetry: an error is shown and the previous telemetry stays.
- Open another log that lacks some streams: those indicators are cleared.
- Fail an import (bad schema, changed file, appended data): previous state stays intact.
- Run `zig build run -- --smoke-test --ulog flight.ulg video.mp4` for lifecycle coverage.
- Open a `.ulg` file or a log-only folder without a video: the telemetry scrubber
  appears, seeks keys and graph click/drag move it, and the Instruments window and flight
  path follow; loading a video afterwards returns seeking to the video.

- Open an MP4 via the CLI or **Video path** and **Open**, including a spaced path.
- The main window has **Playback**, **Export** and **Display** tabs: video
  path, transport/review controls, ULog import, offset and file-name sync;
  the export inputs, button and progress; the graphs toggle and UI scale. Switching tabs preserves the selection and each
  tab's state; the folder path stays above the tabs and **Quit** below them.
- The video is correctly oriented and letterboxed rather than stretched.
- The Ulog Syncer panel stays visible and interactive over the video.
- **Play/Pause**, **−5 s/+5 s**, and the position slider work.
- Seeking while paused changes the frame without resuming playback.
- Dragging the slider previews a position; releasing commits an exact seek.
- Space toggles playback; Left/Right seek 5 s; Shift+Left/Right seek 30 s;
  Home seeks to the beginning; `[` and `]` change playback speed; `-` and
  `+`/`=` scale the whole UI and `0` resets it; G toggles the graphs panel
  and F toggles it fullscreen (F again restores the bottom 45% layout).
- With a video and ULog loaded and a nonzero offset, Ctrl+S renames the video
  to `<stem>__<ulog stem>__off<±s.mmm>s<ext>`; pressing it again reports that
  the name is current. Reopening the renamed file (or stepping back to it in
  a folder) imports that ULog and restores the offset.
  Without a loaded video, the seek keys move the telemetry review position
  instead, and the disabled video controls are replaced by the telemetry
  scrubber. Shortcuts respond even while an ImGui window holds keyboard
  focus; typing in a text field is the only thing that suppresses them.
- Press `?`: the shortcut list window appears and hides again, generated from
  the binding table. While a text input field is active, bound keys are typed
  into the field instead of triggering their action.
- Press `+`/`-`: fonts, style metrics, window sizes and graph geometry all
  rescale together in 0.25x steps (0.5x..3.0x); `0` restores 1.00x.
- EOF retains the final frame; **Play** at EOF restarts playback.
- Invalid media shows an error; a valid file can be opened afterward.
- Import a ULog; verify the selected indicators display data where available.
- While paused, offset edits change telemetry without moving the video.
- Seek forward/backward; telemetry follows mpv's reported position.
- Import another log; the common origin is recomputed and offset resets.
- Resize, minimize, and restore preserve rendering during pause and playback.
- **Quit** and the native window close control exit cleanly.

Rendering uses framebuffer dimensions, including on high-DPI displays. While
minimized, drawing is skipped and the event loop waits to avoid busy spinning.
ImGui layout persistence is disabled, so no `imgui.ini` is created.

Newly opened videos start paused. mpv handles decoding and audio playback and
preserves aspect ratio. Its own UI, keyboard bindings, and user configuration
are disabled. There is no native file picker in this milestone. The path field
holds up to 4095 bytes; CLI paths are passed directly to mpv.

Playback position and duration come from mpv property notifications, not a
separate application clock. Commands are asynchronous and event polling is
nonblocking, allowing video rendering and control on the main GL thread.

## Source layout

- `src/main.zig`: window, context, backend lifecycle, and frame loop
- `src/workspace.zig`: non-UI state (session, log source, folder, loaded video), startup and filename-sync rules, with unit tests
- `src/ui.zig`: UI state and widgets
- `src/player.zig`: mpv lifecycle, playback state, commands, and rendering
- `src/args.zig`: CLI options and argument parsing, with unit tests
- `src/playback.zig`: playback helpers and seek bounds, with unit tests
- `src/gl.zig`: minimal OpenGL loader, framebuffer clearing, export FBO and readback
- `src/c.h` / `src/c.zig`: shared C imports
- `src/ulog.zig` / `src/ulog/`: native framing, owned catalog, schema layouts and checked decoding
- `src/ulog_tests.zig`: deterministic binary fixtures and headless parser/extraction tests
- `src/ulog_check.zig`: headless topic listing and selected import/lookup validation
- `src/telemetry/types.zig`: owned streams, sample values, lookup results
- `src/telemetry/importers/px4_ulog.zig`: explicit PX4 profiles and selected stream candidates
- `src/telemetry/log_source.zig`: transactional pending discovery/selection and active provenance
- `src/telemetry/lookup.zig`: checked time conversion and binary-search queries
- `src/telemetry/session.zig`: source ownership, transactional reloads and offset
- `src/telemetry/ui.zig`: ULog import/offset controls and the compact Instruments window
- `src/sync_name.zig`: video file-name encoding/parsing of the ULog and offset, with unit tests
- `src/telemetry_tests.zig`: headless unit-test root
- `src/export/`: `--export`. `run.zig` (checks, frame loop, signals, cleanup),
  `encoder.zig` (ffmpeg argv and process), `range.zig` (range, size, frame
  rate, progress), `hud_layout.zig` (HUD geometry, colors, formatting),
  `hud.zig` (HUD drawing), `fonts/` (DejaVu Sans Bold and its license).
  `main.zig` imports only `export/run.zig`; the UI modules never import
  `src/export/` and `src/export/` never imports UI modules. `range.zig`,
  `hud_layout.zig` and `encoder.zig` are pure.
- `src/export_job.zig`: the GUI's export button backend: output name choice,
  spawning `ulog_syncer --export` as a child process, non-blocking stderr
  parsing (progress, `error:` lines, summary), cancel and shutdown. No ImGui
  and no imports from `src/export/`; drawn by `ui.zig`.
- `src/export_tests.zig`: headless unit-test root for the pure export modules
  and `export_job.zig` (including a check that it parses `range.formatProgress`)

### Adding another data format

The playback session depends only on `types.zig` and `lookup.zig`, never on file formats,
file I/O, or PX4 column names. Importers return owned `types.Stream(T)` values
allocated with the session allocator. The contract is nonempty samples sorted
by original microsecond timestamps (duplicates allowed), normalized stick axes
(-1..1), throttle (0..1), and indicated airspeed (m/s). Invalid measurements remain
on the timeline with `valid = false`. Staleness is a per-stream policy.

New importers belong under `src/telemetry/importers/`. `Session.replace` takes
ownership only after validating a single stream; `Session.replaceSources` validates
the complete candidate set before changing anything and clears absent sources.
On failure the caller owns all candidates and previous playback data is unchanged.
The lookup and overlay require no parser changes.

No runtime plugin/vtable system is needed: the normalized stream contract is the
extension boundary. Session tests construct samples directly, without file fixtures.

## Third-party licenses

The release binary statically includes the following third-party code and data.
GLFW and libmpv are not included: they are loaded from the system at startup.

### Dear ImGui

[Dear ImGui](https://github.com/ocornut/imgui) v1.92.7, compiled into the executable.
It embeds its default GUI fonts, under the same MIT terms below:
ProggyClean (Copyright (c) 2004, 2005 Tristan Grimmer) and ProggyForever
(Copyright (c) 2026 Disco Hello, Copyright (c) 2019,2023 Tristan Grimmer).
Its bundled stb libraries are used under their public-domain option, and its
Japanese kanji glyph-range table comes from
[everyday_use_kanji](https://github.com/vaiorabbit/everyday_use_kanji)
(CC BY 4.0).

```
The MIT License (MIT)

Copyright (c) 2014-2026 Omar Cornut

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### Dear Bindings

The C bindings for Dear ImGui (`dcimgui`, via
[cimgui.zig](https://github.com/tiawl/cimgui.zig)) are generated by
[Dear Bindings](https://github.com/dearimgui/dear_bindings).

```
The MIT License (MIT)

Copyright (c) 2021-2022 Ben Carter

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### DejaVu Sans Bold

The export HUD font, embedded unmodified. Its copyright notice and full license
(Bitstream Vera and Arev fonts licenses; DejaVu changes are in the public domain)
are stored in the font file's own metadata and are reproduced in
[`src/export/fonts/LICENSE-DejaVu.txt`](src/export/fonts/LICENSE-DejaVu.txt).
