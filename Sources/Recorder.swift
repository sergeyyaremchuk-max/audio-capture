import AppKit
import SwiftUI

enum Phase {
    case idle, starting, recording, paused, saving
    var title: String {
        switch self {
        case .idle: return "Готово к записи"
        case .starting: return "Подключение…"
        case .recording: return "Идёт запись"
        case .paused: return "На паузе"
        case .saving: return "Сохранение…"
        }
    }
}

@MainActor final class Recorder: ObservableObject {
    static let shared = Recorder()
    @Published var phase = Phase.idle
    @Published var sources = [Source.system]
    @Published var selection = Source.system.id
    @Published var format = OutputFormat.wav
    @Published var trimEdges: Bool {
        didSet { UserDefaults.standard.set(trimEdges, forKey: "trimEdges") }
    }
    @Published var folder: URL
    @Published var encoder: Encoder?
    @Published var seconds = 0.0
    @Published var peak: Float = 0
    @Published var note = ""
    @Published var lastFile: URL?
    @Published var quiet = false
    @Published var loadingSources = false
    private var session: TapSession?
    private var lastSound = Date()
    private var initialized = false
    private var quitWhenFinished = false

    init() {
        trimEdges = UserDefaults.standard.object(forKey: "trimEdges") as? Bool ?? true
        folder = UserDefaults.standard.url(forKey: "saveFolder")
            ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0]
    }

    func load() {
        guard !initialized else { return }
        initialized = true
        refresh()
        Task {
            encoder = await Task.detached { Encoder.discover() }.value
        }
    }

    func refresh() {
        guard !loadingSources else { return }
        loadingSources = true
        Task {
            defer { loadingSources = false }
            do {
                let result = try await Task.detached { try Sources.list() }.value
                sources = result
                if !result.contains(where: { $0.id == selection }) {
                    // A vanished app must never silently become system-wide capture.
                    sources.append(Source(id: selection, name: "Приложение закрыто", objects: []))
                }
            } catch { note = error.localizedDescription }
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.prompt = "Выбрать"
        panel.message = "Папка для записей"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        if panel.runModal() == .OK, let url = panel.url {
            folder = url
            UserDefaults.standard.set(url, forKey: "saveFolder")
        }
    }

    func start() {
        guard phase == .idle else { return }
        phase = .starting
        note = ""
        seconds = 0
        peak = 0
        lastFile = nil
        quiet = false
        let key = selection, destination = folder
        Task {
            do {
                session = try await Task.detached { try TapSession.begin(source: key, folder: destination) }.value
                lastSound = Date()
                phase = .recording
                if quitWhenFinished { stop() }
            } catch { settle(error.localizedDescription) }
        }
    }

    func togglePause() {
        guard phase == .recording || phase == .paused else { return }
        let pause = phase == .recording
        session?.pause(pause)
        peak = 0
        quiet = false
        lastSound = Date()
        phase = pause ? .paused : .recording
    }

    func tick() {
        guard phase == .recording || phase == .paused, let session else { return }
        let (reading, changed) = session.poll()
        if reading.status != noErr || changed {
            stop(reason: changed ? "Формат аудиовыхода изменился. Для продолжения начните новую запись." : "")
            return
        }
        seconds = Double(reading.frames) / session.rate
        peak = phase == .paused ? 0 : reading.peak
        if peak > 0.00001 { lastSound = Date() }
        quiet = phase == .recording && Date().timeIntervalSince(lastSound) > 5
    }

    func stop(reason: String = "") {
        guard phase == .recording || phase == .paused, let active = session else { return }
        phase = .saving
        session = nil
        peak = 0
        quiet = false
        let output = format, localEncoder = encoder, trim = trimEdges
        Task {
            do {
                let (wav, reading) = try await Task.detached { try active.finish() }.value
                seconds = Double(reading.frames) / active.rate
                lastFile = wav
                if trim {
                    guard let frames = try await Task.detached(operation: { try WaveTrimmer.trim(wav) }).value else {
                        settle([reason, "Звук выше порога обрезки не обнаружен. Исходная запись сохранена в WAV."].filter { !$0.isEmpty }.joined(separator: "\n"))
                        return
                    }
                    seconds = Double(frames) / active.rate
                }
                lastFile = try await Task.detached { try Encoder.export(wav, to: output, encoder: localEncoder) }.value
                let silence = reading.hadSignal ? "" : "В записи только тишина. Проверьте источник и разрешение macOS."
                settle([reason, silence].filter { !$0.isEmpty }.joined(separator: "\n"))
            } catch { settle(error.localizedDescription) }
        }
    }

    private func settle(_ message: String) {
        phase = .idle
        note = message
        if quitWhenFinished { NSApp.reply(toApplicationShouldTerminate: true) }
    }

    func terminationReply() -> NSApplication.TerminateReply {
        guard phase != .idle else { return .terminateNow }
        quitWhenFinished = true
        if phase == .recording || phase == .paused { stop() }
        return .terminateLater
    }
}
