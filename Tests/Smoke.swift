import Foundation
import AudioToolbox
import AVFAudio

func require(_ passed: Bool, _ message: String) throws {
    if !passed { throw CaptureError("FAIL: \(message)") }
}

func exerciseWriter(_ folder: URL, planar: Bool) throws -> URL {
    let rate = 48000
    let url = folder.appendingPathComponent("Тест \(planar ? "planar" : "interleaved").wav")
    let audio = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate),
                              channels: 2, interleaved: !planar)!
    let writer = try WaveWriter(url: url, format: audio.streamDescription.pointee)
    let buffer = AVAudioPCMBuffer(pcmFormat: audio, frameCapacity: 480)!
    buffer.frameLength = buffer.frameCapacity
    func feed(_ amplitude: Float) {
        let buffers = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        for buf in buffers {
            let values = buf.mData!.assumingMemoryBound(to: Float.self)
            let channels = Int(buf.mNumberChannels)
            for i in 0..<480 {
                let sample = amplitude * sin(Float(i) * .pi / 24)
                for c in 0..<channels { values[i * channels + c] = sample }
            }
        }
        for _ in 0..<50 {
            writer.consume(buffer.audioBufferList)
            Thread.sleep(forTimeInterval: 0.002)
        }
    }
    feed(0.25)
    let first = writer.poll()
    try require(first.frames == 24000 && abs(first.peak - 0.25) < 0.0001 && first.hadSignal, "first interval and meter")
    writer.paused = true
    feed(0.95)
    try require(writer.reading.frames == first.frames && writer.reading.peak == 0, "paused meter and clock")
    writer.paused = false
    feed(0.5)
    try require(writer.reading.frames == 48000 && writer.reading.status == noErr, "resume duration")
    try check(writer.close(), "finish")
    let saved = try AVAudioFile(forReading: url)
    try require(saved.length == 48000 && saved.processingFormat.channelCount == 2, "WAV frames/channels")
    let pcm = AVAudioPCMBuffer(pcmFormat: saved.processingFormat, frameCapacity: 48000)!
    try saved.read(into: pcm)
    for channel in 0..<2 {
        let data = pcm.floatChannelData![channel]
        for i in 0..<48000 {
            let expected: Float = (i < 24000 ? 0.25 : 0.5) * sin(Float(i % 480) * .pi / 24)
            try require(abs(data[i] - expected) < 0.0001, "PCM mismatch at \(i)")
        }
    }
    print("PASS WAV \(planar ? "planar" : "interleaved"), stereo 48 kHz, exact samples, pause/resume, meter")
    return url
}

func exerciseTrim(_ folder: URL) throws {
    let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000, channels: 2, interleaved: true)!
    let count = 240000
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
    buffer.frameLength = buffer.frameCapacity
    let samples = buffer.int16ChannelData![0]
    for i in 0..<count * 2 { samples[i] = 0 }
    func write(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name + ".wav")
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        try file.write(from: buffer)
        file.close()
        return url
    }
    let silent = try write("Только тишина")
    let silentResult = try WaveTrimmer.trim(silent)
    try require(silentResult == nil && FileManager.default.fileExists(atPath: silent.path), "all-silent take retained")
    // The two boundaries live in different channels and different read blocks.
    let first = 74003, last = 166019
    samples[3] = 2
    samples[2 * first + 1] = -4
    samples[2 * (first + 40)] = Int16.min
    samples[2 * (first + 65536)] = 1
    samples[2 * last] = 5
    samples[2 * (count - 1)] = -1
    let url = try write("Границы")
    let length = try WaveTrimmer.trim(url)
    let kept = last - first + 1
    try require(length == Int64(kept), "start and end trim")
    let trimmed = try AVAudioFile(forReading: url)
    try require(Int(trimmed.length) == kept, "trimmed PCM length")
    trimmed.close()
    var ref: AudioFileID?
    try check(AudioFileOpenURL(url as CFURL, .readPermission, 0, &ref), "open PCM data")
    guard let file = ref else { throw CaptureError("Missing WAV") }
    defer { AudioFileClose(file) }
    var actual = [Int16](repeating: 0, count: kept * 2)
    var bytes = UInt32(kept * 4)
    try check(actual.withUnsafeMutableBytes { AudioFileReadBytes(file, false, 0, &bytes, $0.baseAddress!) }, "read trimmed PCM")
    try require(bytes == kept * 4, "exact PCM byte count")
    for i in 0..<kept * 2 {
        try require(actual[i] == samples[2 * first + i], "interior audio and silence preserved")
    }
    let again = try WaveTrimmer.trim(url)
    try require(again == length, "already trimmed")
    print("PASS leading/trailing silence, subthreshold noise, quiet stereo boundaries, exact interior PCM, all-silent take")
}

@main struct Smoke {
    static func main() throws {
        if CommandLine.arguments.contains("--sources") {
            let sources = try Sources.list()
            try require(sources.first?.id == Source.system.id, "system source")
            let apps = sources.filter { !$0.isHelper && $0.id != Source.system.id }
            let helpers = sources.filter(\.isHelper)
            try require(Set(sources.map(\.id)).count == sources.count, "unique source ids")
            print("Main menu: \(apps.count) apps, nested helpers: \(helpers.count)")
            print("Chrome: \(apps.first { $0.id == Sources.chrome }?.name ?? "absent")")
            let media = apps.filter { $0.id == Source.safariMedia.id }
            try require(media.count == 1, "Safari media in main menu")
            let ids = Set(media[0].objects)
            try require(helpers.allSatisfy { ids.isDisjoint(with: $0.objects) }, "no duplicate Safari media helper")
            if !ids.isEmpty {
                let tap = try Sources.description(for: Source.safariMedia.id)
                try require(Set(tap.processes) == ids, "Safari media selection resolves exact audio objects")
            }
            print("Main menu: \(media[0].name), current audio objects: \(ids.count)")
            return
        }
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try require(Sources.isChromeHelper("com.google.Chrome.helper") && Sources.isChromeHelper("com.google.Chrome.helper.renderer") &&
                    !Sources.isChromeHelper("com.google.Chrome.canary.helper") && !Sources.isChromeHelper(nil), "Chrome helper ownership")
        try exerciseTrim(folder)
        let wav = try exerciseWriter(folder, planar: false)
        let other = try exerciseWriter(folder, planar: true)
        let app = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        guard let bundle = Bundle(url: app), let encoder = Encoder.discover(in: bundle) else {
            throw CaptureError("Не найден встроенный кодировщик в \(app.path).")
        }
        let failed = folder.appendingPathComponent("Восстановление.wav")
        try FileManager.default.copyItem(at: wav, to: failed)
        do {
            _ = try Encoder.export(failed, to: .mp3, encoder: nil)
            throw CaptureError("Unexpected export success")
        } catch {
            try require(error.localizedDescription.contains(failed.path) && FileManager.default.fileExists(atPath: failed.path), "recover WAV")
        }
        let expected = failed.deletingPathExtension().appendingPathExtension("m4a")
        let marker = Data("existing".utf8)
        try marker.write(to: expected)
        do {
            _ = try Encoder.export(failed, to: .m4a, encoder: encoder)
            throw CaptureError("Unexpected overwrite")
        } catch {
            let original = try Data(contentsOf: expected)
            try require(error.localizedDescription.contains(failed.path) && original == marker, "existing destination")
        }
        print("PASS export failure retains source WAV and existing destination")
        print("Bundled MP3 encoder: \(encoder.executable.path)")
        let formats: [(URL, OutputFormat)] = [(other, .m4a), (wav, .mp3)]
        for (source, format) in formats {
            let output = try Encoder.export(source, to: format, encoder: encoder)
            var file: AudioFileID?
            try check(AudioFileOpenURL(output as CFURL, .readPermission, 0, &file), "open export")
            guard let file else { throw CaptureError("Missing file") }
            defer { AudioFileClose(file) }
            var desc = AudioStreamBasicDescription()
            var bytes = UInt32(MemoryLayout.size(ofValue: desc))
            try check(AudioFileGetProperty(file, kAudioFilePropertyDataFormat, &bytes, &desc), "export format")
            var duration = 0.0
            bytes = UInt32(MemoryLayout.size(ofValue: duration))
            try check(AudioFileGetProperty(file, kAudioFilePropertyEstimatedDuration, &bytes, &duration), "export duration")
            try require(desc.mFormatID == (format == .mp3 ? kAudioFormatMPEGLayer3 : kAudioFormatMPEG4AAC) &&
                        desc.mChannelsPerFrame == 2 && abs(duration - 1) < 0.1, "encoded format and duration")
            try require(!FileManager.default.fileExists(atPath: source.path), "temporary WAV cleaned")
            print("PASS \(format.rawValue), stereo, duration \(duration) s")
        }
    }
}
