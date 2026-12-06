import AudioToolbox
import Foundation

enum WaveTrimmer {
    // Four counts in 16-bit PCM correspond to approximately −78 dBFS.
    private static let noiseFloor = 3
    private static let blockFrames = 65536

    // The recorder owns this stereo 16-bit PCM WAV and has already closed it.
    // nil means that the entire take is below threshold. Preserve the original.
    static func trim(_ url: URL) throws -> Int64? {
        var source: AudioFileID?
        try check(AudioFileOpenURL(url as CFURL, .readPermission, 0, &source), "Не удалось открыть WAV для обрезки")
        guard let source else { throw CaptureError("Не удалось открыть WAV.") }
        defer { AudioFileClose(source) }
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: format))
        try check(AudioFileGetProperty(source, kAudioFilePropertyDataFormat, &size, &format), "Не удалось прочитать формат WAV")
        guard format.mFormatID == kAudioFormatLinearPCM, format.mChannelsPerFrame == 2,
              format.mBitsPerChannel == 16, format.mBytesPerFrame == 4,
              format.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0,
              format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0 else {
            throw CaptureError("Для обрезки требуется стерео WAV PCM 16 бит.")
        }
        var byteCount: UInt64 = 0
        size = UInt32(MemoryLayout.size(ofValue: byteCount))
        try check(AudioFileGetProperty(source, kAudioFilePropertyAudioDataByteCount, &size, &byteCount), "Не удалось прочитать размер WAV")
        let length = Int64(byteCount / 4)
        var samples = [Int16](repeating: 0, count: blockFrames * 2)
        func read(_ start: Int64, _ frames: Int64) throws {
            var bytes = UInt32(frames * 4)
            let status = samples.withUnsafeMutableBytes {
                AudioFileReadBytes(source, false, start * 4, &bytes, $0.baseAddress!)
            }
            try check(status, "Не удалось прочитать WAV")
            guard bytes == frames * 4 else { throw CaptureError("Не удалось дочитать WAV.") }
        }
        func boundary(fromEnd: Bool) throws -> Int64? {
            var remaining = length
            while remaining > 0 {
                let count = min(remaining, Int64(blockFrames))
                let start = fromEnd ? remaining - count : length - remaining
                try read(start, count)
                for step in 0..<Int(count) {
                    let frame = fromEnd ? Int(count) - 1 - step : step
                    if abs(Int(samples[frame * 2])) > noiseFloor || abs(Int(samples[frame * 2 + 1])) > noiseFloor {
                        return start + Int64(frame)
                    }
                }
                remaining -= count
            }
            return nil
        }
        guard let first = try boundary(fromEnd: false), let last = try boundary(fromEnd: true) else { return nil }
        let kept = last - first + 1
        if kept == length { return length }

        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: temporary) }
        var destination: AudioFileID?
        try check(AudioFileCreateWithURL(temporary as CFURL, kAudioFileWAVEType, &format, [], &destination),
                  "Не удалось создать временный WAV")
        guard let output = destination else { throw CaptureError("Не удалось открыть временный WAV.") }
        defer { if destination != nil { AudioFileClose(output) } }
        var copied: Int64 = 0
        while copied < kept {
            let count = min(Int64(blockFrames), kept - copied)
            try read(first + copied, count)
            var bytes = UInt32(count * 4)
            let status = samples.withUnsafeBytes {
                AudioFileWriteBytes(output, false, copied * 4, &bytes, $0.baseAddress!)
            }
            try check(status, "Не удалось сохранить обрезанный WAV")
            guard bytes == count * 4 else { throw CaptureError("Не хватило места для обрезанного WAV.") }
            copied += count
        }
        let closeStatus = AudioFileClose(output)
        destination = nil
        try check(closeStatus, "Не удалось завершить обрезанный WAV")
        // Atomic publish in the same folder, only after all bytes have been written.
        if rename(temporary.path, url.path) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return kept
    }
}
