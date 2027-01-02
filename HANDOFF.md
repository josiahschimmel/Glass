# Glass v1 handoff

## Content filter, 0.24 (24), on `codex/content-filters`

Based on `f7dbb46`. **The app target is not compiled**: written on Linux. GlassCore tests pass there with Swift 6.1. AetherEngine, `LoadOptions`, `.render(.l512)` and the hybrid cache are unchanged; muting only sets the volume to 0.

| Commit | Files | Change |
| --- | --- | --- |
| `8ff6984` | `ContentFilterController.swift`, `ContentFilterStore.swift`, `SceneFilterStore.swift`, the filter Settings pages, player and engine files, GlassCore filter types | Mute swearing from English subtitles and skip scenes from a matching scene list. Settings are PIN-locked and stay on the device. |
| `28b4d5d` | `PlayerInfoSheet.swift` | Left/Right on the info sheet. |
| `d04a571` | `ContentFilterController.swift`, `PlayerViewModel.swift`, `Subtitles.swift`, GlassCore `SkipPlanner.swift`, `FilterSpeech.swift` | Review fixes: stuck mute after a failed seek, dropped seeks, word matching. |
| `4ee3f67` | Filter Settings pages, `ContentFilterStore.swift`, GlassCore `SceneList.swift` | Review fixes: PIN prompts that never appeared, lost-PIN recovery, scene list import. |
| `f706b2e` | `PlayerInfoSheet.swift`, GlassCore `InfoSheetNavigation.swift` | Moves the focus engine refuses are carried out. |
| `d97e3b3` | `ContentFilterController.swift`, `PlayerViewModel.swift`, `Subtitles.swift`, `RemoteInput.swift`, `PlayerInfoSheet.swift`, `ContentFilterStore.swift`, GlassCore `SkipPlanner.swift`, both build configs | Review fixes: skip recovery, caption masking, lost-PIN lock, info sheet clicks. Builds can turn on the Glass account. |
| `3ec4cc4` | GlassCore `SkipPlanner.swift`, `PlayerViewModel.swift`, `codemagic.yaml` | A failed seek past a scene no longer blacks out the film before it. |
| `d333173` | `ContentFilterController.swift`, GlassCore `SkipPlanner.swift`, `FilterTimeline.swift`, `SubtitleFileParser.swift` | Review fixes: a failed rewind into a scene recovers on the same source, captions start with an early mute, slow add-on subtitles get a startup warning. |
| `fc23004` | `ContentFilterController.swift` | No false subtitle warning on a film that opens without dialogue. |

- [ ] Run Codemagic `glass-ipa` and `glass-tests`. Only the IPA build compiles the app.
- [ ] Phone PIN reset needs `SUPABASE_URL` and `SUPABASE_ANON_KEY` in the Codemagic `trakt` group (or the GitHub Actions secrets). Without them the build works but Forgot PIN? says it isn't configured.
- [ ] Settings: create a PIN, change the swearing level, import a list for a recent title, make one on TV, change its offset, reset the PIN from the phone.
- [ ] Info sheet: click and swipe Left/Right across the tabs and between the Audio and Subtitles columns; Up, Down, Menu and Select still work.
- [ ] Play a TrueHD Atmos film with the filter on. The Sonos app must still show Atmos before, during and after a mute.
- [ ] Skip into a listed scene, over it and back. The sound always returns.
- [ ] Image (PGS) subtitles are hidden while the filter is on, because they can't be masked.

## Stuck opens and lost Atmos, on `claude/dreamy-ritchie-wwjlj5`

Based on main `6a8ca55`. Owner-approved. **Not compiled**: written on Linux without Swift. [Draft PR #48](https://github.com/josiahschimmel/Glass/pull/48). Josiah starts the builds. The hybrid cache stays on, and AetherEngine, `LoadOptions` and `.render(.l512)` are unchanged.

| Commit | Files | Change |
| --- | --- | --- |
| `33a70fb` | `MediaCacheServer.swift`, `Diagnostics.swift`, GlassCore `CacheStall.swift`, `scripts/make-ipa.sh`, `project.yml`, `Config/Info.plist` | With diagnostics on, a watch outside the cache queue reports it while it is stuck and names the filesystem call. Calls over 250 ms are logged. The log names the build's commit. |
| `a795a11` | `MediaCacheServer.swift`, GlassCore `CacheFarReads.swift` | Index reads from the end of a film stay in memory (16 MB a session) instead of extending the cache file by the whole film. |
| `0e8745e` | `AetherPlaybackEngine.swift`, `PlayerInfoSheet.swift`, GlassCore `HDMIRecovery.swift` | If an Atmos-capable HDMI route drops during a load, stop the load, wait up to 8 s for its channels, then open again. No drop, no change. |
| `b3ec79d` | `MediaCacheServer.swift`, GlassCore `CacheReadRoute.swift` | Review fixes. A small read that is only partly cached fetches its missing end. A delayed side-fetch retry stops when its session is gone. |
| `6914b30` | `AetherPlaybackEngine.swift`, `PlaybackEngine.swift`, `PlayerViewModel.swift`, GlassCore `HDMIRecovery.swift` | Review fixes. Back ends the HDMI wait and Home restarts it. The wait is 8 s for HDMI, then 8 s for its channels. The second load must show a picture within 30 s. The system's own notice of the loss counts. |
| `fa1490b` | `MediaCacheServer.swift` | Second review. The queue watch stays on across a session change. An index read too big for memory is logged. |

What is known: the cache queue went silent for 45 s and 109 s in the December 26 capture, and in a third open that was relaunched before it recovered. The write at the end of the film is the best suspect, not proven. The HDMI loss was captured once; whether waiting brings all 32 channels back is what this build tests.

- [ ] Run Codemagic `glass-ipa` and `glass-tests`. Only the IPA build compiles the app.
- [ ] The log's first line shows this branch's commit.
- [ ] Open 10 large remuxes and switch source 5 times, capture on. Look for `QUEUE STUCK`, `SLOW STEP` and `holding …KB … in memory`.
- [ ] Skip an hour ahead soon after a film starts. That write still extends the file and could freeze the same way.
- [ ] Start TrueHD Atmos Dolby Vision films from the Home Screen. If HDMI drops, look for `[hdmi] dropped`, then `back` or `NOT back`, then `picture is back`, and check the Sonos app still shows Atmos.
- [ ] If HDMI drops, press Back during the wait: the film must not start behind the menu. Same with Home for 15 seconds, then return.
- [ ] Resume a film, switch audio, and pause during a load: unchanged.

Next, only if the log calls for it: `SLOW STEP write` on ordinary writes means moving cache writes to their own queue (it must be coordinated with session changes and hole punches). `NOT back` means the fix belongs in AetherEngine: `waitForSwitch` returns early when the TV already shows HDR headroom, so the film mounts during the mode switch.

## 0.22 (22) on `codex/glass-7.85.0-updates`

[Draft PR #47](https://github.com/josiahschimmel/Glass/pull/47) is stacked on #43 at `9c08145`. Josiah will start the builds and approve any merge. The app IDs and rear-speaker work are unchanged. Disk cache changes from #44 and #45 are outside this PR.

### Changes by commit

Player files are under `OrivioTV/Player`. Each GlassCore type below has a matching test file under `Packages/GlassCore/Tests/GlassCoreTests`.

| Commit | Files | Change |
| --- | --- | --- |
| `4cbbfcb` | `Packages/GlassPlayback/Package.swift`, `AGENTS.md`, `HANDOFF.md`, `project.yml`, `Glass.xcodeproj/project.pbxproj`, `codemagic.yaml` | Pin AetherEngine 7.85.0 at `7e0235f`, keep TrueHDObjectAudio and DolbyVisionFelCurves, bump both versions and export the resolved dependencies. |
| `d72e504` | `PlayerViewModel.swift`, `PictureInPicture.swift`, `Engine/PlaybackEngine.swift`, `Engine/AetherPlaybackEngine.swift`, `ForegroundRestore.swift`, `ForegroundRestoreTests.swift` | Restore paused, retain a pending Play, reopen once on throw and propagate PiP. Play immediately after the long-pause rewind. |
| `c7f69b6` | `PlayerViewModel.swift`, both engine files, `PlaybackPosition.swift`, `PlaybackPositionTests.swift` | Keep watched time for progress, credits and scrobbling. Use the requested target for failover. |
| `486f8ce` | `PlayerViewModel.swift`, both engine files, `SeekTracker.swift`, `SeekTrackerTests.swift` | Match seek IDs through deferred replay, rejection, supersession and late landing. |
| `d6ed5fb` | `Engine/AetherPlaybackEngine.swift` | Set subtitle advance to zero to avoid the second forward read. |
| `1247746` | `PlayerViewModel.swift`, `Engine/AetherPlaybackEngine.swift` | Apply saved Audio Sync before loading. |
| `f1e034f` | `Engine/AetherPlaybackEngine.swift` | Skip container attachments. |
| `16d2117` | `PlayerViewModel.swift`, both engine files, `SeekTracker.swift`, `SeekTrackerTests.swift` | After a stalled seek, accept two seconds of steady playback elsewhere. After 30 idle seconds, fail over at the wanted position. Pause, network loss, buffering and active recovery hold the timeout. |
| `36df4d7` | `PlayerViewModel.swift` | Give an early seek another 25 seconds for the first frame. The stalled seek has its own deadline. |
| `b58c1b7` | `PlayerViewModel.swift` | Restamp cache clocks on both notifications and start foreground restore on didBecomeActive. |
| `0372790` | `PlayerViewModel.swift` | Show the spinner while restoring, including when Play is pending. |
| `3642a4b` | `HANDOFF.md` | Record the 0.22 changes and outstanding checks. |
| [Cap stalled seek recovery at 60 seconds without clock movement](https://github.com/josiahschimmel/Glass/pull/47/commits) | `SeekTracker.swift`, `SeekTrackerTests.swift`, `PlayerViewModel.swift`, `HANDOFF.md` | Fail over at the requested position after 30 idle seconds or 60 seconds without motion even while buffering or reconnecting. Clock movement, pause and network loss restart both limits. |

### Open checks

- [ ] Builds and GlassCore tests are pending Josiah. Run Codemagic `glass-ipa` and `glass-tests` at the engine checkpoint `4cbbfcb` and at the updated PR head. Only the IPA build compiles the app.
- [ ] The `Package.resolved` commit is pending. Check AetherEngine and FFmpegBuild revisions in the Xcode-generated `$GLASS_BUILD_RESULTS/Package.resolved` before committing it at `Glass.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`. The checked-in file is stale.
- [ ] On Apple TV, test an early skip spanning the first-frame deadline. Check a late landing, playback resuming elsewhere, failover at the skip target after 30 idle seconds or 60 seconds of continuous buffering or reconnecting, and fresh deadlines after motion, pause or network loss.
- [ ] With hybrid cache on and off, try a Dolby Vision Atmos film, resume, long pause, repeated skips both ways, audio switching, Home and sleep while playing and paused, Play during restore and PiP through a source change.
- [ ] Check forced English PGS, a skip into an active line and −5 s subtitle timing. Start a film at 0:00 with negative Audio Sync and listen for the known missing first sound.

## Disk cache speed on `claude/disk-cache-speed`

Stacked on `claude/disk-cache-reliability` (#44). Owner-approved. Decisions live in GlassCore `CacheSpeed.swift` (`CacheSpeedTests`). Device checks pending.

1. **Rewind soon after a resume or skip.** At 30 s of road ahead (was 60) one connection fetches behind the playhead, nearest film first: 30 s back, then 2 min (`RewindFill`, `pickChunk`). It needs a second connection feeding the front, and stands down during the startup hold. Past 60 s the whole margin fills as before, now nearest first.
2. **Opening a film doesn't freeze the interface.** `beginSession` was a `q.sync` on the main actor. It now waits up to 50 ms. If `q` is still busy with the last film and the listener is up, it returns the URL at once and the session starts under that token when `q` gets to it (`CacheStartHandoff`). The engine's first request is accepted on `q` after that start.

The other speed items (4 connections for an early skip, real seeks only in visited places, current headers) are in #44.

Not changed: LoadOptions, the engine pin, the 4 GB floor, 429 back-off, redaction, off by default.

Device checks (capture on): resume at 1 h, wait 45 s, go back 30 s and 90 s (`hit` in `[cache] serve`); go from episode to episode 5 times and switch source 5 times (no freeze, playback starts, no jump to another source); wake the Apple TV from sleep and start a film.

## Disk cache reliability on `claude/disk-cache-reliability`

Stacked on `codex/v0.21-p0-p1-fixes` (#43). Owner-approved `MediaCacheServer` change: the hybrid disk cache stays and gets fixed, for instant skip and rewind. Still off by default. Decisions live in GlassCore `CacheReliability.swift` (`CacheReliabilityTests`). Device checks pending.

1. **Quiet is not dead.** `CacheDemandClock` times how long a waiting reader has had nothing, not how long ago the last write was. The first skip after a pause used to fail the session on the spot. It holds while the network path is down. The full-window wedge check uses the same clock, and `reapStalledWorkers` judges each worker by its own progress.
2. **A failure is not the end.** While a retry is booked (5, 15, 45 s), reads are relayed from the origin through the proxy (`startRelay`, ordered chunks on one shared session) instead of answered with a 307, which AetherEngine pins. A 307 is left for a cache that is not coming back, and no retry is booked after one. 60 s of healthy running resets the attempts.
3. **Rewinding before the window** (or before a mid-film resume point) moves the pool there like any seek. `CacheReadRoute.passThrough` is gone.
4. **Storage.** The budget leaves room for AetherEngine's own segments (up to 2 GiB) on top of the 4 GB floor. Pending hole punches and deleted cache files count as free. At the floor the window is trimmed and stays trimmed, and a film that fitted becomes a window instead of losing its file.
5. **Right file, right place.** Every 206 is checked against the known length and the requested start before a byte is written; a 200 of another length is refused.
6. **Speed.** A skip after the first frame ends the startup hold and opens up to 4 connections (429 limits still apply). The archive's visited places are real seeks only. Workers send the current request headers.

Not changed: LoadOptions, the engine pin, the 4 GB floor, `beginSession`'s `q.sync` on the main actor.

Device checks (capture on): pause 3 min then skip 30 min (no `SESSION FAILED`); resume at 1 h, rewind 10 min twice (second is `hit`); network off 20 s mid-film (recovers, cache used again); a 60 GB film to the end (no repeating `STORAGE FLOOR`); TrueHD Atmos and Dolby Vision still engage.

## 0.21 (21) on codex/v0.21-p0-p1-fixes — `09712b4`

- `.github/workflows/build-tvos-ipa.yml`, `project.yml`, `Glass.xcodeproj/project.pbxproj` — Trakt injection and release versions.
- `Lenient.swift`, `MetaModels.swift`, `TrackerSync.swift`, `StreamTraits.swift`, `StreamSearch.swift`, `PlayerViewModel+Flow.swift` — checked numbers and runtimes, flat 250 MiB floor.
- `PlayerViewModel.swift`, `StreamModels.swift`, `TraktService.swift` — seek ownership, first-frame recovery, direct link identity and refresh invalidation.
- `scripts/LenientNumberTests.swift` and `LinkFiltersTests.swift` cover numeric and filter regressions. Xcode CI and device checks pending.

## Polish 2 (first frame, skips, audio route, Atmos pick, cache 307s, prewarm, watchdogs, LoadOptions, episode numbering)

`codex/polish-2`, stacked on `codex/aetherengine-7.83.1` (#37). One commit per item; item 8 (LoadOptions) is last.

1. **First frame** (`9945423`): `AetherPlaybackEngine` announces `engineDidRenderFirstFrame` from the startup ladder's `.presenting` (`startupProgress.isComplete`), or, if that never comes, once state is `.playing` and the clock is 0.5 s past the start (GlassCore `FirstFrameGate`). `PlayerViewModel` no longer treats `.playing` as the first frame, so the 25 s first-frame watchdog runs and `MediaCacheServer.noteFirstFrame` follows the real first frame.
2. **Instant skip** (`56ae3f6`): the first arrow press seeks at once; presses within 0.65 s of the last add up into one follow-up seek (GlassCore `SkipRun`).
3. **Audio route** (`cda1767`): `AudioRoute.read` reads the route on a private utility queue and delivers it to the main actor; `start()` and route changes use it, and the Info sheet shows `vm.audioRoute` ("Reading…" until it lands).
4. **Within-language Atmos** (`5634b1a`): `AudioAtOpen.keepsEnginePick` keeps the engine's pick only if it is in the language pool and its `AudioTrackRank` tier is at least the pool's best; otherwise `AudioTrackSelection` picks (AC-3 first + DD+ Atmos → DD+ Atmos). A manual pick is never overridden.
5. **No mid-session 307s** (`bb090dd`, approved `MediaCacheServer` exception): AetherEngine pins a followed redirect for the whole session, so the startup-hold and behind-window 307s silently turned the cache off. During the hold a small uncovered read side-fetches and an open-ended one moves the single worker to it (`repositionForSeek(force:)`). A read behind the sliding window is relayed from the origin, uncached, in 4 MB chunks one ahead (`passThrough`). A 307 remains only for whole-session fail-open and logs `[cache] redirect (engine will pin origin)`. GlassCore `CacheReadRoute`, `PassThroughPlan`.
6. **Next-episode prewarm** (`1a830eb`): the next episode's search starts at max(Up Next trigger − 120 s, 85 % of the episode). When it completes, its top link, if debrid-cached, not marked downloading, not external, not rejected and with the hybrid cache off, is resolved and given to `AetherEngine.prewarm(url:httpHeaders:)` in a detached task; the advance opens that same resolution. Cancelled on Up Next cancel, source switch and teardown. Logs `[prewarm] retained=… declined=…` (no URL). GlassCore `PrewarmPolicy`.
7. **Medium bundle** (`d354e0a`): (a) no-bytes watchdog 12 s, and `[open] first bytes after … ms`; (b) `NetworkPathWatch` (NWPathMonitor): while the path is down the stall and no-bytes watchdogs wait instead of failing over; (c) failover and the next-episode pick treat a link marked as downloading as uncached (`StreamTraits.isUncached`); the next-episode pick also applies the link filters with the runtime size floor and puts uncached links last; (d) a 0.1 s subtitle timer while a subtitle is selected; (e) `exit()` skips the second scrobble stop for a finished title; (f) the stale PiP "Native engine" toast and `_ = kind` are gone.
8. **LoadOptions** (last commit, architect-approved, these three only): `vodStartsPromptly = true`, `boundsResumedHeadFetch = true`, `sourceTailPrefetchBytes = 512 KB`, each checked against 7.83.1. `vodSegmentDuration` is not set.
9. **Episode numbering follow-ups** (`80f1a43`): Trakt watched and playback rows go through a per-show `TrackerEpisodeMap` (Trakt's seasons vs the meta add-on's episodes, by date and title, stored a week in `trakt.episodeMaps.v1`), so a Trakt number lands in `tt…:S:E` only for that episode; pushes and removals go back in Trakt's numbers. Detail's TMDB stills, overviews and ratings are keyed by the meta video they belong to (`EpisodeNumbering.pairs`). Unsure stays unmapped.
10. **Audio badge** (owner-approved; replaces the 5 s badge guardrail): 15 s on screen, 50 pt semibold, padding 36/22, radius 24, top-left (top 60 to stay inside the safe area). Atmos badges (TrueHD Atmos and DD+ Atmos) show the codec, an Atmos mark, then the layout. The mark is Glass's own SwiftUI design (height arcs + "ATMOS" capsule), not Dolby's logo; the old double-D symbol is gone. `PlaybackBadges.Audio.codecText` / `layoutText`; `text` is unchanged and is the accessibility label.
11. **Setup-aware ranking** (owner-approved): Settings → Audio → Audio system (Auto/Atmos/Surround/Stereo, missing = Auto). Auto maps the off-main audio route (Atmos rendering → Atmos, HDMI with >= 6 channels → Surround, else Stereo). GlassCore `SetupProfile` feeds `StreamTraits.sourceScore`; Atmos is the old order. Display support comes from `AetherEngine.displayCapabilities`. `AudioSetup` / `SetupState` hold the profile; Sources re-ranks on a route change; Settings and the Info sheet show it.

## AetherEngine 7.83.1

`codex/aetherengine-7.83.1`, stacked on `codex/source-polish`. Architect-approved: the exact pin in `Packages/GlassPlayback/Package.swift` moves from `7.83.0` to `7.83.1` ([`83ca751`](https://github.com/superuser404notfound/AetherEngine/tree/83ca75107dd41c6925bcefb479accccac3ded7d7), [release](https://github.com/superuser404notfound/AetherEngine/releases/tag/7.83.1)). LibTrueHD stays `3.2.1` (AetherEngine's own requirement is unchanged). `Package.resolved` is untouched. Build only after #35 passes device testing.

- No API changes forced a fix: between the tags the only public change is `AetherEngine.version`. AetherEngine's `Package.swift` and trait names are unchanged.
- PR #1282: after a seek onto cached video the producer restarts at the gap after the cached band, so playback no longer freezes about 50 s later or refetches the band.
- AE#1284: on tvOS, a `pause` that arrives while paused during the Atmos silent stream's 60 s grace is performed as `play` and reaches `nowPlayingCommandInterceptor` as `.play`; Glass's handler already resumes on `.play` when paused.
- AE#1281: a `#1281 subtitle decoder refused` diagnostic line (no behaviour change).

## Source polish (ranking, 1440p, subtitle dedupe, redaction, episode numbering)

`codex/source-polish`, stacked on `codex/playback-start` (#35).

- **Ranking**: `StreamTraits.audioScore` follows `AudioTrackRank`: TrueHD Atmos 40 > E-AC-3 Atmos 30 > "Atmos" with no codec named 25 > TrueHD 20 > E-AC-3 10 > DTS-only 5 > other 0. It was DD+ +15, TrueHD +10, Atmos +20, so DD+ Atmos beat TrueHD Atmos. The 4K size band is 8–70 GB (was 60). `useAIOStreamsOrder`'s default is unchanged.
- **1440p**: "1440p"/"1440P" and "2K" are `resolution == "1440p"` (`resolutionValue` 1440), with a 1440p tier in Sources between 4K and 1080p (after 720p on low-power boxes) and a 3–25 GB size band. S2 still holds.
- **Subtitles**: `SubtitleController.rebuild` folds add-on rows with `SubtitleDedupe` (language + same URL, normalized label, or OpenSubtitles file number), first add-on wins. `AddonSubtitle.label` is decoded when an add-on sends one.
- **Redaction**: `PlaybackLog.redact` (every Diagnostics line) also removes Location headers, host/path URLs with no scheme, bare `/stremio/…` paths, query values of 32+ characters and 32+ character key/base64 runs with letters and digits. `LogSecrets.fragments` registers each playback URL and every installed add-on's manifest URL with `EngineLog` whole and in parts (`ProbeGate.updateManifests`).
- **Episode numbering**: search (#32) is safe: results carry IMDb ids, and Detail's episodes come from the meta add-on. Two paths could glue TMDB numbers to an IMDb id and are fixed:
  - `TMDBService.episodes` (used when the meta add-on sends no episodes) built `tt…:S:E` from TMDB numbers; it now builds `tmdb:<show>:S:E`.
  - `StreamSearch` rewrote a `tmdb:` episode as `tt…:S:E` with TMDB numbers; `StreamSearch.streamID` now maps it to the meta add-on's own episode by air date and title (`EpisodeNumbering`) or keeps the `tmdb:` id. Subtitle requests use the same id.
  - Not changed (reported): Trakt rows (`TrackerSync.playback`, history) use Trakt's numbering in `tt…:S:E`; Detail's TMDB enrichment (stills, ratings) is keyed by episode number, so a double-episode season can show the neighbour's still or rating.

## Playback start (P1, P2, P4-P8, audio at open, hybrid cache, failover, seek diagnostics)

`codex/playback-start`, stacked on `codex/audit-sync`. Fourth of four stacked PRs; the one Grok builds.

- **P5**: between items `PlaybackEngine.stop(resetDisplayCriteria: false)` keeps the TV's display mode; the real exit (teardown) still calls `stop()`, which resets it.
- **P1**: `ChapterNames.isCredits` (GlassCore): only real credit/outro chapter names ("End Credits", "Credits", "Outro", "ED", "NCED2"); "Post-Credits Scene", "Opening Credits", "Mid-credits" are not credits.
- **P2**: `switchSource(..., manual:)`; a failed manual pick keeps the current link playing and shows "That source didn't open" (`SourceSwitchFailure`). Automatic failover is unchanged.
- **P4**: `appWillResign` keeps the error, Up Next, Still Watching and post-play cards.
- **P6**: `PlayerPresenter.dismissForDeepLink()` runs the normal `exit()` (progress, scrobble, teardown) and waits for it before a deep link routes.
- **P7**: the tick publishes `bufferedTime` only on a change of 1 s or more; subtitles draw in `SubtitleOverlay`, which observes `SubtitleController` alone. `VideoHost` re-applies gravity/transform only when an input changed.
- **P8**: `SubtitleTextDecoder` reads UTF-8 (with or without BOM), UTF-16 LE/BE (BOM or BOM-less), then Latin-1.
- **Audio at open**: `AetherPlaybackEngine.preferredAudioLanguages` -> `LoadOptions.preferredAudioLanguages` (the only LoadOptions change). Set from settings + `PlaybackMemory` before `start` (`AudioAtOpen`). The post-ready policy keeps the engine's pick when it is an acceptable track (no reload). `AudioTrackRank` untouched.
- **Hybrid cache** (`MediaCacheServer`): default OFF, "Disk cache" settings group footer says Experimental. Existing installs keep their stored value.
  - `bytes=-N` answers 206 with the last N bytes (`ByteRangeRequest`).
  - Startup hold: armed on a new session and same-origin re-entry; released 4 s after the first frame (`noteFirstFrame`, from `engineDidRenderFirstFrame` on the proxy route) or a 60 s failsafe. While held: pool limit 1; an uncovered read outside every worker's `pendingSegment` gets a 307 to `fetchURL` before any header; no side fetch, seek jump, preemption, ramp or throttled retry. After release the pool starts at 2.
  - `sendRedirect` targets `fetchURL` (`resolvedOrigin ?? origin`); a resolved CDN URL is registered with `EngineLog.registerSecret`.
  - Rewind margin: once the burst is in, `keepBehindBytes` behind `liveReadAnchor()` is fetched before filling forward.
  - Seek jumps start with `frontierChunkBytes` (2 MB). A read's first chunks: 512 KB, 2 MB, then 8 MB (`ServeChunkRamp`).
  - Side-fetch 429/503 -> `noteOriginThrottled` (the pool's ceiling logic), retried after `throttledUntil`.
  - Not changed: no persistence across sessions, free-space/slack/eviction, `sessionSwapPending`.
- **Failover**: 8 s with no source bytes during open (`SourceByteState`, from AetherEngine's `.sourceOpened` checkpoint) fails over; 30 s no-ready stays as the backstop.
- **Diagnostics** (release builds, capture on): `[seek] #n from= target= ms= route=proxy|direct`; `[cache] serve start=…MB hit|partial|miss firstByteMs=… waitedForNetwork=yes|no [seek=#n]` (seek-tagged lines are not capped); `[cache] seek-jump segment at …MB first byte …ms`; `[watchdog] no bytes`.

## Sync audit (SY1, SY1b, T2, T6, B1-B4)

`codex/audit-sync`, stacked on `codex/audit-sources`. Third of four stacked PRs. T1 and T7 shipped in #31.

- **SY1 / SY1b**: `SettingsStore.applyRemote` and `AddonManager.applyRemote` return early when the account's value equals what is here (`RemoteApply`, GlassCore). Add-ons compare URL, order and enabled; installed manifests are kept and placeholders still refresh.
- **T2**: `TraktLedgers.history` (per profile, `trakt.historySent.v1.pN`) remembers each watched mark Trakt accepted, by id and watch time (`TraktHistoryLedger`). A mark Trakt never lists back is POSTed once; a re-watch (new time) goes again.
- **T6**: `TraktLedgers.watchlist` holds the Trakt watchlist last seen. A title that was there and is gone was removed on trakt.tv: it is removed from Library (a normal removal, so the account hears) instead of POSTed back. `TraktLedgers.ratings` holds the ratings both sides last agreed: a rating changed or removed on trakt.tv while the local one is unchanged is taken from Trakt; one changed here goes up (`TraktWatchlistMerge`, `TraktRatingsMerge`). First pass after the update: old behaviour, nothing taken for a removal. Ledgers clear when the profile's Trakt account changes.
- **B1**: `ProgressStore.applyRemote(_:isFullSnapshot:)`; Restore Backup passes false, so no Continue Watching row is deleted or pushed as deleted (`ProgressSnapshot.rowsToDrop`).
- **B2**: the Local Backup footer and export sheet say the file includes add-on links (the AIOStreams link opens that setup) and no passwords, account tokens or TMDB key.
- **B3**: `ProfileStore.verifyPIN` fails closed for a lock with no local hash (`ProfilePIN`); it used to accept any PIN and push it as the account PIN. No screen calls it today.
- **B4**: deleting a profile runs `Persistence.removeProfileData` (2 s later on the write queue): every `orivio.*.pN` preference, spilled blob and Home catalog cache for it. Unscoped and legacy profile-1 keys stay.

## Sources audit (S1, S2)

`codex/audit-sources`, stacked on `codex/search-live-results`. Second of four stacked PRs.

- **S1**: `LinkSizeFloor` (GlassCore) replaces the flat 250 MB floor in `passesLinkFilters`: ~2 MB/min of runtime, 40 MB minimum, 250 MB maximum; unknown-runtime episodes 50 MB, unknown-runtime movies 250 MB. `StreamSearch.minimumLinkSize` feeds the Sources list, `AutoSelect.Context` and Detail's preview. When the filters hide every link, Sources shows a focusable "Your link filters hide all N links" row that shows them for this title.
- **S2**: `StreamTraits` treats "UHD" next to an explicit 1080p/1080i/720p as that resolution; "2160p"/"4k" and "UHD" alone stay 4K.

## Search live results

`codex/search-live-results`, stacked on `codex/enable-trakt` (#31). First of four stacked PRs (search, sources, sync, playback start).

- Search asks TMDB directly when a key is set (`TMDBService.searchTitles`: search/movie + search/tv, IMDb ids via external_ids in parallel, 2 s cap; unresolved keep `tmdb:`). Cinemeta (`AddonClient.cinemetaSearch`) is the only fallback, when TMDB is off, errors or passes 6 s (`SearchSourceChain`, GlassCore). No other add-on catalog is asked.
- `PredictiveSearchSession` delivers `.pending` at once for 2+ characters, drops stale generations, never caches a failure and delivers `.failed`, which shows "Couldn't reach search, try again" with Try Again. `SearchModel.Phase` drives the results pane.
- Diagnostics: `[search] chars=N source=tmdb|cinemeta|none … ms=… tmdb=… cinemeta=…`.
- Keyboard/focus code from #30, the 300 ms debounce and the 2-character minimum are unchanged.

## Trakt on

`codex/enable-trakt` (#31) from `main` at `d578dab` (#30). Third of the three UI PRs.

1. **Keys from Codemagic** (`abc9f3f`). `glass-ipa` references the environment group `trakt`; after `cp Secrets.example.swift OrivioTV/Secrets.swift` a step writes the secure variables `TRAKT_CLIENT_ID` and `TRAKT_CLIENT_SECRET` into `traktClientID` / `traktClientSecret`. It prints only which names it filled. Unset: left blank, build continues, Trakt stays off. The group must exist in Codemagic (Teams → Environment variables) with both variables marked secure. `.github/` is unchanged, so GitHub Actions IPAs have no Trakt.
2. **T1, resume point** (`e26ce37`). `ProgressStore.mergeFromTracker` now goes through `TrackerProgressMerge` (GlassCore). A local row keeps its resume seconds, duration and art unless Trakt's row is newer and more than 2 % away from it (progress made on another device); then Trakt's fraction is applied to the local duration. With no local row, Trakt's row is used unless a removal here is newer. Before, our own scrobble's echo (`paused_at` a moment after our save) replaced the exact resume point with Trakt runtime × percentage and dropped the logo, background, episode title and thumbnail.
3. **T7, token refresh** (`c684d0e`). Network errors are retried twice (1 s, 3 s). Only a 400/401 from `/oauth/token` (`TraktRefreshFailure`) sets `needsReconnect`; other failures keep the session, use the current token while it is valid and try again a minute later. A 401 from an API call still means signed out.
4. **auth.trakt.tv, optional client secret** (last Trakt commit). OAuth calls (`/oauth/device/code`, `/oauth/device/token`, `/oauth/token` refresh) go to `https://auth.trakt.tv`, which Trakt enforces from February 1, 2027 (trakt/trakt-api discussion #1031); every other call stays on `https://api.trakt.tv`. `client_secret` is sent only when `Secrets.traktClientSecret` is non-empty, since Trakt no longer issues one to new apps. `redirect_uri` stays in the refresh body: the current docs don't list the refresh fields and the old reference required it. `verification_url` comes from the device-code response (`https://trakt.tv/activate` only if it is missing).

GlassCore tests: 121 pass on Linux (6 new in `SyncStateTests`).
## Search keyboard focus

`codex/fix-search-keyboard-focus` (#30) from `main` at `e69b99e` (#29). Second of the three UI PRs.

Bug: on Search's grid keyboard, Left from the fifth column (5/T/G/B) did nothing, and Back did nothing on most keys (sidebar style, the default).

1. **Left** (`c49e911`, `RootView` `sidebarChrome`). The closed sidebar is parked with `.offset(x: -480)`, but its `.focusSection()` and `.defaultFocus` came after the offset. `.offset` moves only the drawing, not the frame later modifiers see, so the closed panel's focus area stayed at x 0–420 over every page (40 padding + 340 panel + 40) and took Left moves aimed into it. The keyboard's keys are 64 pt at a 76 pt pitch from x 72, so column 5 is the first that starts inside that strip (x 376); column 6 starts at 452 and still reached column 5. The focus section and default now go before the offset.
2. **Back, and a fallback for Left** (`92da48e`). `backAtRoot` opens the sidebar only when focus passes `focusedAtPageEdge` (x <= 180, so keyboard columns 1–2). Its special case `FocusProbe.focusedInSystemSearch` was for the old `.searchable` keyboard and matched nothing once the grid keyboard replaced it (e0bbf1f); it is removed. Search now registers its keyboard with `PageMenuRouter`, like Settings' categories and Library's sections: Left/Back out of the results lands on the last key used, Back from any key opens the sidebar, and a Left the focus engine still refuses inside the keyboard steps one key left (`PageMenuRouter.stepLeft`), so only the first column's Left reaches the nav. The keyboard layout is unchanged.

Not reproduced in the simulator (no Mac here): the cause comes from the code, the layout arithmetic and the history. To confirm, run with `-tab search -traceFocus` and press Left from T before and after `c49e911`.

## First launch, profiles and icon

`codex/ui-first-launch-profiles-icon` from `main` at `353f175` (#28). First of three UI PRs that go before the held audit branches.

1. **No welcome screen** (`3e2813f`). `Screens/Onboarding/WelcomeFlow.swift` drops the welcome and QR sign-in steps (accounts need Supabase secrets this build doesn't have). A fresh install opens on the AIOStreams step; `onboarding.completed.v1` still shows it once.
2. **AIOStreams step** (`000aeac`). Title, one URL field, Paste from Phone and Save. No paragraph, no Skip; an empty Save asks for the URL.
3. **Profiles out of the UI** (`cdbc7ff`). Removed: the "Who's watching?" gate (`RootView` `.gate`, `ProfileStore.needsGateAtLaunch`, `-profileGateDemo`), the nav's profile header, Switch Profile card and Add Profile (`NavChrome.swift`: sidebar, rail, top bar), Settings → Profiles and the PIN pad. `Screens/Profiles/ProfileGateView.swift` and `Screens/Settings/ProfileSettingsPages.swift` are deleted (pbxproj updated; `project.yml` globs `OrivioTV`). Kept: `ProfileStore` and the active profile, `ProfileScope.current`, per-profile keys and cache names, all profile data on disk. The nav header now reads "Glass" and the clock and takes no focus.
4. **Icon and Top Shelf** (`b0fe1fe`). Twelve PNGs replaced at the same names and sizes; `Contents.json` unchanged.

Not compiled here (no Xcode on Linux): the Codemagic `glass-ipa` build is the compile check.

## AetherEngine 7.83.0

`codex/aetherengine-7.83.0` from `main` at `fd88958` (#27). Architect-approved: the exact pin in `Packages/GlassPlayback/Package.swift` moves from `7.82.0` to `7.83.0` ([`d32ebee`](https://github.com/superuser404notfound/AetherEngine/tree/d32ebee2efa25a607039a3432cd42571bb85a8b8), [release notes](https://github.com/superuser404notfound/AetherEngine/blob/7.83.0/CHANGELOG.md)). `Package.resolved` is untouched.

- No Glass code changes were needed. Traits (`TrueHDObjectAudio`, `DolbyVisionFelCurves`), the tvOS 17.4 floor, swift-tools 6.1 and the LibTrueHD requirement (3.2.1, up to next minor) are unchanged; FFmpegBuild's floor rises from 4.1.0 to 4.1.3. No public declaration Glass uses was removed or changed. The only changed public enums (`RecordingFailure` gained `lookbackUnavailable`; `ScanStop` and `VideoProjection` are new) are unused in Glass, and Glass adopts none of AE's public protocols.
- `AGENTS.md`, `project.yml` and the setup note below name the new pin. Older notes that cite 7.82.0 line numbers stay as written.
- Merged since the Dec 14 brief: #24 Codemagic, #22 sources reliability, #23 HDMI output, #25 SIMKL/MDBList removal, #26 sync cadence, #27 play start. Their sections below are kept for reference.

Device checks before acceptance (roll back to 7.82.0 if Atmos or Dolby Vision regresses):

1. TrueHD Atmos: the Sonos app shows Dolby Atmos, the up-firing speakers are audible and the HDMI output row reads Dolby Atmos.
2. DTS-HD MA: pause about 3 minutes in, seek back to 0:10; playback resumes in under 2 s. Repeat while playing.
3. A long plain TrueHD 7.1 film: lip sync still holds in the last 10 minutes.
4. A DD+ 5.1 remux without Atmos: no Atmos badge.
5. A Dolby Vision Profile 7 FEL title: the TV enters Dolby Vision and the picture is correct.
6. Resume a remote MKV mid-film: time to first frame is no worse than on 7.82.0.

## Sources reliability

[PR #22](https://github.com/josiahschimmel/Glass/pull/22) on `codex/sources-reliability-ci-retry` from `main` at `cf2a514` (#19). Leave unmerged for review. Line numbers in this section refer to `eee1a25`. App paths start at `OrivioTV/`, core paths at `Packages/GlassCore/Sources/GlassCore/` and tests at `Packages/GlassCore/Tests/GlassCoreTests/`.

1. **Optional AIOStreams order** (`ef926b7`). Settings → Playback → Sources → Use AIOStreams order defaults off, including for older profiles. The playable index drives the opt-in order. Score weights, eligibility, resolution groups and caps stay intact. Both modes break ties by arrival.
   - App settings and entries in `Core/Stores/SettingsModels.swift:184–187`, `Screens/Settings/SettingsPages.swift:282–292` and `Core/Models/StreamModels.swift:108–135,198–200`. Lists, automatic picks and resume matches in `Core/Sources/StreamSearch.swift:159–162,254–298,320–379`. See also `Screens/Detail/DetailModel.swift:174–176` and `Player/PlayerViewModel+Flow.swift:174–190` for preview and episode ranking.
   - Core filters and ranking in `StreamTraits.swift:202–265`. Tests in `SourceRankingTests.swift:4–48` and `StreamTraitsTests.swift:16–24`.
2. **Same-resolution failover** (`71e43c1`). Prefer the same add-on with matching resolution, then its other links, matching resolution elsewhere and finally the rest. Unknown quality gives no preference. Rank within each group, skip rejected links and defer uncached torrents until all ready groups are exhausted.
   - App wiring in `Player/PlayerViewModel.swift:480–483` and `Core/Sources/StreamSearch.swift:381–388`. Core groups in `StreamTraits.swift:267–284`. Tests in `SourceFailoverTests.swift:4–43`.
3. **One transient GET retry** (`6331d0e`). Only manifest, catalog, metadata and stream reads opt in. Retry HTTP 429/502/503/504 or a lost connection, failed connect, missing host or DNS lookup failure. Wait 0.5 seconds by default, honor Retry-After up to two seconds, and log only the numeric code. Cancellation during backoff prevents a second request. Both stream attempts share the original search deadline.
   - App calls in `Core/Networking/AddonClient.swift:58–66,83–89,101–106,117–122`, transport in `Core/Networking/HTTP.swift:77–123` and deadline in `Core/Sources/StreamSearch.swift:135–137`. Core policy in `AddonRetry.swift:3–31`. Tests in `AddonRetryTests.swift:4–39`.
4. **Manifest refresh** (`eee1a25`). Check the configured stream manifest on load and foreground. Persist the attempt time and URL digest per storage profile for a ten-minute cooldown, separate from the 60-second placeholder throttle. Only save a changed, valid, same-ID response if the original profile, URL and manifest still match. Save without marking sync dirty. Home now compares catalog type, ID and name in order.
   - App lifecycle and storage in `App/RootView.swift:86–90` and `Core/Stores/AddonManager.swift:15–43,172–227`. Home fingerprint in `Screens/Home/HomeModel.swift:171–180`. Core decisions in `ManifestRefresh.swift:3–18`. Tests in `ManifestRefreshTests.swift:4–34`.
   - When a profile shares the primary profile’s add-ons, the `usesPrimaryProfile` property’s `didSet` in `Core/Stores/AddonManager.swift:15–18` reloads them once at launch, fixing a bug that left the profile using its own add-ons.

Local Swift 6.1.2 on Linux passed all 103 GlassCore tests. Isolated Swift checks covered older settings, source selection, cancellation during retry and manifest refresh across profiles. The tvOS build and device checks are separate.

## Awaiting architect approval

[PR #18](https://github.com/josiahschimmel/Glass/pull/18) merged as [`637e37f`](https://github.com/josiahschimmel/Glass/commit/637e37f68d6ce220f4c01ec85522a91286898dc7). [Main CI](https://github.com/josiahschimmel/Glass/actions/runs/49162094821) passed both jobs and uploaded the unsigned IPA. Items 6–12 are proposals only. Glass line numbers refer to that commit. **AE** refers to [AetherEngine 7.82.0](https://github.com/superuser404notfound/AetherEngine/tree/422784f7f1309129537f307decddb29acb093062).

### `codex/play-start` · based on `cf2a514`

Sources can claim a running search or a usable result completed less than 30 minutes ago, once and only for an exact target match. Continue Watching starts a lookup after 700 ms of settled focus and cancels unclaimed work on focus loss. Ranking and auto-selection are unchanged. On Apple TV, check fast focus moves, resume, Start Over and switching episodes while a preview is loading.

### `codex/remove-simkl-mdblist` · based on `cf2a514`

Removed SIMKL and MDBList services, stores and UI. Old settings and backups ignore retired fields. Account v2 preserves those two opaque fields for older readers. Verify Trakt, TMDB, account sync and importing an older backup on tvOS.

**Debrid and torrent paths retained** (line numbers on this branch, relative to `OrivioTV/`)

| Files | Use with one AIOStreams manifest |
| --- | --- |
| `Core/Stores/SettingsModels.swift:238–280`, `Core/Stores/SettingsStores.swift:73–82`, `App/AppStores.swift:19–20,36,50,70–71` | DebridStore holds profile keys. TorrentSettingsStore holds device settings and defaults to disabled. Creation, profile reload for Debrid, saving and environment injection run independently of manifest count. |
| `Core/Sync/OrivioSync.swift:609,632,720,731–743,760,793–814`, `Core/Persistence/LocalBackup.swift:32,87` | Account sync transfers torrent settings and separately handles provider credentials. Backup exports and restores torrent settings only of these two stores. Existing settings can therefore be present without a sign-in UI. |
| `Core/Models/StreamModels.swift:80–82`, `Core/Sources/StreamSearch.swift:160,265,316,327,371,390`, `Screens/Sources/StreamsView.swift:189,506` | Hash-only streams can reach the list. Auto-selection checks Debrid keys or torrent enablement at line 316. Cached filters, failover ordering and the UI also inspect torrent status. |
| `Core/Sources/StreamResolver.swift:15–41`, `Core/Services/DebridService.swift:28–68,109,182,232,288,323` | Direct URLs bypass both. For a hash-only stream with keys, DebridService tries configured providers and picks a file. Without keys, an enabled TorrServer can resolve it using the stored server URL. Otherwise resolution fails. |

### `codex/sync-cadence-after-removal`

Stacked on `codex/remove-simkl-mdblist` (`9dd50fe`), which merged as #25 (`c866552`). Trakt is the only tracker here. Settings → Sync Now still pulls only the account.

`SyncHub` and GlassCore’s `SyncCadence` replace playback polling with a 600-second idle account cadence. Launch and foreground keep the 15-second floor and 1.5/3-second delay. Closing the last full-screen or parked player schedules one account and tracker pass eight seconds later, allowing HDMI and Home to settle. Restarting playback during the delay cancels the pending pass. Debounced pushes and scrobbling are unchanged. Verify foreground, PiP restore, PiP close and rapid player replacement on tvOS.

### Review note for the separate `codex/play-start` branch

The split at `e39b61f` and `fe24b81` preserves the tree of `5f1b0c6`. On Continue Watching cards, Start Over now checks `allowsActions`. After 0.7 seconds of settled focus, Glass starts a full add-on search. Moving focus away cancels it unless Sources has claimed it.

### `codex/codemagic-backup` · based on `cf2a514`

`codemagic.yaml` adds manual `glass-ipa` and `glass-tests` workflows on Mac mini M2 with Xcode 27.2. The IPA uses the example configuration and existing unsigned build script. Tests use the GitHub job’s simulator selection and build flags. Codemagic collects the build logs and result bundle from `artifacts/GlassBuild` and the test log and result bundle from `artifacts/GlassTests`, including any files produced before a failure. Verify image availability and artifact downloads on Codemagic before adopting this fallback.

### Player PR 2 — audio and startup

Requires Grok’s approval before implementation and a listening test on the Apple TV 4K (3rd generation, tvOS 27) with the Sonos Arc 5.1.2 before acceptance.

**6. Offer a lossless audio bridge in Settings → Playback**

Add a default-off toggle in `OrivioTV/Core/Stores/SettingsModels.swift:198–207` and `OrivioTV/Screens/Settings/SettingsPages.swift:302–305`. Pass the choice through `OrivioTV/Player/PlayerViewModel.swift:276` to `OrivioTV/Player/Engine/AetherPlaybackEngine.swift:37–38,267–280`. Set `options.audioBridgeMode = .lossless` only when enabled. Preserve TrueHD Atmos rendering and DD+ Atmos stream copy.

- **Evidence.** AE `Sources/AetherEngine/PlayerState.swift:847–860,1596` and `Sources/AetherEngine/Audio/AudioBridge.swift:15–32,66–74,93–111`. For bridged multichannel DTS, DTS-HD MA and non-Atmos TrueHD, the default `.surroundCompat` re-encodes to E-AC-3 at 128 kbps per channel (768 kbps for 5.1) and folds 7.1 to 5.1. Stereo already takes the lossless path.
- **Risk and verification.** The lossless bridge uses FLAC or PCM and needs multichannel LPCM support. Legacy ARC can fall back to stereo. CI should build both settings paths and test old settings with the key absent. On eARC, compare both modes with 5.1 and 7.1 channel identification clips. Check the Sonos input, dialogue, surrounds and sync. Do not infer 7.1 output from the source.

**7. Rank eligible audio tracks within the preferred language**

Carry `TrackInfo.profile`, `isDTSX`, `isCommentary` and `isVisualImpaired` from AE `Sources/AetherEngine/PlayerState.swift:2034–2065,2088–2091` through `OrivioTV/Player/Engine/AetherPlaybackEngine.swift:348–357` into `EngineTrack` in `OrivioTV/Player/Engine/PlaybackEngine.swift:56–66`. Exclude commentary and audio description before building automatic language pools in `OrivioTV/Player/PlayerViewModel.swift:715–733`. Keep manual selection available at lines 698–703.

- **Proposed order.** TrueHD Atmos > DTS:X (only with item 8) > DD+ Atmos > lossless (only with item 6 enabled) > DD+ > remaining tracks. Use the profile to distinguish DTS-HD MA from DTS core.
- **Risk and verification.** Missing profiles and late confirmations can cause unwanted switches. In `Packages/GlassCore/Sources/GlassCore/AudioTrackRank.swift:3–42`, update the tier comparison and the hard-coded TrueHD Atmos tier together. Extend `Packages/GlassCore/Tests/GlassCoreTests/AudioTrackRankTests.swift:4–57` for both switches, exclusions, empty eligible pools, ties, late confirmation and manual override. On device, switch tracks manually and confirm the choice sticks.

**8. Consider the optional `DTSXObjectAudio` trait**

If approved, add the trait alongside the existing traits in `Packages/GlassPlayback/Package.swift:17–21`. No new package, pin change or `Package.resolved` edit. AE `Package.swift:28–43` describes the bundled decoder and warns that integrators are responsible for any third-party patent licensing. AE `Sources/AetherEngine/PlayerState.swift:853–867` defaults `rendersDTSXObjectAudio` to true. Glass already requests `.render(.l512)` in `OrivioTV/Player/Engine/AetherPlaybackEngine.swift:268`.

- **Risk and verification.** Review licensing and the possibility of a channel-only fallback. CI should verify the unsigned app links with unchanged pins and run the ranking tests. On device, compare a known DTS:X height sequence with plain DTS-HD MA and recheck TrueHD Atmos. A DTS:X profile alone cannot prove height rendering.

**9. Choose the first audio language at load and skip Matroska attachments**

Feed the saved language and remembered fallback into `options.preferredAudioLanguages` in priority order and set `options.skipsContainerAttachments = true`. See `OrivioTV/Core/Stores/SettingsModels.swift:207`, `OrivioTV/Screens/Settings/SettingsPages.swift:323–325`, `OrivioTV/Player/PlayerViewModel.swift:276,715–728` and `OrivioTV/Player/Engine/AetherPlaybackEngine.swift:267–280`.

- **Evidence.** AE `Sources/AetherEngine/PlayerState.swift:1255–1271,1286–1287,1633–1636` and `Sources/AetherEngine/AetherEngine.swift:6344–6364`. The initial probe can select the language. Matroska attachments normally load after first frame, so skipping them can save reads without necessarily improving startup.
- **Risk and verification.** Initial selection can disagree with item 7. Embedded ASS fonts and cover art become unavailable. CI should test language ordering and missing preferences. On device, check first audible language, subsequent switches, styled English subtitles and artwork. Compare first-frame timings and additional reads on the same file.

### CI PR 3 — workflow proposals

Requires Grok’s approval for `.github/` changes. References point to existing integration sites. New jobs have no line numbers yet.

**10. Add an independent tvOS simulator smoke job**

Leave both existing jobs intact in `.github/workflows/build-tvos-ipa.yml:9–39,43–98`. Reuse the simulator selection approach at lines 57–80. Run the Debug `Glass` scheme’s `GlassUITests/RemoteScriptTests/testRunScript` (`Glass.xcodeproj/xcshareddata/xcschemes/Glass.xcscheme:40–70`). Supply `TEST_RUNNER_REMOTE_SCRIPT_TEXT` and pipe-separated `TEST_RUNNER_REMOTE_ARGS` using `-skipWelcome`, `-playTest` and a public sample URL only. See `OrivioTVUITests/RemoteScriptTests.swift:3–30,56–64` and `OrivioTV/App/RootView.swift:99–108,117–137`.

- **Risk and verification.** Network timing can make this flaky. A missing script skips the test and remote presses alone do not assert playback. In CI require an executed test, capture launch, pause/resume and exit screenshots in the result bundle, and review them for player and return-to-Home state. Never use account credentials or private streams. HDMI and audio still need hardware.

**11. Run Periphery on manual dispatch only**

Use `workflow_dispatch` as the sole trigger for a separate report workflow. The current workflow also runs on pushes and PRs (`.github/workflows/build-tvos-ipa.yml:3–7`). Use the app, extension and test targets in `project.yml:25–35,121–128,157–182` and the artifact pattern at `.github/workflows/build-tvos-ipa.yml:26–31`.

- **Risk and verification.** SwiftUI entry points and cross-target references can produce false positives. Dispatch once, download the findings artifact and spot-check known live symbols. Confirm ordinary pushes and PRs do not launch the scan. Findings are advisory and authorize no deletions. CI only.

**12. Resolve the Node 20 deprecation warning**

[GitHub’s build annotation](https://github.com/josiahschimmel/Glass/actions/runs/49162094821/job/151233141327) reports forced Node 24 execution for `actions/checkout@v4` and `actions/upload-artifact@v4`. Review upgrades to versions targeting Node 24 at `.github/workflows/build-tvos-ipa.yml:14,48` (checkout) and lines 27, 35 and 94 (uploads). Keep runner, signing flags and job behavior unchanged.

- **Risk and verification.** New action versions may change checkout credentials or artifact handling. In CI confirm the warning disappears, both jobs pass, the unsigned IPA downloads and a controlled failing test still uploads diagnostics. No listening test required.

### Open questions for the architect

- Should **Use AIOStreams order** become the default?
- Should Glass score TrueHD above DD+ to align with item 7’s proposed audio order? `Packages/GlassCore/Sources/GlassCore/StreamTraits.swift:183` gives DD+ 15 points and TrueHD 10.
- May Sources reuse a finished Detail preview search or a Continue Watching prefetch for up to ten minutes? S02 currently requires a fresh lookup after completion. Up Next already reuses eligible completed searches for up to 30 minutes.
- If the hybrid-cache A/B favors direct loading, should Glass call `AetherEngine.prewarm(url:)` for the Up Next pick during credits and for the resume link? AE 7.82.0 documents exact URL and header requirements in `Sources/AetherEngine/AetherEngine+Prewarm.swift:62–78`.
- Is the proposed item 7 order right, including the conditional lossless tier? Should item 8 enable DTS:X?
- On December 13, four PR #18 attempts were cancelled with “not acquired by Runner of type hosted” ([two attempts](https://github.com/josiahschimmel/Glass/actions/runs/49135335608), [third](https://github.com/josiahschimmel/Glass/actions/runs/49142974539), [fourth](https://github.com/josiahschimmel/Glass/actions/runs/49145957622/attempts/1)). The [retry passed](https://github.com/josiahschimmel/Glass/actions/runs/49145957622/attempts/2). Keep `xcode-27` and retry manually, or add a fallback?
- Simplify the remaining Live TV references or leave them alone?
  - `AetherPlaybackEngine(isLive:)` always receives false (`OrivioTV/Player/PlayerViewModel.swift:276`, `OrivioTV/Player/Engine/AetherPlaybackEngine.swift:37–38,274`).
  - Both callers of `ScrobblePolicy.allows` pass false for `isLive` and `isRecording` (`OrivioTV/Player/PlayerViewModel.swift:976`, `OrivioTV/Player/PlayerViewModel+Flow.swift:216`, `Packages/GlassCore/Sources/GlassCore/SyncState.swift:97–98`, `Packages/GlassCore/Tests/GlassCoreTests/SyncStateTests.swift:59–65`).
  - `Palette.live` now colors only the `+N` new-episodes badge (`OrivioTV/Design/Tokens.swift:62`, `OrivioTV/Design/Components/Cards.swift:178`).
- **Atmos bed size.** Approve a hidden Settings toggle “Atmos bed: 5.1.2 / 7.1.4” (default 5.1.2) for a Sonos Arc A/B? AE 7.82.0 measured 7.1.4 and 9.1.6 PCM beds reaching a Sonos as Dolby Atmos with Continuous Audio Connection off. The measurement omitted the eight-channel 5.1.2 bed (`Sources/AetherEngine/Audio/Spatial/SpatialBedOutput.swift:14–21`). For DTS:X, AE renders a 5.1.2 request into 7.1.4 and lets the receiver map it to the room (`Sources/AetherEngine/Audio/Spatial/SpatialSpeakerLayout.swift:50–56`).
- **Next engine tag.** Should we bump the pin once the next release is tagged? [AE’s unreleased notes](https://github.com/superuser404notfound/AetherEngine/blob/b896cec6bebf008a6bb2c9d634cd73e3816d5f4b/CHANGELOG.md#L73-L107) cover AE#1265 (bridged DTS or TrueHD backward seeks stalled 5–6 seconds playing and about 28 seconds paused), AE#1268 (re-encoded TrueHD drifted roughly one second ahead over a film) and FFmpegBuild 4.1.3 (some DD+ frames incorrectly signaled Atmos).
- **Cache experiment.** Add a third arm to the hybrid-cache A/B with the hybrid cache off, a higher `forwardBufferSegments` and `retainsSessionCacheAfterStop` enabled? If direct loading holds up, could we retire `MediaCacheServer` and use `prewarm(url:)`? AE 7.82.0 documents reuse constraints in `Sources/AetherEngine/PlayerState.swift:1330–1367` and `Sources/AetherEngine/AetherEngine+Prewarm.swift:35–78`.

## Device session checklist

Record build SHA, tvOS version, HDMI/eARC settings, source format and observed results. Use `637e37f` as the baseline. Leave S05, S09 and Wave 2 on hold while collecting evidence.

- [ ] **AIOStreams order.** Enable Use AIOStreams order and compare Sources with the provider’s own order within each resolution tier. Check the flat list with Link filters off. Confirm the first entry is a playable release and no information or statistics entry wins.
- [ ] **4K failover.** With another eligible, ready 4K link from the same add-on and a 1080p alternative, force the current 4K source to fail. Verify the next link is 4K in both ordering modes.
- [ ] **Catalog refresh.** Rename, replace or reorder a visible catalog in AIOStreams without changing the total count. Background Glass and reopen it once ten minutes have elapsed since the last attempt. Confirm Home reflects the change without saving the URL again.
- [ ] **Upgrade and second launch.** Install over a build with Live TV configured, favorites in multiple profiles and a reminder. Check the first launch and a cold relaunch. Confirm no Live TV surfaces return and profiles, progress and playback preferences survive. If storage is accessible, verify the retired keys and three cache files are gone and the completion flag persists (`OrivioTV/App/OrivioTVApp.swift:54–99`). Keep credentials out of notes.
- [ ] **Movie and episode.** Start both, switch audio and check the non-focusable top-left badge fades after five seconds. A late TrueHD Atmos confirmation should restart it once. Check Dolby Vision Profile 7 → 8.1 with a known sample.
- [ ] **Arc listening.** Compare known TrueHD Atmos (5.1.2 render via Dolby MAT) and DD+ Atmos (HLS stream copy). Record the Sonos app’s input indication separately from the Glass badge. Listen for heights, surrounds, dialogue and sync after seeking and switching.
- [ ] **Detail Start Over.** Resume a partially watched title, return to Detail and choose Start Over. Verify playback begins at zero on the intended movie or episode.
- [ ] **Up Next and Still Watching.** Try countdown, Choose Source and cancellation. Reach the Still Watching threshold without shuffle. Confirm it waits for input and continues to the correct episode once, with no stale sources.
- [ ] **Forced subtitles.** Turn subtitles off for one show with Prefer forced subtitles enabled. Check forced English dialogue, a show without a forced track, late OpenSubtitles results and a return to the first show. Check only English choices appear.
- [ ] **Now Playing.** Check movie title, series title, episode number, artwork and refresh on advance. Try play, pause, toggle, skip and scrub. Compare the HUD and resume point, then verify exit clears the card.
- [ ] **LAN diagnostics.** On a trusted LAN enable Settings → About → Advanced → Capture diagnostics. Read `http://<Apple TV IP>:8123/` in a browser. Check session IDs, search, resolve, engine load, startup stages, first frame and URL redaction. Keep capture enabled for the next check.
- [ ] **Hybrid cache A/B.** Alternate Playback → Hybrid disk cache on and off for the same range-capable source, start position and network. Repeat each setting three times. Confirm the logged route is `proxy` versus `disabled` and label bypasses separately. Compare median Play-to-first-frame times, seek recovery and stalls. Save redacted results before disabling capture, then verify the server stops.
- [ ] **S05 and S09.** Measure cold launch to interactive Home separately from playback startup. Sweep a long Home page up and down rapidly, recording focus jumps, placeholders and hitches.
- [ ] **Wave 2.** Record loading-cover timing, paused and rapid seeks versus saved progress, HDMI recovery on exit, and keyboard/results focus after a failed search and retry.
- [ ] **Top Shelf visual check.** With working App Group signing, inspect artwork, order, Next Up and resume targets. Advance episodes, switch profiles, lock/unlock a PIN and launch with empty history. Check for stale cards or artwork.
- [ ] **HDMI output.** Play known TrueHD Atmos and DD+ Atmos samples. For each, record Audio → Format → HDMI output alongside the Sonos app’s format and the current Continuous Audio Connection setting. Note any Multichannel PCM or Stereo result. Switch audio with the sheet open and check that route diagnostics show port types only.
- [ ] **Display re-sync.** During matched Dolby Vision playback, press Play/Pause three times within two seconds. Expect a brief blank picture followed by Dolby Vision again. Repeat with no preferred criteria and check for “Nothing to re-sync”. Exit or switch titles during the delay and check that the old mode does not return.

## HDMI output and display re-sync

[PR #23](https://github.com/josiahschimmel/Glass/pull/23) on `codex/atmos-output-readout-ci-retry` from `main` at `cf2a514`, independent of sources reliability [#22](https://github.com/josiahschimmel/Glass/pull/22). Leave unmerged for review. App paths below start at `OrivioTV/Player/`.

1. **`40661cf` — Report the tvOS rendering mode.** `UI/PlayerInfoSheet.swift:267–302,572–608` keeps Output for engine delivery and adds HDMI output (System output on other routes). An unavailable mode shows a dash there. The legacy fallback only applies when both delivery and mode are unavailable. `PlayerViewModel.swift:85,209–213,1088–1102` observes mode and route changes during playback, updates on main, logs distinct snapshots without port names and removes observers at teardown. `Packages/GlassCore/Sources/GlassCore/AudioRenderingMode.swift` and `Packages/GlassCore/Tests/GlassCoreTests/AudioRenderingModeTests.swift` cover all modes. The tvOS readout cannot independently confirm what the receiver decoded.
2. **`eefe832` — Restore the engine’s display criteria.** `DisplayModeManager.swift:55–75`, `PlayerViewModel+Flow.swift:251–261` and `PlayerViewModel.swift:103,253–255` replace the unused app pin with the current window’s criteria. `Packages/GlassCore/Sources/GlassCore/DisplayResync.swift` clears them and restores the same object after 600 ms only if the slot is empty and the session has not cancelled the task. `Packages/GlassCore/Tests/GlassCoreTests/DisplayResyncTests.swift` covers missing, restored, replaced and cancelled criteria. The Video tab still uses `supportsDolbyVision`.

All 98 GlassCore tests passed locally on Swift 6.1.2. The two hardware checks above remain open. Engine options, track confirmation and the five-second badge are unchanged.

## On-demand playback only

Branch `codex/remove-live-tv` from `main` at `0b4b931`, after #17 merged. Squash-merged in #18 as `637e37f`.

- `7325ee9` removes Live TV, sports channels, guide reminders, provider services, settings, player controls and Xcode references. Catalogs, cached rows, history and deep links exclude channels. Movies, series and anime remain available. S12 (Live TV/EPG cache) is moot.
- The one-time migration in `OrivioTV/App/OrivioTVApp.swift` and `OrivioTV/Core/Persistence/Persistence.swift` runs before the legacy key rename. It clears both `orivio.livetv.` and `nuvio.livetv.` from defaults, overflow storage and spill files. This covers provider settings, every profile’s favorites and guide reminders. M3U channel IDs could include credentials in the stream URL. It also deletes `epg-guide.json`, the channel list and the provider fingerprint. Missing files are harmless. Other file errors leave `migration.removeChannelProvider.v1` unset for retry on the next launch. No iCloud or KVS sync path was present.
- On Apple TV, verify upgrade from a configured provider, a second launch, Home focus, movie and series playback, Detail Start Over, and the five-second audio badge.

## Player PR 1 — [#17](https://github.com/josiahschimmel/Glass/pull/17)

Branch `codex/player-diagnostics-up-next` from `main` at `898a18c`. Merged as `0b4b931` with six item commits and the diagnostics follow-up. Paths below are under `OrivioTV/` unless marked GlassCore (source and matching tests).

- `64ad4ba` (3, L4) — `Player/PlaybackMemory.swift`, `Player/PlayerViewModel.swift`, `Player/Subtitles/Subtitles.swift`, GlassCore `EnglishSubtitles.swift`. Remember manual on/off by profile and series. Off still permits the forced English fallback.
- `f4dcd70` (2, M3) — `Core/Sources/StreamSearch.swift`, `Player/PlayerViewModel{,+Flow}.swift`. Share the alternatives search, switch on the first usable batch, stop waiting at 15 seconds, and keep the six-link limit.
- `aa79441` (4) — Same app files plus GlassCore `StreamSearchHandoff.swift`. Search before either Up Next prompt. Advance and the picker reuse matching results under 30 minutes old. Refresh exhausted results.
- `f160f9e` (1) — `App/{Navigation,OrivioTVApp}.swift`, `Player/Diagnostics.swift`, both player view model and engine files, `Core/Sources/StreamSearch.swift`, `Screens/Sources/StreamsView.swift`, `Screens/Settings/SettingsPages.swift`, GlassCore `PlaybackDiagnostics.swift`. A request ID links search, resolve, cache route and startup timings.
- `105decb` (5) — `Player/Engine/{AetherPlaybackEngine,PlaybackEngine}.swift` and `Player/PlayerViewModel.swift`. Only the current engine updates loading labels.
- `6917822` (13) — `Player/Engine/AetherPlaybackEngine.swift`, `Player/PlayerViewModel.swift`, GlassCore `NowPlayingTitle.swift`. Set native and software ownership before load. Publish the title, then title with decoded artwork. Glass handles transport. Keep the skip buttons and clear metadata on stop.

Diagnostics default off. Enable Settings → About → Advanced only on a trusted network. Anyone on the LAN can read the last 768 events at `http://<Apple TV IP>:8123/`. Caches retains the current and previous snapshots. Follow-up `6f649e3` limits urgent writes to one per 250 ms and reports dropped lines. Other writes batch for about one second. Background clears the active marker. An unclean exit indicates a foreground interruption, which may include a system kill. Disabling deletes both files.

Checked AetherEngine `7.82.0` (`422784f`) in `Diagnostics/EngineLog.swift`, `StartupProgress.swift`, `AetherEngine.swift` and `Native/SoftwareNowPlaying.swift`. The presenting checkpoint measures first frame. Load options are unchanged. All 92 GlassCore tests passed locally with Swift 6.1.2.

On Apple TV, check LAN access, foreground kill versus normal background, failed single-link resume, Up Next and Still watching, subtitle overrides across shows, loading stages and remote commands during episode changes.

## Settings and dead-code cleanup

Branch `codex/settings-cleanup` from `main` at `c182954` (#15). Leave the merge for architect review.

- `50f7b89` — `OrivioTV/Screens/Settings/SettingsPages.swift` exposes Hero video and Trailer sound under Appearance. Moved the four Account profile pages from `AddonsSettingsPage.swift` to `ProfileSettingsPages.swift`. Removed the add-on store, hidden settings pages and `CollectionsSettingsPage.swift`. Updated `Glass.xcodeproj/project.pbxproj` and documented directory discovery in `project.yml`.
- `8e90654` — `OrivioTV/Core/Stores/SettingsModels.swift`, `SettingsPages.swift` and `OrivioTV/Player/{PlayerViewModel,PlayerViewModel+Flow,UI/PlayerInfoSheet,UI/PlayerPickers}.swift` drop the three obsolete controls and engine picker. Old keys are ignored. All saved engine cases still decode. Existing thumbnails remain readable.
- `b0ff514` — Removed Debrid Cloud and Plex/Jellyfin browsing and direct playback from `OrivioTV/App/{Navigation,RootView,PlayActions}.swift`, `Screens/Library/LibraryView.swift` and `Player/PlayerViewModel+Flow.swift`. Removed `CloudLibraryView.swift`, `MediaServerViews.swift`, `MediaServerService.swift` and `MediaServerSettings.swift` from the tree and Xcode project. Top Shelf now uses the regular Sources route for all IDs.
- `408af95` — Removed `nodeserver/`, its `.gitignore` entry, `scripts/build-nodejs-mobile-tvos.sh`, `ORIVIO_TV_HANDOFF.md` and `SETTINGS_REFERENCE.md`.

On Apple TV, use an existing profile to check saved preferences, Home trailer autoplay, Home and Detail sound, Account → Manage Profiles (including avatars and collection visibility), Library focus and the remaining player options.

## M4 follow-up — Episode changes

`94611cd` on `codex/m4-episode-advance` from `main` at `a6dd5d7` (#14) — `OrivioTV/Player/PlayerViewModel+Flow.swift` skips link rejection when advancing automatically or choosing another episode. Manual source switches, failover and closing an exhausted failover retain their existing checks.

## External review PR 2 — Player exit and source eligibility

Branch `codex/player-exit-links` from `main` at `61f710d` after [architect clearance](https://github.com/josiahschimmel/Glass/pull/13#issuecomment-7663558065).

- `8a02ed8` (M1) — `OrivioTV/Player/DisplayModeManager.swift` and `OrivioTV/Player/PlayerViewModel.swift`. Check the window's actual display criteria before clearing them. Keep the existing bounded HDMI wait when criteria were present and the 0.8 s fallback otherwise.
- `6cc0aff` (M4) — `OrivioTV/Player/PlayerViewModel.swift`. A short clean exit preserves the link. Closing an exhausted failover still applies the existing verdict for the failed source. Manual switches and automatic replacements retain their existing checks.
- `78f0e9b` (M5) — `OrivioTV/Core/Models/StreamModels.swift`, `OrivioTV/Core/Sources/StreamSearch.swift`, `OrivioTV/Screens/Sources/StreamsView.swift`, `Packages/GlassCore/Sources/GlassCore/StreamTraits.swift` and `Packages/GlassCore/Tests/GlassCoreTests/StreamTraitsTests.swift`. Require an in-app playback target for search and last-link reuse. Remove the external app launch and test missing, blank and supported inputs.

Verify both CI checks and leave the merge to the architect. On Apple TV, exit matched HDR and frame-rate playback to SDR menus, then repeat with matching off. Resume a title, exit within five minutes and check that the same source remains eligible. Compare a manual switch and a failed source. Confirm external-only results stay hidden and mixed results play in Glass. M2, M3, L2–L5, S05, S09 and Wave 2 remain out of scope.

## External review PR 1 — Top Shelf and player handoff (merged in `61f710d`)

Branch `codex/top-shelf-handoff` from `main` at `a6b5aa9`.

- `38055bd` (H1, L1) — `Packages/GlassCore/Sources/GlassCore/TopShelfLink.swift`, `Packages/GlassCore/Tests/GlassCoreTests/TopShelfLinkTests.swift`, `OrivioTV/Screens/Home/HomeModel.swift`, `OrivioTV/Core/Shared/TopShelfSnapshot.swift`, `OrivioTV/App/DeepLinks.swift` and `OrivioTV/App/PlayActions.swift`. Top Shelf emits `glass://` links with the metadata ID and exact episode target. The handler looks up the video key for episodes and shares the Home card route, including Plex and Jellyfin. Old schemes remain readable.
- `345b236` (H2) — `OrivioTV/App/Navigation.swift`, `OrivioTV/App/DeepLinks.swift`, `OrivioTV/App/RootView.swift`, `OrivioTV/Player/PlayerViewModel.swift`, `OrivioTV/Player/UI/PlayerScreen.swift` and `OrivioTV/Screens/Sources/StreamsView.swift`. A valid title link or replacement ends the active session on the main actor before switching requests. Save progress, queue the eligible Trakt stop and tear down without a link verdict. Cover and Sources identities follow their own requests.

Both CI jobs passed on #13. On a re-signed Apple TV install with a working App Group, check Next Up without progress, exact episode resume with another episode in history, movie and media-server play, and Display. Test switching while a title is playing, parked in PiP, or exiting. Confirm one engine, saved progress, Trakt stop and stable display matching after the old cover disappears.

## Follow-up PR 2 — merged in `a6b5aa9`

Branch `codex/shelf-and-stream-size` from `main` at `720a8f1`. See the [architect brief](https://github.com/josiahschimmel/Glass/pull/10#issuecomment-7661484316) and [clearance after #11](https://github.com/josiahschimmel/Glass/pull/10#issuecomment-7661733188).

- `209de74` (F03) — `OrivioTV/Core/Shared/TopShelfSnapshot.swift`, `OrivioTV/Screens/Home/HomeModel.swift`, `Packages/GlassCore/Sources/GlassCore/TopShelfExportState.swift` and `Packages/GlassCore/Tests/GlassCoreTests/TopShelfExportStateTests.swift`. Compare full ordered items, profile and PIN status. The first empty snapshot clears the prior session. Successful writes, including PIN clears, update the stored comparison and notify tvOS. Only merged Continue Watching results are exported.
- `f21aef3` (F04) — `OrivioTV/Core/Models/StreamModels.swift`, `Packages/GlassCore/Sources/GlassCore/StreamTraits.swift` and `Packages/GlassCore/Tests/GlassCoreTests/StreamTraitsTests.swift`. Validate both scaled text labels and numeric provider hints. Truncate fractional bytes before exact conversion to Int64.

PR #12 passed both CI jobs and merged. On a physical Apple TV with a working App Group, check an empty cold launch after a populated session, consecutive episodes at zero progress, artwork changes and PIN lock/unlock. S05, S09 and Wave 2 remain on hold.

## Follow-up PR 1 — merged in `720a8f1`

Branch `codex/next-up-recovery` from `main` at `7086fdb`. [Architect instructions](https://github.com/josiahschimmel/Glass/pull/10#issuecomment-7661484316). Keep draft #10 open as the planning record.

- `95a873f` (F01) — `OrivioTV/Core/Services/MetaService.swift`, `OrivioTV/Screens/Home/HomeModel.swift`, `OrivioTV/Screens/Home/HomeView.swift`, `Packages/GlassCore/Sources/GlassCore/NextUpRetry.swift` and `Packages/GlassCore/Tests/GlassCoreTests/NextUpRetryTests.swift`. The three scopes share the initial build and up to two retries of missing metadata. Try Again bypasses the 45-second backoff. Normal refreshes respect it. Successful lookups with no next episode are complete.
- `20259c9` (F02) — `OrivioTV/Core/Services/MetaService.swift`, `OrivioTV/Screens/Home/HomeModel.swift`, `OrivioTV/Screens/Home/HomeRows.swift`, `OrivioTV/Design/Components/HoldMenus.swift`, `Packages/GlassCore/Sources/GlassCore/NextUpEligibility.swift` and `Packages/GlassCore/Tests/GlassCoreTests/NextUpEligibilityTests.swift`. Retain a focusable card during refresh and check watched marks and finished progress before each action. Only confirmed merged items feed Top Shelf and recommendations.

[PR #11](https://github.com/josiahschimmel/Glass/pull/11) passed [both CI checks](https://github.com/josiahschimmel/Glass/actions/runs/49037708535) and merged. On Apple TV, simulate a failed lookup and recovery across tabs. Sync a watched episode with the card focused or the menu open. Check Select, Play/Pause, the hold menu and focus as the next episode arrives.

## Speed audit PR C — merged in `7086fdb`

Branch `codex/speed-c` from `main` at `d59610a`. See the [approved constraints](https://github.com/josiahschimmel/Glass/pull/6#issuecomment-7658736979) and [PR C clearance](https://github.com/josiahschimmel/Glass/pull/6#issuecomment-7660929041).

- `ba9d11b` (S04) — `OrivioTV/Core/Services/MetaService.swift`, `OrivioTV/Core/Stores/ProgressStore.swift`, `WatchedStore.swift`, `OrivioTV/Screens/Home/HomeModel.swift`, `HomeView.swift` and GlassCore `ContinueWatchingOrder.swift` / `ContinueWatchingOrderTests.swift`. Home scopes share one build per input revision. Show local progress first, retain eligible Next Up cards during refresh and use only the current merged result for Top Shelf and recommendations.
- `5c97ef2` (S02) — `OrivioTV/App/Navigation.swift`, `OrivioTV/Core/Sources/StreamSearch.swift`, `OrivioTV/Screens/Detail/DetailModel.swift`, `DetailView.swift`, `DetailSections.swift`, `OrivioTV/Screens/Sources/StreamsView.swift` and GlassCore `StreamSearchHandoff.swift` / `StreamSearchHandoffTests.swift`. Sources can claim an exact running Detail search once. Completed searches and different targets require a fresh lookup. Stream requests remain uncached.

[PR C](https://github.com/josiahschimmel/Glass/pull/9) passed [both CI jobs](https://github.com/josiahschimmel/Glass/actions/runs/49034069379) and merged. On Apple TV, check local cards with slow Next Up, profile switches, dismissals, both sort orders and the final Top Shelf snapshot. Compare request counts for Play during and after a preview, manual selection, resume, shuffle, retry and Back. S05 and S09 remain on hold. Skip S12 and S16.

## Speed audit PR B — merged in `d59610a`

Branch `codex/speed-b` from `main` at `c0b6451`. See the [approved scope](https://github.com/josiahschimmel/Glass/pull/6#issuecomment-7658736979) and [PR B go-ahead](https://github.com/josiahschimmel/Glass/pull/6#issuecomment-7659031289).

- `4e9c59c` (S01) — `OrivioTV/Screens/Sources/StreamsView.swift` and `OrivioTV/Core/Sources/StreamSearch.swift` reuse the selection context and only scan for a saved link when reuse is enabled.
- `c14a6b8` (S06) — `OrivioTV/Screens/Detail/DetailView.swift` checks cancellation and activity before requesting neighbors.
- `51ed6f1` (S03, S08) — `OrivioTV/Screens/Home/HomeModel.swift` and GlassCore `HomeCatalog.swift` / `HomeCatalogTests.swift` publish the first usable catalog, stabilize the hero during loading and prepare only the first 30 eligible unique items per response.
- `d0ac243` (S07) — `OrivioTV/Design/ImagePipeline.swift` lets visible art bypass queued prefetches and starts at most one speculative transfer at a time.
- `39227e9` (S10) — `OrivioTV/Core/Models/StreamModels.swift` and GlassCore `StreamTraits.swift` / `StreamTraitsTests.swift` share precompiled patterns and source scoring with golden tests.
- `b751054` (S11) — `StreamSearch.swift`, `StreamsView.swift`, `OrivioTV/Screens/Detail/DetailModel.swift`, `StreamTraits.swift` and `StreamTraitsTests.swift` cache grouped sources per search and keep preview ties in arrival order.

[PR B](https://github.com/josiahschimmel/Glass/pull/8) passed [both CI jobs](https://github.com/josiahschimmel/Glass/actions/runs/49031603684) and merged. On Apple TV compare cold and cached Home, a slow preferred hero, rapid Detail paging, poster loading during focus moves, and source filters, ties and resume.

## Speed audit PR A — merged in `c0b6451`

Branch `codex/speed-a-cleanup` from `main` at `3fc4520`. See the [architect's approval and sequencing](https://github.com/josiahschimmel/Glass/pull/6#issuecomment-7658736979).

- `92b5cb4` (S13) — removed `OrivioTV/Core/Sync/WatchParty.swift` and its four references in `Glass.xcodeproj/project.pbxproj`. The directory source rule in `project.yml` already covers this change.
- `fbc0571` (S14) — removed the empty scraper implementation and loops from `OrivioTV/Core/Sources/StreamResolver.swift` and `OrivioTV/Core/Sources/StreamSearch.swift`.
- `cd9cfd8` (S15) — removed unused authorization, validation and availability helpers in `OrivioTV/Core/Services/DebridService.swift`. Saved provider settings, resolution and cloud access remain intact.
- `f552766` (S17) — removed nine unused declarations from `OrivioTV/App/NavChrome.swift`, `OrivioTV/App/PlayActions.swift`, `OrivioTV/Design/Components/Buttons.swift`, `OrivioTV/Core/Models/AddonModels.swift`, `OrivioTV/Core/Models/StreamModels.swift`, `OrivioTV/Core/Stores/AddonManager.swift` and `OrivioTV/Core/Performance/PerformanceProfile.swift`. Kept `resolutionOrder` and `engineReadAheadBytes`.

The repository reference scan and [both CI jobs](https://github.com/josiahschimmel/Glass/actions/runs/49019184019) passed. S05 and S09 remain on hold. Skip S12 and S16.

## PR 1b — merged in `3fc4520`

Branch `codex/wave-1b` from `main` at `6d4328d`. Scope follows [the architect brief](https://github.com/josiahschimmel/Glass/pull/3#issuecomment-7646425187). Only stale callbacks from P0-05 are included. Wave 2 and skipped items stay on hold.

- `eac4d73` (P2-01/05/06) — `PlayerViewModel.swift`, `AddonModels.swift` and `Languages.swift` remove obsolete preflight and scrobble state and unused helpers. The info sheet reports the current cache route.
- `d9fbdf7` (P1-01/03) — GlassCore `AudioTrackRank.swift` and `AudioTrackRankTests.swift`, `PlayerViewModel.swift` and `AetherPlaybackEngine.swift` rank the available language candidates and refresh track information without an extra probe.
- `18aebab` (P0-01/02) — `AetherPlaybackEngine.swift`, `PlayerViewModel.swift` and `PlayerViewModel+Flow.swift` handle rebuffer recovery and reopen completed titles at zero.
- `d205d39` (P0-04 and the lifecycle portion of P0-05) — GlassCore `PlaybackTransitions.swift` and `PlaybackTransitionsTests.swift`, `PlayerViewModel.swift`, `PlayerViewModel+Flow.swift`, `PictureInPicture.swift`, `UI/PlayerScreen.swift` and `Core/Cache/MediaCacheServer.swift` cancel obsolete work and reject stale callbacks.

Device checks include a short rebuffer followed by 20 seconds of healthy playback, replay from Post-play, rapid channel or episode changes, dismissal during resolution, a paused seek followed by source replacement, PiP return and close, and the PR 1a badge when switching audio. No separate Atmos probe is enabled.

## PR 1a — merged in `6d4328d`

Branch `codex/wave-1a` from `main` at `bb3e097`. See [the architect's scope](https://github.com/josiahschimmel/Glass/pull/3#issuecomment-7646425187) and [the follow-up](https://github.com/josiahschimmel/Glass/pull/3#issuecomment-7646883798). The follow-up in `fa98a60` kept the telemetry sinks on main and restarted the five-second badge once on late Atmos confirmation.

- `7f6a6e9` (P1-07) — GlassCore `AIOStreamsManifestURL.swift` and `AIOStreamsManifestURLTests.swift` preserve encoded configuration paths and parse named hosts with ports.
- `6d42b40` (partial P1-15) — `PredictiveSearchTests.swift` finishes the suspended fetch. `.github/workflows/build-tvos-ipa.yml` boots the selected tvOS simulator and uploads failure diagnostics with `scripts/make-ipa.sh`. Removed obsolete scheme queries and a stale comment in `project.yml`.
- `fca80ef` (P1-10/11) — GlassCore `EnglishSubtitles.swift` and `EnglishSubtitlesTests.swift`, player `Subtitles/Subtitles.swift`, `PlayerViewModel.swift` and `UI/PlayerInfoSheet.swift` filter English tracks, retry selection after arrival and discard old loads.
- `82deb75` (P1-14/P2-03) — player `Engine/AetherPlaybackEngine.swift`, `PlayerViewModel.swift` and `ScrubThumbnailer.swift` disable background preview generation and retain cached frames.
- `e5caff3` (P1-02 and overlay) — GlassCore `PlaybackBadges.swift` and `PlaybackBadgesTests.swift`, player `Engine/{PlaybackEngine,AetherPlaybackEngine}.swift`, `PlayerViewModel.swift` and `UI/{PlayerScreen,PlayerTransport,PlayerInfoSheet}.swift` share the active format. The Dolby symbol requires a bridged TrueHD track and a live 5.1.2 renderer sample from `diagnostics.liveTelemetry.objectAudio`.

Check both PR jobs. On Apple TV verify the overlay on start and track switch, remote focus, OpenSubtitles arrival across episodes, and Sonos MAT reception. Renderer telemetry alone cannot confirm the HDMI sink.

## Previous milestone status

Status: **Milestone 2 CI is green.** Pull request: https://github.com/josiahschimmel/Glass/pull/2 (`feat/glass-m2` → `feat/glass-m1`). Milestone 1 stays on `feat/glass-m1` (https://github.com/josiahschimmel/Glass/pull/1). Run 48935423422 on `2ef6cf6d801be4958dfe7990a794a0e7a14ecc80` passed `unsigned-ipa` and `unit-tests`. Artifact `Glass-tvOS-unsigned.ipa` is 25208656 bytes.

Branch: `feat/glass-m2` (stacked on `feat/glass-m1`)  
Base for this branch: `feat/glass-m1`  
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

- Local package `Packages/GlassPlayback` pins AetherEngine **exact `7.85.0`** with traits `.defaults`, `TrueHDObjectAudio`, and `DolbyVisionFelCurves`. It `@_exported import`s `AetherEngine`. The app does not link the `TrueHD` product.
- `OrivioTV/Player/Engine/AetherPlaybackEngine.swift` is the only `PlaybackEngine`. Movies and episodes use `PlayerScreen` with `isLive: false`.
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

## Milestone 2

Logic that the simulator can run lives in `Packages/GlassCore` (no AetherEngine, no UIKit). The app calls it. Tests are `Packages/GlassCore/Tests/GlassCoreTests`. `.github/workflows/build-tvos-ipa.yml` runs them on `xcode-27` in an Apple TV simulator, in the `unit-tests` job next to `unsigned-ipa`.

### Settings — one AIOStreams URL

- `AIOStreamsManifestURL` parses, rejects non-http schemes, and normalizes to a `/manifest.json` URL. `aiostreams.fortheweak.cloud` is tagged `.fortheweak`. Private IPv4, `.local`, and `100.64.0.0/10` / `.ts.net` are tagged LAN or Tailscale and default to `http` when the paste has no scheme. Any other https host still saves, so a later hostname is not blocked.
- Settings keeps Account, AIOStreams, Appearance, Playback, Subtitles & Audio, Trakt & SIMKL, and About. The add-on list, debrid sign-in, and the old Content / Integrations / Home layout pages are not in the sidebar.
- Saving the URL replaces every other catalog and stream add-on. OpenSubtitles v3 stays. A manifest deep link sets that same single URL. New installs no longer seed Cinemeta.
- Commit: `1985d1c1b21738d6ea2ea7c2183d5739312d76dd` (`settings: keep one editable AIOStreams manifest URL`).

### English subtitles

- Embedded tracks and OpenSubtitles results both go through `EnglishSubtitles`. Accepted tags are `en`, `eng`, and `english`, including regional forms (`en-US`, `eng_GB`, `English (SDH)`). Anything else, including `und`, is dropped. The default pick looks for English.
- Commit: `8252821eb60e3e2aa83c40dec5978a7029a11bd4` (`subtitles: keep English tracks only`).

### Search

- Search is a box-style grid keyboard on the left and Movie / TV posters on the right. `PredictiveSearchSession` waits **300 ms** (inside 250–350), ignores queries under **2** characters, cancels the in-flight task, ignores a response whose generation lost, and caches normalized queries for the screen session.
- Commit: `e0bbf1f11bf323fd8d67ae94c462c59ac9014fd8` (`search: box keyboard with live movie and TV results`).

### Stremio account sync and Trakt

- Account sync still runs. A full pass includes profiles, add-ons, collections, home, settings, credentials, Continue Watching, watched history, and the library. Light sync during playback is still Continue Watching, watched, and library. `AccountSyncPlan` is what `OrivioSync.syncNow` consults.
- Trakt scrobble, history, Continue Watching, watchlist, ratings, and dropped shows still run. `TrackerSyncPlan` gates them. Continue Watching, watched marks, and the watchlist use the same adopt/skip rules as before (newer row wins, equal timestamp keeps local, tombstones block a stale merge).
- Debrid keys are no longer entered in Settings. Sync of credentials that are already stored is unchanged. AIOStreams is expected to resolve debrid on the server.
- Commit: `6af7af397ff51e6f4762b3f483305ae299fc65f1` (`sync: lock Stremio and Trakt state transitions`).

### Player HUD

- Transport shows badges from `PlaybackBadges`: TrueHD Atmos and Dolby MAT 5.1.2 on the bridged bed, DD+ Atmos on an E-AC-3 JOC stream copy, DV Profile 8.1 when Profile 7 was converted or the source is Profile 8, HDR10 / HDR10+ when the picture is not Dolby Vision.
- A speed control on the HUD opens the existing 0.5×–2× picker.
- Commit: `edc2910d9e0f5fd2809fd14661aceca464f9883d` (`player: show format badges and a speed control`).

### Tests

| Suite | What it locks |
|---|---|
| `AIOStreamsManifestURLTests` | empty, non-http schemes, fortheweak normalization, `stremio://`, LAN `http`, Tailscale CGNAT and `.ts.net`, idempotent manifest path |
| `EnglishSubtitlesTests` | `en` / `eng` / `english` and regional tags pass; other languages and `und` do not; filter keeps only English rows |
| `PredictiveSearchTests` | debounce is 300 ms, minimum 2 characters, in-flight cancel, stale response ignored, session cache skips a second fetch |
| `SyncStateTests` | account full vs light plan, Continue Watching adopt/tombstone, watched and watchlist merges, Trakt job list, scrobble allow/deny and percent clamp |
| `PlaybackBadgesTests` | TrueHD Atmos / Dolby MAT 5.1.2, DD+ Atmos, DV Profile 8.1, HDR10 |

- CI: `5ec56f11cb63dc237b58bd60b99a4b75953c043c` (`ci: run GlassCore unit tests on the Apple TV simulator`).
- Search isolation: `ead2b3883c7b7a9cf686cb467c54daf9cc78afe9` (`search: keep debounce defaults off the main actor`). Run 48934065779 failed both jobs on `PredictiveSearchSession.defaultDebounce`: Xcode 27 type-checks default arguments off the main actor. The timing constants and wall-clock sleeper are `nonisolated`.
- Manifest save: `ea74f076549f9186f0672454166cfcfa94c7a7a7` (`settings: name the manifest binding before saving`). Run 48934569385 passed `unit-tests` and failed `unsigned-ipa` because `Task { await save($0) }` took `$0` as the task closure's argument. The binding value is named before the task.

### v1 readiness

Run 48935423422 is green on `2ef6cf6d801be4958dfe7990a794a0e7a14ecc80`. `unsigned-ipa` uploaded `Glass-tvOS-unsigned.ipa` (25208656 bytes). `unit-tests` passed on an Apple TV simulator. This Linux checkout cannot compile Swift. That Actions run is the proof.

Still a device check, not a CI check: TrueHD Atmos as Dolby MAT into the Sonos Arc, Dolby Vision Profile 7 folded to 8.1, and BeamIPA install of the unsigned IPA. Paste the real AIOStreams manifest (fortheweak, or a LAN / Tailscale URL) before expecting catalogs. OpenSubtitles, the Glass account, and Trakt are still the paths for subtitles, Continue Watching, watched history, scrobble, and the watchlist.

## Remaining — Milestone 2

- [x] Single editable AIOStreams manifest URL in a minimal Settings screen.
- [x] Add-on management and debrid sign-in are not in Settings.
- [x] English-only embedded and OpenSubtitles tracks.
- [x] Stremio account sync and Trakt sync still run through the same stores.
- [x] Box-style grid keyboard, live Movie/TV results, 300 ms debounce, minimum 2 characters, cancel in-flight work, session cache.
- [x] HUD badges and playback speed.
- [x] Unit tests on `xcode-27` next to the unsigned IPA. Run 48935423422 passed both jobs.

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
- `Packages/GlassPlayback` is the only playback package. `Packages/GlassCore` is the tested logic (manifest URL, English subtitles, search, sync, HUD badges), next to vendored `YouTubeKit` (trailers).
- Symbols the adapter calls, all confirmed on tag `7.82.0`: `AetherEngine()`, `bind(view:)`, `AetherPlayerView(frame:)`, `load(url:startPosition:options:)`, `play()`, `pause()`, `seek(to:)`, `setRate(_:)`, `stop()`, `selectAudioTrack(index:)`, `selectSubtitleTrack(index:)`, `clearSubtitle()`, `setAudioDelay(_:)`, `audioDelaySeconds`, `videoGravity`, `nativePlayerLayer`, `currentTime`, `duration`, `bufferedPosition`, `state`, `isBuffering`, `audioTracks`, `subtitleTracks`, `activeAudioTrackIndex`, `subtitleCues`, `mediaChapters`, `videoFormat`, `sourceDVProfile`, `sourceVideoCodecName`, `sourceVideoWidth`, `sourceVideoHeight`, `dolbyVisionConversion`, `audioDelivery`, `LoadOptions`, `ObjectAudioRendering.render`, `SpatialSpeakerLayout.l512`, `DolbyVisionHandling.automatic`, `DolbyVisionConversion.profile7ToProfile81`, `AudioDelivery.streamCopy` / `.bridged`, `TrackInfo.isAtmos` / `profile` / `trueHDAtmos`, `ChapterInfo`, `SubtitleCue`, `ExternalSubtitleTrack` (available; add-on files currently parse locally).
- `scripts/make-ipa.sh` with `UNSIGNED=1` passes `CODE_SIGNING_ALLOWED=NO` `CODE_SIGNING_REQUIRED=NO`, packages `Glass.app` / `com.josiahschimmel.glass`, and writes `ipa_out/Glass-tvOS-unsigned.ipa`.
- `.github/workflows/build-tvos-ipa.yml` builds that file on `xcode-27` and uploads it. The same workflow's `unit-tests` job runs `GlassCore` on an Apple TV simulator.

## Archived Milestone 2 handoff prompt

For historical context only. Follow the latest checkpoint above.

```
Continue Glass v1 on https://github.com/josiahschimmel/Glass, branch feat/glass-m2, based on feat/glass-m1. Read AGENTS.md and HANDOFF.md first.

Milestone 1 is on feat/glass-m1 (PR https://github.com/josiahschimmel/Glass/pull/1). unsigned-ipa succeeded on run 48930827716, head df335d2af57d7d4f85218476c5060987bdda5bfb, artifact Glass-tvOS-unsigned.ipa (25409532 bytes).

Milestone 2 commits on feat/glass-m2: settings 1985d1c1b21738d6ea2ea7c2183d5739312d76dd, subtitles 8252821eb60e3e2aa83c40dec5978a7029a11bd4, search e0bbf1f11bf323fd8d67ae94c462c59ac9014fd8, sync 6af7af397ff51e6f4762b3f483305ae299fc65f1, player edc2910d9e0f5fd2809fd14661aceca464f9883d, ci 5ec56f11cb63dc237b58bd60b99a4b75953c043c, search isolation ead2b3883c7b7a9cf686cb467c54daf9cc78afe9, manifest save ea74f076549f9186f0672454166cfcfa94c7a7a7. Run 48935423422 passed unsigned-ipa and unit-tests on 2ef6cf6d801be4958dfe7990a794a0e7a14ecc80. Artifact Glass-tvOS-unsigned.ipa is 25208656 bytes. GlassCore holds the tested logic. The workflow's unit-tests job runs that suite on an Apple TV simulator.

This machine is Linux with no Xcode. Do not guess AetherEngine or LibTrueHD APIs. Verified symbols stay in HANDOFF.md (AetherEngine 7.82.0 commit 422784f7f1309129537f307decddb29acb093062, LibTrueHD 3.2.1 commit 75d2090039f09a52ac7bcc81e78fb2dafb1371af, tags with no v prefix).
```
