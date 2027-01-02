import XCTest
@testable import GlassCore

final class SkipPlannerTests: XCTestCase {
    private let scene1 = SceneInterval(id: 1, rawStart: 100, rawEnd: 120, protectedStart: 99.5, protectedEnd: 120.5)
    private let scene2 = SceneInterval(id: 2, rawStart: 122, rawEnd: 130, protectedStart: 121.5, protectedEnd: 130.5)

    func testNormalSkipAndLateLandingVerification() {
        var planner = SkipPlanner(scenes: [scene1])
        let step = planner.evaluate(displayTime: 99.35, renderedTime: 99.35, duration: 1000,
                                    canSeek: true, allowSkip: true, isSeeking: false, isRestoring: false, now: 10)
        XCTAssertEqual(step, .coverAndSkip(sceneID: 1, target: 120.75))
        XCTAssertTrue(planner.isCovered(at: 100))

        // Engine reports `.landed(118)` (within 5 s of target, still inside scene) -> stays covered in blackout.
        XCTAssertTrue(planner.handleFilterSeekResult(.landed(118), sceneID: 1, renderedTime: 118))
        XCTAssertTrue(planner.blackoutScenes.contains(1))

        // Once confirmed past the scene, cover lifts.
        let clear = planner.evaluate(displayTime: 121.0, renderedTime: 121.0, duration: 1000,
                                     canSeek: true, allowSkip: true, isSeeking: false, isRestoring: false, now: 15)
        XCTAssertEqual(clear, .clear)
    }

    func testTimeoutEntersBlackoutAndHoldsRecoveryWatchdog() {
        var planner = SkipPlanner(scenes: [scene1])
        _ = planner.evaluate(displayTime: 99.4, renderedTime: 99.4, duration: 1000,
                             canSeek: true, allowSkip: true, isSeeking: false, isRestoring: false, now: 10)

        XCTAssertTrue(planner.handleFilterSeekResult(.timedOut, sceneID: 1, renderedTime: 105))
        XCTAssertTrue(planner.filterRecoveryActive)
        XCTAssertTrue(planner.blackoutScenes.contains(1))
        XCTAssertTrue(planner.isCovered(at: 105))

        // Late landing outside scene clears recovery and cover.
        let clear = planner.evaluate(displayTime: 122.0, renderedTime: 122.0, duration: 1000,
                                     canSeek: true, allowSkip: true, isSeeking: false, isRestoring: false, now: 20)
        XCTAssertEqual(clear, .clear)
        XCTAssertFalse(planner.filterRecoveryActive)
    }

    func testEOFFallbackAndStartZeroFallback() {
        let eofScene = SceneInterval(id: 1, rawStart: 990, rawEnd: 999, protectedStart: 989.5, protectedEnd: 999.5)
        var planner = SkipPlanner(scenes: [eofScene])
        let step = planner.evaluate(displayTime: 989.4, renderedTime: 989.4, duration: 1000,
                                    canSeek: true, allowSkip: true, isSeeking: false, isRestoring: false, now: 10)
        XCTAssertEqual(step, .coverBlackout(sceneID: 1))

        let zeroScene = SceneInterval(id: 2, rawStart: 0, rawEnd: 15, protectedStart: 0, protectedEnd: 15.5)
        var zeroPlanner = SkipPlanner(scenes: [zeroScene])
        let zeroStep = zeroPlanner.evaluate(displayTime: 0.1, renderedTime: 0.1, duration: 1000,
                                            canSeek: true, allowSkip: true, isSeeking: false, isRestoring: false, now: 1)
        XCTAssertEqual(zeroStep, .coverBlackout(sceneID: 2))
    }

    func testSoftwareRouteBlackoutAndSingleSameSourceReopen() {
        var planner = SkipPlanner(scenes: [scene1])
        // Software route defaults to blackout (`allowSkip: false`).
        let swStep = planner.evaluate(displayTime: 99.4, renderedTime: 99.4, duration: 1000,
                                      canSeek: true, allowSkip: false, isSeeking: false, isRestoring: false, now: 10)
        XCTAssertEqual(swStep, .coverBlackout(sceneID: 1))

        // If a skip was active and software pipeline failed, reopen same source at target ONCE.
        var planner2 = SkipPlanner(scenes: [scene1])
        _ = planner2.evaluate(displayTime: 99.4, renderedTime: 99.4, duration: 1000,
                              canSeek: true, allowSkip: true, isSeeking: false, isRestoring: false, now: 10)
        XCTAssertEqual(planner2.shouldReopenSameSourceOnSoftwareFailure(), 120.75)
        XCTAssertNil(planner2.shouldReopenSameSourceOnSoftwareFailure())
    }

    func testBackwardSeekLandsThreeSecondsBeforeAndReconnectStaysSafe() {
        var planner = SkipPlanner(scenes: [scene1])
        // Backward seek from 150 into scene (110) lands ~3 s before protectedStart (96.5).
        let back = planner.planSeek(requested: 110, from: 150, purpose: .user,
                                    duration: 1000, canSeek: true, allowSkip: true)
        XCTAssertEqual(back, .seek(target: 96.5, adjusted: true, sceneID: 1))
        XCTAssertEqual(planner.backwardArmedScene, 1)

        // Forward seek from 50 into scene (110) lands past scene end (120.75).
        let fwd = planner.planSeek(requested: 110, from: 50, purpose: .user,
                                   duration: 1000, canSeek: true, allowSkip: true)
        XCTAssertEqual(fwd, .seek(target: 120.75, adjusted: true, sceneID: 1))

        // 1 s reconnect rewind from 121.0 -> 120.0 (inside scene) redirects safely past scene.
        let reconnect = planner.planSeek(requested: 120.0, from: 121.0, purpose: .reconnect,
                                         duration: 1000, canSeek: true, allowSkip: true)
        XCTAssertEqual(reconnect, .seek(target: 120.75, adjusted: true, sceneID: 1))
    }

    func testSkipIntroMergesWithOverlappingSceneAndAudioSyncUnion() {
        var planner = SkipPlanner(scenes: [scene1, scene2])
        // Intro ends at 105 (inside scene1); merged seek lands past scene1 (120.75, before scene2 at 121.5).
        let intro = planner.planSeek(requested: 105, from: 10, purpose: .intro,
                                     duration: 1000, canSeek: true, allowSkip: true)
        XCTAssertEqual(intro, .seek(target: 120.75, adjusted: true, sceneID: 1))

        // Audio Sync +1.0 s keeps scene audio muted until 121.5 s.
        XCTAssertTrue(scene1.mutesAudio(at: 121.0, effectiveAudioSync: 1.0))
        XCTAssertFalse(scene1.mutesAudio(at: 121.6, effectiveAudioSync: 1.0))

        // Negative Audio Sync -1.0 s mutes scene audio 1 s earlier.
        XCTAssertTrue(scene1.mutesAudio(at: 98.6, effectiveAudioSync: -1.0))
    }

    func testViewerSeekIsNeverDroppedWhenSkippingIsNotAllowed() {
        var planner = SkipPlanner(scenes: [scene1])
        for purpose in [SeekPurpose.user, .intro] {
            XCTAssertEqual(planner.planSeek(requested: 110, from: 50, purpose: purpose,
                                            duration: 1000, canSeek: true, allowSkip: false),
                           .seek(target: 110, adjusted: false, sceneID: 1))
        }
        // The reconnect refresh still runs when playback is already inside the scene.
        XCTAssertEqual(planner.planSeek(requested: 109, from: 110, purpose: .reconnect,
                                        duration: 1000, canSeek: true, allowSkip: false),
                       .seek(target: 109, adjusted: false, sceneID: 1))
        XCTAssertTrue(planner.blackoutScenes.contains(1))
    }

    func testSeekInFlightCoversWithoutSpendingTheSkip() {
        var planner = SkipPlanner(scenes: [scene1])
        XCTAssertEqual(planner.evaluate(displayTime: 99.4, renderedTime: nil, duration: 1000,
                                        canSeek: true, allowSkip: true, isSeeking: true, isRestoring: false, now: 1),
                       .coverBlackout(sceneID: 1))
        XCTAssertEqual(planner.evaluate(displayTime: 99.5, renderedTime: 99.5, duration: 1000,
                                        canSeek: true, allowSkip: true, isSeeking: false, isRestoring: false, now: 2),
                       .coverAndSkip(sceneID: 1, target: 120.75))
    }

    func testSoftwareFailureAfterTimeoutStillReopensOnce() {
        var planner = SkipPlanner(scenes: [scene1])
        _ = planner.evaluate(displayTime: 99.4, renderedTime: 99.4, duration: 1000,
                             canSeek: true, allowSkip: true, isSeeking: false, isRestoring: false, now: 1)
        _ = planner.handleFilterSeekResult(.timedOut, sceneID: 1, renderedTime: 99.4)
        XCTAssertEqual(planner.shouldReopenSameSourceOnSoftwareFailure(), 120.75)
        XCTAssertNil(planner.shouldReopenSameSourceOnSoftwareFailure())

        // A skip that landed leaves nothing to reopen.
        var landed = SkipPlanner(scenes: [scene1])
        _ = landed.evaluate(displayTime: 99.4, renderedTime: 99.4, duration: 1000,
                            canSeek: true, allowSkip: true, isSeeking: false, isRestoring: false, now: 1)
        XCTAssertFalse(landed.handleFilterSeekResult(.landed(120.75), sceneID: 1, renderedTime: 120.75))
        XCTAssertNil(landed.shouldReopenSameSourceOnSoftwareFailure())
    }

    func testUnconfirmedAndEarlyFramesDoNotEndRecovery() {
        for result in [SeekTracker.Result.timedOut, .rejected(noSession: false), .landed(120.75)] {
            var planner = SkipPlanner(scenes: [scene1])
            planner.trackSceneSeek(sceneID: 1, target: 120.75, now: 1)
            XCTAssertTrue(planner.handleFilterSeekResult(result, sceneID: 1, renderedTime: nil))
            for frame: Double? in [nil, 99.35, 118, 120.49] {
                XCTAssertEqual(planner.evaluate(displayTime: 120.75, renderedTime: frame, duration: 1000,
                    canSeek: true, allowSkip: true, isSeeking: false, isRestoring: false, now: 2),
                    .coverBlackout(sceneID: 1))
                XCTAssertTrue(planner.filterRecoveryActive)
            }
            XCTAssertEqual(planner.evaluate(displayTime: 121, renderedTime: 121, duration: 1000,
                canSeek: true, allowSkip: true, isSeeking: false, isRestoring: false, now: 3), .clear)
            XCTAssertFalse(planner.filterRecoveryActive)
            XCTAssertNil(planner.shouldReopenSameSourceOnSoftwareFailure())
        }
    }

    func testRearmNeedsAnEarlierRenderedFrame() {
        var planner = SkipPlanner(scenes: [scene1])
        _ = planner.planSeek(requested: 110, from: 150, purpose: .user, duration: 1000, canSeek: true, allowSkip: true)
        _ = planner.evaluate(displayTime: 96.5, renderedTime: 96.5, duration: 1000,
                             canSeek: true, allowSkip: true, isSeeking: true, isRestoring: false, now: 1)
        XCTAssertTrue(planner.attemptedScenes.contains(1))
        planner.noteConfirmedSafePosition(96.5)
        XCTAssertFalse(planner.attemptedScenes.contains(1))
        XCTAssertNil(planner.backwardArmedScene)
    }

    func testSimultaneousIntroAndSceneSkipUseLaterSafeDestination() {
        var planner = SkipPlanner(scenes: [scene1, scene2])
        XCTAssertEqual(planner.planSeek(requested: 125, from: 99.4, purpose: .filterScene(1),
            duration: 1000, canSeek: true, allowSkip: true), .seek(target: 130.75, adjusted: true, sceneID: 1))
    }

    func testZeroSceneIsCoveredEvenOnLateFirstFrame() {
        let scene = SceneInterval(id: 1, rawStart: 0, rawEnd: 10, protectedStart: 0, protectedEnd: 10.5)
        var planner = SkipPlanner(scenes: [scene])
        XCTAssertEqual(planner.safeStartPosition(0, duration: 1000, allowSkip: true), 0)
        XCTAssertEqual(planner.evaluate(displayTime: 1, renderedTime: 1, duration: 1000, canSeek: true,
            allowSkip: true, isSeeking: false, isRestoring: false, now: 1), .coverBlackout(sceneID: 1))
    }

    func testSameSourceReopenLandingShortDoesNotLoop() {
        var planner = SkipPlanner(scenes: [scene1])
        planner.resumeAfterFailedSkip(at: 119)
        XCTAssertEqual(planner.evaluate(displayTime: 119, renderedTime: 119, duration: 1000,
            canSeek: true, allowSkip: true, isSeeking: false, isRestoring: false, now: 0), .coverBlackout(sceneID: 1))
        XCTAssertEqual(planner.evaluate(displayTime: 121, renderedTime: 121, duration: 1000,
            canSeek: true, allowSkip: true, isSeeking: false, isRestoring: false, now: 2), .clear)
    }

    private func step(_ planner: inout SkipPlanner, display: Double, rendered: Double?, canSeek: Bool = true,
                      allowSkip: Bool = true) -> SkipPlanner.PlaybackStep {
        planner.evaluate(displayTime: display, renderedTime: rendered, duration: 1000, canSeek: canSeek,
                         allowSkip: allowSkip, isSeeking: false, isRestoring: false, now: 1)
    }

    func testFailedSeekFromFarBeforeTheSceneDoesNotHideTheFilm() {
        // The viewer is at 50 s, seeks into the scene at 100 s, and the seek never lands.
        for result in [SeekTracker.Result.timedOut, .superseded, .landed(50)] {
            var planner = SkipPlanner(scenes: [scene1])
            planner.trackSceneSeek(sceneID: 1, target: 120.75, now: 1)
            XCTAssertTrue(planner.handleFilterSeekResult(result, sceneID: 1, renderedTime: 50))
            // Frozen: still recovering, so the same source can be reopened.
            XCTAssertEqual(step(&planner, display: 50, rendered: 50), .coverBlackout(sceneID: 1))
            XCTAssertEqual(step(&planner, display: 50, rendered: 50), .coverBlackout(sceneID: 1))
            XCTAssertTrue(planner.filterRecoveryActive)
            // Playing on from where it was: shown again, and the scene's skip is available again.
            XCTAssertEqual(step(&planner, display: 50.6, rendered: 50.6), .clear)
            XCTAssertFalse(planner.filterRecoveryActive)
            XCTAssertEqual(step(&planner, display: 99.4, rendered: 99.4), .coverAndSkip(sceneID: 1, target: 120.75))
        }
    }

    func testRefusedSeekFromFarBeforeTheSceneUncoversAtOnce() {
        var planner = SkipPlanner(scenes: [scene1])
        planner.trackSceneSeek(sceneID: 1, target: 120.75, now: 1)
        XCTAssertFalse(planner.handleFilterSeekResult(.rejected(noSession: false), sceneID: 1, renderedTime: 50))
        XCTAssertEqual(step(&planner, display: 50, rendered: 50), .clear)

        // A dead session keeps the skip so the same source can be reopened past the scene.
        planner.trackSceneSeek(sceneID: 1, target: 120.75, now: 1)
        XCTAssertTrue(planner.handleFilterSeekResult(.rejected(noSession: true), sceneID: 1, renderedTime: 50))
        XCTAssertEqual(planner.shouldReopenSameSourceOnSoftwareFailure(), 120.75)
    }

    func testSourceStillOpeningDoesNotSpendTheSkip() {
        // Resuming inside a scene: the route is unknown until the source has opened.
        var planner = SkipPlanner(scenes: [scene1])
        XCTAssertEqual(step(&planner, display: 110, rendered: nil, canSeek: false, allowSkip: false), .coverBlackout(sceneID: 1))
        XCTAssertEqual(step(&planner, display: 110, rendered: 110), .coverAndSkip(sceneID: 1, target: 120.75))

        // The software route plays the scene out under cover.
        var software = SkipPlanner(scenes: [scene1])
        XCTAssertEqual(step(&software, display: 110, rendered: 110, allowSkip: false), .coverBlackout(sceneID: 1))
        XCTAssertTrue(software.blackoutScenes.contains(1))
    }

    func testLandingInsideASceneIsCoveredBeforeItsPictureArrives() {
        var planner = SkipPlanner(scenes: [scene1])
        XCTAssertEqual(step(&planner, display: 110, rendered: 50), .coverBlackout(sceneID: 1))
        XCTAssertFalse(planner.attemptedScenes.contains(1))
    }

    func testBackwardRedirectOwnsRecoveryOnBothRoutes() {
        for allowSkip in [true, false] {
            var planner = SkipPlanner(scenes: [scene1])
            let plan = planner.planSeek(requested: 110, from: 150, purpose: .user,
                                        duration: 1000, canSeek: true, allowSkip: allowSkip)
            XCTAssertEqual(plan, .seek(target: 96.5, adjusted: true, sceneID: 1))
            planner.trackSceneSeek(sceneID: 1, target: 96.5, now: 1)
            XCTAssertTrue(planner.handleFilterSeekResult(.stalled, sceneID: 1, renderedTime: 150))
            XCTAssertTrue(planner.handleFilterSeekResult(.timedOut, sceneID: 1, renderedTime: 150))
            XCTAssertEqual(step(&planner, display: 96.5, rendered: 150), .coverBlackout(sceneID: 1))
            var failed = planner
            XCTAssertEqual(failed.shouldReopenSameSourceOnSoftwareFailure(), 96.5)
            XCTAssertNil(failed.shouldReopenSameSourceOnSoftwareFailure())
            var resumed = planner
            XCTAssertEqual(step(&resumed, display: 150.6, rendered: 150.6), .clear)
            XCTAssertEqual(step(&planner, display: 96.5, rendered: 101), .coverBlackout(sceneID: 1))
            XCTAssertEqual(step(&planner, display: 96.5, rendered: 96.5), .clear)
            XCTAssertNil(planner.backwardArmedScene)
            XCTAssertFalse(planner.filterRecoveryActive)
        }
    }
}
