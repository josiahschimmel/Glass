# Glass v1 handoff

Status: **Milestone 1 complete. The unsigned IPA built.** Pull request: https://github.com/josiahschimmel/Glass/pull/1

Branch: `feat/glass-m1`  
Base: `main` (`04f26d0697d80a2f1ef8ec4afce218ace9306c1f`)  
Repo: https://github.com/josiahschimmel/Glass

This file is the status board. `AGENTS.md` is the permanent architecture.
Update this file at the end of every step, including the new commit SHA.

## Completed

### Step 1 — Architecture docs

- `AGENTS.md` — permanent Glass v1 rules (hardware, engine pins, traits, v1 scope, CI).
- `HANDOFF.md` — this file.
- Commit: `023160be7b2a028136100a8ef225fb758c7830ab` (`docs: add Glass v1 AGENTS.md and HANDOFF.md`).
- SHA line: `0432f55` (`docs: record the step 1 commit SHA in HANDOFF.md`).

### Step 2 — Rebrand to Glass

- Display name **Glass**. Bundle id `com.josiahschimmel.glass` (Top Shelf `.topshelf`, UI tests `.uitests`) in `project.yml`, `Glass.xcodeproj/project.pbxproj`, and `Config/Info.plist`.
- Xcode project renamed `OrivioTV.xcodeproj` → `Glass.xcodeproj`. Targets and scheme are `Glass`, `GlassTopShelf`, `GlassUITests`. Swift sources stay in `OrivioTV/`.
- User-facing copy (welcome, settings, account, watch party, backup errors, phone page, Plex/Jellyfin client name, User-Agent) says Glass. Internal types (`OrivioAccount`, `OrivioSync`) and cache directories (`OrivioCache`) are unchanged. Backup import still accepts `orivio-tvos` blobs.
- `scripts/build.sh` and `scripts/make-ipa.sh` build `Glass.xcodeproj` / scheme `Glass` / `Glass.app`.
- Commit: `25bd1efde1af9c4ff48ffa87201014db56968f62` (`rebrand: name the app Glass for Josiah's Apple TV`).

### Step 3 — AetherEngine only

- Local package `Packages/GlassPlayback` pins AetherEngine **exact `7.82.0`** with traits `.defaults`, `TrueHDObjectAudio`, and `DolbyVisionFelCurves`. It `@_exported import`s `AetherEngine`. The app does not link the `TrueHD` product.
- `OrivioTV/Player/Engine/AetherPlaybackEngine.swift` is the only `PlaybackEngine`. Every `PlaybackRequest` (VOD movies and episodes, Live TV, sports, recordings) is presented on `PlayerScreen`. `isLive` is `request.isLive` or `meta.type == "channel"` — a series (`type == "tv"`) stays seekable. Live channels already set `isLive`.
- Load options actually passed: `objectAudioRendering = .render(.l512)`, `foldsDolbyVisionFEL = true`, `dolbyVisionHandling = .automatic`, `panelPresentsDolbyVision = true`, `preferDualLayerDolbyVision = false`, `isLive`, `httpHeaders`.
- Removed: `OrivioTV/ClassicPlayer/`, `OrivioTV/Player/Engine/KSEngine.swift`, `VLCEngine.swift`, `OrivioTV/Player/Engine/DV/`, `OrivioTV/Core/Services/ExternalPlayers.swift`, `Vendor/KSPlayer`, `Vendor/libdovi.xcframework`. Infuse / external-player settings and hold-menu actions are gone. `EnginePreference` cases stay so saved settings still decode; playback ignores them.
- Local types that used to come from KSPlayer: `Chapter`, `SubtitlePart`, `TextPosition` in `PlaybackEngine.swift`. Add-on sidecars are `SidecarSubtitle` in `Subtitles.swift` (SRT/VTT). Scrub stills no longer decode with KSPlayer's FFmpeg; cached sets under `OrivioCache/scrub` still load.
- tvOS deployment target is **17.4** in `project.yml` and `Glass.xcodeproj/project.pbxproj`.
- This VM cannot compile Swift. `xcode-27` (step 4) is the first real build.
- Commit: `37b653958e5a40005fc1e89be205b9a1712dfc1a` (`playback: play every title with AetherEngine 7.82.0`).

### Step 4 — `xcode-27` unsigned `.ipa`

- `.github/workflows/build-tvos-ipa.yml` runs on `xcode-27` for `workflow_dispatch`, pushes to `main`, and pull requests.
- The job copies `Secrets.example.swift` to `OrivioTV/Secrets.swift` (gitignored; the target compiles it), then runs `UNSIGNED=1 ./scripts/make-ipa.sh`.
- `UNSIGNED=1` passes `CODE_SIGNING_ALLOWED=NO` and `CODE_SIGNING_REQUIRED=NO`. The script also copies the Sideload IPA to `ipa_out/Glass-tvOS-unsigned.ipa`.
- The workflow uploads that file as the artifact `Glass-tvOS-unsigned.ipa`. Download it from the Actions run and sideload with BeamIPA on Windows 11.
- This VM cannot compile Swift. The first real build is that workflow. If it fails, fix the compiler errors it prints and push to `feat/glass-m1`.
- Commit: `eb091595f3b6fcb673f5b5c8a853975abe9eac4e` (`ci: build an unsigned tvOS IPA on xcode-27`).

### Step 5 — Pull request

- https://github.com/josiahschimmel/Glass/pull/1 (`feat/glass-m1` → `main`).

### CI fix — types the engine deletion still used

The first `unsigned-ipa` run (https://github.com/josiahschimmel/Glass/actions/runs/48929429189, head `b76ddb95c5dd1ac5c084877d1fc04388b20db8a6`) failed in `OrivioTV/` on symbols that lived in the deleted Classic and DV files:

- `ExternalPlayback` in `DeepLinks.swift` — the callback now shows a toast. Playback stays in AetherEngine.
- `@Atomic`, `PlayerProbe`, `PlayerViewModel.colorTrail`, `PlayerTempSweep`, `ProbeGate`, and `ColorProbeServer` — restored in `OrivioTV/Player/Diagnostics.swift` and added to `Glass.xcodeproj`. No KSPlayer import.
- Commit: `0431d145ceae387bde6bf361116a85cc6321707d` (`fix: restore diagnostics types the engine swap still calls`).

## Remaining — Milestone 1

- [x] `unsigned-ipa` succeeded on https://github.com/josiahschimmel/Glass/actions/runs/48930827716 (head `df335d2af57d7d4f85218476c5060987bdda5bfb`). Artifact `Glass-tvOS-unsigned.ipa` is 25,409,532 bytes. Download it from that run and sideload with BeamIPA.

## Remaining — Milestone 2 (do not start)

- [ ] Single editable AIOStreams manifest URL in a minimal Settings screen.
- [ ] Remove add-on store, debrid, and external-player menus (handoff code
  itself is Milestone 1; the menu trim is Milestone 2 if any chrome remains).
- [ ] English-only OpenSubtitles filter.
- [ ] Verify native Stremio sync and Trakt sync.
- [ ] Custom SwiftUI box-style grid keyboard on the left, live predictive
  Movie/TV results on the right: 250–350 ms debounce, minimum 2 characters,
  cancel in-flight work, session cache.
- [ ] Vortex-inspired glass HUD and visual polish.

## Verified engine API (read from the tags, not from memory)

Tags have **no** `v` prefix. `v7.82.0` / `v3.2.1` 404 at GitHub.

### AetherEngine `7.82.0`

- Commit: `422784f7f1309129537f307decddb29acb093062`
- `Package.swift` tools version 6.1. Platforms: iOS 17.4, tvOS 17.4, macOS 14.4, visionOS 1.
- Products: `AetherEngine`, `AetherEngineSMB`. Do not link `aetherctl` (it uses `Process`, unavailable on tvOS).
- Traits (all default **off**): `TrueHDObjectAudio`, `DTSXObjectAudio`, `DualLayerDolbyVision`, `DolbyVisionFelCurves`, `DolbyVisionStillReshaping`.
- LibTrueHD pin inside that package: `.upToNextMinor(from: "3.2.1")`, product `TrueHD`, linked only `.when(traits: ["TrueHDObjectAudio"])`.
- LibDovi pin: `.upToNextMinor(from: "2.2.0")` (this is what folds RPU curves; do not keep Orivio's vendored `libdovi.xcframework` once `DVSampleEngine` is gone).
- FFmpegBuild pin: `.upToNextMinor(from: "4.1.0")`. The `dec3` JOC box for DD+ Atmos dates to FFmpegBuild 3.7.0 and is still in this line.

Public types used by Glass:

- `AetherEngine` — `@MainActor`, `public init() throws`.
- `LoadOptions` — mutate after `LoadOptions()`. Fields that matter:
  - `objectAudioRendering: ObjectAudioRendering` (default `.off`)
  - `foldsDolbyVisionFEL: Bool` (default `true`; ignored unless the `DolbyVisionFelCurves` trait is on)
  - `dolbyVisionHandling: DolbyVisionHandling` (default `.automatic`)
  - `panelPresentsDolbyVision: Bool` (default `false`; Profile 7 → 8.1 packaging is still gated on this)
  - `preferDualLayerDolbyVision: Bool` (default `false`; leave it false — Glass wants the native 8.1 route, not the dual-layer software composer)
  - `isLive: Bool`, `httpHeaders: [String: String]`, `audioBridgeMode: AudioBridgeMode` (default `.surroundCompat`)
- `ObjectAudioRendering`: `.off`, `.render(SpatialSpeakerLayout)`, `.apac(...)`, `.lpcm(...)`.
  - `.render` picks linear PCM unless the route is AirPlay, then APAC. tvOS wraps the PCM/APAC bed as Dolby MAT.
  - `isAvailable` is true on tvOS 26+. This box is tvOS 27. Below 26, `.render` is a no-op and `audioBridgeMode` wins.
- `SpatialSpeakerLayout.l512` raw value `"5.1.2"` (`kAudioChannelLayoutTag_Atmos_5_1_2`). Also `l514`, `l712`, `l714`, `l916`. Sonos Arc is `l512`.
- `DolbyVisionConversion.profile7ToProfile81` — published on `AetherEngine.dolbyVisionConversion` when a Profile 7 source is rewritten per packet.
- `DolbyVisionFoldState` — published on `dolbyVisionFoldState`. `OffReason` includes the build that lacks `DolbyVisionFelCurves`.
- `AudioDelivery.streamCopy` — E-AC-3 JOC (and other fMP4-legal bitstreams) reach AVPlayer unchanged on the loopback route. `.bridged` is the channel/object render path (TrueHD Atmos under `objectAudioRendering`).
- `VideoRoute`: `.loopback` (default: demux + local HLS fMP4 + AVPlayer), `.remoteBypass` (`LoadOptions.nativeRemoteHLS`), `.software`, `.audio`.

Calls:

```swift
let engine = try AetherEngine()
engine.bind(view: playerView) // AetherPlayerView
let probe = try await engine.load(
    url: url,
    startPosition: resumeSeconds,
    options: options,
    audioSourceStreamIndex: nil
)
engine.play()
engine.pause()
await engine.seek(to: seconds)
engine.setRate(rate)          // 0 pauses; video cap is 2x (maxSupportedRate)
engine.selectAudioTrack(index: trackInfo.id)
engine.selectSubtitleTrack(index: trackInfo.id)
engine.clearSubtitle()
engine.stop()
```

Read-only state: `state: PlaybackState`, `currentTime`, `duration`, `bufferedPosition`,
`isBuffering`, `canSeek`, `audioTracks` / `subtitleTracks` (`TrackInfo.id` is the
FFmpeg stream index; `TrackInfo.isAtmos` is E-AC-3 JOC; TrueHD Atmos shows up on
`profile` / `trueHDAtmos`), `activeAudioTrackIndex`, `subtitleCues`,
`videoFormat`, `sourceDVProfile`, `sourceVideoCodecName`, `audioDelivery`,
`videoRoute`, `nativePlayerLayer`, `currentAVPlayer`, `mediaChapters`
(`ChapterInfo.startSeconds`).

`Chapter` now lives in `OrivioTV/Player/Engine/PlaybackEngine.swift`
(`start`, `end`, `title`) and is filled from `ChapterInfo.startSeconds` /
`durationSeconds` / `name`.

### LibTrueHD `3.2.1`

- Commit: `75d2090039f09a52ac7bcc81e78fb2dafb1371af`
- `Package.swift` tools version 6.0. One product: `TrueHD`, a binary xcframework.
- Same floor: iOS / tvOS 17.4, macOS 14.4.
- Glass does not call `truehd_atmos_decoder_*` itself. AetherEngine does, and
  only when `TrueHDObjectAudio` is enabled. Do not add a second direct link to
  the `TrueHD` product (the binary would be linked twice).

## How the app plays today (after step 3)

- `PlayerPresenter.present` always sets `request`. `RootView` shows `PlayerScreen`. There is no Classic player.
- `PlayerViewModel.openEngine` builds `AetherPlaybackEngine(isLive:)`. Failure moves to the next source link. There is no second engine.
- `Packages/GlassPlayback` is the only playback package, next to vendored `YouTubeKit` (trailers).
- Symbols the adapter calls, all confirmed on tag `7.82.0`: `AetherEngine()`, `bind(view:)`, `AetherPlayerView(frame:)`, `load(url:startPosition:options:)`, `play()`, `pause()`, `seek(to:)`, `setRate(_:)`, `stop()`, `selectAudioTrack(index:)`, `selectSubtitleTrack(index:)`, `clearSubtitle()`, `setAudioDelay(_:)`, `audioDelaySeconds`, `videoGravity`, `nativePlayerLayer`, `currentTime`, `duration`, `bufferedPosition`, `state`, `isBuffering`, `audioTracks`, `subtitleTracks`, `activeAudioTrackIndex`, `subtitleCues`, `mediaChapters`, `videoFormat`, `sourceDVProfile`, `sourceVideoCodecName`, `sourceVideoWidth`, `sourceVideoHeight`, `dolbyVisionConversion`, `audioDelivery`, `LoadOptions`, `ObjectAudioRendering.render`, `SpatialSpeakerLayout.l512`, `DolbyVisionHandling.automatic`, `DolbyVisionConversion.profile7ToProfile81`, `AudioDelivery.streamCopy` / `.bridged`, `TrackInfo.isAtmos` / `profile` / `trueHDAtmos`, `ChapterInfo`, `SubtitleCue`, `ExternalSubtitleTrack` (available; add-on files currently parse locally).
- `scripts/make-ipa.sh` with `UNSIGNED=1` passes `CODE_SIGNING_ALLOWED=NO` `CODE_SIGNING_REQUIRED=NO`, packages `Glass.app` / `com.josiahschimmel.glass`, and writes `ipa_out/Glass-tvOS-unsigned.ipa`.
- `.github/workflows/build-tvos-ipa.yml` builds that file on `xcode-27` and uploads it.

## Resume handoff prompt

Paste this into a new coding session to start Milestone 2. Milestone 1's IPA has already built.

```
Continue Glass v1 on https://github.com/josiahschimmel/Glass, branch feat/glass-m1. Milestone 1's pull request is https://github.com/josiahschimmel/Glass/pull/1.

Read AGENTS.md and HANDOFF.md first. Milestone 1 is complete. Start Milestone 2 only. This machine is Linux with no Xcode; GitHub Actions runs-on: xcode-27 is the compile check. Do not guess AetherEngine or LibTrueHD APIs — the verified symbols are in HANDOFF.md (AetherEngine 7.82.0 commit 422784f7f1309129537f307decddb29acb093062, LibTrueHD 3.2.1 commit 75d2090039f09a52ac7bcc81e78fb2dafb1371af, tags with no v prefix).

Milestone 1 code is on branch feat/glass-m1. Step 1 docs 023160be7b2a028136100a8ef225fb758c7830ab. Step 2 rebrand 25bd1efde1af9c4ff48ffa87201014db56968f62. Step 3 AetherEngine 37b653958e5a40005fc1e89be205b9a1712dfc1a (Packages/GlassPlayback exact 7.82.0, traits TrueHDObjectAudio and DolbyVisionFelCurves, AetherPlaybackEngine, tvOS 17.4). Step 4 IPA workflow eb091595f3b6fcb673f5b5c8a853975abe9eac4e (.github/workflows/build-tvos-ipa.yml on runs-on xcode-27). UNSIGNED=1 sets CODE_SIGNING_ALLOWED=NO. The artifact is Glass-tvOS-unsigned.ipa. The job copies Secrets.example.swift to OrivioTV/Secrets.swift before building.

The first unsigned-ipa run (48929429189, head b76ddb95) failed because deleting ClassicPlayer and DVSupport dropped types the rest of the app still calls. Those types are back in OrivioTV/Player/Diagnostics.swift (Atomic, PlayerProbe, colorTrail, PlayerTempSweep, ProbeGate, ColorProbeServer), commit 0431d145ceae387bde6bf361116a85cc6321707d. DeepLinks no longer calls ExternalPlayback.

unsigned-ipa then succeeded: run 48930827716, head df335d2af57d7d4f85218476c5060987bdda5bfb, artifact Glass-tvOS-unsigned.ipa (25409532 bytes). Download it from that Actions run. Milestone 1 is complete. Do not guess AetherEngine APIs; the symbols Glass calls are listed in HANDOFF.md.

Milestone 2, start here: one editable AIOStreams manifest URL in a minimal Settings screen; strip add-on store, debrid, and leftover external-player menus; English-only OpenSubtitles; verify native Stremio and Trakt sync; custom SwiftUI box-style grid keyboard on the left with live predictive Movie/TV results on the right (250–350 ms debounce, minimum 2 characters, cancel in-flight work, session cache); Vortex-inspired glass HUD.
```
