import Accelerate
import AVFoundation
import MediaToolbox
import os

/// Per-device sound preferences, stored under the same name and fields as Android's `music_sound`.
/// Band levels are millibels, as on Android.
nonisolated struct SoundSettings: Codable, Equatable, Sendable {
    var loudnessNormalization = true
    var equalizerEnabled = false
    var bandLevelsMb: [Int] = []
    var presetName: String?
    var bassBoostStrength = 0
    var playbackSpeed: Double = 1

    static let key = "music_sound"

    init() {}

    /// Missing fields take their defaults. Bass is kept to 0...1000 and speed to 0.5...2, as on Android.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        loudnessNormalization = try c.decodeIfPresent(Bool.self, forKey: .loudnessNormalization) ?? true
        equalizerEnabled = try c.decodeIfPresent(Bool.self, forKey: .equalizerEnabled) ?? false
        bandLevelsMb = try c.decodeIfPresent([Int].self, forKey: .bandLevelsMb) ?? []
        let name = try c.decodeIfPresent(String.self, forKey: .presetName)
        presetName = name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? name : nil
        bassBoostStrength = min(max(try c.decodeIfPresent(Int.self, forKey: .bassBoostStrength) ?? 0, 0), 1000)
        playbackSpeed = min(max(try c.decodeIfPresent(Double.self, forKey: .playbackSpeed) ?? 1, 0.5), 2)
    }

    static func load() -> SoundSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let value = try? JSONDecoder().decode(SoundSettings.self, from: data) else { return SoundSettings() }
        return value
    }

    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    /// Levels for every band, padding a short saved list with zeros.
    var levels: [Int] { (0..<Equalizer.bandCenterHz.count).map { bandLevelsMb.indices.contains($0) ? bandLevelsMb[$0] : 0 } }
}

nonisolated enum SoundOptions {
    /// The speed and sleep choices Android's Sound sheet offers.
    static let speeds: [Double] = [0.75, 1, 1.25, 1.5, 2]
    static let sleepMinutes = [15, 30, 45, 60, 90]
}

nonisolated enum LoudnessGain {
    /// True peak never goes above this after gain, as on Android and the web player.
    static let peakCeilingDbtp = -1.0

    /// Album gain when the queue is one album, otherwise track gain. Without a measured peak the gain may only cut.
    static func normalizationGainDb(trackGainDb: Double?, trackPeakDbtp: Double?,
                                    albumGainDb: Double?, albumPeakDbtp: Double?, albumMode: Bool) -> Double? {
        let (gain, peak) = albumMode && albumGainDb != nil ? (albumGainDb, albumPeakDbtp) : (trackGainDb, trackPeakDbtp)
        guard let gain else { return nil }
        let limited = peak.map { min(gain, peakCeilingDbtp - $0) } ?? min(gain, 0)
        return min(max(limited, -30), 12)
    }

    static func linear(_ db: Double) -> Double { pow(10, db / 20) }
}

/// Biquad coefficients from the RBJ audio EQ cookbook, normalized as vDSP expects: [b0, b1, b2, a1, a2].
nonisolated enum Biquad {
    static let identity: [Double] = [1, 0, 0, 0, 0]

    static func peaking(frequency: Double, gainDb: Double, q: Double, sampleRate: Double) -> [Double] {
        guard gainDb != 0, frequency < sampleRate / 2 else { return identity }
        let a = pow(10, gainDb / 40)
        let w = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w) / (2 * q)
        let a0 = 1 + alpha / a
        return [(1 + alpha * a) / a0, (-2 * cos(w)) / a0, (1 - alpha * a) / a0,
                (-2 * cos(w)) / a0, (1 - alpha / a) / a0]
    }

    static func lowShelf(frequency: Double, gainDb: Double, sampleRate: Double) -> [Double] {
        guard gainDb != 0 else { return identity }
        let a = pow(10, gainDb / 40)
        let w = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w) / 2 * sqrt(2)  // Shelf slope 1.
        let c = cos(w)
        let root = 2 * sqrt(a) * alpha
        let a0 = (a + 1) + (a - 1) * c + root
        return [a * ((a + 1) - (a - 1) * c + root) / a0,
                2 * a * ((a - 1) - (a + 1) * c) / a0,
                a * ((a + 1) - (a - 1) * c - root) / a0,
                -2 * ((a - 1) + (a + 1) * c) / a0,
                ((a + 1) + (a - 1) * c - root) / a0]
    }

    /// Magnitude response at a frequency, used by tests and to check presets.
    static func magnitude(_ c: [Double], frequency: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        let (c1, s1, c2, s2) = (cos(w), sin(w), cos(2 * w), sin(2 * w))
        let numRe = c[0] + c[1] * c1 + c[2] * c2, numIm = -(c[1] * s1 + c[2] * s2)
        let denRe = 1 + c[3] * c1 + c[4] * c2, denIm = -(c[3] * s1 + c[4] * s2)
        return sqrt((numRe * numRe + numIm * numIm) / (denRe * denRe + denIm * denIm))
    }
}

/// A ten-band graphic equalizer with Android-style named presets and a bass boost shelf.
nonisolated enum Equalizer {
    static let bandCenterHz: [Double] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let minLevelMb = -1200
    static let maxLevelMb = 1200
    static let q = 1.41
    static let bassShelfHz = 100.0
    /// Android's bass boost strength runs 0 to 1000. Full strength is a 10 dB shelf.
    static let bassMaxDb = 10.0

    /// Preset levels in millibels for the ten bands.
    static let presets: [(name: String, levels: [Int])] = [
        ("Normal", [300, 200, 0, 0, 0, 0, 0, 0, 200, 300]),
        ("Classical", [500, 300, 0, 0, 0, 0, -200, -200, 200, 400]),
        ("Dance", [600, 500, 200, 0, 0, -100, 0, 300, 400, 300]),
        ("Flat", [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        ("Folk", [300, 200, 0, 0, 100, 200, 200, 100, 200, 200]),
        ("Heavy Metal", [400, 300, 100, 0, -100, 100, 300, 400, 300, 200]),
        ("Hip Hop", [500, 400, 300, 100, -100, -100, 100, 0, 200, 300]),
        ("Jazz", [400, 300, 100, 200, -200, -200, 0, 200, 300, 400]),
        ("Pop", [-100, 0, 200, 400, 500, 400, 200, 0, -100, -200]),
        ("Rock", [500, 400, 300, 100, -100, -100, 100, 300, 400, 500]),
    ]

    /// Every active filter section for the settings, in processing order. Flat bands are skipped.
    static func sections(_ settings: SoundSettings, sampleRate: Double) -> [[Double]] {
        var sections: [[Double]] = []
        if settings.equalizerEnabled {
            for (hz, mb) in zip(bandCenterHz, settings.levels) where mb != 0 {
                sections.append(Biquad.peaking(frequency: hz, gainDb: Double(mb) / 100, q: q, sampleRate: sampleRate))
            }
            if settings.bassBoostStrength > 0 {
                let db = bassMaxDb * Double(min(settings.bassBoostStrength, 1000)) / 1000
                sections.append(Biquad.lowShelf(frequency: bassShelfHz, gainDb: db, sampleRate: sampleRate))
            }
        }
        return sections.filter { $0 != Biquad.identity }
    }
}

/// Real-time processing state shared with an MTAudioProcessingTap. The main thread posts new
/// settings; the audio thread picks them up at the start of the next buffer.
nonisolated final class SoundProcessor: @unchecked Sendable {
    private struct Pending {
        var gainDb: Double
        var settings: SoundSettings
    }

    private let lock = OSAllocatedUnfairLock()
    private var pending: Pending?
    // Audio-thread state.
    private var sampleRate = 44_100.0
    private var channels = 0
    private var isFloat = false
    private var gain: Float = 1
    private var setup: vDSP_biquad_Setup?
    private var sectionCount = 0
    private var delays: [[Float]] = []
    private var scratch: [Float] = []
    private var current = Pending(gainDb: 0, settings: SoundSettings())
    // What the tap last put out, for checks that sound really passes through it.
    private var meterFrames = 0
    private var meterPeak: Float = 0

    /// Frames processed so far and the loudest sample of the last buffer.
    var meter: (frames: Int, peak: Float) { lock.withLock { (meterFrames, meterPeak) } }

    /// With the app's mute on, the tap puts out silence. The meter is read first, so a check still
    /// sees the signal, and the player itself need not be muted: a muted player may hand a tap nothing.
    private let silent: Bool

    init(gainDb: Double, settings: SoundSettings, silent: Bool = AudioMute.isOn) {
        pending = Pending(gainDb: gainDb, settings: settings)
        self.silent = silent
    }

    deinit {
        if let setup { vDSP_biquad_DestroySetup(setup) }
    }

    func update(gainDb: Double, settings: SoundSettings) {
        lock.withLock { pending = Pending(gainDb: gainDb, settings: settings) }
    }

    func prepare(format: AudioStreamBasicDescription, maxFrames: Int) {
        sampleRate = format.mSampleRate > 0 ? format.mSampleRate : 44_100
        channels = Int(format.mChannelsPerFrame)
        isFloat = format.mFormatID == kAudioFormatLinearPCM && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
            && format.mBitsPerChannel == 32
        scratch = [Float](repeating: 0, count: max(maxFrames, 4096) * max(channels, 1))
        lock.withLock { if pending == nil { pending = current } }
    }

    /// Applies gain, equalizer and bass in place to Float32 buffers, then clips to full scale.
    func process(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int) {
        guard isFloat, frames > 0 else { return silence(buffers) }
        if let next = lock.withLock({ () -> Pending? in defer { pending = nil }; return pending }) {
            rebuild(next)
        }
        var peak: Float = 0
        for (index, buffer) in buffers.enumerated() {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            let interleaved = buffer.mNumberChannels > 1
            // Interleaved buffers are filtered per channel with a stride; planar buffers are one channel each.
            let channelCount = interleaved ? Int(buffer.mNumberChannels) : 1
            for channel in 0..<channelCount {
                let delayIndex = interleaved ? channel : index
                let start = data.advanced(by: interleaved ? channel : 0)
                let stride = vDSP_Stride(channelCount)
                let n = vDSP_Length(min(frames, count / channelCount))
                var g = gain
                if let setup, sectionCount > 0, delays.indices.contains(delayIndex) {
                    // Filter into scratch, then write back with the loudness gain in one pass.
                    scratch.withUnsafeMutableBufferPointer { out in
                        delays[delayIndex].withUnsafeMutableBufferPointer { delay in
                            vDSP_biquad(setup, delay.baseAddress!, start, stride, out.baseAddress!, 1, n)
                        }
                        vDSP_vsmul(out.baseAddress!, 1, &g, start, stride, n)
                    }
                } else if g != 1 {
                    vDSP_vsmul(start, stride, &g, start, stride, n)
                }
                var low: Float = -1, high: Float = 1
                vDSP_vclip(start, stride, &low, &high, start, stride, n)
                var loudest: Float = 0
                vDSP_maxmgv(start, stride, &loudest, n)
                peak = max(peak, loudest)
            }
        }
        let last = peak
        lock.withLock { meterFrames += frames; meterPeak = last }
        silence(buffers)
    }

    /// Zero is silence in every sample format, so this holds for audio the filters do not take too.
    private func silence(_ buffers: UnsafeMutableAudioBufferListPointer) {
        guard silent else { return }
        for buffer in buffers { if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) } }
    }

    private func rebuild(_ next: Pending) {
        current = next
        gain = Float(LoudnessGain.linear(next.gainDb))
        let sections = Equalizer.sections(next.settings, sampleRate: sampleRate)
        if let setup { vDSP_biquad_DestroySetup(setup) }
        setup = nil
        sectionCount = sections.count
        if !sections.isEmpty {
            let flat = sections.flatMap { $0 }
            setup = vDSP_biquad_CreateSetup(flat, vDSP_Length(sections.count))
        }
        delays = Array(repeating: [Float](repeating: 0, count: 2 * sections.count + 2), count: max(channels, 2))
    }

    // MARK: Tap

    /// Builds an audio mix that runs this processor on the item's first audio track.
    func audioMix(for track: AVAssetTrack) -> AVAudioMix? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(self).toOpaque()),
            init: { _, clientInfo, storage in storage.pointee = clientInfo },
            finalize: { tap in
                Unmanaged<SoundProcessor>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, maxFrames, format in
                let processor = Unmanaged<SoundProcessor>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                processor.prepare(format: format.pointee, maxFrames: Int(maxFrames))
            },
            unprepare: nil,
            process: { tap, frames, _, bufferList, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut) == noErr else { return }
                let processor = Unmanaged<SoundProcessor>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                processor.process(UnsafeMutableAudioBufferListPointer(bufferList), frames: Int(framesOut.pointee))
            })
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard status == noErr, let tap else {
            Unmanaged.passUnretained(self).release()
            return nil
        }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }
}
