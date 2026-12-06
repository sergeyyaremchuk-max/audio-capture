import AudioToolbox
import CoreAudio
import Foundation

final class TapSession {
    private let io = DispatchQueue(label: "AudioCapture.input", qos: .userInteractive)
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private var started = false
    private var stream: AudioObjectID = 0
    private var listener: AudioObjectPropertyListenerBlock?
    private var formatChanged = false
    private var sink: WaveWriter?
    private(set) var rate: Double = 48000

    static func begin(source: String, folder: URL) throws -> TapSession {
        let session = TapSession()
        do {
            try session.configure(source: source, folder: folder)
            return session
        } catch {
            session.detach()
            if let sink = session.sink {
                sink.close()
                if sink.reading.frames == 0 { try? FileManager.default.removeItem(at: sink.url) }
            }
            throw error
        }
    }

    private static func inputFormat(_ stream: AudioObjectID) throws -> AudioStreamBasicDescription {
        var key = address(kAudioStreamPropertyVirtualFormat)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: format))
        try check(AudioObjectGetPropertyData(stream, &key, 0, nil, &size, &format),
                  "Не удалось прочитать формат потока")
        return format
    }

    private func configure(source: String, folder: URL) throws {
        let description = try Sources.description(for: source)
        description.name = "Audio Capture"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(description, &tap), "Не удалось создать аудиовход. Проверьте разрешение на запись звука системы")
        guard tap != kAudioObjectUnknown else { throw CaptureError("Аудиовход недоступен.") }
        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Audio Capture",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey: true]]
        ]
        try check(AudioHardwareCreateAggregateDevice(config as CFDictionary, &device), "Не удалось подключить системный звук")
        let streamsKey = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        for _ in 0..<25 {
            if let ids = try? objectList(device, streamsKey), ids.count == 1 {
                stream = ids[0]
                break
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        guard stream != 0 else { throw CaptureError("У аудиовхода не появился стереопоток. Проверьте устройство вывода.") }
        let format = try Self.inputFormat(stream)
        rate = format.mSampleRate
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let name = "Запись \(date.string(from: Date())) \(UUID().uuidString.prefix(8)).wav"
        let writer = try WaveWriter(url: folder.appendingPathComponent(name), format: format)
        sink = writer
        let streamID = stream
        let changed: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            let current = try? Self.inputFormat(streamID)
            if current?.mSampleRate != format.mSampleRate || current?.mFormatFlags != format.mFormatFlags ||
                current?.mBytesPerFrame != format.mBytesPerFrame || current?.mChannelsPerFrame != format.mChannelsPerFrame {
                self?.formatChanged = true
                writer.paused = true
            }
        }
        var key = address(kAudioStreamPropertyVirtualFormat)
        try check(AudioObjectAddPropertyListenerBlock(stream, &key, io, changed), "Не удалось подключить наблюдение за форматом")
        listener = changed
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, device, io) { _, input, _, _, _ in
            writer.consume(input)
        }, "Не удалось подключить обработчик звука")
        try check(AudioDeviceStart(device, proc), "Не удалось начать захват. Проверьте разрешение на запись звука системы")
        started = true
    }

    func pause(_ value: Bool) { io.sync { sink?.paused = value || formatChanged } }

    func poll() -> (Reading, Bool) {
        io.sync { (sink?.poll() ?? Reading(), formatChanged) }
    }

    private func detach() {
        if started { AudioDeviceStop(device, proc); started = false }
        if let proc { AudioDeviceDestroyIOProcID(device, proc); self.proc = nil }
        if let listener {
            var key = address(kAudioStreamPropertyVirtualFormat)
            AudioObjectRemovePropertyListenerBlock(stream, &key, io, listener)
            self.listener = nil
        }
        io.sync {}
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device); device = 0 }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap); tap = 0 }
    }

    func finish() throws -> (URL, Reading) {
        detach()
        guard let sink else { throw CaptureError("Нет открытой записи.") }
        self.sink = nil
        let status = sink.close()
        let reading = sink.reading
        if status != noErr || reading.status != noErr {
            throw CaptureError("Запись прервана. Проверьте место на диске и размер WAV (до 4 ГиБ). Частичный файл: \(sink.url.path). Код \(status == noErr ? reading.status : status).")
        }
        guard reading.frames > 0 else {
            try? FileManager.default.removeItem(at: sink.url)
            throw CaptureError("Звуковые данные не поступили. Включите воспроизведение и проверьте разрешение macOS.")
        }
        return (sink.url, reading)
    }
}
