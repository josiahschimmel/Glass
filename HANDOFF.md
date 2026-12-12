# Glass v1 handoff

Status: **Milestone 1 in progress** (steps 1–2 landed; steps 3–5 remain).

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

## Remaining — Milestone 1

- [ ] **Step 3 — AetherEngine only.** Remove KSPlayer, VLCKit, `DVSampleEngine`
  / `ClassicDVSampleEngine`, and external-player handoff. Depend on
  AetherEngine `7.82.0` with traits `TrueHDObjectAudio` and
  `DolbyVisionFelCurves` (LibTrueHD `3.2.1` comes in through that trait).
  Load with `objectAudioRendering: .render(.l512)`, Profile 7 → 8.1 via
  `foldsDolbyVisionFEL` (default true) and `panelPresentsDolbyVision = true`,
  and E-AC-3 JOC on the AVPlayer HLS stream-copy path. Send VOD, Live TV, and
  sports through that one engine. Update `project.yml` and the checked-in
  `pbxproj` together.
- [ ] **Step 4 — `xcode-27` unsigned `.ipa`.** Add
  `.github/workflows/build-tvos-ipa.yml` (`workflow_dispatch`, push to `main`,
  pull requests). `runs-on: xcode-27`, `UNSIGNED=1` /
  `CODE_SIGNING_ALLOWED=NO`, artifact `Glass-tvOS-unsigned.ipa`.
- [ ] **Step 5 — Pull request** from `feat/glass-m1` into `main`, titled
  `Glass v1 — Milestone 1: Rebrand, AetherEngine 5.1.2, xcode-27 IPA CI, & Handoff Docs`.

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

`TrackInfo` is not `KSPlayer`'s `Chapter`. The app's `Chapter` type today lives
in KSPlayer (`start` / `end` / `title`). When KSPlayer is removed, define a
Glass `Chapter` and map `ChapterInfo` into it.

### LibTrueHD `3.2.1`

- Commit: `75d2090039f09a52ac7bcc81e78fb2dafb1371af`
- `Package.swift` tools version 6.0. One product: `TrueHD`, a binary xcframework.
- Same floor: iOS / tvOS 17.4, macOS 14.4.
- Glass does not call `truehd_atmos_decoder_*` itself. AetherEngine does, and
  only when `TrueHDObjectAudio` is enabled. Do not add a second direct link to
  the `TrueHD` product (the binary would be linked twice).

## How the app plays today (before step 3)

- `PlayerPresenter.present` sends live / channel / recording to `PlayerScreen`
  (`PlayerViewModel` + `KSEngine` / `VLCEngine` / `DVDirectEngine`) and
  everything else to `ClassicPlayer` (`ClassicPlayerViewModel`,
  `ClassicDVSampleEngine`, `ClassicVLCEngine`, `ClassicAtmosHLS`).
- KSPlayer is the local package `Vendor/KSPlayer`. VLCKit is the remote package
  `vlckit-spm` product `VLCKitSPM`. `Vendor/libdovi.xcframework` feeds the
  sample engines.
- External handoff: `OrivioTV/Core/Services/ExternalPlayers.swift`,
  `SettingsModels.externalPlayer`, Infuse rows in `DetailView.swift`.
- `scripts/make-ipa.sh` already understands `UNSIGNED=1`
  (`CODE_SIGNING_ALLOWED=NO`). After step 2 it packages `Glass.app` with
  `com.josiahschimmel.glass`. Step 4 adds the Actions workflow and the
  `Glass-tvOS-unsigned.ipa` artifact name.
- There is no `.github/workflows` at the repo root yet (only vendor copies).

## Resume handoff prompt

Paste this into a new coding session if this one stops. Do not start Milestone 2.

```
Continue Glass v1 Milestone 1 on https://github.com/josiahschimmel/Glass, branch feat/glass-m1.

Read AGENTS.md and HANDOFF.md first. Stay inside Milestone 1. This machine is Linux with no Xcode; GitHub Actions runs-on: xcode-27 is the compile check. Do not guess AetherEngine or LibTrueHD APIs — the verified symbols are in HANDOFF.md (AetherEngine 7.82.0 commit 422784f7f1309129537f307decddb29acb093062, LibTrueHD 3.2.1 commit 75d2090039f09a52ac7bcc81e78fb2dafb1371af, tags with no v prefix).

Done: Step 1 (AGENTS.md, HANDOFF.md, 023160be7b2a028136100a8ef225fb758c7830ab) and Step 2 (rebrand, 25bd1efde1af9c4ff48ffa87201014db56968f62: Glass.xcodeproj, scheme Glass, bundle id com.josiahschimmel.glass).

Next, in order, commit and push to feat/glass-m1 after each step, and update HANDOFF.md with files and SHAs:

3. Remove KSPlayer, VLCKit, DVSampleEngine / ClassicDVSampleEngine, and external-player handoff. Integrate AetherEngine 7.82.0 with traits TrueHDObjectAudio and DolbyVisionFelCurves (LibTrueHD 3.2.1 via that trait, not a second product link). Load options: objectAudioRendering .render(.l512), foldsDolbyVisionFEL true, dolbyVisionHandling .automatic, panelPresentsDolbyVision true, isLive for Live TV and sports. Route VOD, Live TV, and sports through that one engine. Update project.yml and the checked-in pbxproj. Raise the tvOS deployment target to 17.4.
4. Add .github/workflows/build-tvos-ipa.yml (workflow_dispatch, push to main, pull requests) on runs-on: xcode-27. Unsigned Release ipa via UNSIGNED=1 / CODE_SIGNING_ALLOWED=NO. Artifact Glass-tvOS-unsigned.ipa. Mark Milestone 1 complete in HANDOFF.md and refresh this prompt for Milestone 2 and for fixing CI compiler errors.
5. Open a PR into main titled "Glass v1 — Milestone 1: Rebrand, AetherEngine 5.1.2, xcode-27 IPA CI, & Handoff Docs". Stop after the PR is open.

Do not start Milestone 2 (AIOStreams URL, Settings trims, English-only OpenSubtitles, Stremio/Trakt verification, grid keyboard, Vortex HUD).
```
