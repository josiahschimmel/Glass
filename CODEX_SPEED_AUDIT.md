# Glass speed and cleanup audit

**Architect review · [main at 3fc4520](https://github.com/josiahschimmel/Glass/commit/3fc452057f4682d9e869b846e76213b4dac14278) · 17 proposals**

4 High · 8 Medium · 5 Low. Please mark individual IDs **approve**, **hold** or **skip** in the draft PR. All implementation is on hold.

| Start here | Expected benefit | Acceptance check |
|---|---|---|
| S01 | Resume responds faster on large libraries | No history traversal per candidate |
| S03 | Home shows useful content sooner | First eligible catalog appears before the slow peer finishes |
| S02 | Play benefits from work Detail already started | One request for a matching in-flight transition |
| S04 | Local Continue Watching cards appear offline or on a slow network | Zero remote dependencies for the initial local list |
| S13 | Less unused code to compile | Remove one isolated 1,233-line source from the app target |

**Evidence.** Static review of call paths, task ownership, references across Swift targets, Xcode source membership and asset manifests. The reference scan covered 167 tracked Swift files. Counts below are source facts, worked examples or proposed acceptance criteria. There are no device timing measurements in this report. Start with S01 and S03 for small, independently measurable changes. Measure S02 and S04 separately because both can change network contention.

**Verification.** “CI” means the existing `unsigned-ipa` build and `unit-tests` on `xcode-27`. The simulator job covers GlassCore. The IPA job compiles the app. Fixture checks below are suggested tests for approved changes, eligible for that test job where the logic is isolated in GlassCore. “Device” means a physical third-generation Apple TV 4K on tvOS 27 with the Siri Remote.

## High

### S01 · Remove repeated history scans from automatic source selection

- [`OrivioTV/Screens/Sources/StreamsView.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Sources/StreamsView.swift#L56-L61) lines 56–61, 137–166 · `context`, `runFinalPickIfReady`
- [`OrivioTV/Core/Stores/ProgressStore.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Stores/ProgressStore.swift#L92-L97) lines 92–97, 251–253 · `allEntries`, `lastLink(for:)`
- [`OrivioTV/Core/Sources/StreamSearch.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Sources/StreamSearch.swift#L291-L321) lines 291–321 · `AutoSelect.reuseLastLink`, `finalPick`

When earlier choices produce no candidates, the resume and shuffle fallbacks evaluate `context` inside the eligibility filter. Each evaluation computes the latest saved link by scanning history, even when link reuse is disabled. With 500 candidates and 2,000 progress records, that filter alone can visit **one million records** on the UI thread. Signature matching also checks each entry against an array of matches.

Build one context per synchronous selection attempt, looking up the last link only for the reuse decision. Exclude signature matches with a set of entry IDs while preserving the existing ordered arrays. **Low risk** if each retry reads fresh preferences and rejection state. **CI** can compare chosen IDs and tie order on fixtures. **Device** should compare selection CPU and time from results to player presentation for resume, shuffle and a rejected first link.

### S02 · Carry an in-flight Detail search through Play

- [`OrivioTV/Screens/Detail/DetailView.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Detail/DetailView.swift#L384-L409) lines 384–409, 452–462, 818–824 · `DetailPage.activate`, `play`
- [`OrivioTV/Screens/Detail/DetailModel.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Detail/DetailModel.swift#L167-L190) lines 167–190 · `startSourcePreview`, `stopPreview`
- [`OrivioTV/Screens/Sources/StreamsView.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Sources/StreamsView.swift#L35) lines 35, 78–82, 119–134 · `start`
- [`OrivioTV/Core/Sources/StreamSearch.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Sources/StreamSearch.swift#L39-L115) lines 39–115 · `start`, `entries`
- [`OrivioTV/Core/Networking/AddonClient.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Networking/AddonClient.swift#L112-L120) lines 112–120 · `streams`

On the high tier, Detail can start a fresh scrape after the 0.7-second settle and metadata load. Play pushes a new screen with its own search. Dismissing Detail cancels its search, so pressing Play mid-request can discard the wait already paid and issue a second fresh request.

Transfer ownership of matching in-flight work **before** the push. Match profile, exact manifest configuration and query, canonical type and episode ID, request options and timeout. Keep independent consumers, deliver the full list to Sources, and cancel when the last consumer leaves. Preserve fresh retries and avoid persisting or logging signed URLs. **Medium risk** from stale links or a missed completion during navigation. **CI** can exercise a fake delayed fetch with two consumers, cancellation and mismatched episodes. **Device** should show two starts falling to one for an overlapping request and lower Play-to-first-frame time. A completed preview stays outside this optimization.

### S03 · Publish the first usable catalog immediately

- [`OrivioTV/Screens/Home/HomeModel.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Home/HomeModel.swift#L190-L245) lines 190–245 · `load(stores:force:)`
- [`OrivioTV/Screens/Home/HomeView.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Home/HomeView.swift#L123-L134) lines 123–134 · `HomeView.body`

On an empty Home, the 400 ms batching check runs only when another task completes. If a usable result arrives at 100 ms and the next completion is at 2 s, the ready row can sit unpublished for **1.9 s**. Those times illustrate the scheduling gap.

Flush the first nonempty, displayable result immediately when there are no usable cached rows. Batch later updates and keep descriptor order, placeholder heights and the focused card stable. **Low risk** of an extra redraw or an initial hero change. **CI** can exercise first-empty, fast-success, cached and all-failed sequences with a controlled clock. **Device** should compare first focusable poster and hero stability with one slow catalog.

### S04 · Separate local Continue Watching from remote Next Up

- [`OrivioTV/Core/Services/MetaService.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Services/MetaService.swift#L39-L48) lines 39–48, 79–148 · `cachedShow`, `ContinueWatchingBuilder.build`
- [`OrivioTV/Screens/Home/HomeModel.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Home/HomeModel.swift#L244) lines 244, 287–306 · `refreshContinueWatching`
- [`OrivioTV/Screens/Home/HomeView.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Home/HomeView.swift#L317-L335) lines 317–335 · `HomeDataLifecycle.body`

The builder creates local progress cards, then waits for every one of up to **32** show lookups before returning any of them. The initial load and two debounced publisher snapshots can also trigger three builds on a quiet first mount. Cancellation can interrupt a build after lookups have started. Cache hits make the actual HTTP count variable.

Show the sorted local slice first, then merge Next Up using bounded concurrency and one refresh per distinct input revision. Preserve immediate removals, profile boundaries and focus by stable ID. Check cancellation before enrichment, Top Shelf export and recommendations. **Medium risk** of reordering or restoring a dismissed show. **CI** can check merge order, stale completions and dismissals. **Device** should verify one initial build per scope, immediate local cards with a stalled provider, and correct refresh after a real sync.

## Medium

### S05 · Reduce synchronous work before the first frame

- [`OrivioTV/App/OrivioTVApp.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/App/OrivioTVApp.swift#L7-L37) lines 7–37 · `init` and [`OrivioTV/App/AppStores.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/App/AppStores.swift#L5-L38) lines 5–38 · `AppStores.shared`
- [`OrivioTV/Core/Persistence/Persistence.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Persistence/Persistence.swift#L45-L53) lines 45–53, 107–117, 271–302 · `loadScoped`, `rawData`, `dataURL`
- [`OrivioTV/Core/Stores/ProgressStore.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Stores/ProgressStore.swift#L106-L116) lines 106–116 · `ProgressStore.load`
- [`OrivioTV/Core/Stores/WatchedStore.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Stores/WatchedStore.swift#L27-L35) lines 27–35 · `WatchedStore.load`
- [`OrivioTV/Core/Stores/LibraryStore.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Stores/LibraryStore.swift#L23-L31) lines 23–31 · `LibraryStore.load`
- [`OrivioTV/Core/Stores/CollectionsStore.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Stores/CollectionsStore.swift#L222-L225) lines 222–225 · `CollectionsStore.init`

Progress, watched and library alone make seven synchronous scoped loads during main-actor store construction. File lookups repeatedly ask to create the data directory. Collections also reads and decodes its library inline. Large saved histories amplify the cost.

Make read-only path construction free of directory creation and ensure directories on writes, including after cache eviction. Profile again before moving any large decodes to a worker with an independent decoder. Keep repair, migrations and profile selection ordered, and block sync, saves and dependent views until their data is ready. **High risk** for deferred hydration if empty state gets written back. **CI** can check missing files, legacy fallback and round trips. **Device** should compare process launch to first frame and interactive Home on fresh and large profiles, including immediate backgrounding.

### S06 · Give visible Detail pages priority over speculative work

- [`OrivioTV/Screens/Home/HomeView.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Home/HomeView.swift#L1012-L1017) lines 1012–1017 · `HomeBackdrop`
- [`OrivioTV/Screens/Detail/DetailView.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Detail/DetailView.swift#L366-L382) lines 366–382 · `DetailPage` activation task
- [`OrivioTV/Screens/Detail/DetailModel.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Detail/DetailModel.swift#L96-L145) lines 96–145, 195–245 · `performLoad`, `DetailModelCache.warm` and `prefetch`

A 1.5 s Home dwell and up to two neighboring Detail pages can start the full enrichment chain. A model publishes its core metadata early, then may request comments, cast, seasons and ratings. The eight-model cache limits retained entries but eviction does not cancel those tasks. A page can also schedule neighbors after it has gone inactive during an await.

Warm base metadata and artwork first. Promote shared work when a page becomes visible, defer optional sections and trailer lookup until needed, and cancel superseded speculation after checking active consumers. Recheck cancellation after awaiting the model and before scheduling neighbors. **Medium risk** of slower trailer or secondary section arrival. **CI** can test cancellation and promotion with fake loaders. **Device** should count offscreen requests across ten dwell-and-move actions and compare time to usable Detail and Back navigation.

### S07 · Reserve image capacity for visible posters

- [`OrivioTV/Design/ImagePipeline.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Design/ImagePipeline.swift#L28-L43) lines 28–43, 57–91, 144–157 · `downloadURL`, `image`, `prefetch`
- [`OrivioTV/Core/Performance/PerformanceProfile.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Performance/PerformanceProfile.swift#L56-L58) lines 56–58 · `backdropMaxPixels`, `imageCacheBytes`
- [`OrivioTV/Screens/Home/HomeModel.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Home/HomeModel.swift#L275-L280) lines 275–280 · `recomputeHero` and [`OrivioTV/Screens/Detail/DetailModel.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Detail/DetailModel.swift#L213-L220) lines 213–220 · `prefetch`

ImageIO downsampling and same-size request sharing already exist. Each prefetch call can enqueue 12 tasks, and a miss starts user-initiated work even for speculative art. Three full 3840 × 2160 four-byte hero images cost about **95 MiB** decoded against a 256 MiB high-tier cache budget, before neighbor art. Actual cost varies with the source.

Start with one speculative backdrop at a time across screens. Discard obsolete queued work, let visible requests jump ahead or join existing work, and preserve the current hero’s resolution. **Medium risk** of later art on a fast swipe. **CI** can check concurrency and deduplication with fake images. **Device** should compare peak resident memory, visible-poster latency, cache hits and dropped frames during repeated row changes.

### S08 · Transform each incoming catalog once

- [`OrivioTV/Screens/Home/HomeModel.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Home/HomeModel.swift#L227-L284) lines 227–284 · `apply`, `recomputeHero`
- [`OrivioTV/Core/Stores/SettingsModels.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Stores/SettingsModels.swift#L139-L140) lines 139–140 · `HomeSettings.maxHomeRows`

Every flush revisits all descriptors, linearly searches old rows for missing results and transforms every eligible poster before keeping 30. With 30 rows of 100 eligible items, one full pass makes **3,000** poster transformations for **900** displayed items. The hero key also publishes on equal assignments.

Index existing rows, process only changed results and stop after 30 eligible unique items in the existing filter order. Invalidate on presentation setting changes and publish the hero key only when it changes. **Low risk** if stale fallback rows and empty final rows retain their current behavior. **CI** can check duplicates, unreleased items, empty responses and ordering. **Device** should compare main-thread time across staggered completions.

### S09 · Reuse Home row positions during focus moves

- [`OrivioTV/Screens/Home/HomeView.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Home/HomeView.swift#L454-L491) lines 454–491, 613–706 · `rowKeys`, `focusedIndex`, `rowsStack`, `kind(of:)`, `placeholder`, `rowSlot`

The live row window already reduces view work. Computing a slot still rebuilds ordered keys and searches them for both the focused and current row. A full 30-slot pass in rows can build 60 key arrays before placeholder lookups. Finding a row’s kind scans the catalog again.

Compute one ordered layout snapshot with index, kind and first index per kind for the current row composition. Reuse it throughout the pass and keep the measured heights, focus IDs and live radius. **Medium risk** of stale positions when Continue Watching appears or disappears. **CI** can verify index mappings across insertions. **Device** should compare slow frames and press-to-focus latency over 30 rows, including rapid reversal, sidebar return and removal of the focused card.

### S10 · Reduce repeated parsing per AIOStreams result

- [`OrivioTV/Core/Models/StreamModels.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Models/StreamModels.swift#L126-L186) lines 126–186, 222–241 · `StreamTraits.init`, `resolution`, `resolutionTag`, `StreamEntry.init`
- [`OrivioTV/Core/Sources/StreamSearch.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Sources/StreamSearch.swift#L109-L115) lines 109–115 · `entries`

Entry construction already runs off the main actor. Both resolution helpers run the same 4K expression, and display fields split the same title three times. At 1,000 entries that is 1,000 redundant 4K checks and 2,000 extra splits.

Share the 4K result and split once. Keep grading tier and display label distinct for interlaced, SD and mixed labels. **Low risk** of parsing drift. **CI** can compare complete fixture outputs, including IDs, scores and ordering. **Device** should time response-to-entries CPU and allocations on identical sanitized payloads.

### S11 · Stop rebuilding sorted source lists on unrelated redraws

- [`OrivioTV/Screens/Sources/StreamsView.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Sources/StreamsView.swift#L246-L249) lines 246–249, 287–342 · `groups`, `list`
- [`OrivioTV/Core/Sources/StreamSearch.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Sources/StreamSearch.swift#L202-L243) lines 202–243 · `SourceFilters.group`
- [`OrivioTV/Screens/Detail/DetailModel.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Detail/DetailModel.swift#L167-L185) lines 167–185 · `startSourcePreview`

With filters enabled, each group computation scans each provider list once per tier, including Other, then sorts before truncation. Detail separately sorts the complete filtered list to keep three. Selection or overlay state can invalidate the list without changing its entries.

Bucket entries once and reuse a result keyed by search revision, filter settings, selected provider and provider order. Keep a stable top three for preview and preserve its badges over the full set. **Medium risk** of stale results or changing ties. **CI** can compare IDs against current output for ties, unknown tiers and filters off. **Device** should see zero regrouping on an unchanged list during resolution overlays and stable first-link focus.

### S12 · Keep channel and guide cache reads off the UI thread

- [`OrivioTV/Core/Services/LiveTVService.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Services/LiveTVService.swift#L38-L99) lines 38–99 · `LiveTVModel.init`, `rebuildIndexes`
- [`OrivioTV/Core/Services/EPGService.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Services/EPGService.swift#L25-L70) lines 25–70 · `EPGGuide.init`, `dateRange`
- [`OrivioTV/Screens/LiveTV/LiveTVView.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/LiveTV/LiveTVView.swift#L20-L21) lines 20–21, 102, 606–625 · `LiveTVView`, `HomeLiveChannelsRow`

First use of each singleton can synchronously decode an entire cached playlist or guide on the main actor. Channel grouping and ID indexing add full passes. This affects Live TV entry and potentially pinned Home channels. A regular launch without those consumers may pay none of it.

Read and index immutable snapshots on demand off the main actor. Share the initial load and validate the current source fingerprint before publishing. **Medium risk** of a late snapshot overwriting a refresh or delaying the first tile. **CI** can check cold, valid and stale snapshots. **Device** should measure first focused channel and guide opening with a large playlist, then verify favorites, reminders, live sports and catch-up.

## Low

### S13 · Retire the isolated upstream Watch Party implementation

- [`OrivioTV/Core/Sync/WatchParty.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Sync/WatchParty.swift) · `WatchPartyService`, `WatchPartyPlayer`, `PartyRealtimeChannel` and eight party models
- [`project.yml`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/project.yml#L25-L29) lines 25–29 · Glass sources · [`Glass.xcodeproj/project.pbxproj`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/Glass.xcodeproj/project.pbxproj#L107) lines 107, 943 · Sources phase

All 11 non-private top-level types occur only in this file across Swift targets. There is no player conformance or external service entry point. The target still compiles **1,233 lines / 48,455 source bytes**. The lazy singleton gives no evidence of an active heartbeat.

Remove this file and its project references, keeping XcodeGen’s directory-based source list and the checked-in project consistent. Preserve shared account and sync services. **Low risk** of losing a future integration starting point. **CI** and a reference scan can verify removal. Compare clean Swift compilation time separately from IPA size, which depends on linker stripping. No device speedup assumed.

### S14 · Delete the empty scraper path

- [`OrivioTV/Core/Sources/StreamResolver.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Sources/StreamResolver.swift#L71-L78) lines 71–78 · `PluginHost`
- [`OrivioTV/Core/Sources/StreamSearch.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Sources/StreamSearch.swift#L65-L66) lines 65–66, 85–99 · `StreamSearch.start`

`enabledScrapers` always returns an empty array. Its only search consumer builds states and contains a second task loop for a method that itself always returns no streams. Remove the stub, its reference model and both plugin-only loops. Keep the real manifest task group and `LiveStreamOptions`. **Low risk** because zero scrapers run today. **CI** plus reference checks suffice for removal. Expect a smaller search implementation with unchanged request counts.

### S15 · Trim unused provider sign-in and availability helpers

- [`OrivioTV/Core/Services/DebridService.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Services/DebridService.swift#L30) lines 30, 80–180, 289–296, 348–353 · `DebridService.cachedHashes`, `validate`, device-code and PIN helpers, `Premiumize.cached` and `TorBox.cached`
- [`OrivioTV/Core/Sources/StreamResolver.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Sources/StreamResolver.swift#L25-L41) lines 25–41 · `resolve` and [`OrivioTV/Screens/Library/CloudLibraryView.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Library/CloudLibraryView.swift#L203-L215) lines 203–215 · provider reads

The old sign-in, validation and availability entry points have no callers. Their internal helpers account for roughly 110 lines together. Remove only those isolated routines and their private dependencies. Preserve working resolution, cloud reads, stored settings and backup compatibility. **Low risk** if the boundary stays narrow. **CI** plus reference checks verify the cut. Smoke-test existing configured sources on **device**. No network savings are assumed for unused functions.

### S16 · End catalog refresh timers with their owner

- [`OrivioTV/Screens/Home/HomeModel.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Home/HomeModel.swift#L113) lines 113, 382–394 · `refreshTimer`, `scheduleAutoRefresh`
- [`OrivioTV/Core/Stores/SettingsModels.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Stores/SettingsModels.swift#L139) line 139 · `HomeSettings.autoRefreshMinutes`

Automatic refresh defaults to off. When enabled, the run loop retains the repeating timer. Its closure clears the shared catalog cache before checking whether the weak model still exists. A discarded five-minute timer could cause **12 unnecessary cache clears per active hour**.

Invalidate the timer when its owner is released and guard owner validity before any cache operation. **Low risk** if refresh continues for mounted scopes and remains disabled at zero. **CI** covers compilation. **Device** should verify no cache clear after releasing a model and one refresh per interval for a live one.

### S17 · Remove isolated UI and model helpers

| Path | Declarations with no other Swift references |
|---|---|
| [`OrivioTV/App/NavChrome.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/App/NavChrome.swift) | `NavItemLabel` |
| [`OrivioTV/App/PlayActions.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/App/PlayActions.swift) | `PlayActionsKey` |
| [`OrivioTV/Design/Components/Buttons.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Design/Components/Buttons.swift) | `PrimaryCapsuleButton` |
| [`OrivioTV/Core/Models/AddonModels.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Models/AddonModels.swift) | `isStreamAddon`, `isSubtitleAddon` |
| [`OrivioTV/Core/Stores/AddonManager.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Stores/AddonManager.swift) | `metaAddons` |
| [`OrivioTV/Core/Models/StreamModels.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Models/StreamModels.swift) | `StreamScoring.resolutionRank` |
| [`OrivioTV/Core/Performance/PerformanceProfile.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Performance/PerformanceProfile.swift) | `imageMaxPixels`, `engineReadAheadBytes`, `cacheWorkers` |

Remove these ten declarations only. They have no external reads or call sites in the checked sources. Preserve the active button styles, actual query and resolution helpers, cache budgets and all serialized fields. **Low risk** of a missed conditional reference. **CI** and a repeat symbol scan cover this source cleanup. No measurable runtime gain assumed.

## Boundaries and measurement

- **Playback start.** Time Play → results → selected source → presentation → first visible video separately. [`OrivioTV/Player/PlayerViewModel.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Player/PlayerViewModel.swift) (`openEngine`, `cachedPlaybackURL`) calls [`OrivioTV/Core/Cache/MediaCacheServer.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Cache/MediaCacheServer.swift) (`beginSession`, lines 934–1041) synchronously for eligible cached files. Measure queue wait and file setup in Instruments if a delay remains after selection. No change to the proxy, engine or media delivery is proposed.
- **Live TV and inherited settings.** [`OrivioTV/Core/Stores/SettingsModels.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Stores/SettingsModels.swift) enables Live TV by default. [`OrivioTV/App/RootView.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/App/RootView.swift) routes the tab and [`OrivioTV/Core/Services/EPGService.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Core/Services/EPGService.swift) already gates the reminder timer on pending items. Keep active channels and sports. The dormant `HomeLayoutSettings`, `ContentSettings` and `IntegrationsSettings` in [`OrivioTV/Screens/Settings/SettingsPages.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Settings/SettingsPages.swift) remain outside approval under the earlier settings hold. [`OrivioTV/Screens/Settings/AddonsSettingsPage.swift`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Screens/Settings/AddonsSettingsPage.swift) also contains active profile screens. Keep the one-time Nuvio migration and existing persistence keys.
- **Assets.** All 12 PNGs in [`OrivioTV/Assets.xcassets`](https://github.com/josiahschimmel/Glass/tree/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Assets.xcassets) are named in their local manifests. [`OrivioTV/Assets.xcassets/App Icon & Top Shelf Image.brandassets/Contents.json`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/OrivioTV/Assets.xcassets/App%20Icon%20%26%20Top%20Shelf%20Image.brandassets/Contents.json) assigns both Top Shelf sets, together 9,067,928 source bytes. [`project.yml`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/project.yml) selects the brand set. No orphan PNG was established. Check compiled `Assets.car` before estimating IPA savings.
- **Protected scope.** Keep [`Glass.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`](https://github.com/josiahschimmel/Glass/blob/3fc452057f4682d9e869b846e76213b4dac14278/Glass.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved), AetherEngine 7.82.0, LibTrueHD 3.2.1, TrueHD Atmos 5.1.2 MAT, Dolby Vision, E-AC-3 Atmos stream-copy, the five-second badge, English-only subtitles, account sync, CI and unsigned signing settings unchanged. No additional player, store or sign-in UI. Wave 1 fixes and held work stay closed to this review.
- **Compare fairly.** Use the same Release build settings, profile, title, provider and network. Separate cold and warm runs. Compare median and slow-tail timings over repeated runs, plus request counts, memory and focus hitches. Use synthetic or sanitized fixtures and never record manifest credentials or signed links. Report regressions alongside wins before expanding the approved scope.
