# Demorec

![Demorec](Resources/AppIcon.png)

Free screen recorder for app demos on macOS, in the spirit of Screen Studio. Record any app window, and Demorec logs every click while it records. Then edit: pick which clicks zoom, cut the dull parts, style the background and cursor, and export a sharp 60fps MP4.

## Install

Run this in Terminal (Apple silicon, macOS 15.2+):

```sh
curl -fsSL https://raw.githubusercontent.com/yoouTaro/demorec/main/install.sh | sh
```

It downloads the latest release, checks its SHA-256, puts **Demorec.app** in Applications and opens it. Run it again to update.

Or download the zip from [Releases](https://github.com/yoouTaro/demorec/releases), unzip it and move **Demorec.app** to Applications. It isn't notarized, so macOS blocks the first launch of a downloaded zip: right-click **Demorec.app** and choose **Open**, or run:

```sh
xattr -dr com.apple.quarantine /Applications/Demorec.app
```

Then click **Record**, pick a window, and allow Screen Recording when macOS asks.

## Use

1. **Record:** click **Record** (⌘R) and pick a window in the system picker. Use the app as usual. Stop with the floating **Stop** button, the red menu-bar icon, ⌘⇧2 or a click on the Dock icon.
2. **Edit:** the editor opens on the new take.
   - **Clicks:** every click is a dot on the timeline. Select one to zoom on it, set the level and how long it holds, and drag the crosshair on the preview to aim the zoom somewhere else.
   - **Clips:** split at the playhead with **S** (or ⌘B), select a clip and press Delete to remove it (press again to restore), drag a clip edge to trim. **Cut idle** removes the moments where nothing changes. ⌘Z undoes.
   - **Style:** background (gradient, color, image or none), padding, corners, shadow; cursor (white, black, macOS cursors or your own image) and size; click effect (dot, ring or none), color and size.
3. **Export:** 1080p or 4K MP4. The sheet shows progress, then lets you open, copy or show the file.

Each take lives in `~/Movies/demorec/<name>-<time>/` as `raw.mov`, `session.json` and `final.mp4`. Takes are listed on the Home screen.

## Build

```sh
scripts/bundle.sh        # build/Demorec.app and dist/Demorec-<version>-macos-arm64.zip
```

The version comes from `VERSION`. The icon is drawn by `swift scripts/make-icon.swift`.

## Command line

The app bundle contains a `demorec-cli` binary, or build it with `swift build -c release` (`.build/release/demorec`). Your terminal needs Screen Recording permission.

```sh
demorec record                      # pick a window from a list, use the mouse, Ctrl+C to stop
demorec record Safari               # or name the app or window title
demorec record --no-zoom            # no auto zoom on clicks
demorec record --no-edit            # skip the editor, render final.mp4 right away
demorec run examples/sample-flow.json --driver /path/to/agent-device
demorec render ~/Movies/demorec/<session>   # re-render after editing session.json
```

After you stop, the take opens in Demorec.app if it's installed.

## Flow files

`demorec run` drives the simulator with [agent-device](https://github.com/callstack/agent-device) and records the Simulator window at the same time. It finds the screen inside the bezel, times the cursor from the real screen changes and cuts still moments.

```json
{
  "name": "digital-title",
  "window": "Simulator",
  "maxIdle": 0.8,
  "steps": [
    { "swipe": [201, 640, 201, 400] },
    { "tap": [37, 91] },
    { "wait": 3.5 },
    { "scroll": { "px": 290, "at": [201, 620], "ms": 900 } },
    { "tap": [201, 412], "focus": 1.65, "hold": 3.0 },
    { "tap": [201, 412], "unfocus": true }
  ]
}
```

Coordinates are device points. Step fields:

| field | meaning |
| --- | --- |
| `tap` | `[x, y]` |
| `swipe` | `[x1, y1, x2, y2]` |
| `scroll` | `{ "px": 290, "at": [x, y], "ms": 900 }`, positive `px` scrolls down |
| `wait` | seconds of real time (not cut if the screen is changing) |
| `cmd` | any other driver command, e.g. `["open", "com.example.app"]` |
| `hold` | seconds kept after the step (default 0.6) |
| `focus` | zoom level to start from this step, on its point or `focusAt` |
| `unfocus` | zoom back out after this step |

## session.json

`render` reads `crop` (screen rect in raw.mov pixels), `radius`, `samples` (cursor), `clicks`, `focus` (zooms), `autoZoom` (zoom per click), `cuts` (source time ranges to drop), `splits` (clip boundaries) and `style` (background, cursor, clicks, export size). Edit it and run `demorec render` to tweak a take without recording again.

## Limits

- Apple silicon and macOS 15.2+ only, and not notarized (see Install).
- One window per take; no audio yet.
