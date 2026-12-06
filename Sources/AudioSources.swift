import AppKit
import CoreAudio

struct CaptureError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func check(_ status: OSStatus, _ action: String) throws {
    guard status == noErr else { throw CaptureError("\(action) (Core Audio \(status)).") }
}

func address(_ selector: AudioObjectPropertySelector,
             scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

func objectList(_ object: AudioObjectID, _ property: AudioObjectPropertyAddress) throws -> [AudioObjectID] {
    var property = property
    var bytes: UInt32 = 0
    try check(AudioObjectGetPropertyDataSize(object, &property, 0, nil, &bytes), "Список источников недоступен")
    guard bytes > 0 else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(bytes) / MemoryLayout<AudioObjectID>.stride)
    let status = ids.withUnsafeMutableBytes {
        AudioObjectGetPropertyData(object, &property, 0, nil, &bytes, $0.baseAddress!)
    }
    try check(status, "Не удалось прочитать список источников")
    return Array(ids.prefix(Int(bytes) / MemoryLayout<AudioObjectID>.stride))
}

struct Source: Identifiable {
    let id: String
    let name: String
    var objects: [AudioObjectID]
    var isHelper = false
    static let system = Source(id: "system", name: "Весь системный звук", objects: [])
    static let safariMedia = Source(id: "safari-media", name: "Safari Graphics and Media", objects: [])
}

enum Sources {
    static let chrome = "com.google.Chrome"

    private static func key(for app: NSRunningApplication) -> String {
        app.bundleIdentifier == chrome ? chrome : "app:\(app.processIdentifier)"
    }

    static func isChromeHelper(_ bundle: String?) -> Bool {
        guard let bundle else { return false }
        return bundle == chrome + ".helper" || bundle.hasPrefix(chrome + ".helper.")
    }

    static func list() throws -> [Source] {
        let apps = NSWorkspace.shared.runningApplications
        let regular = apps.filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() }
        var choices = [Source.safariMedia.id: Source.safariMedia]
        for app in regular {
            let key = Self.key(for: app)
            choices[key] = Source(id: key, name: app.localizedName ?? app.bundleIdentifier ?? key, objects: [])
        }
        if choices[chrome] == nil, NSWorkspace.shared.urlForApplication(withBundleIdentifier: chrome) != nil {
            choices[chrome] = Source(id: chrome, name: "Google Chrome · закрыт", objects: [])
        }
        let ids = try objectList(AudioObjectID(kAudioObjectSystemObject), address(kAudioHardwarePropertyProcessObjectList))
        for id in ids {
            var pid: pid_t = 0
            var property = address(kAudioProcessPropertyPID)
            var size = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &pid) == noErr,
                  pid > 0, pid != getpid() else { continue }
            let process = NSRunningApplication(processIdentifier: pid)
            var bundleRef: Unmanaged<CFString>?
            property = address(kAudioProcessPropertyBundleID)
            size = UInt32(MemoryLayout.size(ofValue: bundleRef))
            let status = AudioObjectGetPropertyData(id, &property, 0, nil, &size, &bundleRef)
            let bundle = status == noErr ? bundleRef?.takeRetainedValue() as String? : nil
            // WebKit media helpers also serve other apps. Match Safari's own
            // published name, then resolve the current audio object IDs at start.
            if process?.localizedName == Source.safariMedia.name || bundle == Source.safariMedia.name {
                choices[Source.safariMedia.id]?.objects.append(id)
                continue
            }
            // Some audio clients live inside a helper .app nested in the main app.
            let executable = process?.executableURL?.standardizedFileURL.path ?? ""
            let owner = regular.first { $0.processIdentifier == pid }
                ?? regular.first { app in
                    guard let path = app.bundleURL?.standardizedFileURL.path else { return false }
                    return executable.hasPrefix(path + "/")
                }
                ?? regular.first { bundle != nil && bundle == $0.bundleIdentifier }
                ?? (isChromeHelper(bundle) || isChromeHelper(process?.bundleIdentifier)
                    ? regular.first { $0.bundleIdentifier == chrome } : nil)
            let key = owner.map { Self.key(for: $0) } ?? "app:\(pid)"
            let name = [owner?.localizedName, process?.localizedName, bundle]
                .compactMap { $0 }.first { !$0.isEmpty } ?? "Аудиопроцесс"
            if choices[key] == nil {
                choices[key] = Source(id: key, name: "\(name) · \(pid)", objects: [], isHelper: true)
            }
            choices[key]?.objects.append(id)
        }
        return [.system] + choices.values.sorted {
            if $0.isHelper != $1.isHelper { return !$0.isHelper }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    static func description(for key: String) throws -> CATapDescription {
        if key == Source.system.id { return CATapDescription(stereoGlobalTapButExcludeProcesses: []) }
        if key == chrome, NSRunningApplication.runningApplications(withBundleIdentifier: chrome).isEmpty {
            throw CaptureError("Откройте Google Chrome и включите звук во вкладке, затем нажмите «Начать запись».")
        }
        let source = try list().first(where: { $0.id == key })
        if key == Source.safariMedia.id, source?.objects.isEmpty != false {
            throw CaptureError("Откройте Safari, включите воспроизведение во вкладке и снова нажмите «Начать запись».")
        }
        guard let source, !source.objects.isEmpty else {
            throw CaptureError("У приложения пока нет аудиопотока. Включите в нём воспроизведение и начните запись снова. У браузера звук может идти через отдельный аудиопроцесс.")
        }
        return CATapDescription(stereoMixdownOfProcesses: source.objects)
    }
}
