import SwiftUI
import AppKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Recorder.shared.terminationReply()
    }
}

@main struct AudioCaptureApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        Window("Audio Capture", id: "recorder") {
            RecorderView(model: .shared)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
    }
}

private struct RecorderView: View {
    @ObservedObject var model: Recorder
    let timer = Timer.publish(every: 0.12, on: .main, in: .common).autoconnect()
    private let mint = Color(red: 0.39, green: 0.89, blue: 0.73)

    private var selectedSource: String {
        model.sources.first { $0.id == model.selection }?.name ?? "Выбрать источник"
    }

    private func sourceButton(_ source: Source) -> some View {
        Button {
            model.selection = source.id
        } label: {
            if model.selection == source.id {
                Label(source.name, systemImage: "checkmark")
            } else {
                Text(source.name)
            }
        }
    }

    private var time: String {
        let total = Int(model.seconds)
        return String(format: "%02d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Circle().fill(model.phase == .recording ? Color.red : model.phase == .paused ? Color.orange : mint)
                        .frame(width: 8, height: 8)
                    Text(model.phase.title).font(.subheadline.weight(.medium))
                    Spacer()
                    Image(systemName: "waveform").foregroundStyle(mint).accessibilityHidden(true)
                }
                Text(time).font(.system(size: 43, weight: .medium, design: .rounded)).monospacedDigit()
                    .accessibilityLabel("Длительность записи \(time)")
                HStack(spacing: 10) {
                    GeometryReader { geometry in
                        let scale = model.peak > 0 ? max(0, min(1, (20 * log10(Double(model.peak)) + 60) / 60)) : 0
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.15))
                            Capsule().fill(mint).frame(width: geometry.size.width * scale)
                        }
                    }.frame(height: 6)
                    Text(model.peak > 0.001 ? String(format: "%.0f дБ", 20 * log10(model.peak)) : "−∞ дБ")
                        .font(.caption.monospacedDigit()).frame(width: 51, alignment: .trailing)
                }.accessibilityElement(children: .combine).accessibilityLabel("Пиковый уровень звука")
            }
            .padding(18).foregroundStyle(.white)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color(red: 0.08, green: 0.14, blue: 0.16)))

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 13) {
                GridRow {
                    Text("Источник").foregroundStyle(.secondary)
                    HStack {
                        Menu {
                            sourceButton(.system)
                            Divider()
                            ForEach(model.sources.filter { !$0.isHelper && $0.id != Source.system.id }) { source in
                                sourceButton(source)
                            }
                            if model.sources.contains(where: \.isHelper) {
                                Divider()
                                Menu("Служебные процессы") {
                                    ForEach(model.sources.filter(\.isHelper)) { source in sourceButton(source) }
                                }
                            }
                        } label: {
                            Text(selectedSource).lineLimit(1).truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.accessibilityLabel("Источник: \(selectedSource)")
                        Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                            .help("Обновить список приложений").accessibilityLabel("Обновить список приложений")
                            .disabled(model.loadingSources)
                    }
                }
                GridRow {
                    Text("Формат").foregroundStyle(.secondary)
                    Picker("Формат", selection: $model.format) {
                        Text("WAV").tag(OutputFormat.wav)
                        if model.encoder != nil { Text("MP3").tag(OutputFormat.mp3) }
                        Text("M4A").tag(OutputFormat.m4a)
                    }.pickerStyle(.segmented).labelsHidden()
                    .help(model.encoder == nil ? "Встроенный MP3-кодировщик недоступен." : "MP3 кодируется встроенным LAME 4.0.")
                }
                GridRow {
                    Text("Папка").foregroundStyle(.secondary)
                    HStack {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        Text(model.folder.path).truncationMode(.middle).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading).help(model.folder.path)
                        Button("Выбрать…") { model.chooseFolder() }
                    }
                }
            }.disabled(model.phase != .idle)

            Toggle("Убирать тишину в начале и конце", isOn: $model.trimEdges)
                .toggleStyle(.checkbox).disabled(model.phase != .idle)
                .help("После остановки запись обрезается по первому и последнему звуку. Паузы внутри сохраняются.")

            Divider()
            HStack {
                if model.phase == .idle || model.phase == .starting {
                    Button { model.start() } label: { Label("Начать запись", systemImage: "record.circle") }
                        .buttonStyle(.borderedProminent).disabled(model.phase != .idle)
                } else {
                    Button { model.togglePause() } label: {
                        Label(model.phase == .paused ? "Продолжить" : "Пауза",
                              systemImage: model.phase == .paused ? "play.fill" : "pause.fill")
                    }.disabled(model.phase == .saving)
                    Button { model.stop() } label: { Label("Стоп", systemImage: "stop.fill") }
                        .disabled(model.phase == .saving)
                }
                if model.phase == .starting || model.phase == .saving {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                if let file = model.lastFile, model.phase == .idle {
                    Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                        .help(file.path)
                }
            }.controlSize(.large)
            if model.quiet || !model.note.isEmpty {
                Text(model.quiet ? "Нет сигнала. Проверьте воспроизведение, источник и разрешение на запись системного аудио." : model.note)
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }.padding(20).frame(width: 456)
        .onAppear { model.load() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .merge(with: NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification))
            .debounce(for: .milliseconds(350), scheduler: RunLoop.main)) { _ in model.refresh() }
        .onReceive(timer) { _ in model.tick() }
    }
}
