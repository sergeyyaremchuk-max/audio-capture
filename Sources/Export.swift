import Foundation
import AudioToolbox

enum OutputFormat: String, CaseIterable {
    case wav = "WAV"
    case mp3 = "MP3"
    case m4a = "M4A"
}

struct Encoder {
    let executable: URL

    static func discover(in bundle: Bundle = .main) -> Encoder? {
        let path = bundle.bundleURL.appendingPathComponent("Contents/Helpers/lame")
        guard FileManager.default.isExecutableFile(atPath: path.path) else { return nil }
        return Encoder(executable: path)
    }

    // Only a fallback for AAC if the system AAC converter is unavailable.
    private static func externalFFmpeg() -> URL? {
        let candidates = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/opt/local/bin/ffmpeg",
                          "/Applications/ClipGrab.app/Contents/MacOS/ffmpeg",
                          "/Applications/Що там скачувальник.app/Contents/Resources/bin/ffmpeg"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    @discardableResult static func invoke(_ url: URL, _ args: [String]) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = url
        process.arguments = args
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let log = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw CaptureError("Кодировщик завершился с ошибкой \(process.terminationStatus). \(log.suffix(320))")
        }
        return log
    }

    static func export(_ wav: URL, to format: OutputFormat, encoder: Encoder?) throws -> URL {
        guard format != .wav else { return wav }
        let ext = format.rawValue.lowercased()
        let result = wav.deletingPathExtension().appendingPathExtension(ext)
        let partial = wav.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).\(ext)")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: partial) }
        do {
            switch format {
            case .mp3:
                guard let encoder else { throw CaptureError("Кодировщик MP3 недоступен.") }
                try invoke(encoder.executable, ["--silent", "-V", "2", wav.path, partial.path])
            case .m4a:
                // Use AAC from macOS when available. The local FFmpeg can also encode AAC.
                do {
                    try invoke(URL(fileURLWithPath: "/usr/bin/afconvert"),
                               ["-f", "m4af", "-d", "aac", "-b", "192000", wav.path, partial.path])
                } catch {
                    guard let ffmpeg = externalFFmpeg() else { throw error }
                    try invoke(ffmpeg, ["-nostdin", "-loglevel", "error", "-y", "-i", wav.path,
                                                    "-c:a", "aac", "-b:a", "192k", partial.path])
                }
            case .wav: return wav
            }
            // Check the encoded stream before replacing the temporary PCM recording.
            var file: AudioFileID?
            try check(AudioFileOpenURL(partial as CFURL, .readPermission, 0, &file), "Проверка экспорта не удалась")
            guard let file else { throw CaptureError("Кодировщик создал нечитаемый файл.") }
            defer { AudioFileClose(file) }
            var packets: UInt64 = 0
            var size = UInt32(MemoryLayout.size(ofValue: packets))
            try check(AudioFileGetProperty(file, kAudioFilePropertyAudioDataPacketCount, &size, &packets),
                      "Не удалось проверить экспорт")
            guard packets > 0 else { throw CaptureError("Экспорт пуст.") }
            try fm.moveItem(at: partial, to: result)
        } catch {
            throw CaptureError("\(error.localizedDescription)\nИсходный WAV: \(wav.path)")
        }
        try? fm.removeItem(at: wav)
        return result
    }
}
