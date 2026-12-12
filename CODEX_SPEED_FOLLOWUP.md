# Glass speed audit follow-up

**Decision requested from the architect.** Please approve, hold, or skip each ID below. These are code review findings against `main` at `7086fdb` after [PR #9](https://github.com/josiahschimmel/Glass/pull/9). The scenarios below are proposed regression tests. Device behavior has yet to be verified.

## F01 · High — Let Next Up recover after a failed lookup

**Where** — [`OrivioTV/Core/Services/MetaService.swift`](https://github.com/josiahschimmel/Glass/blob/7086fdb0c241f9a563a67ef144c987ff7f5f8c74/OrivioTV/Core/Services/MetaService.swift#L177-L241) in `ContinueWatchingBuilder.build(stores:)` and [`OrivioTV/Screens/Home/HomeModel.swift`](https://github.com/josiahschimmel/Glass/blob/7086fdb0c241f9a563a67ef144c987ff7f5f8c74/OrivioTV/Screens/Home/HomeModel.swift#L307-L325) in `HomeModel.refreshContinueWatching(stores:)`.

A failed metadata lookup drops the affected show from the merged list. The shared build introduced in PR #9 can return that same partial result for up to an hour when the inputs stay unchanged. Even [Home retry](https://github.com/josiahschimmel/Glass/blob/7086fdb0c241f9a563a67ef144c987ff7f5f8c74/OrivioTV/Screens/Home/HomeModel.swift#L436-L440) clears only the catalog cache, so the identity check can suppress a new lookup after connectivity returns.

**Proposal** — Track unsuccessful lookups separately from successful lookups with no next episode. Let explicit retry or a subsequent refresh after a short backoff create one shared retry for failed IDs, keeping successful metadata and work already in flight. Preserve the revision check and publish Top Shelf and recommendations only from the current merged result.

**Risk and verification** — Medium risk of repeated requests across tabs. Test one success and one timeout, then restore connectivity without changing history. Assert Home, Movies and Shows share one retry, the missing card returns, and a completed series causes no retry loop.

## F02 · Medium — Prevent replay of a stale Next Up episode

**Where** — [`OrivioTV/Core/Services/MetaService.swift`](https://github.com/josiahschimmel/Glass/blob/7086fdb0c241f9a563a67ef144c987ff7f5f8c74/OrivioTV/Core/Services/MetaService.swift#L166-L172) in `Build.provisional(retaining:)`, [`OrivioTV/Screens/Home/HomeRows.swift`](https://github.com/josiahschimmel/Glass/blob/7086fdb0c241f9a563a67ef144c987ff7f5f8c74/OrivioTV/Screens/Home/HomeRows.swift#L143-L159) in `ContinueWatchingRow.body` and [`OrivioTV/App/PlayActions.swift`](https://github.com/josiahschimmel/Glass/blob/7086fdb0c241f9a563a67ef144c987ff7f5f8c74/OrivioTV/App/PlayActions.swift#L37-L44) in `PlayActions.resume`.

PR #9 retains a previous Next Up card if its **show** is still a candidate. After another device marks episode 2 watched, that card can still point to episode 2 while metadata for the merged list loads. Select and Play/Pause pass the retained video directly to Sources.

**Proposal** — Retain a card only when the episode remains eligible under the current watch history, progress and Next Up settings. If its target has changed or cannot be verified, withhold the stale action until the updated target is available. Preserve focus on unaffected shows.

**Risk and verification** — Medium risk of focus movement during refresh. Unit-test watched, finished and unchanged episodes. On Apple TV, delay a lookup, sync episode 2 as watched, and exercise Select, Play/Pause and manual play during refresh. Verify episode 2 cannot launch from Next Up and episode 3 appears once ready.

## F03 · Medium — Refresh Top Shelf when the episode or profile changes

**Where** — [`OrivioTV/Screens/Home/HomeModel.swift`](https://github.com/josiahschimmel/Glass/blob/7086fdb0c241f9a563a67ef144c987ff7f5f8c74/OrivioTV/Screens/Home/HomeModel.swift#L453-L478) in `TopShelfExporter.export(items:stores:)` and [`OrivioTV/Core/Shared/TopShelfSnapshot.swift`](https://github.com/josiahschimmel/Glass/blob/7086fdb0c241f9a563a67ef144c987ff7f5f8c74/OrivioTV/Core/Shared/TopShelfSnapshot.swift#L5-L21) in `TopShelfSnapshot.Item`.

The existing comparison uses only card ID and progress. Two successive Next Up episodes can share the same show ID and zero progress, leaving the old episode label or image on the shelf. Clearing the shelf for a PIN-protected profile also leaves the old comparison state intact, so returning to the unlocked profile can skip restoring its shelf.

**Proposal** — Compare the ordered snapshot items and active profile, excluding the timestamp. Treat the first export and PIN clearing as explicit state changes, update the comparison state after a successful write, and notify tvOS when the visible shelf changes. Keep the merged-only export rule.

**Risk and verification** — Low risk of redundant writes. Test consecutive episodes with the same progress, identical repeated exports, and unlocked → PIN-protected → unlocked transitions. Confirm the episode label, artwork and clearing behavior on an Apple TV installation with a working shared App Group.

## F04 · Low likelihood — Avoid a crash on an out-of-range stream size

**Where** — [`Packages/GlassCore/Sources/GlassCore/StreamTraits.swift`](https://github.com/josiahschimmel/Glass/blob/7086fdb0c241f9a563a67ef144c987ff7f5f8c74/Packages/GlassCore/Sources/GlassCore/StreamTraits.swift#L137-L147) in `StreamTraits.size(in:range:)`.

The existing text parser converts a scaled `Double` directly to `Int64`. An unusually large size in a provider description can exceed the representable range and trap during parsing.

**Proposal** — Check that the scaled value is finite and nonnegative. Truncate toward zero and use a failable integer conversion, returning an unknown size on overflow so the source remains available.

**Risk and verification** — Low. Add GlassCore tests for fractional and comma-decimal values, ordinary MB/GB/TB sizes, the first unrepresentable value and very long numeric input. Preserve valid size filtering and ranking.

## Review boundary

This draft adds only this report. Implementation needs separate approval. The [speed audit holds and skips](https://github.com/josiahschimmel/Glass/pull/6#issuecomment-7661269557) remain in effect. Any approved follow-up should preserve playback, subtitle policy, dependencies, signing and CI, and pass both `unit-tests` and `unsigned-ipa` before merge.
