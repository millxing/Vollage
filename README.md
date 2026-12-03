# Vollage

**Turn your video collection into a living collage.**

Vollage is a native Mac app for creating video collages that play, loop, and change in real time. Bring clips together on a single canvas, arrange them side by side, or overlap them with blend modes. Shuffle through a folder of footage to discover unexpected combinations, keep the moments you like, and let the rest change around them.

![Vollage showing four videos playing together on a single canvas](docs/images/vollage.png)

Build a composition by hand, set up an ever-changing video wall, or experiment with footage as a visual instrument. Vollage gives you direct control over each clip and a quick way to capture what happens.

- **Compose freely.** Drag, resize, layer, and mirror videos, still images and GIFs, or arrange them in a grid that respects their proportions.
- **Find new combinations.** Shuffle on demand or at a chosen interval. Keep favorite clips in the mix and lock elements in place.
- **Shape the playback.** Adjust speed, scrub to a moment, pause individual clips, and mix their audio. Combine layers with Screen, Multiply, Difference, and Overlay blending.
- **Add live video effects.** Stack up to 16 effects on any clip: Slit-Scan, Video Feedback, Displacement Map, Motion Trails, Pixel Sort, and more. Twelve effects in all, from the FrameShift family, each with its own controls and a mix amount.
- **Save a set of scenes.** Capture up to nine compositions and recall them with a keystroke.
- **Let the visuals fill the screen.** Hide the editing controls with Clean View or go fullscreen.
- **Keep what you create.** Export a still image, record the canvas with mixed audio to MP4, and save compact projects that reference your original videos.

Built with SwiftUI, AppKit, and AVFoundation for **macOS 26 and later**.

## Build

```sh
./build.sh --open
```

The ad hoc signed app is created at `build/Vollage.app`. Use `--debug` for development. Every build also installs to `/Applications/Vollage.app`; `--open` opens that installed copy. This native app is the maintained version of Vollage. The former Electron app has been retired.

`tools/swift.sh` isolates outdated private PackageDescription interfaces in this Mac's Command Line Tools. It copies the matching public interfaces and library to `/tmp/vollage-native-build/toolchain`, selects the existing macOS 26.5 SDK when available, and uses SwiftPM's native build engine. No SDK is copied and no global developer settings change. SwiftPM emits a deprecation notice for this engine. `VOLLAGE_BUILD_ROOT` and `VOLLAGE_SDK` override the defaults.

## Settings

Open **Vollage > Settings…** (Command-comma) or click the toolbar gear. Choose **System**, **Light**, or **Dark** appearance. System follows your Mac; your choice applies immediately to every Vollage window and is remembered across launches.

## Editing

Add videos or drag files from Finder onto the canvas. MP4, M4V, MOV, MKV, WMV, FLV, AVI and WebM are accepted. AVFoundation is tried first; unsupported media is converted locally using FFmpeg at `/opt/homebrew/bin/ffmpeg` or `/usr/local/bin/ffmpeg`. Originals remain unchanged. Corrupt or protected files may still fail.

Pictures and GIFs work too: drop PNG, JPEG, HEIC or GIF files onto the canvas like any video. Adding one PNG to an empty canvas sets the output to its pixel dimensions and fills the frame. Images over the 7680-pixel output limit are fitted proportionally. A still PNG starts with a ten-second loop at normal speed. Animated effects share a loop length based on their settings, up to two minutes. The Video timeline shows that length. Displacement Map noise follows a closed path, and its waves complete whole cycles. Feedback and frame-history effects can need a warm-up pass. MP4 recording still runs from the moment you start it until you press Stop. Other still pictures loop every five seconds. A GIF keeps its frame timing. Transparent areas turn black. Pictures larger than 2560 pixels are shrunk. Effects that need motion (for example Slit-Scan or Motion Trails) do nothing on a still picture; Video Feedback, Displacement Map, Scanline Distortion, Pixel Sort and Temporal Kaleidoscope do. Folder shuffle uses videos only. The converted clip is cached in Application Support; the original file stays unchanged.

Click a video to select it; Shift-click extends or toggles selection. Drag selected videos together. Drag any selected corner to scale the group's sizes and spacing around the opposite corner. Position-locked members stay fixed. Selection does not change stacking order. Layers gives access to covered videos.

The Video inspector provides individual play/pause, scrubbing, speed from 0% to 400% with 100% at the slider midpoint, volume, mute, mirror, five blend modes, keep/position locks, double size, layer order, duplicate, delete, source rating, external-player opening and Reveal in Finder. Double-click a slider to reset it. Speed and volume return to 100%, the timeline returns to the start, each effect slider returns to its own default, and a modulation depth returns to its starting depth. To type a value, right-click (or Control-click) the number beside a speed, volume, effect, or depth slider, then press Return. Escape cancels. Typed values stop at the slider limits. Playback/effect controls apply to all selected videos. The timeline and rating apply to a single video.

Undo/redo covers composition edits, scenes, folder settings and transforms; a drag or slider gesture is one history step. The last 50 snapshots are retained. Source ratings live outside the document and are not part of composition undo.

## Effect LFOs and project clock

Select a clip and open an effect. Click the waveform beside a continuous slider and choose **New LFO**. Select the same LFO on another slider to share its wave and timing. Depth is a signed fraction of the parameter range. The slider sets the center. Values stop at the parameter limits.

**Clip Loop** completes a whole number of cycles per clip loop. This is the default for still PNGs. Feedback may need a warm-up pass. **Project Beat** runs across clip loop boundaries and is the default for videos. In **Setup → Project Clock**, select **Internal** to set BPM or **Ableton Link** to follow the shared beat. Enable Link in Live. Enable Start Stop Sync in Live and **Follow Start/Stop** in Vollage to freeze beat-synced modulation when transport stops. Clip playback has its own controls.

For a fresh source checkout, run `git submodule update --init --recursive` before building. Vollage uses Ableton Link 3.1.5 under GPL-2.0-or-later and Asio under the Boost Software License. The build includes their license notices.

## Beat sync

**Sync to Clock** in the Video inspector loops the whole video in time with the project clock (Internal BPM or Ableton Link). **Length** sets the beats for one pass through the video (1 to 64). **Forward** plays from start to end, **Backward** from end to start, and **Pendulum** forward in one pass and backward in the next. The beat sets the position, so the loop starts on the downbeat and follows tempo changes at once. With **Follow Start/Stop**, the video stops when the transport stops. Pause Selected and Pause All keep the frame.

While synced, the clip sound is off and the speed and position sliders are disabled. Vollage first decodes the frames into memory, at most 1920 pixels on the long side and about 768 MB per video. It keeps only the frames that the 30 fps canvas can show in one pass, so a long video in a short loop needs few frames. Still PNGs cannot sync. Loop sections (start and end points) are not supported yet.

## MIDI CC control

Effect sliders can follow MIDI Control Change messages from VCV Rack, Ableton Live, or a hardware controller.

1. Turn on the IAC Driver: open **Audio MIDI Setup**, choose **Window → Show MIDI Studio**, double-click **IAC Driver**, and select **Device is online**.
2. Send CC to **IAC Driver Bus 1**. In VCV Rack, use **Core → CV-CC** with the **Core MIDI** driver. In Ableton Live, set a MIDI track's **MIDI To** to the IAC bus.
3. In Vollage, open **Settings → MIDI Control** and set **Input** to the IAC bus.
4. Click the waveform beside a continuous slider, choose **MIDI CC**, then click **Learn** and move the control. You can also set the controller (0–119) and channel by hand.

**Full Range** (the default) maps CC 0 to the lowest value and CC 127 to the highest. **Around Base** keeps the slider value at CC 64 and moves it by **Depth** at the ends, like an LFO. Until the first value arrives, a route uses the slider value. A setting has one source: an LFO or a CC.

**Settings → MIDI Control** selects one input (no input is selected at first), sets **Smoothing**, and shows the last message. Vollage remembers the input by its CoreMIDI ID and connects again when it comes back. These settings apply to all windows and are not saved in projects. CC routes are saved in projects and scenes.

Limits: CC values have 128 steps. Rack's CV-CC sends only 0 V to +10 V and only when the value changes, so offset a bipolar LFO by +5 V. Vollage reads CC values 30 times per second, so modulation faster than about 15 Hz aliases. Live CC values are in output recordings but not in projects. Integer and picker settings, scene changes by MIDI, and MIDI output are not supported yet. See `docs/MIDI-CC-CONTROL-PLAN.md`.

## FrameShift effects

Select one video and open **Video → Appearance → Effects**. Choose **Add Effect** and pick from 12 effects in four groups. Temporal: Slit-Scan, Time Displacement, Motion Echo, Time Stacking, Rolling Shutter. Feedback: Video Feedback, Motion Trails, Temporal Kaleidoscope. Spatial: Displacement Map, Scanline Distortion, Pixel Sort. Motion: Frame Difference, which can also mask the next effect. Open an effect to adjust its settings and Mix. Use the checkbox to bypass it and the arrows to reorder it. The stack runs from top to bottom.

Effects appear in the live canvas, screenshots, scene previews, and MP4 recordings. Shuffle keeps the settings in each slot. Seeking, replacing footage, or recalling a scene starts a fresh effect history. Projects with effects require a build that supports them. Use Save Project As to keep a copy of an existing project without effects.

Run `tools/effects-test.sh` after building to check the effects with generated clips and a 20-second Full HD recording. Use `VOLLAGE_TEST_APP` to select an installed copy for the checks. `./build.sh --effects-test` still installs a separate **Vollage Effects Test** app with its own settings, for trying changes without touching the main app.

## Folders, layout and ratings

Setup contains the recursive source folder, requested count (1–100), automatic shuffle and interval (2–3600 seconds), canvas size, and grid arrangement. Changing the count shuffles immediately. Fewer available files produces fewer videos; sources are not duplicated to fill slots.

Keep Video preserves a source while allowing grid movement. Lock Position preserves its source and geometry. Neither is removed to satisfy a lower count. Shuffles prefer sources not currently displayed and preserve playback/effect settings in replaced slots. A grid maximizes video area among candidate row layouts using actual aspect ratios, within free space around position locks. An active grid reflows with workspace size. Dragging or manual resizing switches to manual placement.

Automatic shuffle waits while globally paused, busy, hidden, or showing a modal file dialog. Existing videos continue during preparation. Automatic mode and the source folder are restored from projects when the folder remains accessible. New videos are muted by default.

Unrated or 1–10 ratings are written atomically to `vollage-ratings.json` in the source file's directory and refreshed across native windows. They do not affect shuffle probability. Embedded-only media uses its extracted copy's directory. Renaming/moving a source requires updating its rating sidecar.

## Projects and scenes

Command-N creates an independent document window. Command-O opens projects in new windows. Command-S saves to the current project; Command-Shift-S saves under another name.

Normal `.vollage` saves contain settings, scene previews, and references to the original videos; they do not copy video data into the project. References are shared across the current composition and all nine scenes. Keep the original videos available. Relative paths let a project and its media folder move together; absolute paths also allow a project to move separately on the same Mac. Missing media produces an error without replacing the current composition. Converted playback files are regenerated from originals when needed.

Existing embedded projects (browser versions 1/4 and desktop version 5) still open. Saving them writes the smaller linked format (version 6), referencing originals where available or extracted media in the app cache otherwise. Keep the old embedded project as a backup if its originals are gone. Existing files shrink when saved again; other saved copies are unchanged. Linked saves require the native app and cannot open in the retired Electron app. Earlier `.vollage-native` version-1 files can also be imported, provided their original media still exists.

Scenes capture videos, geometry, layer order, playback positions/settings, locks, blending and global pause. Use the Scenes tab to capture/update, name and recall a slot. Previews are saved in the project. Scene recall deliberately replaces the complete composition, including kept and locked videos.

Windows display project names and edited state. Closing edited work offers Save, Discard or Cancel. Saving from that prompt closes the document after success. Finish recording before closing. The existing bundle identifier (`com.vollage.native`) and data directory are retained so the rename preserves preferences and cached media. Recovery snapshots are refreshed after edits and periodically in `~/Library/Application Support/VollageNative/recovery`; interrupted documents reopen. Recovery references local sources/cache files and is not a backup against deleting them. Embedded originals, conversions and decoded recording audio are cached under the same application-support directory.

## Output

Resize Output Frame (in Setup or Save and Output) offers Current, Window Size, and six pixel sizes: 3840 × 2160, 3440 × 1440, 2560 × 1440, 1920 × 1200, 2048 × 2048, and 1024 × 1024. Choose Current to fix the frame at its present dimensions, or Resize Manually to drag its edges and corners. Choosing a new size fits a single automatically arranged, unlocked layer into the frame with the usual grid margin. For a hand-placed layer or a multilayer collage, the frame expands or crops around the existing composition. Dragging the frame manually preserves layer pixel sizes. Undo and redo support both methods. Escape or Done Resizing finishes. New compositions use a fixed Full HD frame independent of the app window. Output dimensions are locked during recording. Window Size follows the available canvas as the window changes size. Preview, screenshots and recordings share the same Core Image compositor, including mirrored video and Normal, Screen, Multiply, Difference and Overlay blending.

Save Screenshot writes a PNG at canvas resolution. The Record Output button beside Play/Pause opens the MP4 save dialog. Click the same button to stop and save the recording. Record Output streams H.264 video and mixed stereo AAC audio to an MP4. Source audio respects mute, volume, pause and speed. FFmpeg prepares decoded audio in a disk cache; no microphone or screen-recording permission is needed for composition output. A recording badge and Stop control remain available in clean view. Real-time performance depends on media, video count, resolution and hardware; overloaded rendering can drop frames.

Clean View hides editing controls and disables editing. Fullscreen is independent. Playback, shuffle, scene recall, screenshot and recording remain available.

Motion recording and playback are not supported. Imported motion is ignored, and a notice explains that saving omits it.

## Keyboard

| Shortcut | Action |
| --- | --- |
| Command-N / O / S / Shift-S | New / Open / Save / Save As |
| Command-Z / Shift-Z | Undo / Redo |
| Command-A / Command-D | Select all videos / Duplicate |
| Space | Play/pause all while preserving individual pause |
| P / Escape | Clean view / Return to editing |
| Return | Fullscreen |
| G / Shift-G | Arrange grid / Shuffle |
| K / Shift-K | Keep video / Lock position |
| 1–9 / Shift-1–9 | Recall / Capture scene |
| H / V | Screenshot / Start or stop output recording |
| + / − | Adjust selected speed by 25 percentage points |
| [ / ] | Adjust selected volume by 10% |
| M / N | Mirror / Mute |
| A / B | Forward / Backward one layer |
| C / Delete / Z | Duplicate / Delete / Double size |
| U / Y | Undo / Redo |
| O / L / S | Add videos / Open project / Save project |
| R / Q | Remove all videos / Close document |

Unmodified editing shortcuts apply while the canvas has focus; click the canvas to return focus from the inspector. Inspector controls and text fields receive their normal keyboard input. Arrow keys move selected, unlocked videos by one pixel; Shift-arrow moves ten pixels. Escape leaves clean view from anywhere in the window. Help is available from the Help menu.

## Tests

```sh
tools/selftest.sh
tools/tooltip-test.sh
tools/grid-lint.sh
```

The self-test uses generated color, portrait, rotated and legacy-codec video, plus two audio tones, in `/tmp`. It verifies actual playback, pause, looping, undo/redo, selection edits, locked/free-region grids, pinned shuffle/count changes, automatic shuffle, scenes, ratings, conversion caching, small linked saves, linked media relocation and missing-file handling, portable media without originals, recovery storage, per-pixel blending, and recorded video/audio tracks. It opens a separate embedded-format test export with a frozen legacy storage module in `Tests/Compatibility`, saves it there, and reopens that output and legacy browser-format fixtures natively. It also checks that both source tones reach the recording and captures all inspector tabs in light/dark appearances.

`Vollage --midi-selftest` checks MIDI CC routes, project decoding, the CC parser, smoothing, and delivery through a CoreMIDI virtual source. It opens no window and needs no IAC bus. `tools/effects-test.sh` also sends CC to a paused still and a looping video and checks the rendered result.

`VOLLAGE_DATA_ROOT` isolates test state. `VOLLAGE_TEST_MEDIA` selects test fixtures; `VOLLAGE_UI_ONLY=1` seeds an interactive test window without running the assertions. No personal videos or projects are used during verification.

`tools/tooltip-test.sh` checks native toolbar tooltip registration for all ten actions and repeats after playback and sidebar changes. SwiftUI `.help` is supplemented on the AppKit toolbar items and host views because this macOS toolbar integration can drop button help.

## License

Vollage is free software under the GNU General Public License, version 3 (GPL-3.0). See [LICENSE](LICENSE). It includes Ableton Link (GPL-2.0-or-later) and Asio (Boost Software License). The app bundle includes all three license notices in `Contents/Resources/Licenses`.
