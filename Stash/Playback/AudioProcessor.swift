import Foundation
import Accelerate
import AVFoundation
import MediaToolbox
import os

/// Equalizer, bass boost, pre-amp and loudness normalisation, applied inside AVPlayer's
/// own pipeline with an MTAudioProcessingTap (Android does the same with ExoPlayer's
/// AudioProcessor chain).
///
/// The tap only exists for media AVFoundation exposes as audio tracks: downloaded files,
/// Qobuz FLAC and progressive YouTube AAC. An HLS stream has no tap; it plays untouched.

/// Shared settings, read on the real-time audio thread. One lock, held for a copy only.
final class AudioEffects: @unchecked Sendable {
    static let shared = AudioEffects()

    static let bandFrequencies: [Double] = [60, 230, 910, 3_600, 14_000]
    static let presets: [(name: String, gains: [Double])] = [
        ("Flat", [0, 0, 0, 0, 0]),
        ("Bass Boost", [6, 3, 0, 0, 0]),
        ("Treble Boost", [0, 0, 0, 3, 6]),
        ("Vocal", [-2, 0, 3, 3, 0]),
        ("Rock", [4, 2, -1, 2, 4]),
        ("Pop", [-1, 2, 4, 2, -1]),
        ("Jazz", [3, 1, -1, 1, 3]),
        ("Classical", [4, 2, 0, 2, 3]),
        ("Hip-Hop", [5, 3, 0, 1, 2]),
        ("Electronic", [4, 1, 0, 2, 4]),
    ]

    struct Snapshot {
        var enabled = false
        var bands: [Double] = [0, 0, 0, 0, 0]
        var bassBoost: Double = 0
        var preamp: Double = 0
        var normalize = true
        var version = 0
    }

    private var lock = os_unfair_lock()
    private var state = Snapshot()

    func update(enabled: Bool, bands: [Double], bassBoost: Double, preamp: Double, normalize: Bool) {
        os_unfair_lock_lock(&lock)
        state.enabled = enabled
        state.bands = bands
        state.bassBoost = bassBoost
        state.preamp = preamp
        state.normalize = normalize
        state.version += 1
        os_unfair_lock_unlock(&lock)
    }

    func snapshot() -> Snapshot {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return state
    }
}

/// RBJ cookbook biquad coefficients (normalised by a0), run by vDSP.
private struct Biquad {
    var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0

    static func peaking(freq: Double, gainDb: Double, q: Double, rate: Double) -> Biquad {
        let a = pow(10, gainDb / 40)
        let w = 2 * Double.pi * min(freq, rate * 0.45) / rate
        let alpha = sin(w) / (2 * q)
        let a0 = 1 + alpha / a
        var f = Biquad()
        f.b0 = (1 + alpha * a) / a0
        f.b1 = (-2 * cos(w)) / a0
        f.b2 = (1 - alpha * a) / a0
        f.a1 = (-2 * cos(w)) / a0
        f.a2 = (1 - alpha / a) / a0
        return f
    }

    static func lowShelf(freq: Double, gainDb: Double, rate: Double) -> Biquad {
        let a = pow(10, gainDb / 40)
        let w = 2 * Double.pi * freq / rate
        let alpha = sin(w) / 2 * sqrt(2)
        let cw = cos(w), sa = 2 * sqrt(a) * alpha
        let a0 = (a + 1) + (a - 1) * cw + sa
        var f = Biquad()
        f.b0 = a * ((a + 1) - (a - 1) * cw + sa) / a0
        f.b1 = 2 * a * ((a - 1) - (a + 1) * cw) / a0
        f.b2 = a * ((a + 1) - (a - 1) * cw - sa) / a0
        f.a1 = -2 * ((a - 1) + (a + 1) * cw) / a0
        f.a2 = ((a + 1) + (a - 1) * cw - sa) / a0
        return f
    }
}

/// Per-item state the tap callbacks reach through their storage pointer.
///
/// The work runs on Accelerate's vector units (vDSP biquad cascade, then one multiply and
/// one clip per buffer), and skips the buffer entirely when there's nothing to change.
final class TapState: @unchecked Sendable {
    /// Loudness correction for this recording (dB), from the source's own measurement.
    let itemGainDb: Double
    private var sampleRate = 44_100.0
    private var channels = 2
    private var isFloat = false
    private var builtVersion = -1
    private var gain: Float = 1
    private var active = false
    private var sections = 0
    private var setup: vDSP_biquad_Setup?
    /// One delay line per channel: 2 * sections + 2 floats each.
    private var delays: [[Float]] = []

    init(itemGainDb: Double) { self.itemGainDb = itemGainDb }

    deinit { if let setup { vDSP_biquad_DestroySetup(setup) } }

    func prepare(_ format: AudioStreamBasicDescription) {
        sampleRate = format.mSampleRate > 0 ? format.mSampleRate : 44_100
        channels = Int(max(format.mChannelsPerFrame, 1))
        isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0 && format.mBitsPerChannel == 32
        builtVersion = -1
    }

    private func rebuild(_ s: AudioEffects.Snapshot) {
        builtVersion = s.version
        var chain: [Biquad] = []
        if s.enabled {
            if s.bassBoost > 0.05 { chain.append(.lowShelf(freq: 120, gainDb: s.bassBoost, rate: sampleRate)) }
            for (i, f) in AudioEffects.bandFrequencies.enumerated() where abs(s.bands[i]) > 0.05 {
                chain.append(.peaking(freq: f, gainDb: s.bands[i], q: 1.0, rate: sampleRate))
            }
        }
        if let setup { vDSP_biquad_DestroySetup(setup); self.setup = nil }
        sections = chain.count
        if !chain.isEmpty {
            let coefficients = chain.flatMap { [$0.b0, $0.b1, $0.b2, $0.a1, $0.a2] }
            setup = vDSP_biquad_CreateSetup(coefficients, vDSP_Length(sections))
        }
        delays = Array(repeating: [Float](repeating: 0, count: 2 * sections + 2), count: channels)
        var db = s.enabled ? s.preamp : 0
        if s.normalize { db += itemGainDb }
        // Headroom: never let the boosts add up past +6 dB of make-up gain.
        gain = Float(pow(10, min(db, 6) / 20))
        active = setup != nil || abs(db) > 0.05
    }

    func process(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard isFloat, frames > 0 else { return }
        let s = AudioEffects.shared.snapshot()
        if s.version != builtVersion { rebuild(s) }
        guard active else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        let interleaved = buffers.count == 1 && channels > 1
        var g = gain
        var low: Float = -1, high: Float = 1
        for (b, buffer) in buffers.enumerated() {
            guard let raw = buffer.mData else { continue }
            let samples = raw.assumingMemoryBound(to: Float.self)
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            if let setup {
                if interleaved {
                    let perChannel = count / channels
                    for ch in 0..<channels {
                        delays[ch].withUnsafeMutableBufferPointer { d in
                            vDSP_biquad(setup, d.baseAddress!, samples + ch, vDSP_Stride(channels),
                                        samples + ch, vDSP_Stride(channels), vDSP_Length(perChannel))
                        }
                    }
                } else {
                    let ch = min(b, delays.count - 1)
                    delays[ch].withUnsafeMutableBufferPointer { d in
                        vDSP_biquad(setup, d.baseAddress!, samples, 1, samples, 1, vDSP_Length(count))
                    }
                }
            }
            if g != 1 { vDSP_vsmul(samples, 1, &g, samples, 1, vDSP_Length(count)) }
            vDSP_vclip(samples, 1, &low, &high, samples, 1, vDSP_Length(count))
        }
    }
}

enum AudioProcessor {
    /// Attaches the effects tap to [item] once its audio track is known. Returns false for
    /// media with no tappable track (HLS).
    @discardableResult
    static func attach(to item: AVPlayerItem, asset: AVURLAsset, gainDb: Double) async -> Bool {
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else { return false }
        let state = TapState(itemGainDb: gainDb)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(state).toOpaque()),
            init: tapInit,
            finalize: tapFinalize,
            prepare: tapPrepare,
            unprepare: nil,
            process: tapProcess
        )
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
                                         kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr,
              let tap else {
            Unmanaged<TapState>.fromOpaque(callbacks.clientInfo!).release()
            return false
        }
        let params = AVMutableAudioMixInputParameters(track: track)
        params.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        await MainActor.run { item.audioMix = mix }
        return true
    }
}

private let tapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, storageOut in
    storageOut.pointee = clientInfo
}

private let tapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    Unmanaged<TapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
}

private let tapPrepare: MTAudioProcessingTapPrepareCallback = { tap, _, format in
    Unmanaged<TapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().prepare(format.pointee)
}

private let tapProcess: MTAudioProcessingTapProcessCallback = { tap, frames, _, bufferList, framesOut, flagsOut in
    guard MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut) == noErr else { return }
    Unmanaged<TapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
        .process(bufferList, frames: Int(framesOut.pointee))
}
