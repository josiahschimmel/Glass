import XCTest
import GlassCore

final class AudioRenderingModeTests: XCTestCase {
    func testModeDeterminesOutputEvenWhenChannelCountsMatch() {
        XCTAssertEqual(AudioRenderingMode.dolbyAtmos.label(outputChannels: 8), "Dolby Atmos")
        XCTAssertEqual(AudioRenderingMode.dolbyAudio.label(outputChannels: 8), "Dolby Audio")
        XCTAssertEqual(AudioRenderingMode.surround.label(outputChannels: 8), "Multichannel PCM, 8 ch")
        XCTAssertEqual(AudioRenderingMode.surround.label(outputChannels: 6), "Multichannel PCM, 6 ch")
        XCTAssertEqual(AudioRenderingMode.monoStereo.label(outputChannels: 2), "Stereo")
        XCTAssertEqual(AudioRenderingMode.spatialAudio.label(outputChannels: 2), "Spatial Audio")
    }

    func testUnavailableModesDoNotInferOutputFromChannelCount() {
        XCTAssertNil(AudioRenderingMode.notApplicable.label(outputChannels: 2))
        XCTAssertNil(AudioRenderingMode.unknown.label(outputChannels: 8))
    }
}
