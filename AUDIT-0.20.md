# Glass 0.20 audit

Report only. Nothing in this file is changed by this PR except where marked
**fixed in 0.20**. Ranked by impact on the owner's setup (Apple TV 4K, tvOS 27,
Sonos Arc 5.1.2 over eARC). Out of scope: KSPlayer, VLCKit, external players, an
add-on store, debrid sign-in, non-English subtitles, Live TV and profile PIN.

Method: read-through of `OrivioTV/` (about 32.7k lines), GlassCore, and
AetherEngine 7.83.1 where it touches disk or the audio session. Nothing in this
report was profiled on the Apple TV. Every "Apple TV test" entry still needs a
device run.

| # | Area | Severity | Apple TV test |
|---|---|---|---|
| 1 | Disk: two 200 MB caches | High | Yes |
| 2 | Atmos read as Surround on HDMI | High | Yes (**fixed in 0.20**) |
| 3 | Clear Cache freed nothing until relaunch | High | Yes (**fixed in 0.20**) |
| 4 | Main thread waits on the cache queue at Play | Medium | Yes |
| 5 | Cold launch decodes every store on main | Medium | Yes |
| 6 | Engine temp left after a kill | Medium | Yes (**fixed in 0.20**) |
| 7 | Next-episode prewarm off with the hybrid cache | Medium | Yes (noted, unchanged) |
| 8 | Size floor is runtime-scaled, not flat 250 MB | Medium | No (decision) |
| 9 | Transport geometry overlap (focus) | Medium | Yes |
| 10 | Focus-art trim does syscalls inside a sort | Low | No |
| 11 | Diagnostics `queue.sync` on background | Low | No |
| 12 | Recommendation rows had no switch | Low | Yes (**fixed in 0.20**) |
| 13 | Dead code: debrid / TorrServer | Low | No |
| 14 | Dead code: AvatarCatalog | Low | No |
| 15 | Dead code: Live TV (`isLive`) leftovers | Low | No |
| 16 | Dead code: scrub previews | Low | No (**fixed in 0.20**, stub file left) |
| 17 | Binary: asset catalog PNGs | Low | No |
| 18 | Speed notes: Home, Detail, Sources, first frame, seek | Info | Yes |

---

## 1. Disk: two 200 MB caches (High)

- **Where:** `OrivioTV/Core/Networking/HTTP.swift:46` (`URLCache` disk 200 MB)
  and `OrivioTV/Design/FocusArtView.swift:159` (`FocusArtStore.capBytes = 200 << 20`).
- **Root cause:** the shared URLCache (artwork and API responses) and the
  folder focus-art store each fill to 200 MB by design. Together that is about
  400 MB of the roughly 440 MB of app data reported on the Apple TV. Focus art
  only trims after a write (`FocusArtView.swift:170-196`), and only down to 150 MB.
- **Proposed fix:** owner decision. URLCache stays at 200 MB, as asked. For focus
  art, either lower the cap to 50 to 100 MB, or store a downsampled
  (1920 px) HEIC instead of the original 3 to 4 MB GIF/PNG body. 0.20's
  Settings › Playback › Storage shows the split, so the next device run measures it.
- **Apple TV test:** yes. Browse folders with animated art, then read the Storage row.

## 2. Atmos read as Surround on HDMI (High, fixed in 0.20)

- **Where:** `Packages/GlassCore/Sources/GlassCore/SetupProfile.swift:47`,
  `OrivioTV/Player/UI/PlayerInfoSheet.swift:615`.
- **Root cause:** `AVAudioSession.renderingMode` is `.notApplicable` unless the
  selected port is CarPlay or AirPlay (Apple's documentation), so on HDMI the
  Atmos branch never fired.
- **Fix:** HDMI advertising more than 8 channels is Atmos (the Arc reports 32),
  6 to 8 channels is Surround, everything else is Stereo. A manual setting wins.
  The rule has tests.
- **Apple TV test:** Settings › Subtitles & Audio footer should read
  "Auto: Atmos (HDMI, 32 channels)" on the Arc, and Stereo on TV speakers.

## 3. Clear Cache freed nothing until relaunch (High, fixed in 0.20)

- **Where:** the old `CacheCleaner.clear` (`SettingsPages.swift`, the About page).
- **Root cause:** it cleared `URLCache.shared`, not the cache that `HTTP.session`
  uses. It then deleted that cache's folder while its store was open. It also
  deleted the Home snapshot.
- **Fix:** the cache is now cleared in place through `HTTP.urlCache`. Only cache
  buckets go (GlassCore `StoragePolicy`, with tests). The control moved to
  Settings › Playback › Storage, and it is off during playback and Picture in Picture.
- **Apple TV test:** Clear cache. The Storage total should drop at once, with no relaunch.

## 4. Main thread waits on the cache queue at Play (Medium)

- **Where:** `OrivioTV/Player/PlayerViewModel.swift:989` calls
  `MediaCacheServer.beginSession`, which returns `q.sync { … }`
  (`OrivioTV/Core/Cache/MediaCacheServer.swift:1024`) on the main actor.
- **Root cause:** with the hybrid cache on, Play, a source switch and the next
  episode all block the main thread until the cache queue is free. That queue
  also runs session teardown, storage-floor checks and the write path.
  Teardown already avoids the big unlink (rename, then unlink elsewhere,
  `MediaCacheServer.swift:1183-1206`), but the wait is unbounded.
- **Proposed fix:** an async `beginSession` that hands the proxied URL back on
  main, so the switching cover keeps animating. Alternatively, a deadline that
  falls back to the direct URL.
- **Apple TV test:** yes. With the hybrid cache on, switch sources mid-film and
  watch for a frozen cover (`-launchTiming` hitch lines).

## 5. Cold launch decodes every store on main (Medium)

- **Where:** `OrivioTV/App/AppStores.swift:9-24` (16 stores built in
  `OrivioTVApp.init`), each going through `Persistence.load` → disk read, zlib,
  JSON decode (`Persistence.swift:46-55`). Also the static stores in
  `PlaybackMemory.swift:16,40-41` and `StreamSearch.swift:230`.
- **Root cause:** progress, watched, library and collections grow with use, and
  all of them decode before the first frame of Home.
- **Proposed fix:** measure first (`-launchTiming`, the "stores" mark). If it is
  over about 150 ms, load progress, watched and collections off main and publish.
  Home already paints its own snapshot off main (`HomeModel.swift:214`).
- **Apple TV test:** yes, a cold launch timing on the 4K.

## 6. Engine temp left after a kill (Medium, fixed in 0.20)

- **Where:** AetherEngine writes `tmp/aether-segments/<uuid>` and
  `tmp/aether-software-packets/<uuid>`. Glass's launch sweep
  (`Diagnostics.swift`, `PlayerTempSweep`) did not include them.
- **Root cause:** the engine deletes its folder when a session ends normally.
  After a kill, its own sweep waits for the next load and for folders 1 h old,
  16 at a time.
- **Fix:** the launch sweep and Clear cache take engine folders created before
  the sweep started.
- **Apple TV test:** kill the app mid-film, relaunch, and check the
  "Engine temp" line.

## 7. Next-episode prewarm skipped with the hybrid cache (Medium, noted, unchanged)

- **Where:** `OrivioTV/Player/PlayerViewModel+Flow.swift:67`
  (`PrewarmPolicy.shouldPrewarm(…, hybridCache:)`).
- **Effect:** binge-watching with the hybrid cache on pays a full resolve and
  open at each episode change.
- **Proposed fix:** none for now, as the owner asked. If it comes back, resolve
  the link only (no bytes), so the cache session is never shared.

## 8. Size floor is runtime-scaled, not a flat 250 MB (Medium, owner decision)

- **Where:** `Packages/GlassCore/Sources/GlassCore/StreamTraits.swift:374-387`,
  used by `StreamSearch.minimumLinkSize` (`StreamSearch.swift:112-115`).
- **Finding:** the brief asks to keep "the flat 250 MB size floor". Main has
  carried S1 since #33: 2 MB per minute of runtime, between 40 MB and 250 MB,
  and 50 MB for an episode with no runtime. 250 MB applies only to films of
  125 minutes or more, or with no runtime. This PR does not change it.
- **Proposed fix:** none unless the owner wants the flat floor back. That would
  be a one-line change to return `defaultBytes`.

## 9. Transport geometry overlap: focus (Medium)

- **Where:** `OrivioTV/Player/UI/PlayerTransport.swift`. The glyph row ends
  around y=961, and the bar starts at y=950 under `.allowsHitTesting(false)`.
- **Root cause:** 0.19 fixed the stuck glyph row by capturing arrows in code.
  The overlapping frames remain, so any other path left to the focus engine
  (a new control, a popover) can land the same way.
- **Proposed fix:** give the glyph row and the bar separate frames, about 12 pt
  apart, and keep the 0.19 capture. Check `focus move failed` lines in
  diagnostics after a session.
- **Apple TV test:** yes.

## 10. Focus-art trim does syscalls inside a sort (Low)

- **Where:** `OrivioTV/Design/FocusArtView.swift:183-192`. `info(_:)` calls
  `resourceValues` from the sort comparator, so O(n log n) file metadata reads
  run on every trim.
- **Proposed fix:** read `(date, size)` once per file, then sort the tuples.

## 11. Diagnostics `queue.sync` on background (Low)

- **Where:** `OrivioTV/Player/Diagnostics.swift:343` (`setActive(false)`) and
  `:351` (`finish()`), both on main.
- **Root cause:** by design, a flush before suspension. It is only bounded by
  the capture queue's backlog, and only while capture is on.
- **Proposed fix:** none needed. If it ever shows in hitch logs, cap the flush
  at 250 ms.

## 12. Recommendation rows had no switch (Low, fixed in 0.20)

- **Where:** `HomeSettings.afterWatchingRows` (`SettingsModels.swift:127`).
- **Fix:** Settings › Appearance › Home › Recommendation rows. Turning it off
  clears the rows at once (`HomeModel.refreshContinueWatching`).

## 13. Dead code: debrid / TorrServer (Low)

- **Where:**
  - `OrivioTV/Core/Services/DebridService.swift` (340 lines, including TorrServer
    at `:321`)
  - `OrivioTV/Core/Sources/StreamResolver.swift:33-48`
  - `OrivioTV/Core/Stores/SettingsStores.swift:73-82` (`DebridStore`,
    `TorrentSettingsStore`)
  - `OrivioTV/App/AppStores.swift:19-20, 36, 50, 70-71`
- **Finding:** these run only for a stream with no URL (`isTorrent`).
  AIOStreams sends URLs. There is no UI to enter a key, by design (debrid
  sign-in is out of scope). The two stores still load at every launch and
  every profile switch.
- **Proposed fix:** remove the stores and service, and turn the torrent branch
  into a plain "This source can't be played" error. That cuts launch work,
  not much binary.

## 14. Dead code: AvatarCatalog (Low)

- **Where:** `OrivioTV/Core/Stores/AvatarCatalog.swift` (65 lines). Nothing
  outside the file references `AvatarCatalog.shared`.
- **Finding:** it is never instantiated, and its `avatar-catalog.json` is kept
  by Clear cache as asked.
- **Proposed fix:** remove it with the next project-file change, and delete
  `avatar-catalog.json` in a migration.

## 15. Dead code: Live TV (`isLive`) leftovers (Low)

- **Where:**
  - `AetherPlaybackEngine(isLive: false)` (`PlayerViewModel.swift:354`) and
    `options.isLive = live` (`AetherPlaybackEngine.swift:45-46, 310`)
  - `ScrobblePolicy.allows(…, isLive: false, isRecording: false, …)`
    (`PlayerViewModel+Flow.swift:301`, `PlayerViewModel.swift:1169`)
  - `LiveStreamOptions.split`, IPTV-style `url|User-Agent=…`
    (`StreamResolver.swift:55-76`)
  - `Color.live` (`Design/Tokens.swift:62`)
  - The Live TV file cleanup migration (`OrivioTVApp.swift:95-98`)
- **Proposed fix:** drop the constant parameters. Keep the migration for one
  more release, then remove it.

## 16. Dead code: scrub previews (Low, fixed in 0.20)

- **Where:** `OrivioTV/Player/ScrubThumbnailer.swift`.
- **Finding:** it only read `OrivioCache/scrub`, which nothing writes since
  `generatesBackgroundScrubPreviews = false`.
- **Fix:** the reader and the player hooks are removed, and the launch sweep
  deletes the folder. The file is now a comment-only stub, because deleting it
  needs a pbxproj edit. Delete it with the next project-file change.

## 17. Binary: asset catalog PNGs (Low)

- **Where:** `OrivioTV/Assets.xcassets` (8 MB in source). The largest:
  - `topshelf@2x.png` (1.7 MB) and `topshelf-wide@2x.png` (1.7 MB)
  - App Store icon layers `back@2x.png` (1.1 MB) and `front@2x.png` (1.0 MB)
  - `topshelf.png` and `topshelf-wide.png` (0.65 MB each)
- **Finding:** these are uncompressed, high-detail PNGs. Most of the roughly
  56 MB install is AetherEngine with FFmpeg and the TrueHD and Dolby Vision FEL
  traits, which are required.
- **Proposed fix:** lossless-optimise the PNGs (oxipng or pngquant at high
  quality), probably 30 to 60% smaller. Leave the engine alone. Do not remove
  anything yet.

## 18. Speed notes (Info)

- **Cold launch:** see #5. Home paints its snapshot off main, then revalidates.
- **Home:** recommendation rows cost a TMDB round-trip per finished title
  (`HomeModel.swift:377-418`), cached per title. Switching them off now skips
  the lookups.
- **Detail:** TMDB requests are deduped in flight (0.19 #39). The trailer
  autoplay delay is a setting.
- **Sources:**
  - Entries are parsed and scored off main (`StreamSearch.swift:150-185`).
  - The grouped list is memoised per settings and route
    (`StreamSearch.sourceList`). Ranking reads each score once (`SourceRanking.ordered`).
- **Time to first frame:**
  - The VOD loopback starts at 1.5 s buffered (PR38 item 8).
  - The hybrid cache's startup hold lifts 4 s after the first frame.
  - #4 is the remaining main-thread wait.
- **Seek:**
  - With the hybrid cache, seeks inside the cached span are served from disk.
  - Without it, each seek is a new ranged request.
  - Worth a device timing on both, with `[seek]` diagnostics.
