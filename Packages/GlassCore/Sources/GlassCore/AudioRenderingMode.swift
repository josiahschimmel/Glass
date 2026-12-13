/// System output is independent of the engine's delivery and the route's channel ceiling.
public enum AudioRenderingMode: String, Sendable {
    case dolbyAtmos, dolbyAudio, surround, monoStereo, spatialAudio, notApplicable, unknown

    public func label(outputChannels: Int) -> String? {
        switch self {
        case .dolbyAtmos: return "Dolby Atmos"
        case .dolbyAudio: return "Dolby Audio"
        case .surround: return "Multichannel PCM, \(outputChannels) ch"
        case .monoStereo: return "Stereo"
        case .spatialAudio: return "Spatial Audio"
        case .notApplicable, .unknown: return nil
        }
    }
}
