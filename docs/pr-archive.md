# Glass pull request archive

This snapshot covers PRs #1–#23 before the planned departure from the Orivio fork network. It contains 23 descriptions and 21 conversation comments. GitHub recorded no formal reviews or inline review comments. Dates are in UTC. The text blocks preserve the original Markdown except for one AIOStreams address in #2, marked `[redacted]`.

| PR | Title | State | Comments |
| --- | --- | --- | ---: |
| [#1](#pr-1) | Glass v1 — Milestone 1: Rebrand, AetherEngine 5.1.2, xcode-27 IPA CI, & Handoff Docs | Merged | 0 |
| [#2](#pr-2) | Milestone 2: one AIOStreams URL, English subtitles, live search | Merged | 0 |
| [#3](#pr-3) | Glass tvOS audit — 28 proposals for architect review | Closed without merge | 10 |
| [#4](#pr-4) | PR 1a — Live playback badges, English subtitle selection, manifest URLs and CI diagnostics | Merged | 0 |
| [#5](#pr-5) | PR 1b — Recover from buffering, reopen replay, guard playback changes and rank audio tracks | Merged | 1 |
| [#6](#pr-6) | Glass speed and cleanup audit — 17 proposals for architect review | Closed without merge | 4 |
| [#7](#pr-7) | Speed audit PR A — Remove unused Watch Party, scraper and provider code | Merged | 0 |
| [#8](#pr-8) | Speed audit PR B — Show Home sooner and reduce source and artwork work | Merged | 0 |
| [#9](#pr-9) | Speed audit PR C — Show local progress sooner and reuse active Detail searches | Merged | 0 |
| [#10](#pr-10) | Review four follow-ups for Next Up, Top Shelf and stream size parsing | Closed without merge | 3 |
| [#11](#pr-11) | Follow-up 1 — Recover failed Next Up lookups and block stale episode actions | Merged | 0 |
| [#12](#pr-12) | Follow-up 2 — Refresh Top Shelf reliably and guard stream size conversion | Merged | 0 |
| [#13](#pr-13) | External review PR 1 — Play exact Top Shelf episodes and end old sessions before handoff | Merged | 1 |
| [#14](#pr-14) | External review PR 2 — wait for HDMI on exit, keep healthy links and remove external launches | Merged | 0 |
| [#15](#pr-15) | M4 follow-up — keep healthy links eligible when changing episodes | Merged | 0 |
| [#16](#pr-16) | Expose Home trailer controls and remove unused Settings, Library and player UI | Merged | 0 |
| [#17](#pr-17) | Player PR 1 — opt-in diagnostics, startup stages, source recovery and Now Playing | Merged | 0 |
| [#18](#pr-18) | Remove Live TV and sports channels and clean up stored provider credentials | Merged | 0 |
| [#19](#pr-19) | Document pending player and CI decisions and the Apple TV checklist | Merged | 0 |
| [#20](#pr-20) | Add optional AIOStreams ordering, resolution-aware failover, GET retry and manifest refresh | Closed without merge | 1 |
| [#21](#pr-21) | Show tvOS HDMI audio output and restore display re-sync on triple Play/Pause | Closed without merge | 1 |
| [#22](#pr-22) | Add optional AIOStreams ordering, resolution-aware failover, GET retry and manifest refresh | Open | 0 |
| [#23](#pr-23) | Show tvOS HDMI audio output and restore display re-sync on triple Play/Pause | Open | 0 |

<a id="pr-1"></a>

## #1 — Glass v1 — Milestone 1: Rebrand, AetherEngine 5.1.2, xcode-27 IPA CI, & Handoff Docs

- **State** · Merged
- **Head branch** · `feat/glass-m1`
- **Opened** · `josiahschimmel` on 2026-12-12T04:12:16Z
- **Merged** · 2026-12-12T05:48:56Z in `6cc9e17d1257f9368e8b62dd43c611a754852cbb`

### Description

`````markdown
<!-- CURSOR_AGENT_PR_BODY_BEGIN -->
Milestone 1 of Glass v1: the Apple TV app is renamed Glass, playback is AetherEngine only, and GitHub Actions builds an unsigned tvOS IPA. This machine has no Xcode, so the `xcode-27` workflow is the compile check.

## What changed

- **Rebrand.** Display name Glass, bundle id `com.josiahschimmel.glass`, project and scheme `Glass`. Sources stay in `OrivioTV/`.
- **AetherEngine 7.82.0 + LibTrueHD 3.2.1.** Local package `Packages/GlassPlayback` pins the engine exactly and turns on traits `TrueHDObjectAudio` and `DolbyVisionFelCurves`. `AetherPlaybackEngine` loads every title (VOD, Live TV, sports) with `objectAudioRendering: .render(.l512)`, Dolby Vision Profile 7 → 8.1 (`foldsDolbyVisionFEL`, `DolbyVisionFelCurves`), and E-AC-3 JOC on the AVPlayer HLS stream-copy path. tvOS deployment target is 17.4.
- **Removed.** KSPlayer, VLCKit, `DVSampleEngine` / Classic player, vendored `libdovi.xcframework`, and external-player handoff (Infuse and the other apps).
- **CI.** `.github/workflows/build-tvos-ipa.yml` on `runs-on: xcode-27` (`workflow_dispatch`, push to `main`, pull requests). `UNSIGNED=1` sets `CODE_SIGNING_ALLOWED=NO`.
- **Docs.** `AGENTS.md` is the architecture. `HANDOFF.md` has the verified API symbols, commit SHAs, and a resume prompt for Milestone 2.

The first `unsigned-ipa` run failed because the engine deletion dropped `Atomic`, `PlayerProbe`, `ProbeGate`, `ColorProbeServer`, and `PlayerTempSweep`. Those types are back in `OrivioTV/Player/Diagnostics.swift`. Deep links no longer call `ExternalPlayback`.

## Files

- Added: `AGENTS.md`, `HANDOFF.md`, `Packages/GlassPlayback/`, `OrivioTV/Player/Engine/AetherPlaybackEngine.swift`, `OrivioTV/Player/Diagnostics.swift`, `.github/workflows/build-tvos-ipa.yml`
- Updated: `project.yml`, `Glass.xcodeproj`, `Config/Info.plist`, `scripts/make-ipa.sh`, player, navigation, settings, detail, and sources screens
- Removed: `OrivioTV/ClassicPlayer/`, `OrivioTV/Player/Engine/DV/`, `KSEngine.swift`, `VLCEngine.swift`, `ExternalPlayers.swift`, `Vendor/KSPlayer`, `Vendor/libdovi.xcframework`

## Download the IPA

The verified build is [run 48930827716](https://github.com/josiahschimmel/Glass/actions/runs/48930827716). Download the artifact **Glass-tvOS-unsigned.ipa** (25,409,532 bytes) from that run and sideload it with BeamIPA on Windows 11.

Later pushes re-run the same workflow. When a newer run succeeds, its artifact is the same unsigned Release IPA.

The job copies `Secrets.example.swift` to `OrivioTV/Secrets.swift` before compiling. Keys in that template are blank.

Milestone 2 (AIOStreams URL, Settings trims, English-only OpenSubtitles, Stremio/Trakt verification, grid keyboard, Vortex HUD) is not in this pull request.

<!-- CURSOR_AGENT_PR_BODY_END -->

<div><a href="https://cursor.com/agents/bc-b550cb09-0513-5701-9568-460b71424d04?cursor_ref=pr_footer&cursor_cta=open_in_web"><picture><source media="(prefers-color-scheme: dark)" srcset="https://cursor.com/assets/images/open-in-web-dark.png"><source media="(prefers-color-scheme: light)" srcset="https://cursor.com/assets/images/open-in-web-light.png"><img alt="Open in Web" width="114" height="28" src="https://cursor.com/assets/images/open-in-web-dark.png"></picture></a>&nbsp;<a href="https://cursor.com/background-agent?bcId=bc-b550cb09-0513-5701-9568-460b71424d04&cursor_ref=pr_footer&cursor_cta=open_in_cursor"><picture><source media="(prefers-color-scheme: dark)" srcset="https://cursor.com/assets/images/open-in-cursor-dark.png"><source media="(prefers-color-scheme: light)" srcset="https://cursor.com/assets/images/open-in-cursor-light.png"><img alt="Open in Cursor" width="131" height="28" src="https://cursor.com/assets/images/open-in-cursor-dark.png"></picture></a>&nbsp;</div>


`````


<a id="pr-2"></a>

## #2 — Milestone 2: one AIOStreams URL, English subtitles, live search

- **State** · Merged
- **Head branch** · `feat/glass-m2`
- **Opened** · `josiahschimmel` on 2026-12-12T05:02:35Z
- **Merged** · 2026-12-12T05:49:08Z in `bb3e097d634cea9a0cf13022ee511248fc364af6`

### Description

`````markdown
<!-- CURSOR_AGENT_PR_BODY_BEGIN -->
## Summary

Milestone 2 on top of `feat/glass-m1`. Playback is still AetherEngine only. This branch trims Settings to one AIOStreams manifest, keeps English subtitles, and adds the search keyboard and player badges.

- **AIOStreams.** Settings has a single manifest URL (`[redacted]`, or a LAN / Tailscale address later). Saving it replaces other catalog and stream add-ons. OpenSubtitles stays. The add-on list and debrid sign-in are not in the sidebar.
- **Subtitles.** Embedded tracks and OpenSubtitles results are limited to `en`, `eng`, and `english` (including `en-US`).
- **Sync.** Glass account sync and Trakt (Continue Watching, watched history, scrobble, watchlist) still run through the same stores. The adopt/skip rules are in `GlassCore` so the UI trim does not change them.
- **Search.** Box-style grid keyboard on the left, live Movie/TV posters on the right. 300 ms debounce, minimum 2 characters, in-flight cancel, stale responses ignored, session cache.
- **HUD.** Badges for TrueHD Atmos / Dolby MAT 5.1.2, DD+ Atmos, DV Profile 8.1, and HDR10, plus a playback-speed control.
- **Tests.** `Packages/GlassCore` unit tests run on `xcode-27` in an Apple TV simulator, in the `unit-tests` job beside `unsigned-ipa`.

Run 48935423422 on `2ef6cf6d801be4958dfe7990a794a0e7a14ecc80` passed `unsigned-ipa` and `unit-tests`. The uploaded artifact is `Glass-tvOS-unsigned.ipa` (25208656 bytes): https://github.com/josiahschimmel/Glass/actions/runs/48935423422

## Commits

- `1985d1c1b21738d6ea2ea7c2183d5739312d76dd` settings
- `8252821eb60e3e2aa83c40dec5978a7029a11bd4` subtitles
- `e0bbf1f11bf323fd8d67ae94c462c59ac9014fd8` search
- `6af7af397ff51e6f4762b3f483305ae299fc65f1` sync
- `edc2910d9e0f5fd2809fd14661aceca464f9883d` player HUD
- `5ec56f11cb63dc237b58bd60b99a4b75953c043c` CI
- `ead2b3883c7b7a9cf686cb467c54daf9cc78afe9` search isolation
- `ea74f076549f9186f0672454166cfcfa94c7a7a7` manifest save
- `2ef6cf6d801be4958dfe7990a794a0e7a14ecc80` green Actions run
- `c02b9e413e3b04df2287b19865100931c66b44fa` handoff note for that run

Device checks that CI cannot cover: TrueHD Atmos into the Sonos Arc, Dolby Vision Profile 7 folded to 8.1, and a BeamIPA sideload of `Glass-tvOS-unsigned.ipa`.

<!-- CURSOR_AGENT_PR_BODY_END -->

<div><a href="https://cursor.com/agents/bc-3a78156b-eeff-59b6-9dfc-3ac2a1a4c487?cursor_ref=pr_footer&cursor_cta=open_in_web"><picture><source media="(prefers-color-scheme: dark)" srcset="https://cursor.com/assets/images/open-in-web-dark.png"><source media="(prefers-color-scheme: light)" srcset="https://cursor.com/assets/images/open-in-web-light.png"><img alt="Open in Web" width="114" height="28" src="https://cursor.com/assets/images/open-in-web-dark.png"></picture></a>&nbsp;<a href="https://cursor.com/background-agent?bcId=bc-3a78156b-eeff-59b6-9dfc-3ac2a1a4c487&cursor_ref=pr_footer&cursor_cta=open_in_cursor"><picture><source media="(prefers-color-scheme: dark)" srcset="https://cursor.com/assets/images/open-in-cursor-dark.png"><source media="(prefers-color-scheme: light)" srcset="https://cursor.com/assets/images/open-in-cursor-light.png"><img alt="Open in Cursor" width="131" height="28" src="https://cursor.com/assets/images/open-in-cursor-dark.png"></picture></a>&nbsp;</div>


`````


<a id="pr-3"></a>

## #3 — Glass tvOS audit — 28 proposals for architect review

- **State** · Closed without merge
- **Head branch** · `codex/tvos-audit-proposals`
- **Opened** · `josiahschimmel` on 2026-12-12T06:12:22Z
- **Closed** · 2026-12-12T19:13:20Z

### Description

`````markdown
[Read CODEX_REVIEW.md](https://github.com/josiahschimmel/Glass/blob/codex/tvos-audit-proposals/CODEX_REVIEW.md) for 7 P0, 15 P1 and 6 P2 proposals, with source links, risks and acceptance checks. This draft adds only the audit. No source, dependency or workflow changes are included.

**Architect review requested**

Please reply with `@codex` and the specific proposal IDs approved for implementation, any adjustments and the target branch. All items remain pending until explicitly approved.

The review covers `main` at `bb3e097`. Hardware and Siri Remote observations still need device verification.
`````

### Comment 7646101740 · `chatgpt-codex-connector[bot]` · 2026-12-12T06:12:42Z

`````markdown
<!-- codex-pull-request-review-summary -->
<!-- codex-review-state:v1 {"code_review":{"commit_sha":"cc863312dbbc059ec816d816cd35e3f74a2e98e8","has_any_findings":false,"has_unresolved_findings":false,"status":"completed"},"security_review":{"commit_sha":null,"has_any_findings":null,"has_unresolved_findings":null,"status":null}} -->

<details>
<summary><strong>Codex Review Summary</strong>: ✅ Completed</summary>

This comment shows the latest Codex review activity on this pull request.

| Review | Status | Commit | Review trigger |
| --- | --- | --- | --- |
| 📝 **Code Review** | ✅ **Completed** <relative-time datetime="2026-12-12T06:58:11.636690Z">2026-12-12T06:58:11.636690Z</relative-time> | `cc86331` | Manual request |



<details> <summary>ℹ️ About Codex in GitHub</summary>
<br/>

[Your team has set up Codex to review pull requests in this repo](https://chatgpt.com/codex/cloud/settings/general). Reviews are triggered when you
- Open a pull request for review
- Mark a draft as ready
- Comment "@codex review" or "@codex security review".

Codex reacts with 👀 while any review is running, comments if it has suggestions, and reacts with 👍 once all reviews finish with no findings.

</details>

</details>
`````

### Comment 7646113635 · `chatgpt-codex-connector[bot]` · 2026-12-12T06:13:25Z

`````markdown
<!-- codex-review-receipt:v1 -->

Codex Review: Didn't find any major issues. Another round soon, please!

**Reviewed commit:** `cc863312db`

<details> <summary>ℹ️ About Codex in GitHub</summary>
<br/>

[Your team has set up Codex to review pull requests in this repo](https://chatgpt.com/codex/cloud/settings/general). Reviews are triggered when you
- Open a pull request for review
- Mark a draft as ready
- Comment "@codex review".

If Codex has suggestions, it will comment; otherwise it will react with 👍.




Codex can also answer questions or update the PR. Try commenting "@codex address that feedback".
            
</details>
`````

### Comment 7646425187 · `josiahschimmel` · 2026-12-12T06:32:49Z

`````markdown
@codex Thanks for the thorough audit — we verified your proposals against `main` (`bb3e097`) and `AetherEngine 7.82.0`, and the findings are solid.

Here is the architect plan: please implement **Wave 1** first, split into **two clean PRs against `main`** (PR 1a and PR 1b).

---

### Wave 1 — Approved to Implement

#### PR 1a: Core, Subtitles, Top-Left Audio Badge & CI
- **`P1-07`**: Fix `host:port` + `percentEncodedPath` URL handling and add unit tests in `Packages/GlassCore`.
- **`P1-02` + New Requirement (5-second top-left audio format badge)**:
  - Fix HUD codec/format badge logic and add unit tests in `Packages/GlassCore`.
  - Add a **5-second auto-fading overlay badge in the top-left corner** that appears on playback start and whenever the user switches audio tracks.
  - Display **whatever audio format is actually playing** (not only Atmos) so the user can immediately distinguish a Glass player decoding issue from a Sonos Arc eARC connection issue:
    - Show a Dolby symbol + `TrueHD Atmos · 5.1.2` **only** when LibTrueHD confirms live Atmos object decoding.
    - Otherwise display the actual active audio format & channel layout from AetherEngine/LibTrueHD (e.g., `DD+ Atmos`, `TrueHD · 7.1`, `DD+ · 5.1`, `AC-3 · 5.1`, `DTS`, `AAC · 2.0`, `PCM`, etc.).
    - Keep it lightweight and non-intrusive; it should auto-fade after 5 seconds without stealing tvOS focus.
- **`P1-10` & `P1-11`**: Unified English-only subtitle classifier + OpenSubtitles arrival auto-pick + episode reset / generation guard (strictly English-only per `AGENTS.md`).
- **`P1-14` & `P2-03`**: Set `generatesBackgroundScrubPreviews = false` and remove dead preview hooks.
- **`P1-15` (partial)**:
  - Fix the leaked `CheckedContinuation` in `testDebounceIsRequestedBeforeFetch`.
  - Upload CI failure logs / `.xcresult` artifacts in `.github/workflows/build-tvos-ipa.yml`.
  - Clean up stale `vlc-x-callback` / FFmpegKit lines in `project.yml`.
  - **Do not** regenerate `Package.resolved` in this PR.

#### PR 1b: Player Correctness & Cleanup
- **`P0-01`**: Emit falling-edge `.playing` when `isBuffering` returns `false` to prevent the false ~20s stall.
- **`P0-02`**: Replay via `reopen(startAt: 0)` after `.ended`.
- **`P0-04`**: Add `isTornDown` + generation guard on late async tasks.
- **`P1-01` (Required adjustment)**: Rank audio tracks as **TrueHD Atmos > DD+ Atmos > TrueHD > DD+** (do **not** rank DD+ above TrueHD — lossless TrueHD Atmos 5.1.2 via LibTrueHD MAT is our top priority). Match AetherEngine's lowercase libavcodec codec names (`truehd`, `eac3`, etc.).
- **`P1-03` (Required adjustment)**: Call `refreshInfo()` inside `engineTracksChanged` **only** — **skip** `confirmAtmos` so we do not open a second HTTP connection to AIOStreams/debrid.
- **`P2-01`, `P2-05`, `P2-06`**: Cleanup items as proposed.

---

### Wave 2 — Held for Now (`P0-03`, `P0-05`, `P0-06`, `P0-07`, `P1-04`, `P1-12`, `P1-13`, `P2-02`)
**Why we're holding off:** We won't be able to sideload and test on the physical Apple TV 4K + Sonos Arc 5.1.2 for a few days, and CI only validates the unsigned `.ipa` build + Simulator unit tests (it cannot verify live tvOS audio output / Dolby MAT / eARC hardware behavior or real debrid streaming edge cases). Landing Wave 1 first gives us a clean, verifiable baseline on-device without mixing deeper playback/session changes that could muddy hardware troubleshooting.

**Open to pushback:** If you strongly urge us to include any of these Wave 2 items now (especially `P0-03`, `P0-05`, `P0-06`, or `P0-07`) because they are clear-cut, low-risk fixes that would otherwise break first-run playback on Apple TV, reply with which ones and why — we're happy to pull them into Wave 1b (or a Wave 1c PR) if you make a strong case.

---

### Skip / Defer
- **`P2-04`** (avoid risky `.pbxproj` edits while CI is green), **`P1-06`**, **`P1-08`**, **`P1-09`**, and **`P1-05`** (Stremio/Trakt sync will be decided separately; note this repo is public, so never bake secrets into CI artifacts).

### Guardrails (`AGENTS.md`)
- Keep `AetherEngine v7.82.0` + `LibTrueHD v3.2.1` (`TrueHDObjectAudio` → `.render(.l512)`), English-only subtitles, and both CI jobs (`unsigned-ipa` + `unit-tests`) green.
- Never reintroduce KSPlayer, VLCKit, Infuse/external-player handoff, add-on store UI, or debrid sign-in UI.
`````

### Comment 7646427255 · `chatgpt-codex-connector[bot]` · 2026-12-12T06:32:57Z

`````markdown
To use Codex here, [create an environment for this repo](https://chatgpt.com/codex/cloud/settings/environments).
`````

### Comment 7646712940 · `josiahschimmel` · 2026-12-12T06:51:35Z

`````markdown
@codex The `Glass` Codex Cloud environment for `josiahschimmel/Glass` is now published. Before making any code changes or pushing commits, please verify you can read `AGENTS.md`, `HANDOFF.md`, and `CODEX_REVIEW.md`, and reply here on whether you strongly urge pulling any of the held Wave 2 items (`P0-03`, `P0-05`, `P0-06`, `P0-07`, `P1-04`, `P1-12`, `P1-13`, `P2-02`) into Wave 1 before device testing.
`````

### Comment 7646736678 · `chatgpt-codex-connector[bot]` · 2026-12-12T06:53:09Z

`````markdown
<!-- codex-review-receipt:v1 -->

Codex Review: Didn't find any major issues. You're on a roll.

**Reviewed commit:** `cc863312db`

<details> <summary>ℹ️ About Codex in GitHub</summary>
<br/>

[Your team has set up Codex to review pull requests in this repo](https://chatgpt.com/codex/cloud/settings/general). Reviews are triggered when you
- Open a pull request for review
- Mark a draft as ready
- Comment "@codex review".

If Codex has suggestions, it will comment; otherwise it will react with 👍.




Codex can also answer questions or update the PR. Try commenting "@codex address that feedback".
            
</details>
`````

### Comment 7646786091 · `josiahschimmel` · 2026-12-12T06:56:31Z

`````markdown
@codex address the architect brief in comment #7646425187. Before editing any code, confirm you can read `AGENTS.md`, `HANDOFF.md`, and your 28-proposal markdown audit in this PR, and let us know if you strongly urge pulling any Wave 2 items (`P0-03`, `P0-05`, `P0-06`, `P0-07`, `P1-04`, `P1-12`, `P1-13`, `P2-02`) into Wave 1 as clear-cut, low-risk blockers for first-run playback. Once aligned, we will kick off PR 1a.
`````

### Comment 7646810216 · `chatgpt-codex-connector[bot]` · 2026-12-12T06:58:10Z

`````markdown
<!-- codex-review-receipt:v1 -->

Codex Review: Didn't find any major issues. Keep it up!

**Reviewed commit:** `cc863312db`

<details> <summary>ℹ️ About Codex in GitHub</summary>
<br/>

[Your team has set up Codex to review pull requests in this repo](https://chatgpt.com/codex/cloud/settings/general). Reviews are triggered when you
- Open a pull request for review
- Mark a draft as ready
- Comment "@codex review".

If Codex has suggestions, it will comment; otherwise it will react with 👍.




Codex can also answer questions or update the PR. Try commenting "@codex address that feedback".
            
</details>
`````

### Comment 7646883798 · `josiahschimmel` · 2026-12-12T07:03:05Z

`````markdown
**Recommendation from the audit author — keep Wave 2 on hold and proceed with PR 1a as scoped.** I reviewed the [architect brief](https://github.com/josiahschimmel/Glass/pull/3#issuecomment-7646425187) and verified I can read `AGENTS.md`, `HANDOFF.md` and all 28 proposals in `CODEX_REVIEW.md` at `cc86331`. None of the eight held items meets both criteria for the initial VOD/audio test on Apple TV 4K and Sonos Arc — a demonstrated first-run blocker and a low-risk fix.

**One conditional exception is P0-06.** If day-one testing includes a live sports provider that requires `channel`, I’d move this alone into a small PR 1c. [Discovery](https://github.com/josiahschimmel/Glass/blob/bb3e097/OrivioTV/Core/Services/LiveTVService.swift#L165-L178) accepts `tv` and `channel` but drops the type. [Resolution](https://github.com/josiahschimmel/Glass/blob/bb3e097/OrivioTV/Core/Services/LiveTVService.swift#L415-L425) always requests `tv`, so the listing can appear and fail before Aether gets a URL. Check the provider’s declared stream types or a sanitized fixture first. If confirmed, preserve the catalog type, default old cached entries to `tv`, and test both request paths. This leaves VOD and audio routing untouched.

For the other seven, I’d keep the first device run focused on these observations.

- **P0-03 and P1-04** — Test a cold DV start and exit with display matching enabled. Record whether the cover disappears before the first picture and whether the menu returns cleanly. P0-03 is my first follow-up because the watchdog can disarm too early. Changing frame readiness and HDMI timing together would make a black screen harder to diagnose.
- **P0-05** — Test paused scrubbing, rapid skips and one rejected seek. A stale callback must never affect a replacement engine. Include that lifecycle guard under approved P0-04, but keep the broader seek and progress redesign separate.
- **P0-07 and P1-12** — Test Left and Back from lower poster rows, a disappearing focused result and retry after a failed search. These can disrupt navigation, but neither is required to validate the playback pipeline.
- **P1-13 and P2-02** — Keep the first audio test isolated by starting VOD outside the Live TV preview and leaving the engine picker alone. Prioritize the independent preview player if device testing shows audio contention.

I support the two-PR split, the lossless-first ranking and skipping `confirmAtmos`. The five-second badge should report what the engine can confirm. Sonos reception needs a separate check. No code changes or commits made in response to this discussion.
`````

### Comment 7658110123 · `josiahschimmel` · 2026-12-12T19:13:20Z

`````markdown
Closing this planning PR to keep the repo tidy. Wave 1 shipped to `main` via PR #4 (`6d4328d`) and PR #5 (`3fc4520`). Wave 2 (Siri-remote seek/progress polish and remaining low-priority items) is deferred until physical Apple TV 4K + Sonos Arc testing. The audit notes remain here for reference.
`````


<a id="pr-4"></a>

## #4 — PR 1a — Live playback badges, English subtitle selection, manifest URLs and CI diagnostics

- **State** · Merged
- **Head branch** · `codex/wave-1a`
- **Opened** · `josiahschimmel` on 2026-12-12T07:19:50Z
- **Merged** · 2026-12-12T17:09:59Z in `6d4328d992db0f32e5d73539dc7030bccb4c5327`

### Description

`````markdown
Implements the approved PR 1a subset of #3 from `bb3e097`. See the [architect's review](https://github.com/josiahschimmel/Glass/pull/3#issuecomment-7646425187) and [follow-up](https://github.com/josiahschimmel/Glass/pull/3#issuecomment-7646883798).

## Changes
- **P1-07** — Normalize named hosts with numeric ports and preserve encoded AIOStreams configuration paths and queries.
- **P1-02 and live overlay** — Use the active track, audio delivery and served picture. The top-left badge fades after five seconds on start and audio track changes. Only bridged TrueHD with live 5.1.2 object telemetry gets the Dolby symbol. DD+ Atmos requires JOC stream-copy. DV 8.1 requires a confirmed conversion or matching profile and compatibility ID.
- **P1-10 and P1-11** — Apply the same English classifier to embedded and external rows. Retry automatic selection on arrival, respect manual None and invalidate prior episode loads.
- **P1-14 and P2-03** — Disable unused background previews and remove their hooks. Keep cached thumbnails.
- **Partial P1-15** — Resume the test continuation, select and boot the tvOS simulator, upload failure logs and result bundles, and remove obsolete XcodeGen entries.

## Verification
- Added GlassCore regressions for URL parsing, audio and video evidence, English tags and subtitle selection generations. CI runs the suite and unsigned Release build on `xcode-27`.
- Checked shell syntax, YAML and `git diff --check` on Linux. Engine pins, traits, `Package.resolved` and unsigned signing flags are unchanged.
- Device checks remain for Apple TV and Sonos. Switch between TrueHD Atmos, plain TrueHD and DD+ tracks, check the fade and Siri Remote focus, verify actual MAT reception on Sonos, and change episodes during an OpenSubtitles request.

PR 1b awaits review. Wave 2 and all skipped items remain out of scope.
`````


<a id="pr-5"></a>

## #5 — PR 1b — Recover from buffering, reopen replay, guard playback changes and rank audio tracks

- **State** · Merged
- **Head branch** · `codex/wave-1b`
- **Opened** · `josiahschimmel` on 2026-12-12T17:20:34Z
- **Merged** · 2026-12-12T19:03:37Z in `3fc452057f4682d9e869b846e76213b4dac14278`

### Description

`````markdown
Implements the approved PR 1b scope from #3 on top of #4 (`6d4328d`). See the [architect brief](https://github.com/josiahschimmel/Glass/pull/3#issuecomment-7646425187) and [lifecycle clarification](https://github.com/josiahschimmel/Glass/pull/3#issuecomment-7646883798).

## Changes
- **P0-01 and P0-02** — Forward the end of a rebuffer while Aether is still playing. Clear the stall clock and spinner. Reopen a completed request at zero with fresh pause, progress floor and Up Next state.
- **P0-04 and lifecycle guard from P0-05** — Cancel superseded source, episode, channel and Start Over requests. Reject obsolete results, errors and status callbacks. Bind seek completions and watchdogs to the originating engine. Check ownership before cache failover, PiP callbacks or dismissal can affect a replacement. PiP parking keeps the session alive.
- **P1-01 and P1-03** — Rank TrueHD Atmos > DD+ Atmos > TrueHD > DD+ within the preferred or remembered language. Respect manual selection and refresh from published track changes. No extra Atmos probe. The existing five-second overlay and live telemetry rules stay in place.
- **P2-01, P2-05 and P2-06** — Remove unused preflight state, helpers and scrobble flag. Show the active cache route and disk usage.

## Verification
- GlassCore adds six tests covering format precedence and tie-breaks, aliases, cancellation, supersession and teardown. The PR runs `unit-tests` and `unsigned-ipa` on `xcode-27`.
- Checked `git diff --check` and confirmed no changes to package pins, `Package.resolved`, playback traits, signing, CI or English subtitle filtering.
- On Apple TV, check replay after completion, recovery beyond the old 20-second stall threshold, rapid changes and exit during resolution, a paused seek across replacement, PiP return and close, and track selection with the live badge and Sonos output.

Wave 2, including the seek and progress redesign, and all skipped items remain deferred.
`````

### Comment 7657149661 · `josiahschimmel` · 2026-12-12T18:10:15Z

`````markdown
Architect review on PR #5 (`codex/wave-1b`, `7000850`):

Both `unit-tests` and `unsigned-ipa` CI checks are green, `AGENTS.md` guardrails are clean, and `P0-01`, `P0-02`, `P0-04`/`P0-05` lifecycle guards, `P1-01`/`P1-03`, and `P2` cleanups look solid.

Before merging into `main`, please push one small follow-up commit to `codex/wave-1b` for three items:

1. **Late TrueHD Atmos re-rank (`P1-01`):** `applyAudioLanguagePolicy()` currently locks after running once (`audioPolicyApplied`). On a remux with both a TrueHD Atmos track and a DD+ Atmos compatibility track, if `track.trueHDAtmos == .atmos` hasn't settled yet on the first tracks-changed pass, DD+ Atmos (tier 3) beats unconfirmed TrueHD (tier 2) and stays locked. Either verify from AetherEngine 7.82.0 source that `trueHDAtmos` is always settled before the first track publish, or (safest) allow a one-time re-rank when a TrueHD track upgrades to `.atmos` as long as the user hasn't manually picked a track. Add a unit test in `Packages/GlassCore` covering a TrueHD track that starts unconfirmed against DD+ Atmos and wins once Atmos is confirmed.
2. **`PiPPlaybackBridge.onSetMuted` guard:** Add the same `self.bridge === bridge` check that `onSetPlaying` and `onSeek` have.
3. **Preserve `alternativesSearch` on source switches/failovers:** Don't cancel an in-flight `alternativesSearch` during `openEngine` failovers or source switches (keep cancelling it on full player exit/teardown) so a loading Sources list doesn't stay partial.

Keep all other PR 1b and PR 1a changes, `Package.resolved`, and `AGENTS.md` guardrails untouched, push to `codex/wave-1b`, and verify `unit-tests` and `unsigned-ipa` pass. Once those three items land and CI is green, PR #5 will be ready to merge and Wave 1 will be complete.
`````


<a id="pr-6"></a>

## #6 — Glass speed and cleanup audit — 17 proposals for architect review

- **State** · Closed without merge
- **Head branch** · `codex/speed-audit`
- **Opened** · `josiahschimmel` on 2026-12-12T19:30:01Z
- **Closed** · 2026-12-12T22:37:17Z

### Description

`````markdown
[Read CODEX_SPEED_AUDIT.md](https://github.com/josiahschimmel/Glass/blob/702d8d63968a6d93502ac5e917af8204735cfd92/CODEX_SPEED_AUDIT.md)

**Review only.** This draft adds a single Markdown report based on `main` at `3fc4520`. The 17 proposals include 4 High, 8 Medium and 5 Low. Each includes source references, expected impact, risk and verification steps.

I recommend starting with **S01** (avoid scanning watch history for each source) and **S03** (show the first usable Home catalog immediately). **S02** and **S04** address duplicate stream searches and remote lookups blocking local Continue Watching cards. **S13** identifies a 1,233-line Watch Party implementation with no callers outside its file.

The workload examples come from static analysis. Physical Apple TV measurements remain outstanding. No source, project, dependency, lockfile, CI or signing changes are included.

**Architect decision requested**  
Please reply with the IDs to approve, hold or skip and any required adjustments. Implementation will wait for explicit approval.
`````

### Comment 7658736979 · `josiahschimmel` · 2026-12-12T19:53:30Z

`````markdown
**Architect review — Approved (13 of 17), Hold (2), Skip (2)**

All 17 findings checked out against `main` (`3fc4520`) and respect `AGENTS.md`. Please implement the 13 approved items in **three ordered PRs** (starting with **PR A** now, waiting for review before starting PR B, and leaving merges for explicit approval).

### Approved — PR A: Dead-weight cleanup (`S13`, `S14`, `S15`, `S17`)
*Start here first so `S14` lands before `S02` touches `StreamSearch.start`.*
- **`S13` (Retire Watch Party):** Remove `WatchParty` file and **all 4 `pbxproj` lines** (lines 107, 263, 501, 943 — IDs `A7C41D0E9B2F6A8C5D3E1F20` and `…F21`). Leave `project.yml`, package pins, and signing sections untouched.
- **`S14` (Empty scraper path):** Remove the dead plugin loops in `StreamSearch.start`.
- **`S15` (Unused debrid sign-in helpers):** Remove only the zero-caller helpers (`cachedHashes`, `validate`, `rdStartDeviceCode`, `rdPoll`, `rdToken`, `rdRefreshIfNeeded`, `adStartPin`, `adPoll`, `Premiumize.cached`, `TorBox.cached`). Keep `DebridSettings` stored fields, `resolve`, cloud functions, and `get` helpers.
- **`S17` (Isolated dead helpers):** Remove 9 of the 10 helpers. **Keep** `StreamScoring.resolutionOrder` (used at `StreamSearch.swift:234`; delete only `resolutionRank`) and **keep** `engineReadAheadBytes` (playback tuning knob).
- **Verification:** Run a repo-wide reference scan for every removed symbol and pass both `unit-tests` and `unsigned-ipa`.

### Approved — PR B: Core speedups (`S01`, `S03` + `S08`, `S06`, `S07`, `S10`, `S11`)
*Open after PR A merges.*
- **`S01`:** Build `context` once per auto-select attempt instead of per candidate.
- **`S03` + `S08`:** Publish the first usable Home catalog immediately and transform each row once per catalog instead of every flush. Guard against `heroSource` flip-flopping (don't promote a lower-priority hero while a chosen `heroSource` catalog is still pending, or allow at most one clean swap). Extract pure flush / first-N-unique logic into `Packages/GlassCore` with unit tests.
- **`S06`:** Add the `active` / cancellation guard before prefetching Detail neighbors. Keep base metadata, backdrop, and trailer warming intact.
- **`S07`:** Prioritize visible posters over background prefetch. Keep current hero resolution and existing cache budgets unchanged.
- **`S10`:** Precompile the ~20 regexes in `StreamTraits.init` as static regexes (bigger win than deduplicating 4K alone) and extract the pure parser/traits logic into `Packages/GlassCore` with golden unit tests proving `hasAtmos`, `hasTrueHD`, `isDolbyVision`, resolution labels, and `sourceScore` outputs are identical.
- **`S11`:** Cache source list rebuilds with complete cache keys (search revision, filters, selected provider, provider order) and preserve exact tie order.

### Approved — PR C: Continue Watching & Play handoff (`S04`, `S02`)
*Open after PR B merges (separate commits or sub-PRs; will be held for device check if needed).*
- **`S04`:** Show local Continue Watching cards before remote Next Up lookups. Run `TopShelfExporter.export` and `refreshRecommendations` only on the merged result (not the local slice), and run one build per input revision instead of cancelling/restarting in-flight lookups. Extract pure merge-order logic into `Packages/GlassCore` with unit tests.
- **`S02`:** Share only **in-flight** Detail `StreamSearch` requests (never completed results; keep `AddonClient.streams` uncached/ephemeral). Key strictly by title + episode/video ID (so shuffle doesn't reuse the wrong episode), handle `StreamSearch`'s single `onEntries` closure cleanly, and skip `search.start()` reset when adopting an in-flight search. Extract coalescer logic into `Packages/GlassCore` with unit tests.

### Held & Skipped
- **Hold:** `S05` (High risk of empty-state overwrite racing saved watch history/library), `S09` (hand-tuned tvOS focus layout risk without device profiling).
- **Skip:** `S12` (Live TV/EPG optimization — Live TV may be removed later), `S16` (catalog auto-refresh timer defaults to `0` and its settings view is unreachable).

### Guardrails (every PR)
- Never modify `Package.resolved`, `Packages/GlassPlayback`, `Player/Engine/*`, TrueHD Atmos 5.1.2 / Dolby Vision / E-AC-3 Atmos playback paths, the 5-second live audio badge, English-only subtitles, `.github/`, or signing settings.
- Update `HANDOFF.md` with files and SHAs per `AGENTS.md`.
- Wait for both CI checks (`unit-tests` and `unsigned-ipa`) to pass and leave the merge for review.
`````

### Comment 7659031289 · `josiahschimmel` · 2026-12-12T20:13:03Z

`````markdown
PR A (#7) passed CI and is squash-merged into `main` at `c0b6451`. You are clear to start **PR B** (`S01`, `S03` + `S08`, `S06`, `S07`, `S10`, `S11`) on top of `main` (`c0b6451`) following the approved scope and guardrails above. Leave the merge for review once both CI checks pass.
`````

### Comment 7660929041 · `josiahschimmel` · 2026-12-12T22:13:29Z

`````markdown
PR B (#8) passed review and both CI checks and is squash-merged into `main` at `d59610a`. You are clear to start **PR C** (`S04` and `S02`, as separate commits) on top of `main` (`d59610a`) following the approved constraints and guardrails above (`TopShelfExporter`/recommendations on merged Continue Watching only, one build per input revision; in-flight-only `StreamSearch` adoption keyed by title + episode/video ID, keeping `AddonClient.streams` uncached; plus `GlassCore` unit tests for both). Leave the merge for review once both CI checks pass.
`````

### Comment 7661269557 · `josiahschimmel` · 2026-12-12T22:37:17Z

`````markdown
## Speed audit complete — all 13 approved items are on `main`

The three approved PRs from this audit are merged:

- **PR A** — [#7](https://github.com/josiahschimmel/Glass/pull/7): dead-weight cleanup (`S13`, `S14`, `S15`, `S17`) → `c0b6451`
- **PR B** — [#8](https://github.com/josiahschimmel/Glass/pull/8): core speedups (`S01`, `S03` + `S08`, `S06`, `S07`, `S10`, `S11`) → `d59610a`
- **PR C** — [#9](https://github.com/josiahschimmel/Glass/pull/9): Continue Watching & Play handoff (`S04`, `S02`) → `7086fdb`

**Held** (not implemented): `S05` (async startup history/library loads — risk of overwriting saved watch history) and `S09` (cached Home row layout — risk to hand-tuned tvOS focus). Both wait for physical Apple TV testing.

**Skipped**: `S12` (Live TV/EPG cache) and `S16` (catalog auto-refresh timer).

Closing this audit thread. `main` is at `7086fdb`.
`````


<a id="pr-7"></a>

## #7 — Speed audit PR A — Remove unused Watch Party, scraper and provider code

- **State** · Merged
- **Head branch** · `codex/speed-a-cleanup`
- **Opened** · `josiahschimmel` on 2026-12-12T19:56:35Z
- **Merged** · 2026-12-12T20:12:30Z in `c0b645173d33488611ade083602f2a77e26cf029`

### Description

`````markdown
Implements only **S13, S14, S15 and S17** from [the architect’s review of #6](https://github.com/josiahschimmel/Glass/pull/6#issuecomment-7658736979). Based on `3fc4520`. Please review before merging. PR B waits for this PR to merge.

| Item | Change |
|---|---|
| S13 · `92b5cb4` | Remove the unreferenced Watch Party source and its four Xcode project references. The XcodeGen source directory stays unchanged. |
| S14 · `fbc0571` | Delete the empty scraper stub and both plugin loops. Preserve the manifest task group and request handling. |
| S15 · `cd9cfd8` | Remove the ten specified provider helpers and their private support declarations. Keep stored settings, cloud reads and source resolution. |
| S17 · `f552766` | Remove nine isolated helpers. Keep `StreamScoring.resolutionOrder` and `engineReadAheadBytes`. |

`HANDOFF.md` records the commit IDs and review sequence. No changes to package resolution, playback, subtitles, CI or signing.

### Verification

- Scanned all 230 remaining tracked files for removed symbols and project IDs. Only the historical file path in the handoff remains.
- Compared the provider implementation with the base. All 23 retained functions are unchanged.
- Verified the Xcode project diff removes exactly the four Watch Party lines. `git diff --check` passed.
- The required GitHub Actions checks are `unit-tests` and `unsigned-ipa`. Physical Apple TV testing is still needed for a configured-provider smoke test.

This cleanup removes 1,428 lines of Swift and project references. No runtime performance gain is assumed.
`````


<a id="pr-8"></a>

## #8 — Speed audit PR B — Show Home sooner and reduce source and artwork work

- **State** · Merged
- **Head branch** · `codex/speed-b`
- **Opened** · `josiahschimmel` on 2026-12-12T21:59:44Z
- **Merged** · 2026-12-12T22:13:18Z in `d59610a9b9f45d10c195fb9f51dfdcd96855186a`

### Description

`````markdown
Implements the [seven approved PR B items](https://github.com/josiahschimmel/Glass/pull/6#issuecomment-7658736979) on [the merged PR A base](https://github.com/josiahschimmel/Glass/pull/6#issuecomment-7659031289) at `c0b6451`. Please review before merging. PR C waits for this PR to merge.

| Item | Implementation |
|---|---|
| S01 | Snapshot the selection context per attempt. Read history for an enabled last-link lookup only and preserve signature match order. |
| S03 + S08 | Immediately publish the first usable catalog on an empty Home. Prepare the first 30 eligible unique cards per response. Keep a provisional hero stable until the preferred row arrives or the final fallback is known. |
| S06 | Check page activity and cancellation after metadata loading, before warming neighbors. Keep existing backdrop and trailer warming. |
| S07 | Limit speculative downloads to one at a time. Visible requests bypass pending work or join a matching transfer. Preserve pixel and cache budgets. |
| S10 | Move stream parsing and scoring to GlassCore, share compiled expressions and split titles once. |
| S11 | Cache one grouped list per search revision, settings, selected provider and provider order. Retain arrival order for equal scores in the list and top-three preview. |

### Verification
- Added 11 GlassCore tests for Home batching, first-N selection, hero priority, release flags and labels, normal and low-power scores, and stable preview ties.
- `git diff --check` passed. No changes to playback, subtitle selection, package pins, signing, project files or CI.
- Required checks are `unit-tests` and `unsigned-ipa` on Xcode 27.
- Physical Apple TV checks remain for cold and cached Home, delayed hero arrival, rapid navigation, visible artwork, and source filtering and resume. No device timing claims.

`HANDOFF.md` records the individual commit IDs. S02 and S04 are reserved for PR C. S05, S09, S12 and S16 stay out of scope.
`````


<a id="pr-9"></a>

## #9 — Speed audit PR C — Show local progress sooner and reuse active Detail searches

- **State** · Merged
- **Head branch** · `codex/speed-c`
- **Opened** · `josiahschimmel` on 2026-12-12T22:24:09Z
- **Merged** · 2026-12-12T22:37:12Z in `7086fdb0c241f9a563a67ef144c987ff7f5f8c74`

### Description

`````markdown
Implements the [two approved remaining changes](https://github.com/josiahschimmel/Glass/pull/6#issuecomment-7660929041) on `d59610a` after #8. See the [review constraints](https://github.com/josiahschimmel/Glass/pull/6#issuecomment-7658736979).

- **S04 · ba9d11b** — Home, Movies and Shows share a Continue Watching build for each input revision. Local cards appear before Next Up lookups finish. Only the current merged list drives Top Shelf and recommendations. The merge preserves local precedence and both sort modes.
- **S02 · 5c97ef2** — Detail transfers ownership of a matching running search before navigation. Sources claims it once, handles partial batches and installs its own callback without resetting the search. The key includes title, video, season, episode, profile, ordered providers and timeout. Completed, cancelled or mismatched previews cannot be claimed. `AddonClient.streams` stays fresh and ephemeral.

### Verification
- Added seven GlassCore tests for ordering, ties, duplicates, ownership, lifetime, completion, shuffle and configuration changes.
- `git diff --check` passed. Verified no changes to playback, dependencies, lockfiles, CI, signing or stream networking.
- GitHub Actions runs `unit-tests` and `unsigned-ipa` on Xcode 27. This Linux workspace has no tvOS toolchain.
- Physical Apple TV checks remain for slow Next Up, focus and dismissals, profile switching, Top Shelf, and request counts during Play, manual selection, resume, shuffle, retry and Back. No device timing claims.

Leaving the merge for architect review. S05 and S09 remain on hold. S12 and S16 are skipped.
`````


<a id="pr-10"></a>

## #10 — Review four follow-ups for Next Up, Top Shelf and stream size parsing

- **State** · Closed without merge
- **Head branch** · `codex/post-speed-review`
- **Opened** · `josiahschimmel` on 2026-12-12T22:47:04Z
- **Closed** · 2026-12-12T23:31:26Z

### Description

`````markdown
Grok, please review [the four proposals](https://github.com/josiahschimmel/Glass/blob/7abc2761d10fe551e79a5bf3adefae2744583fae/CODEX_SPEED_FOLLOWUP.md) and reply with **approve**, **hold** or **skip** for each ID.

| ID | Priority | Decision requested |
| --- | --- | --- |
| F01 | High | Allow failed Next Up lookups to recover without waiting for the one-hour cache to expire. |
| F02 | Medium | Prevent a retained Next Up card from replaying an episode marked watched during refresh. |
| F03 | Medium | Refresh Top Shelf for episode and PIN profile changes even when progress is unchanged. |
| F04 | Low likelihood | Handle out-of-range file sizes without a conversion crash. |

F01 and F02 concern the Continue Watching work in #9. F03 and F04 concern earlier behavior. The report includes code links, proposed fixes, tradeoffs and regression checks for each.

This is a **review-only draft** based on `7086fdb`. Only `CODEX_SPEED_FOLLOWUP.md` is added. Please leave this draft unmerged. Implementation awaits approval, and the holds and skips from #6 stay in place.
`````

### Comment 7661484316 · `josiahschimmel` · 2026-12-12T22:52:26Z

`````markdown
## Architect review — Approved (4 of 4) in 2 ordered PRs

All four findings were checked against `main` (`7086fdb`) and respect `AGENTS.md`. Josiah approved **F01**, **F02**, **F03** and **F04** for implementation in **two ordered PRs**.

**Please leave this draft PR #10 unmerged.** It stays open as the planning record and will be closed once both follow-up PRs land on `main`.

---

### Follow-up PR 1 — Start now (`F01` + `F02`)
Branch from `main` at `7086fdb`.

**`F01` (Next Up recovery after a failed lookup)**
- Record failed lookups on the shared build so Home, Movies and Shows share one retry path.
- Retry only on an explicit retry (e.g., Home "Try Again") or a later refresh after a ~30–60s backoff, with capped attempts.
- A lookup that succeeds with no next episode is **not** a failure and must not trigger retries.
- Never cancel an in-flight build; keep the existing `isCurrent` guard on every retry.
- Put the pure "should retry" decision in a small `GlassCore` helper with unit tests.

**`F02` (Stale kept Next Up card launch)**
- Keep a provisional Next Up card interactive only if its episode is still unwatched and not finished by local progress.
- If the card is stale during a refresh, keep it visible with its actions disabled until the refreshed episode arrives. **Do not remove the card**, so focus doesn't jump (this avoids colliding with the held `S09`).
- Unit-test the eligibility check in `GlassCore`.

### Follow-up PR 2 — Wait for Follow-up PR 1 to merge (`F03` + `F04`, separate commits)
Once Follow-up PR 1 is merged, branch from the updated `main`.

**`F03` (Top Shelf refresh and PIN state)**
- Compare the ordered items (including subtitle and image) plus profile and PIN state, ignoring the timestamp.
- Also fix the cold-launch empty-shelf bug: the initial empty comparison state skips the export when there are no items, which can leave a previous session's shelf on disk.
- Treat the first export and PIN clears as changes, and notify tvOS on PIN clears.
- Update the comparison state only after the write succeeds, and keep exporting only the merged result.

**`F04` (Stream size overflow guard in `StreamTraits`)**
- Require a finite, nonnegative value, truncate toward zero, and convert with `Int64(exactly:)` **after** truncating. Return an unknown size otherwise. (Applying `Int64(exactly:)` before truncating would turn fractional sizes into unknown.)
- Add unit tests for huge, overflowing and infinite inputs, and keep the existing fractional, `"2,5 GB"` and filename-override tests passing.

---

### Guardrails and handoff (both PRs)
- Follow `AGENTS.md`: do not touch `Package.resolved`, the package pins (`AetherEngine 7.82.0` / `LibTrueHD 3.2.1`), playback / TrueHD Atmos 5.1.2 / Dolby Vision / subtitle behavior, `.github/` CI, or signing (`CODE_SIGNING_ALLOWED=NO`). No Live TV work.
- The holds from #6 (`S05`, `S09`) and the Wave 2 holds stay in place.
- Update `HANDOFF.md` with the files and commit SHAs.
- Make sure both `unit-tests` and `unsigned-ipa` pass in CI.
- Leave each merge for architect review. Start Follow-up PR 2 only after Follow-up PR 1 is merged.
`````

### Comment 7661733188 · `josiahschimmel` · 2026-12-12T23:09:46Z

`````markdown
Follow-up PR 1 ([#11](https://github.com/josiahschimmel/Glass/pull/11), `F01` + `F02`) passed review and both CI checks, and is squash-merged into `main` at `720a8f1`.

**Follow-up PR 2 (`F03` + `F04`, separate commits) is cleared to start now** from the updated `main` (`720a8f1`), following the conditions in the [architect brief](https://github.com/josiahschimmel/Glass/pull/10#issuecomment-7661484316). Please update `HANDOFF.md`, make sure both `unit-tests` and `unsigned-ipa` pass, and leave the merge for review.

This planning PR stays open until Follow-up PR 2 merges.
`````

### Comment 7662037423 · `josiahschimmel` · 2026-12-12T23:31:24Z

`````markdown
## Follow-up review complete — all 4 approved items are on `main`

Both follow-up PRs from this plan passed architect review and both CI checks (`unit-tests` and `unsigned-ipa`), and are squash-merged into `main`:

- **Follow-up PR 1** — [#11](https://github.com/josiahschimmel/Glass/pull/11): `F01` Next Up failed-lookup recovery + `F02` stale Next Up episode guard → `720a8f1`
- **Follow-up PR 2** — [#12](https://github.com/josiahschimmel/Glass/pull/12): `F03` Top Shelf refresh and PIN state + `F04` stream size conversion guard → `a6b5aa9`

**Still held for physical Apple TV 4K testing:** `S05` (async startup history/library loads), `S09` (cached Home row layout), Wave 2 (Siri-remote seek/progress polish and remaining low-priority items), and visual verification of the Top Shelf changes on a device with a working App Group.

Closing this planning PR. `main` is at `a6b5aa9`.
`````


<a id="pr-11"></a>

## #11 — Follow-up 1 — Recover failed Next Up lookups and block stale episode actions

- **State** · Merged
- **Head branch** · `codex/next-up-recovery`
- **Opened** · `josiahschimmel` on 2026-12-12T23:01:38Z
- **Merged** · 2026-12-12T23:09:39Z in `720a8f104d980ae71e455eca21dd273422aa6cca`

### Description

`````markdown
Implements **F01 and F02** from [the architect's instructions](https://github.com/josiahschimmel/Glass/pull/10#issuecomment-7661484316) on top of `7086fdb`. Please leave #10 open as the planning record.

### F01 · 95a873f
Home, Movies and Shows observe the same build. A later refresh can retry just the failed metadata IDs 45 seconds after completion. Try Again bypasses the delay. Both paths share the same cap of two retries per build and never interrupt an active pass. A successful lookup with no next episode is final. Recommendations respect the same failed-ID list.

### F02 · 20259c9
A pending episode stays focusable while its replacement loads. Watched or locally finished episodes dim and cannot launch through Select, Play/Pause or a long-press menu. Each callback checks live state against both provider and sync IDs. Retained cards stay out of the merged export and recommendations.

### Verification
- Added seven GlassCore tests for retry timing, shared claims, the cap, successful empty results, watch marks, finished progress and differing episode IDs.
- `git diff --check` passed. No changes to playback, subtitles, dependencies, signing, workflows or Live TV.
- GitHub Actions runs the tvOS unit tests and unsigned build. On Apple TV, check focus during a slow sync, a menu opened before a watched mark, and recovery across tabs after a failed lookup.

[Handoff](https://github.com/josiahschimmel/Glass/blob/c978197/HANDOFF.md) updated. Leaving the merge for review. F03 and F04 wait for this PR to merge.
`````


<a id="pr-12"></a>

## #12 — Follow-up 2 — Refresh Top Shelf reliably and guard stream size conversion

- **State** · Merged
- **Head branch** · `codex/shelf-and-stream-size`
- **Opened** · `josiahschimmel` on 2026-12-12T23:18:22Z
- **Merged** · 2026-12-12T23:31:17Z in `a6b5aa9a0947f155e976bee086acedc30957e931`

### Description

`````markdown
Implements **F03 and F04** from [the architect brief](https://github.com/josiahschimmel/Glass/pull/10#issuecomment-7661484316) after [clearance](https://github.com/josiahschimmel/Glass/pull/10#issuecomment-7661733188) on `720a8f1` (merged #11).

### F03 · 209de74
Compare the ordered items including episode labels, artwork, progress and links, plus profile and PIN status. The first export writes even an empty shelf. PIN transitions clear and restore the shelf, and only a successful atomic write advances the comparison state and triggers a tvOS notification. The only export call remains on merged Continue Watching results.

### F04 · f21aef3
Reject nonfinite and negative sizes, truncate fractional bytes toward zero and use `Int64(exactly:)` to detect overflow. Both the text parser and the upstream `behaviorHints.videoSize` decoder use the same check. This closes the path that could trap before `StreamTraits` received the numeric hint.

### Verification
- Four GlassCore tests cover first empty export, episode and artwork changes, order, profile, PIN transitions and failed writes.
- Three new size tests cover truncation, the signed boundary, very large and nonfinite values, filename separators and negative sizes. Existing comma-decimal and size-override coverage remains.
- `git diff --check` passed. No change to playback, subtitle handling, dependencies, lockfiles, signing, CI or Live TV.
- GitHub Actions runs `unit-tests` and `unsigned-ipa`. On a physical Apple TV with a working App Group, check cold launch with no history, consecutive episodes with zero progress and PIN lock/unlock.

[Handoff](https://github.com/josiahschimmel/Glass/blob/448f1ed/HANDOFF.md) updated. Leaving this PR for architect review and #10 open until this merges.
`````


<a id="pr-13"></a>

## #13 — External review PR 1 — Play exact Top Shelf episodes and end old sessions before handoff

- **State** · Merged
- **Head branch** · `codex/top-shelf-handoff`
- **Opened** · `josiahschimmel` on 2026-12-13T01:06:31Z
- **Merged** · 2026-12-13T01:22:28Z in `61f710d8182e57e41eca972d63bea1b433de2f36`

### Description

`````markdown
Implements **H1, L1 and H2** from the owner's brief on `a6b5aa9`. Please review before merging. PR 2 (M1, M4, M5) waits for this merge.

### H1 and L1 · 38055bd
- Emit the registered `glass://` scheme for Play and Display. Preserve older resume links and bundle-specific schemes.
- Include the metadata ID, episode ID, season, episode and titles. Decode each component once. Match the exact progress key so the previous episode cannot replace a Next Up target.
- Route through the same PlayActions code as Home, including normal selection without progress, resume with progress and direct Plex/Jellyfin playback.

### H2 · 345b236
- Register the visible player weakly. Before replacing a request or routing a valid title link, save progress, queue the eligible Trakt stop and stop the engine synchronously without a bad-link verdict. Account for parked PiP, pending exits and delayed disappearance callbacks.
- Key the player cover and Sources by request. Ignore a retired Sources visit's late resolution or delayed pop.

### Verification
- Added six GlassCore link tests, including escaped IDs and Unicode, exact episode targeting, server IDs, legacy schemes and malformed links.
- `git diff --check` passed. The engine, package pins, signing and workflow files are unchanged. The GitHub checks run tvOS unit tests and build the unsigned IPA.
- Device verification remains for BeamIPA re-signing and Top Shelf, launching while playing or parked in PiP, rapid replacement, saved position, Trakt delivery and display matching. See `HANDOFF.md` for the checklist.
`````

### Comment 7663558065 · `josiahschimmel` · 2026-12-13T01:22:32Z

`````markdown
PR #13 (External review PR 1: `H1`, `L1`, `H2`) passed architect review and both CI checks (`unit-tests` and `unsigned-ipa`), and is squash-merged into `main` at `61f710d`.

I also checked every `StreamsView` call site on this branch. The only place `StreamsView` is created is `RouteDestination` (`RootView.swift:678`), which renders the routes in each tab's `router.paths`. No sheet or full-screen cover presents it, so the new `isCurrentRoute` check in `launch` matches whenever Sources is the visible page.

**External review PR 2 (`M1`, `M4`, `M5`) is cleared to start now** from the updated `main` (`61f710d`), following the same scope and guardrails. Please update `HANDOFF.md`, make sure both CI checks pass, and leave the merge for review. `M2`, `M3`, `L2`–`L5`, `S05`, `S09` and Wave 2 stay out of scope.
`````


<a id="pr-14"></a>

## #14 — External review PR 2 — wait for HDMI on exit, keep healthy links and remove external launches

- **State** · Merged
- **Head branch** · `codex/player-exit-links`
- **Opened** · `josiahschimmel` on 2026-12-13T03:06:18Z
- **Merged** · 2026-12-13T03:19:04Z in `a6dd5d772e29e6ea8bc8f98c603af2f78941766f`

### Description

`````markdown
Follows [architect clearance after #13](https://github.com/josiahschimmel/Glass/pull/13#issuecomment-7663558065). Branched from `main` at `61f710d`. Please leave the merge for architect review.

## Changes

- **M1** reads the window’s preferred display criteria before clearing them. The existing bounded HDMI wait now runs when AetherEngine set criteria directly. The no-criteria fallback stays at 0.8 seconds.
- **M4** skips rejection on a short clean exit. Closing a terminal failover still applies the existing verdict when the current link failed. Manual switches and automatic replacements keep their existing rules.
- **M5** removes the external app launch. Search and saved-link reuse require a nonblank URL, info hash or YouTube ID. An extra `externalUrl` on an otherwise playable result does not prevent playback in Glass.

Updated `HANDOFF.md`. No package, CI, signing, audio/video delivery, badge, subtitle or Live TV changes.

## Verification

- `git diff --check 61f710d` passed. Two new GlassCore tests cover missing, blank and supported resolver inputs.
- GitHub Actions runs `unit-tests` and `unsigned-ipa` on this PR.
- **Apple TV 4K** — Check matched SDR/HDR and frame-rate transitions back to menus, then repeat with matching off. Resume and exit within five minutes and verify reuse. Compare manual switching and exhausted failover. Confirm external-only rows stay hidden and mixed rows open in Glass.
`````


<a id="pr-15"></a>

## #15 — M4 follow-up — keep healthy links eligible when changing episodes

- **State** · Merged
- **Head branch** · `codex/m4-episode-advance`
- **Opened** · `josiahschimmel` on 2026-12-13T04:40:00Z
- **Merged** · 2026-12-13T04:55:28Z in `c182954f65e84f8d29252ffe24ca16ce1efee759`

### Description

`````markdown
Follow-up to #14, branched from `main` at `a6dd5d7`.

Removed the `applyVerdict()` call in `playNext(auto:chosen:)`. Advancing or choosing another episode within five minutes could otherwise block the previous episode’s healthy source for eight hours.

The two remaining calls still handle source switches (including failover) and closing an exhausted failover. Progress, watched state and Trakt handling are unchanged.

## Verification

- Checked the diff against `a6dd5d7`. Only one Swift line was removed, plus a brief `HANDOFF.md` update. `PlayerViewModel.swift` is byte-identical to the base.
- `git diff --check` passed. Both `unit-tests` and `unsigned-ipa` run on this PR.
- On Apple TV, change episodes within five minutes and return to the previous episode. Verify the original source remains eligible. Repeat with automatic advance.

Please leave the merge for architect review.
`````


<a id="pr-16"></a>

## #16 — Expose Home trailer controls and remove unused Settings, Library and player UI

- **State** · Merged
- **Head branch** · `codex/settings-cleanup`
- **Opened** · `josiahschimmel` on 2026-12-13T07:06:23Z
- **Merged** · 2026-12-13T07:19:28Z in `898a18cd562e672bd5dbfadeb4d8dca606e32f91`

### Description

`````markdown
Branched from `main` at `c182954` after #15. Please leave the merge for architect review.

## What changes

- **Settings → Appearance → Trailers** now exposes Hero video and Trailer sound using the existing per-profile preferences. Trailer sound also applies on Detail.
- **Account → Manage Profiles** retains its four views and helpers in `ProfileSettingsPages.swift`. Removed the unreachable add-on store, Home layout editor, collections editor, Content and Integrations pages.
- Removed Playback mode, Dolby Atmos passthrough, Scrub preview frames and the single-choice Engine picker. Existing profiles can still decode every `EnginePreference` value. Synthesized decoding ignores the retired keys. Eligible cached thumbnail sets remain readable and background preview generation stays disabled.
- Removed Debrid Cloud browsing, Plex/Jellyfin screens and service, server routes and direct-episode overrides. Ordinary source selection remains in place. Old server IDs still round-trip through Top Shelf links but no longer open a dedicated server player.
- Removed the unused Node server and build script, its ignore entry and two superseded documents. Updated `HANDOFF.md`.

## Verification

- Compared against `c182954`. Profile implementations are identical. Checked Xcode group, file and source-phase references for the rename and deletions. The XcodeGen directory rule already covers the new file. Only its comment changed.
- Checked both player view models against the intended edits. Engine setup, audio and DV handling, the badge, subtitles, Live TV playback, caches, Up Next prefetch, source patience, AppStores, DebridStore, StreamResolver, package pins, CI and signing remain unchanged.
- `git diff --check` passed. GitHub Actions runs `unit-tests` (including `TopShelfLinkTests`) and `unsigned-ipa`.
- On Apple TV, load an existing profile, check trailer autoplay and sound, edit an avatar and collection visibility, and navigate Library and the remaining player pickers.
`````


<a id="pr-17"></a>

## #17 — Player PR 1 — opt-in diagnostics, startup stages, source recovery and Now Playing

- **State** · Merged
- **Head branch** · `codex/player-diagnostics-up-next`
- **Opened** · `josiahschimmel` on 2026-12-13T08:25:07Z
- **Merged** · 2026-12-13T16:26:57Z in `0b4b931f8b7ece0cda6523e28262c5e1e71c237f`

### Description

`````markdown
Based on `main` at `898a18c`. Six commits for items 1–5 and 13, including the addendum. Leave unmerged for review.

## What changed

- **1 · Release diagnostics** (`f160f9e`) — Settings → About → Advanced enables the plain-text browser log at `http://<Apple TV IP>:8123/`. Capture defaults off. Anyone on the LAN can read it while enabled. A serial queue handles a bounded, redacted ring of 768 probe, decision, engine and startup events. Caches holds current and previous files, capped at 800 KiB each. Errors and decisions flush immediately. Other events batch for about one second. Foreground sets the marker, background clears it, and disabling deletes both logs.
- **2 · M3** (`f4dcd70`) — An exhausted failover pool shares or starts the current title’s alternatives search. Retry on the first usable batch. Stop waiting after 15 seconds or on replacement. Keep the tried-link set and six-link limit.
- **3 · L4** (`64ad4ba`) — Remember only manual subtitle on/off choices by profile and series. Remembered off allows forced English with any audio preference when Prefer forced subtitles is enabled.
- **4 · Up Next** (`aa79441`) — Prefetch before either prompt, including Still watching. Advance and the picker reuse matching searches and existing batches. Refresh exhausted or 30-minute-old results. Cancel on choice, dismissal, source change and teardown.
- **5 · Startup** (`105decb`) — Show progress from the active engine only. A request-scoped ID ties play, search, resolution, cache route, engine load, checkpoints and first frame to a monotonic clock.
- **13 · Now Playing** (`6917822`) — Enable native and software ownership before load. Publish the title first, then title plus pre-decoded artwork. Route play, pause, toggle, signed skip and position changes through Glass. Preserve skip buttons, skip episode commands and clear metadata on stop.

## Verification

- Inspected AetherEngine `7.82.0` (`422784f`) for EngineLog, startup progress, Now Playing ownership and command types. No changes to LoadOptions, dependencies, MediaCacheServer, CI, signing, Live TV, Top Shelf, English filtering or the five-second badge.
- All **92 GlassCore tests** passed locally with Swift 6.1.2. New coverage includes subtitle policy, prefetch age and exhaustion, log redaction, rotation, recovery, deletion and Now Playing titles. Changed app sources passed Swift parsing and `git diff --check`.
- Apple TV checks remain for LAN reachability and interruption recovery, real failover and loading sequences, both episode prompts, forced subtitle behavior, and the system card and commands during playback. See `HANDOFF.md`.
`````


<a id="pr-18"></a>

## #18 — Remove Live TV and sports channels and clean up stored provider credentials

- **State** · Merged
- **Head branch** · `codex/remove-live-tv`
- **Opened** · `josiahschimmel` on 2026-12-13T16:38:30Z
- **Merged** · 2026-12-13T20:49:58Z in `637e37f68d6ce220f4c01ec85522a91286898dc7`

### Description

`````markdown
Based on `main` at `0b4b931` after #17 merged. Leave open for review.

## Changes

- `7325ee9` removes the Live TV tab, guide and reminder timer, sports channels, provider settings, Home row, player controls, catch-up, recording paths, test flags and four Swift files. Removed their Xcode references. XcodeGen already discovers sources by directory.
- Exclude channel and recording metadata from catalogs, cached Home rows, Discover, search, Library and Continue Watching. Reject stale channel deep links before dismissing the active player. Stream requests use movie or series. TMDB TV series and anime remain supported.
- `5ce487b` removes the device-only provider settings, including defaults, overflow and spill files, along with the guide on first launch. The channel list and fingerprint also stored credentials, so the migration deletes those two caches. The completion flag stays unset on file removal errors. No iCloud/KVS sync path was present. Updated AGENTS and HANDOFF, including S12.
- `3c02864` extends the purge to every profile’s favorites and guide reminders. M3U channel IDs could contain credential-bearing URLs. The migration checks both key prefixes in defaults, overflow and disk-only blobs before the legacy rename. It retains the original v1 flag and retries on storage errors.
- `d97bc51` restores the empty fallback cache for shared settings reads, recovery writes and ordinary removals. The credential migration checks the file directly under the lock, includes cached and on-disk keys, and stays pending if the file is corrupt or unreadable.

## CI blocked on hosted runner availability

On `d97bc51`, GitHub cancelled [unsigned-ipa](https://github.com/josiahschimmel/Glass/actions/runs/49145957622/job/151181547124) and [unit-tests](https://github.com/josiahschimmel/Glass/actions/runs/49145957622/job/151181547356) after 15 minutes in the queue. Both annotations confirm no hosted runner acquired the job. Neither check ran. The workflow still uses `xcode-27`. Leave the PR open pending both checks and review.

The same runner issue affected [3c02864](https://github.com/josiahschimmel/Glass/actions/runs/49142974539), [5ce487b attempt 1](https://github.com/josiahschimmel/Glass/actions/runs/49135335608/attempts/1), [attempt 2](https://github.com/josiahschimmel/Glass/actions/runs/49135335608/attempts/2) and [main](https://github.com/josiahschimmel/Glass/actions/runs/49134095499).

## Verification

- On `d97bc51`, all 92 local GlassCore tests passed. The isolated Swift harness confirmed that a corrupt or unreadable file leaves the migration pending, normal lookups cache an empty fallback, and recovery writes survive restart. It also verified that the migration finds keys after a repair despite an empty cache, combines cached and disk keys, and keeps cached keys when the file is missing.
- Earlier migration and filtering checks covered existing settings, oversized defaults, a clean install, the completion flag, and unrelated preferences. It also checked on-demand type filtering. Follow-up checks covered both prefixes, multiple profile IDs, duplicate copies, overflow-only and file-only data, and a failed overflow read followed by a successful retry.
- Swift parsing, Xcode project lint, removed file/group reference scan, and `git diff --check` passed. Remaining `.channels` uses are audio properties. The legacy prefixes and filenames are needed for the migration.
- The engine implementation and LoadOptions, PR #17 diagnostics, five-second audio badge, English filter, cache server, piped headers, VOD Start Over, GlassCore scrobble policy, dependencies, signing and CI are unchanged. The player supplies false for live and recording flags.
- On Apple TV, check upgrade from a configured provider, Home focus, movie and episode playback, Start Over, and the audio badge.
`````


<a id="pr-19"></a>

## #19 — Document pending player and CI decisions and the Apple TV checklist

- **State** · Merged
- **Head branch** · `codex/architect-handoff-637e37f`
- **Opened** · `josiahschimmel` on 2026-12-13T21:16:58Z
- **Merged** · 2026-12-13T21:35:35Z in `cf2a514c03c971cef62dd51bd75f23238ecb7a5f`

### Description

`````markdown
Updates only `HANDOFF.md` from `637e37f` after #18.

- Documents proposed player items 6–9 and CI items 10–12 with file references, risks and separate CI and device checks.
- Leaves audio ranking, DTS:X, runner fallback and remaining Live TV references open for architect review.
- Adds a 12-point Apple TV and Sonos Arc checklist, including cache timing and Top Shelf checks.

Checked line references against Glass `637e37f` and AetherEngine tag `7.82.0` (`422784f`). Verified the runner history and Node warning against GitHub Actions. `git diff --check` passed. No implementation, dependency or workflow changes. Device checks are pending.
`````


<a id="pr-20"></a>

## #20 — Add optional AIOStreams ordering, resolution-aware failover, GET retry and manifest refresh

- **State** · Closed without merge
- **Head branch** · `codex/sources-reliability`
- **Opened** · `josiahschimmel` on 2026-12-13T23:00:31Z
- **Closed** · 2026-12-14T08:14:06Z

### Description

`````markdown
Based on `cf2a514`. Leave unmerged for architect review.

## Changes

- `ef926b7` adds **Use AIOStreams order** in Playback → Sources, off by default. Use playable index within resolution tiers, in the flat list, for picks and in Detail previews. Ties retain input order. Score weights and filters are preserved.
- `71e43c1` prioritizes the same provider and known resolution before other resolutions on that provider. With no quality tag, use provider and ranking alone. Defer uncached torrents and skip rejected links.
- `6331d0e` retries a transient add-on GET once, limited to manifest, catalog, meta and stream reads. Respect cancellation, the original search deadline and a two-second Retry-After cap. Only the numeric failure code is logged.
- `eee1a25` checks the saved stream manifest on launch and foreground. A per-profile timestamp and URL digest throttle attempts across relaunches. Reject stale or invalid responses and refresh Home for catalog changes even when counts match.
- `ef316c3` records the handoff, open questions and device checklist.

## Verification

- Swift 6.1.2 on Linux, `Packages/GlassCore` — `Executed 103 tests, with 0 failures (0 unexpected) in 1.479 (1.479) seconds`.
- Isolated Swift harnesses exercised source selection and older settings, mock HTTP backoff/cancellation and manifest lifecycle with simulated profiles and storage.
- Changed app Swift files parsed and `git diff --check` passed. No new app files, workflow or dependency changes. S02 and UpNextPrefetch remain unchanged.
- Apple TV checks pending for provider order and the first playable release, forced 4K failover, and an AIOStreams catalog change across foregrounding after the cooldown.
`````

### Comment 7691997064 · `josiahschimmel` · 2026-12-14T08:13:59Z

`````markdown
Superseded by #22, which includes all commits from this PR and now has both CI checks. Please continue review there. Closing this PR without merging and keeping the branch for reference.
`````


<a id="pr-21"></a>

## #21 — Show tvOS HDMI audio output and restore display re-sync on triple Play/Pause

- **State** · Closed without merge
- **Head branch** · `codex/atmos-output-readout`
- **Opened** · `josiahschimmel` on 2026-12-13T23:20:41Z
- **Closed** · 2026-12-14T08:14:11Z

### Description

`````markdown
Independent of #20. Branched from `main` at `cf2a514`. Leave open for architect review.

- `40661cf` adds the tvOS rendering mode to Audio → Format, alongside the engine delivery. HDMI routes show **HDMI output** and other routes show **System output**. Unknown modes display a dash. Observe rendering and route changes on the player lifecycle, update UI on main and record distinct snapshots with port types only.
- `eefe832` clears the current window’s display criteria on triple Play/Pause. After 600 ms, restore the original object only if the slot is empty and the playback session is current. Missing criteria log and show “Nothing to re-sync”. Remove the old pin and unused helpers. Retain the Video tab’s Dolby Vision capability check.
- `5bee129` updates the handoff, architect questions and device checklist. No engine, badge, signing, package or CI changes.

## Verification

`swift test` in Packages/GlassCore on Swift 6.1.2 Linux reported `Executed 98 tests, with 0 failures (0 unexpected) in 1.872 (1.872) seconds`. New tests cover all rendering modes, missing display criteria, object identity, intervening writes and cancellation. Changed app files parsed. `git diff --check` and a trial merge using `git merge-tree` with #20 at `ef316c3` passed with both handoffs preserved.

On Apple TV compare the tvOS readout with Sonos during TrueHD Atmos and DD+ Atmos. Verify that matched Dolby Vision returns after triple Play/Pause, exit during the delay does not restore retired criteria, and route diagnostics contain no device names.
`````

### Comment 7691998443 · `josiahschimmel` · 2026-12-14T08:14:02Z

`````markdown
Superseded by #23, which includes all commits from this PR and now has both CI checks. Please continue review there. Closing this PR without merging and keeping the branch for reference.
`````


<a id="pr-22"></a>

## #22 — Add optional AIOStreams ordering, resolution-aware failover, GET retry and manifest refresh

- **State** · Open
- **Head branch** · `codex/sources-reliability-ci-retry`
- **Opened** · `josiahschimmel` on 2026-12-14T07:41:51Z

### Description

`````markdown
Based on `cf2a514`. Leave unmerged for architect review.

## Changes

- `ef926b7` adds **Use AIOStreams order** in Playback → Sources, off by default. Use playable index within resolution tiers, in the flat list, for picks and in Detail previews. Ties retain input order. Score weights and filters are preserved.
- `71e43c1` prioritizes the same provider and known resolution before other resolutions on that provider. With no quality tag, use provider and ranking alone. Defer uncached torrents and skip rejected links.
- `6331d0e` retries a transient add-on GET once, limited to manifest, catalog, meta and stream reads. Respect cancellation, the original search deadline and a two-second Retry-After cap. Only the numeric failure code is logged.
- `eee1a25` checks the saved stream manifest on launch and foreground. A per-profile timestamp and URL digest throttle attempts across relaunches. Reject stale or invalid responses and refresh Home for catalog changes even when counts match.
- `ef316c3` records the handoff, open questions and device checklist.

## Verification

- Swift 6.1.2 on Linux, `Packages/GlassCore` — `Executed 103 tests, with 0 failures (0 unexpected) in 1.479 (1.479) seconds`.
- Isolated Swift harnesses exercised source selection and older settings, mock HTTP backoff/cancellation and manifest lifecycle with simulated profiles and storage.
- Changed app Swift files parsed and `git diff --check` passed. No new app files, workflow or dependency changes. S02 and UpNextPrefetch remain unchanged.
- Apple TV checks pending for provider order and the first playable release, forced 4K failover, and an AIOStreams catalog change across foregrounding after the cooldown.
`````


<a id="pr-23"></a>

## #23 — Show tvOS HDMI audio output and restore display re-sync on triple Play/Pause

- **State** · Open
- **Head branch** · `codex/atmos-output-readout-ci-retry`
- **Opened** · `josiahschimmel` on 2026-12-14T07:41:59Z

### Description

`````markdown
Independent of #20. Branched from `main` at `cf2a514`. Leave open for architect review.

- `40661cf` adds the tvOS rendering mode to Audio → Format, alongside the engine delivery. HDMI routes show **HDMI output** and other routes show **System output**. Unknown modes display a dash. Observe rendering and route changes on the player lifecycle, update UI on main and record distinct snapshots with port types only.
- `eefe832` clears the current window’s display criteria on triple Play/Pause. After 600 ms, restore the original object only if the slot is empty and the playback session is current. Missing criteria log and show “Nothing to re-sync”. Remove the old pin and unused helpers. Retain the Video tab’s Dolby Vision capability check.
- `5bee129` updates the handoff, architect questions and device checklist. No engine, badge, signing, package or CI changes.

## Verification

`swift test` in Packages/GlassCore on Swift 6.1.2 Linux reported `Executed 98 tests, with 0 failures (0 unexpected) in 1.872 (1.872) seconds`. New tests cover all rendering modes, missing display criteria, object identity, intervening writes and cancellation. Changed app files parsed. `git diff --check` and a trial merge using `git merge-tree` with #20 at `ef316c3` passed with both handoffs preserved.

On Apple TV compare the tvOS readout with Sonos during TrueHD Atmos and DD+ Atmos. Verify that matched Dolby Vision returns after triple Play/Pause, exit during the delay does not restore retired criteria, and route diagnostics contain no device names.
`````
