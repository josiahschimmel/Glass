# Glass tvOS audit

**Architect review requested.** All 28 proposals are pending. Please comment with the IDs to implement, any adjustments, and the target branch. For example, `@codex implement P0-01 and P0-02 only on a new branch from main`. No implementation is included here.

Reviewed [main at bb3e097](https://github.com/josiahschimmel/Glass/tree/bb3e097d634cea9a0cf13022ee511248fc364af6), [AetherEngine 7.82.0](https://github.com/superuser404notfound/AetherEngine/tree/422784f7f1309129537f307decddb29acb093062) and [LibTrueHD 3.2.1](https://github.com/superuser404notfound/LibTrueHD/tree/75d2090039f09a52ac7bcc81e78fb2dafb1371af). This is a source review. Hardware effects and Siri Remote behavior still need device tests.

## What the source confirms

- `Packages/GlassPlayback/Package.swift` pins AetherEngine 7.82.0 with `TrueHDObjectAudio` and `DolbyVisionFelCurves`. Aether links TrueHD conditionally. Keep that single link and the tvOS 17.4 floor.
- `AetherPlaybackEngine.start` requests `.render(.l512)`, automatic DV conversion with FEL folding, a DV-capable panel, single-layer output, live status and headers. Keep TrueHD Atmos heights on tvOS 27 and E-AC-3 JOC stream-copy through native loopback HLS. Actual MAT delivery, JOC preservation and FEL folding require device checks.
- Settings, onboarding and manifest deep links call `setSingleManifest`. Search already debounces for 300 ms, requires two characters, cancels prior work and checks a generation before delivery.
- [Run 48938240468](https://github.com/josiahschimmel/Glass/actions/runs/48938240468) passed `unsigned-ipa` and failed `unit-tests` with exit 65. Only HANDOFF.md changed since the [documented green run](https://github.com/josiahschimmel/Glass/actions/runs/48935423422). Detailed logs were unavailable, so the cause remains open.

## P0 — Real bugs and playback or focus breakage

### P0-01 — Recovery can trigger a false stall

- [`OrivioTV/Player/Engine/AetherPlaybackEngine.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/Engine/AetherPlaybackEngine.swift#L55) — `observe(_:)`
- [`OrivioTV/Player/PlayerViewModel.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/PlayerViewModel.swift#L358) — `checkStall()`

Glass forwards buffering start and ignores recovery. Aether can keep the same playing state throughout, so the 20-second watchdog can replace a healthy stream. Observe `playbackPhase` or reconcile both buffering edges and clear the spinner and stall timer on recovery. **Low risk** if pauses and seeks stay distinct.

### P0-02 — Replay fails after natural completion

- [`OrivioTV/Player/PlayerViewModel+Flow.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/PlayerViewModel+Flow.swift#L99) — `replay()`

Aether [rejects seeks after completion](https://github.com/superuser404notfound/AetherEngine/blob/422784f7f1309129537f307decddb29acb093062/Sources/AetherEngine/AetherEngine.swift#L7947-L7955). Reopen the request at zero and reset completion, pause, progress floor and Up Next state. **Low risk** with a fresh load on replay.

### P0-03 — Playback intent prematurely clears the loading cover

- [`OrivioTV/Player/Engine/AetherPlaybackEngine.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/Engine/AetherPlaybackEngine.swift#L282) — `apply(_:)`
- [`OrivioTV/Player/PlayerViewModel.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/PlayerViewModel.swift#L992) — `engine(_:state:), engineDidRenderFirstFrame(_:)`

Both layers infer a visible frame from `.playing`, which Aether can publish before the picture appears. This cancels the first-frame watchdog and starts scrobbling early. Use `hasFirstFrameReadyForDisplay` once per video session and handle audio-only readiness separately. **Medium risk** on slow DV starts and live joins.

### P0-04 — Late source, episode or channel changes can outlive the player

- [`OrivioTV/Player/PlayerViewModel.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/PlayerViewModel.swift#L393) — `switchSource(to:at:label:), teardown()`
- [`OrivioTV/Player/PlayerViewModel+Flow.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/PlayerViewModel+Flow.swift#L113) — `playNext(auto:chosen:), switchChannel(to:), startOver()`

Untracked tasks can reopen playback after dismissal or overwrite a newer selection. Give each transition a task and generation, cancel superseded work and validate after suspension before mutating state. **Medium risk** because PiP intentionally survives cover dismissal.

### P0-05 — Rejected or superseded seeks can change transport state

- [`OrivioTV/Player/Engine/AetherPlaybackEngine.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/Engine/AetherPlaybackEngine.swift#L209) — `seek(to:completion:)`
- [`OrivioTV/Player/PlayerViewModel.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/PlayerViewModel.swift#L507) — `seek(to:keepPaused:), armSeekPlayWatch(expectPlaying:from:), commitScrub()`

The adapter always reports success and the model optimistically updates progress. A late callback can pause a different engine. Use `canSeek` and `seekEvents`, correlate events with the active seek and engine, and persist the actual landing. **Medium risk** for rapid skips, suspended playback and forward-only media.

### P0-06 — Channel catalogs can produce unplayable sports entries

- [`OrivioTV/Core/Services/LiveTVService.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Core/Services/LiveTVService.swift#L165) — `LiveTVModel.addonChannels(), LivePlayback.resolve(_:)`

Discovery accepts both `channel` and `tv`, but resolution always requests `tv`. Preserve each catalog's resource type on the channel and use it for stream lookup while keeping live requests in Aether. **Low risk** with a compatible default for cached channels.

### P0-07 — Search lacks keyboard focus recovery

- [`OrivioTV/Screens/Search/SearchView.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Screens/Search/SearchView.swift#L111) — `SearchView.body, results, posterGrid`
- [`OrivioTV/App/RootView.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/App/RootView.swift#L419) — `MainShell.returnToPageMenuIfNeeded(), backAtRoot()`
- [`OrivioTV/App/Navigation.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/App/Navigation.swift#L326) — `PageMenuRouter`

Search tracks keys only and omits the shell's two-pane focus registration. Back or a failed Left from a poster can skip the keyboard or leave focus in place. Register the keyboard, remember the last key and restore it when the focused result disappears. **Medium risk** pending Siri Remote checks in all three navigation styles.

## P1 — High-impact reliability, performance and UX

### P1-01 — Automatic audio selection can miss lossless Atmos

- [`OrivioTV/Player/PlayerViewModel.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/PlayerViewModel.swift#L590) — `applyAudioLanguagePolicy(), score(_:)`

The score favors DD+ in principle and compares uppercase labels with Aether's lowercase codec names in practice. Rank confirmed TrueHD Atmos first within the preferred language, then DD+ Atmos, while respecting manual selections. **Medium risk** for commentary and tracks with unsettled metadata.

### P1-02 — HUD overstates audio and picture output

- [`Packages/GlassCore/Sources/GlassCore/PlaybackBadges.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/Packages/GlassCore/Sources/GlassCore/PlaybackBadges.swift#L35) — `PlaybackBadges.picture(_:), audio(_:)`
- [`OrivioTV/Player/Engine/AetherPlaybackEngine.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/Engine/AetherPlaybackEngine.swift#L117) — `videoInfo, audioInfo`
- [`OrivioTV/Player/UI/PlayerTransport.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/UI/PlayerTransport.swift#L98) — `formatBadges`

Plain TrueHD gets an Atmos label, bridged Atmos can be misidentified as TrueHD, and profile 8 alone cannot establish 8.1. Separate source metadata from delivery, confirmed conversion and available renderer layout telemetry. **Low risk** of less specific labels until confirmed. Verify actual MAT reception on Sonos.

### P1-03 — DD+ confirmation and audio changes can leave stale badges

- [`OrivioTV/Player/Engine/AetherPlaybackEngine.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/Engine/AetherPlaybackEngine.swift#L174) — `start(url:headers:startAt:), observe(_:)`
- [`OrivioTV/Player/PlayerViewModel.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/PlayerViewModel.swift#L1105) — `engineTracksChanged(_:), selectAudio(_:)`

Aether defaults `confirmAtmos` to false and Glass uses a fixed delay after audio selection. Refresh format information on track, selection and delivery updates, and consider bounded confirmation for eligible VOD without changing JOC stream-copy. **Medium risk** because confirmation can require another source connection.

### P1-04 — HDMI recovery has no active display pin

- [`OrivioTV/Player/DisplayModeManager.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/DisplayModeManager.swift#L47) — `beginPlayback(), request(frameRate:range:), blindResync(), releaseForExit()`
- [`OrivioTV/Player/PlayerViewModel.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/PlayerViewModel.swift#L885) — `exit()`

Only the unused request method sets the pin, so blind resync returns early and exit takes the fixed delay. Keep Aether in charge of display criteria, observe actual display switching under the exit cover and only report successful recovery when it occurred. **Medium risk** with Match Frame Rate and Match Dynamic Range enabled.

### P1-05 — The standard IPA lacks account and Trakt configuration

- [`.github/workflows/build-tvos-ipa.yml`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/.github/workflows/build-tvos-ipa.yml#L16) — `unsigned-ipa`
- [`Secrets.example.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/Secrets.example.swift#L20) — `Secrets`
- [`OrivioTV/Core/Sync/OrivioAccount.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Core/Sync/OrivioAccount.swift#L73) — `OrivioAccount.isConfigured, authed`
- [`OrivioTV/Core/Services/TraktService.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Core/Services/TraktService.swift#L63) — `TraktService.isConfigured, request`

The workflow copies blank Supabase and Trakt values. The account client uses Supabase RPCs, and direct Stremio account compatibility remains unverified. Clarify the backend contract, distinguish personal configuration from CI validation and explain unavailable actions in Settings. **High integration risk**. Keep confidential credentials out of source and public artifacts.

### P1-06 — Sync and restore bypass single-manifest settings

- [`OrivioTV/Core/Stores/AddonManager.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Core/Stores/AddonManager.swift#L57) — `load(), setSingleManifest(_:), applyRemote(urls:), importURLs(_:)`
- [`OrivioTV/Core/Sync/OrivioSync.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Core/Sync/OrivioSync.swift#L275) — `pullAddons(_:)`
- [`OrivioTV/Core/Persistence/LocalBackup.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Core/Persistence/LocalBackup.swift#L52) — `LocalBackup.importBackup(_:)`

Legacy lists, account pulls and imports bypass the single-manifest policy, and installation saves an intermediate list. Validate once and publish one profile-scoped update with one stream manifest and enabled OpenSubtitles v3. **Medium risk**. Agree on migration behavior before changing any legacy remote list.

### P1-07 — Hostnames with ports fail LAN and Tailscale parsing

- [`Packages/GlassCore/Sources/GlassCore/AIOStreamsManifestURL.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/Packages/GlassCore/Sources/GlassCore/AIOStreamsManifestURL.swift#L42) — `AIOStreamsManifestURL.parse(_:), explicitScheme(_:)`

The scheme regex consumes the hostname in `media.local:3000/aio` or `glass.tailnet.ts.net:3000/aio`. Recognize a numeric port before defaulting the scheme, preserve encoded paths and queries, and test rejection of unsupported schemes. **Low risk** if explicit HTTP and HTTPS remain authoritative.

### P1-08 — In-flight sync can cross profiles

- [`OrivioTV/Core/Services/TraktService.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Core/Services/TraktService.swift#L65) — `TraktService.token(), refreshTask`
- [`OrivioTV/Core/Sync/TrackerSync.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Core/Sync/TrackerSync.swift#L13) — `TraktSync.sync(), playback(), watchlist()`
- [`OrivioTV/Core/Sync/OrivioSync.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Core/Sync/OrivioSync.swift#L325) — `pullProgress(_:)`

A shared refresh task and mutable active-profile stores allow an old response to affect a new profile. Scope refreshes by account and profile, cancel obsolete passes and recheck session identity after awaits before writes. **Medium risk** of restarting interrupted work.

### P1-09 — Watchlist removals can be undone by a later tracker pull

- [`OrivioTV/Core/Stores/LibraryStore.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Core/Stores/LibraryStore.swift#L67) — `LibraryStore.applyRemote(_:), mergeFromTracker(_:)`
- [`OrivioTV/Core/Sync/TrackerSync.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Core/Sync/TrackerSync.swift#L166) — `TraktSync.watchlist()`
- [`OrivioTV/Core/Stores/WatchedStore.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Core/Stores/WatchedStore.swift#L140) — `WatchedStore.applyRemote(_:)`

Account pulls retire tombstones when the account omits the item, even if Trakt still has it. Retain pending removals until each destination acknowledges them and test account-then-tracker merges for library and watched history. **Medium risk**. Explicit re-additions must supersede removals.

### P1-10 — English filtering and automatic selection disagree

- [`Packages/GlassCore/Sources/GlassCore/EnglishSubtitles.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/Packages/GlassCore/Sources/GlassCore/EnglishSubtitles.swift#L8) — `EnglishSubtitles.isEnglish(_:)`
- [`OrivioTV/Core/Services/Languages.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Core/Services/Languages.swift#L35) — `Languages.normalize(_:), SubtitleFetcher.fetchAll`
- [`OrivioTV/Player/Subtitles/Subtitles.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/Subtitles/Subtitles.swift#L243) — `englishEmbedded(_:), autoPickIfNeeded(settings:)`

`en (SDH)` can fail while mixed labels containing English pass. Missing embedded tags can pass by title but then fail automatic selection. Use one classifier for en, eng, English, regional, forced and SDH labels, falling back to unambiguous embedded titles only when metadata is missing. **Low risk**. Exclude ambiguous and unidentified external tracks.

### P1-11 — External subtitles can arrive too late or for an old episode

- [`OrivioTV/Player/Subtitles/Subtitles.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/Subtitles/Subtitles.swift#L210) — `reset(), loadAddonSubtitles(meta:video:filename:), autoPickIfNeeded(settings:)`

Reset retains external rows and loading state, and automatic picking can finish before a usable English result arrives. Clear episode-specific data, cancel old work, validate the title generation and retry selection on arrival unless the viewer made a choice. **Low risk** if manual None remains authoritative.

### P1-12 — Search caches failed requests and swaps focus targets

- [`OrivioTV/Screens/Search/SearchView.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Screens/Search/SearchView.swift#L66) — `SearchModel.fetch(_:), queryChanged(), SearchView.results`
- [`Packages/GlassCore/Sources/GlassCore/PredictiveSearch.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/Packages/GlassCore/Sources/GlassCore/PredictiveSearch.swift#L78) — `PredictiveSearchSession.submit(_:deliver:)`

Catalog failures become cached empty results, and the first pending search shows a non-scrolling Trending grid. Distinguish failures from successful empty responses, bound concurrency, invalidate on profile or manifest changes and cancel on departure. Keep one scrollable results pane and main-actor delivery. **Low to medium risk** of extra retries. Retain debounce and generation tests.

### P1-13 — The live header opens a second player

- [`OrivioTV/Screens/LiveTV/LiveTVView.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Screens/LiveTV/LiveTVView.swift#L548) — `LivePreviewController.focusChanged(_:enabled:)`

High-tier devices can start a separate muted AVPlayer for focused HLS channels. Keep artwork and guide data in the header or route previews exclusively through Aether with clear lifecycle ownership. **Low risk** for artwork only. Video previews require additional session and resource testing.

### P1-14 — Unused engine previews add background reads

- [`OrivioTV/Player/Engine/AetherPlaybackEngine.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/Engine/AetherPlaybackEngine.swift#L183) — `start(url:headers:startAt:)`
- [`OrivioTV/Player/ScrubThumbnailer.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/ScrubThumbnailer.swift#L27) — `ScrubPreviews.start, refine`

Aether generates background scrub previews by default, while Glass reads only historical disk sets. Disable `generatesBackgroundScrubPreviews` until the UI consumes those frames. **Very low risk**. Preserve cached thumbnail display.

### P1-15 — Resolve dependency drift and investigate the test failure

- [`Glass.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/Glass.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved#L2) — `pins`
- [`.github/workflows/build-tvos-ipa.yml`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/.github/workflows/build-tvos-ipa.yml#L31) — `unit-tests`
- [`Packages/GlassCore/Tests/GlassCoreTests/PredictiveSearchTests.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/Packages/GlassCore/Tests/GlassCoreTests/PredictiveSearchTests.swift#L23) — `testDebounceIsRequestedBeforeFetch()`

The lockfile still lists FFmpegKit and VLCKit, while Aether permits compatible LibTrueHD patches. Regenerate and verify the approved pins on Xcode 27 without linking TrueHD directly. The debounce test leaves a checked continuation pending. Finish it and retain failing xcresult bundles to investigate exit 65 independently. **Low to medium risk** from dependency resolution. Run both CI jobs.

## P2 — Safe cleanup and dead code removal

### P2-01 — Remove obsolete preflight bookkeeping

- [`OrivioTV/Player/PlayerViewModel.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/PlayerViewModel.swift#L116) — `preflightTask, preflightToken, openWithPreflight`

The wrapper directly opens the engine and no probe sets the task or token. Remove the unused state and wrapper while retaining engine decision logging. **Low risk**.

### P2-02 — Retire the single-choice engine picker

- [`OrivioTV/Player/UI/PlayerInfoSheet.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/UI/PlayerInfoSheet.swift#L179) — `PlayerInfoSheet`
- [`OrivioTV/Player/UI/PlayerPickers.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/UI/PlayerPickers.swift#L166) — `PlayerPickers.engineRows`
- [`OrivioTV/Player/PlayerViewModel.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/PlayerViewModel.swift#L461) — `switchEngine(_:)`

Choosing the sole engine reloads the current stream. Show read-only engine information and remove the redundant action. **Low risk** if focus restoration is updated and saved preferences still decode.

### P2-03 — Remove inactive preview work

- [`OrivioTV/Player/ScrubThumbnailer.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/ScrubThumbnailer.swift#L17) — `playbackHealthy, cacheLane, refine, endScrub`
- [`OrivioTV/Player/PlayerViewModel.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/PlayerViewModel.swift#L1136) — `PreviewGate`

The cached-only preview reader never uses the old generation callbacks. Remove unused locks, polling and no-op calls while preserving cached frames and the playback cache. **Low risk** after checking callers.

### P2-04 — Remove unreachable legacy settings views

- [`OrivioTV/Screens/Settings/SettingsPages.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Screens/Settings/SettingsPages.swift#L393) — `ContentSettings, IntegrationsSettings`
- [`OrivioTV/Screens/Settings/AddonsSettingsPage.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Screens/Settings/AddonsSettingsPage.swift#L5) — `AddonsSettingsPage`

These views no longer appear in the settings categories. Remove unreachable UI only after checking shared declarations and keeping sync, backup decoding and existing live services intact. **Low to medium risk**. Update both project definitions if files are removed.

### P2-05 — Remove unreferenced helpers

- [`OrivioTV/Core/Models/AddonModels.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Core/Models/AddonModels.swift#L231) — `DefaultAddons.cinemeta`
- [`OrivioTV/Core/Services/Languages.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Core/Services/Languages.swift#L71) — `SubtitleFetcher.preferredSubtitleURL(meta:video:)`

The old default catalog constant and subtitle URL helper appear unused. Confirm references across targets before removing them and keep legacy manifest recognition. **Low risk**.

### P2-06 — Correct cache diagnostics and remove unused scrobble state

- [`OrivioTV/Player/PlayerViewModel.swift`](https://github.com/josiahschimmel/Glass/blob/bb3e097d634cea9a0cf13022ee511248fc364af6/OrivioTV/Player/PlayerViewModel.swift#L131) — `scrobbleStarted, refreshInfo(), scrobble(_:)`

The scrobble flag is written without being read and diagnostics label active caching as direct streaming. Remove the unused flag or use it for a tested session lifecycle, and derive cache status from the active session. **Low risk** if event ordering stays intact.

## Acceptance checks for approved work

- Keep both `xcode-27` jobs, `UNSIGNED=1`, `CODE_SIGNING_ALLOWED=NO`, `CODE_SIGNING_REQUIRED=NO` and `Glass-tvOS-unsigned.ipa` for BeamIPA. Keep project.yml and Glass.xcodeproj in sync.
- Verify TrueHD Atmos 5.1.2 and DD+ JOC on Apple TV 4K (3rd generation) with Sonos Arc. Check DV Profile 7 FEL conversion to 8.1, HDR10 fallback reporting, HDMI changes and cold starts.
- Exercise replay, recovery after short buffering, repeated seeks, exit during resolution, rapid live zapping and PiP. Check keyboard-to-results travel, Back, empty results and cancellation with the Siri Remote.
- Test single-manifest sync and restore, profile switches during sync, deletion propagation, Continue Watching, scrobbling and delayed English subtitles. Keep the existing restrictions in [AGENTS.md](AGENTS.md).
