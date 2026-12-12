# Glass v1 — agent instructions

Glass is Josiah Schimmel's personal Apple TV app: a tvOS fork of Orivio TV
(`OrivioTVAppleTV`) that plays Stremio-style add-on streams on an Apple TV 4K
(3rd generation) running tvOS 27, into a Sonos Arc (5.1.2). Lossless TrueHD
Atmos, delivered as 5.1.2 PCM / Dolby MAT, is the top priority.

Read this file before changing playback, packaging, or branding. `HANDOFF.md`
is the live status board: what is done, which commit, and the copy-paste
prompt for the next session.

## Target

- Device: Apple TV 4K 3rd generation, tvOS 27.
- Audio: Sonos Arc, 5.1.2. TrueHD Atmos must be rendered into a 5.1.2 bed
  (`objectAudioRendering: .render(.l512)`) so tvOS can send Dolby MAT. Do not
  fall back to a stereo or 5.1 channel bridge for TrueHD Atmos.
- Picture: native Dolby Vision. Profile 7 is converted to Profile 8.1, with
  the enhancement layer folded into the RPU (`DolbyVisionFelCurves`).
- DD+ (E-AC-3) Atmos stays a bitstream. AVPlayer plays the engine's HLS fMP4
  stream-copy, including the `dec3` JOC box. Do not decode JOC to plain PCM
  on that path.
- Live TV and sports (NFL, NBA, and any other live channel) use the same
  engine as movies and episodes. There is no second player.

## Playback engine (only)

Pin these versions. Tags have no `v` prefix.

| Package | Tag | Product | Role |
|---|---|---|---|
| [AetherEngine](https://github.com/superuser404notfound/AetherEngine) | `7.82.0` (`422784f7f1309129537f307decddb29acb093062`) | `AetherEngine` | Demux, decode, HLS fMP4, AVPlayer / software host |
| [LibTrueHD](https://github.com/superuser404notfound/LibTrueHD) | `3.2.1` (`75d2090039f09a52ac7bcc81e78fb2dafb1371af`) | `TrueHD` | TrueHD Atmos object decoder. Linked only when the `TrueHDObjectAudio` trait is on |

Enable these package traits on the AetherEngine dependency. Both are off by
default; without them the matching `LoadOptions` fields compile and do nothing.
Glass turns them on in `Packages/GlassPlayback` (exact `7.82.0`) and links that
local product. The app does not link the `TrueHD` product itself.

- `TrueHDObjectAudio` — links LibTrueHD and the bed regression.
- `DolbyVisionFelCurves` — folds a Profile 7 FEL residual into the Profile 8.1 RPU.

Do not add KSPlayer, VLCKit, `DVSampleEngine`, `ClassicDVSampleEngine`, or an
external-player handoff (Infuse, VLC, or any other app). Do not vendor a second
FFmpeg. AetherEngine brings its own FFmpeg (FFmpegBuild) and libdovi (LibDovi).

Verified load shape (tvOS 27, Sonos Arc 5.1.2):

```swift
var options = LoadOptions()
options.objectAudioRendering = .render(.l512)   // SpatialSpeakerLayout.l512
options.foldsDolbyVisionFEL = true              // default; needs DolbyVisionFelCurves
options.dolbyVisionHandling = .automatic        // Profile 7 takes the native 8.1 route
options.panelPresentsDolbyVision = true         // Profile 7 → 8.1 packaging is gated on this
options.isLive = isLive                         // Live TV / sports; VOD stays false
options.httpHeaders = headers
```

`ObjectAudioRendering` only renders on tvOS 26 and later (the APAC encoder).
This Apple TV is on tvOS 27, so `.render(.l512)` is live. E-AC-3 JOC is
`AudioDelivery.streamCopy` on the loopback route (FFmpegBuild writes the `dec3`
JOC extension). TrueHD Atmos is not fMP4-legal; with the trait on, the engine
renders it into the 5.1.2 bed and tvOS wraps that bed as Dolby MAT.

Host surface: `AetherEngine` (`init() throws`), `bind(view: AetherPlayerView)`,
`load(url:startPosition:options:) async throws`, `play()`, `pause()`,
`seek(to:) async`, `setRate(_:)`, `stop()`, `selectAudioTrack(index:)`,
`selectSubtitleTrack(index:)`, `clearSubtitle()`. Read `currentTime`,
`duration`, `bufferedPosition`, `audioTracks`, `subtitleTracks`,
`subtitleCues`, `videoFormat`, `sourceDVProfile`, `dolbyVisionConversion`,
`dolbyVisionFoldState`, `audioDelivery`, `nativePlayerLayer`, `currentAVPlayer`.

Do not guess later symbols. Open the tagged sources (or `HANDOFF.md`) before
calling anything not listed here.

Platform floor: AetherEngine and LibTrueHD declare tvOS 17.4. Keep the app
target at 17.4 or newer. Do not drop it back to 17.0.

## v1 scope

Milestone 1 — core engine, rebrand, and the unsigned `.ipa` workflow:

- `AGENTS.md` and `HANDOFF.md`.
- Display name, bundle id prefix `com.josiahschimmel.glass`, schemes, and
  primary user-facing strings say Glass.
- AetherEngine `7.82.0` + LibTrueHD `3.2.1` only, with the traits and load
  options above. VOD, Live TV, and sports all enter that engine.
- GitHub Actions `runs-on: xcode-27` builds an unsigned Release tvOS `.ipa`
  (`CODE_SIGNING_ALLOWED=NO`) and uploads `Glass-tvOS-unsigned.ipa`.

Milestone 2 — on `feat/glass-m2` (see `HANDOFF.md` for the commits):

- One editable AIOStreams manifest URL, in a minimal Settings screen.
- Add-on store, debrid sign-in, and the extra settings sections are not reachable.
- OpenSubtitles and embedded subtitle tracks are English only.
- Native Stremio account sync and Trakt stay wired.
- Custom SwiftUI box-style grid keyboard on the left, live predictive
  Movie/TV results on the right (300 ms debounce, minimum 2 characters,
  cancel in-flight requests, session cache).
- Player HUD badges (TrueHD Atmos / Dolby MAT 5.1.2, DD+ Atmos, DV Profile 8.1, HDR10) and a playback-speed control.
- `GlassCore` unit tests run on `xcode-27` in an Apple TV simulator, beside the unsigned IPA job.

## Build and sideload

This repository is edited on Linux. Nothing here can run `xcodebuild`. The
compile check is GitHub Actions on `xcode-27`.

- Workflow: `.github/workflows/build-tvos-ipa.yml`.
- Triggers: `workflow_dispatch`, push to `main`, and pull requests.
- `scripts/make-ipa.sh` with `UNSIGNED=1` (or the same
  `CODE_SIGNING_ALLOWED=NO` / `CODE_SIGNING_REQUIRED=NO` flags).
- Artifact name: `Glass-tvOS-unsigned.ipa`.
- Install on Windows 11 with BeamIPA (wireless sideload). The `.ipa` is
  unsigned; BeamIPA re-signs it.

`project.yml` (XcodeGen) is the project source. `Glass.xcodeproj` is
checked in because the runner may not have XcodeGen. Change both when the
target, packages, or file list change, or the Actions build will not match
the spec. The scheme and the app target are both named `Glass`. The Swift
sources still live in the `OrivioTV/` directory.

## Rules for every change

- Stay inside the milestone that `HANDOFF.md` says is in progress.
- After each milestone step, commit and push to the branch `HANDOFF.md` names,
  then update `HANDOFF.md` with the files and the commit SHA.
- Inspect the real AetherEngine / LibTrueHD tag before writing a new call.
  SwiftPM trait and symbol names in this file were read from tag `7.82.0`
  and tag `3.2.1`, not from memory.
- Do not commit `NuvioTV/Secrets.swift` or any provider key.
- Keep commits atomic: one step, one subject, a body that says why.
