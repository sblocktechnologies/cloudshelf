import AVFoundation
import Foundation
import Testing
@testable import CloudShelf

struct LoudnessGainTests {
    @Test func albumModeUsesAlbumGainAndPeak() {
        let gain = LoudnessGain.normalizationGainDb(trackGainDb: -3, trackPeakDbtp: -2, albumGainDb: 4, albumPeakDbtp: -6, albumMode: true)
        #expect(gain == 4)
        let track = LoudnessGain.normalizationGainDb(trackGainDb: -3, trackPeakDbtp: -2, albumGainDb: 4, albumPeakDbtp: -6, albumMode: false)
        #expect(track == -3)
    }

    @Test func boostStopsAtTheTruePeakCeiling() {
        // A +8 dB boost on a track peaking at -4 dBTP may only reach -1 dBTP.
        #expect(LoudnessGain.normalizationGainDb(trackGainDb: 8, trackPeakDbtp: -4, albumGainDb: nil, albumPeakDbtp: nil, albumMode: false) == 3)
        // Without a measured peak a gain can only cut.
        #expect(LoudnessGain.normalizationGainDb(trackGainDb: 5, trackPeakDbtp: nil, albumGainDb: nil, albumPeakDbtp: nil, albumMode: false) == 0)
        #expect(LoudnessGain.normalizationGainDb(trackGainDb: -40, trackPeakDbtp: 1, albumGainDb: nil, albumPeakDbtp: nil, albumMode: false) == -30)
        #expect(LoudnessGain.normalizationGainDb(trackGainDb: nil, trackPeakDbtp: nil, albumGainDb: nil, albumPeakDbtp: nil, albumMode: false) == nil)
    }

    @Test func albumModeFallsBackToTrackWithoutAlbumGain() {
        #expect(LoudnessGain.normalizationGainDb(trackGainDb: -2, trackPeakDbtp: 0, albumGainDb: nil, albumPeakDbtp: nil, albumMode: true) == -2)
    }
}

struct BiquadTests {
    let rate = 48_000.0

    private func db(_ linear: Double) -> Double { 20 * log10(linear) }

    @Test func peakingHitsItsGainAtTheCentre() {
        for gain in [-9.0, 6.0, 12.0] {
            let c = Biquad.peaking(frequency: 1000, gainDb: gain, q: Equalizer.q, sampleRate: rate)
            #expect(abs(db(Biquad.magnitude(c, frequency: 1000, sampleRate: rate)) - gain) < 0.01)
            // Far from the band the filter is transparent.
            #expect(abs(db(Biquad.magnitude(c, frequency: 20, sampleRate: rate))) < 0.2)
        }
    }

    @Test func flatBandsAreIdentity() {
        #expect(Biquad.peaking(frequency: 1000, gainDb: 0, q: 1.4, sampleRate: rate) == Biquad.identity)
        #expect(Biquad.lowShelf(frequency: 100, gainDb: 0, sampleRate: rate) == Biquad.identity)
        // A band above Nyquist is skipped instead of producing an unstable filter.
        #expect(Biquad.peaking(frequency: 16000, gainDb: 6, q: 1.4, sampleRate: 22_050) == Biquad.identity)
    }

    @Test func lowShelfBoostsBassOnly() {
        let c = Biquad.lowShelf(frequency: 100, gainDb: 10, sampleRate: rate)
        #expect(abs(db(Biquad.magnitude(c, frequency: 5, sampleRate: rate)) - 10) < 0.1)
        #expect(abs(db(Biquad.magnitude(c, frequency: 10_000, sampleRate: rate))) < 0.1)
    }

    @Test func sectionsFollowSettings() {
        var settings = SoundSettings()
        settings.bandLevelsMb = [600, 0, 0, 0, 0, 0, 0, 0, 0, -300]
        #expect(Equalizer.sections(settings, sampleRate: rate).isEmpty)
        settings.equalizerEnabled = true
        #expect(Equalizer.sections(settings, sampleRate: rate).count == 2)
        settings.bassBoostStrength = 500
        #expect(Equalizer.sections(settings, sampleRate: rate).count == 3)
        #expect(Equalizer.presets.allSatisfy { $0.levels.count == Equalizer.bandCenterHz.count })
    }

    @Test func settingsUseAndroidFieldNames() throws {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(SoundSettings())) as? [String: Any]
        let keys = Set(object?.keys.map { $0 } ?? [])
        #expect(keys.isSuperset(of: ["loudnessNormalization", "equalizerEnabled", "bandLevelsMb", "bassBoostStrength", "playbackSpeed"]))
        #expect(SoundSettings.key == "music_sound")
    }
}

struct SoundProcessorTests {
    /// Runs the processor over one planar Float32 channel and returns the output.
    private func run(_ input: [Float], gainDb: Double, settings: SoundSettings = SoundSettings()) -> [Float] {
        let processor = SoundProcessor(gainDb: gainDb, settings: settings, silent: false)
        let format = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved, mBytesPerPacket: 4,
            mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        processor.prepare(format: format, maxFrames: input.count)
        var samples = input
        samples.withUnsafeMutableBufferPointer { pointer in
            let list = AudioBufferList.allocate(maximumBuffers: 1)
            defer { free(list.unsafeMutablePointer) }
            list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(input.count * 4), mData: pointer.baseAddress)
            processor.process(list, frames: input.count)
        }
        return samples
    }

    /// Settings changed while a track plays, as the equalizer screen does: the signal goes on. The
    /// processor is muted as it is while tests run.
    @Test func settingsChangedMidStreamKeepTheSignalAndAMutedTapIsSilent() {
        let processor = SoundProcessor(gainDb: 0, settings: SoundSettings(), silent: true)
        let format = AudioStreamBasicDescription(
            mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved, mBytesPerPacket: 4,
            mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        processor.prepare(format: format, maxFrames: 4096)
        var phase = 0
        func pass() -> Float {
            var left = (0..<4096).map { Float(0.05 * sin(2 * Double.pi * 440 * Double(phase + $0) / 44_100)) }
            var right = left
            phase += 4096
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    let list = AudioBufferList.allocate(maximumBuffers: 2)
                    defer { free(list.unsafeMutablePointer) }
                    list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(4096 * 4), mData: l.baseAddress)
                    list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(4096 * 4), mData: r.baseAddress)
                    processor.process(list, frames: 4096)
                }
            }
            // Muted for tests: nothing leaves the tap, and the meter has still read the signal.
            #expect(left.allSatisfy { $0 == 0 } && right.allSatisfy { $0 == 0 })
            return processor.meter.peak
        }
        #expect(pass() > 0.01)
        var settings = SoundSettings()
        settings.equalizerEnabled = true
        settings.bandLevelsMb = [500, 400, 300, 100, -100, -100, 100, 300, 400, 500]
        processor.update(gainDb: 0, settings: settings)
        #expect(pass() > 0.01)
        for level in stride(from: 300, through: 1500, by: 100) {
            settings.bandLevelsMb[2] = level
            processor.update(gainDb: 0, settings: settings)
            #expect(pass() > 0.01)
        }
        for _ in 0..<20 { #expect(pass() > 0.01) }
    }

    @Test func appliesBoostAndCut() {
        let boosted = run([0.1, -0.2, 0.25], gainDb: 6.0206)
        #expect(zip(boosted, [0.2, -0.4, 0.5]).allSatisfy { abs($0 - Float($1)) < 0.001 })
        let cut = run([0.5], gainDb: -6.0206)
        #expect(abs(cut[0] - 0.25) < 0.001)
    }

    @Test func clipsToFullScale() {
        #expect(run([0.8, -0.9], gainDb: 12) == [1, -1])
    }

    @Test func equalizerChangesTheSignal() {
        var settings = SoundSettings()
        settings.equalizerEnabled = true
        settings.bassBoostStrength = 1000
        // A DC step settles near the shelf's full low-frequency gain of 10 dB.
        let output = run([Float](repeating: 0.1, count: 48_000), gainDb: 0, settings: settings)
        #expect(abs(output.last! - 0.1 * Float(LoudnessGain.linear(10))) < 0.01)
    }
}

struct MusicDownloadTests {
    private func track(sha: String, size: Int64) -> MediaItem {
        let file = MediaFile(id: "f", role: "primary", order: 0, relativePath: "a/01.mp3", name: "01 Song.mp3",
                             mediaType: "audio/mpeg", size: size, sha256: sha, contentUrl: URL(string: "https://x.test/f")!)
        return MediaItem(id: "t-\(sha)", libraryId: "music", type: .music, title: "Song", sortTitle: nil, summary: nil,
                         description: nil, series: nil, assets: nil, files: [file], media: nil, package: nil)
    }

    @Test func onlyAVerifiedPackageCountsAsDownloadedAndRemoveDeletes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OfflineStore(root: root)
        let a = track(sha: "AB12", size: 4), b = track(sha: "cd34", size: 4)
        #expect(store.state(of: [a, b]) == .none)
        // A complete download leaves the file plus the verified marker for its file set.
        try FileManager.default.createDirectory(at: store.folder(for: a), withIntermediateDirectories: true)
        try Data("1234".utf8).write(to: store.localURL(for: a.files[0], of: a))
        FileManager.default.createFile(atPath: store.folder(for: a).appendingPathComponent(".verified-\(OfflineStore.packageHash(a))").path, contents: Data())
        // A file without the marker is a partial download.
        try FileManager.default.createDirectory(at: store.folder(for: b), withIntermediateDirectories: true)
        try Data("12".utf8).write(to: store.localURL(for: b.files[0], of: b))
        #expect(store.isDownloaded(a))
        #expect(store.localPrimary(a) != nil)
        #expect(!store.isDownloaded(b))
        #expect(store.state(of: [a, b]) == .some)
        store.remove([a])
        #expect(!FileManager.default.fileExists(atPath: store.folder(for: a).path))
        #expect(store.state(of: [a]) == .none)
    }

    @Test func listsOnlyVerifiedDownloadsWithTheirSize() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OfflineStore(root: root)
        let done = track(sha: "aa11", size: 4), partial = track(sha: "bb22", size: 4)
        for t in [done, partial] {
            try FileManager.default.createDirectory(at: store.folder(for: t), withIntermediateDirectories: true)
            try Data("1234".utf8).write(to: store.localURL(for: t.files[0], of: t))
        }
        FileManager.default.createFile(atPath: store.folder(for: done).appendingPathComponent(".verified-\(OfflineStore.packageHash(done))").path, contents: Data())
        #expect(store.downloadedIDs() == [done.id])
        #expect(store.bytesOnDisk(itemID: done.id) == 4)
        store.remove(itemID: done.id)
        #expect(store.downloadedIDs().isEmpty)
    }
}

struct SoundTapIntegrationTests {
    /// Reads a file through the same audio mix the player uses, so the tap runs without any audio output.
    @Test func tapBoostsAudioReadThroughAnAudioMix() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
            buffer.frameLength = 44_100
            for channel in 0..<2 {
                for i in 0..<44_100 { buffer.floatChannelData![channel][i] = 0.1 * sin(Float(i) * 0.05) }
            }
            try file.write(from: buffer)
        }
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let processor = SoundProcessor(gainDb: 6.0206, settings: SoundSettings(), silent: false)
        let mix = try #require(processor.audioMix(for: track))
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        output.audioMix = mix
        reader.add(output)
        #expect(reader.startReading())
        var peak: Float = 0
        while let sample = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sample) {
            var length = 0
            var pointer: UnsafeMutablePointer<CChar>?
            CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer)
            pointer?.withMemoryRebound(to: Float.self, capacity: length / 4) { floats in
                for i in 0..<(length / 4) { peak = max(peak, abs(floats[i])) }
            }
        }
        // The source peaks at 0.1; doubling through the tap gives 0.2.
        #expect(abs(peak - 0.2) < 0.01)
    }
}
