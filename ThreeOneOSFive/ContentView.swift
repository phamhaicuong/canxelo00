import SwiftUI

private enum CanxeloTheme {
    static let bgBlack      = Color(red: 0.02, green: 0.03, blue: 0.06)
    static let cardNavy     = Color(red: 0.05, green: 0.09, blue: 0.17)
    static let cardElevated = Color(red: 0.07, green: 0.13, blue: 0.24)
    static let deepBlue     = Color(red: 0.09, green: 0.25, blue: 0.58)
    static let accentBlue   = Color(red: 0.15, green: 0.39, blue: 0.92)
    static let borderBlue   = Color(red: 0.14, green: 0.27, blue: 0.52).opacity(0.45)
    static let textPrimary  = Color.white
    static let textMuted    = Color(red: 0.58, green: 0.68, blue: 0.84)
}

private enum ContainerPathResolver {
    static func resolveTargetURL(bundleID: String, containerType: String, relativePath: String) -> URL? {
        let cleanRel = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanRel.isEmpty else { return nil }

        let cleanID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        // KhÃ´ng Ä‘iá»n BUNDLE_ID -> dÃ¹ng tháº³ng Ä‘Æ°á»ng dáº«n tuyá»‡t Ä‘á»‘i
        if cleanID.isEmpty {
            return URL(fileURLWithPath: cleanRel)
        }

        let mode = containerType.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let trimmedRel = cleanRel.hasPrefix("/") ? String(cleanRel.dropFirst()) : cleanRel

        guard let baseURL = findContainerRoot(bundleID: cleanID, mode: mode) else {
            return nil
        }

        if mode == "BUNDLE" {
            return resolveBundleSubpath(baseURL: baseURL, relativePath: trimmedRel)
        }
        return baseURL.appendingPathComponent(trimmedRel)
    }

    private static func findContainerRoot(bundleID: String, mode: String) -> URL? {
        let rootDir: String
        switch mode {
        case "BUNDLE": rootDir = "/var/containers/Bundle/Application"
        case "GROUP":  rootDir = "/var/mobile/Containers/Shared/AppGroup"
        default:       rootDir = "/var/mobile/Containers/Data/Application"
        }

        // Lá»›p 1: QuÃ©t trá»±c tiáº¿p metadata plist trong Container (chuáº©n khi Ä‘Ã£ má»Ÿ R/W)
        if let scanned = scanContainerDirectory(rootPath: rootDir, matchingID: bundleID) {
            return scanned
        }

        // Lá»›p 2: Dá»± phÃ²ng qua LSApplicationProxy (chá»‰ Ã¡p dá»¥ng DATA / BUNDLE)
        if mode != "GROUP", let proxyURL = resolveViaLSProxy(bundleID: bundleID, mode: mode) {
            return proxyURL
        }

        return nil
    }

    private static func scanContainerDirectory(rootPath: String, matchingID: String) -> URL? {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: rootPath) else { return nil }

        for entry in entries {
            let containerPath = (rootPath as NSString).appendingPathComponent(entry)
            let metaPath = (containerPath as NSString).appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
            if let dict = NSDictionary(contentsOfFile: metaPath),
               let id = dict["MCMMetadataIdentifier"] as? String,
               id.caseInsensitiveCompare(matchingID) == .orderedSame {
                return URL(fileURLWithPath: containerPath, isDirectory: true)
            }
        }
        return nil
    }

    private static func resolveViaLSProxy(bundleID: String, mode: String) -> URL? {
        guard let proxyClass = NSClassFromString("LSApplicationProxy") as? NSObject.Type else { return nil }
        let proxySel = NSSelectorFromString("applicationProxyForIdentifier:")
        guard proxyClass.responds(to: proxySel),
              let proxy = proxyClass.perform(proxySel, with: bundleID)?.takeUnretainedValue() as? NSObject else {
            return nil
        }
        let urlSel = NSSelectorFromString(mode == "BUNDLE" ? "bundleURL" : "dataContainerURL")
        guard proxy.responds(to: urlSel),
              let url = proxy.perform(urlSel)?.takeUnretainedValue() as? URL else {
            return nil
        }
        return url
    }

    private static func resolveBundleSubpath(baseURL: URL, relativePath: String) -> URL {
        // Náº¿u baseURL Ä‘Ã£ lÃ  ".../AppName.app" (tá»« LSApplicationProxy)
        if baseURL.pathExtension.lowercased() == "app" {
            let appName = baseURL.lastPathComponent
            if relativePath.hasPrefix(appName + "/") {
                let stripped = String(relativePath.dropFirst(appName.count + 1))
                return baseURL.appendingPathComponent(stripped)
            }
            return baseURL.appendingPathComponent(relativePath)
        }

        // Náº¿u baseURL lÃ  thÆ° má»¥c UUID chá»©a thÆ° má»¥c ".app"
        let firstPart = relativePath.components(separatedBy: "/").first ?? ""
        if firstPart.lowercased().hasSuffix(".app") {
            return baseURL.appendingPathComponent(relativePath)
        }

        // Tá»± chui vÃ o thÆ° má»¥c .app bÃªn trong náº¿u ngÆ°á»i cáº¥u hÃ¬nh bá» qua tÃªn .app
        if let items = try? FileManager.default.contentsOfDirectory(at: baseURL, includingPropertiesForKeys: nil),
           let appBundle = items.first(where: { $0.pathExtension.lowercased() == "app" }) {
            return appBundle.appendingPathComponent(relativePath)
        }

        return baseURL.appendingPathComponent(relativePath)
    }
}

struct ModSlot: Identifiable {
    let id: Int
    var name: String
    var bundleID: String
    var containerType: String
    var relativePath: String
    var bundledFilePath: String
    var isEnabled: Bool
}

final class ModMenuViewModel: ObservableObject {
    @Published var slots: [ModSlot] = [] {
        didSet { saveEnabledStates() }
    }
    @Published var statusLog: String = "Sáºµn sÃ ng."
    @Published var busySlotID: Int? = nil

    private let enabledKey = "canxelo_enabled_states_v3"

    init() {
        loadSlots()
    }

    private func loadEnabledStates() -> [Int: Bool] {
        guard let data = UserDefaults.standard.data(forKey: enabledKey),
              let dict = try? JSONDecoder().decode([Int: Bool].self, from: data) else {
            return [:]
        }
        return dict
    }

    private func saveEnabledStates() {
        let states = Dictionary(uniqueKeysWithValues: slots.map { ($0.id, $0.isEnabled) })
        if let data = try? JSONEncoder().encode(states) {
            UserDefaults.standard.set(data, forKey: enabledKey)
        }
    }

    private func loadSlots() {
        let baseDir = Bundle.main.bundleURL.appendingPathComponent("MOD_CUA_TOI", isDirectory: true)
        let savedStates = loadEnabledStates()
        var loaded: [ModSlot] = []

        for i in 1...4 {
            let slotDir = baseDir.appendingPathComponent("Slot_\(i)", isDirectory: true)
            var name = "Demo \(i)"
            var bundleID = ""
            var containerType = "DATA"
            var relativePath = ""
            var bundledPath = ""

            let configURL = slotDir.appendingPathComponent("cau_hinh.txt")
            if let content = try? String(contentsOf: configURL, encoding: .utf8) {
                for rawLine in content.components(separatedBy: .newlines) {
                    let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                    if line.isEmpty || line.hasPrefix("#") { continue }
                    if let eqIdx = line.firstIndex(of: "=") {
                        let key = line[..<eqIdx].trimmingCharacters(in: .whitespaces).uppercased()
                        let val = line[line.index(after: eqIdx)...].trimmingCharacters(in: .whitespaces)
                        switch key {
                        case "TEN":       if !val.isEmpty { name = val }
                        case "BUNDLE_ID": bundleID = val
                        case "LOAI":      if !val.isEmpty { containerType = val.uppercased() }
                        case "DUONG_DAN": relativePath = val
                        default: break
                        }
                    }
                }
            }

            if let items = try? FileManager.default.contentsOfDirectory(
                at: slotDir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                if let modFile = items.first(where: { url in
                    let fname = url.lastPathComponent.lowercased()
                    let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    return !isDir && fname != "cau_hinh.txt" && !fname.hasPrefix("huong_dan")
                }) {
                    bundledPath = modFile.path
                }
            }

            loaded.append(ModSlot(
                id: i,
                name: name,
                bundleID: bundleID,
                containerType: containerType,
                relativePath: relativePath,
                bundledFilePath: bundledPath,
                isEnabled: savedStates[i] ?? false
            ))
        }
        self.slots = loaded
    }

    private var backupsDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("CanxeloBackups", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func backupURL(for slotID: Int) -> URL {
        backupsDir.appendingPathComponent("slot_\(slotID).bak")
    }

    func toggleSlot(at index: Int, newValue: Bool) {
        guard busySlotID == nil else { return }
        let slot = slots[index]
        let backupFile = backupURL(for: slot.id)
        busySlotID = slot.id

        statusLog = newValue ? "Äang báº­t \(slot.name)..." : "Äang táº¯t \(slot.name)..."

        DispatchQueue.global(qos: .userInitiated).async {
            guard let targetURL = ContainerPathResolver.resolveTargetURL(
                bundleID: slot.bundleID,
                containerType: slot.containerType,
                relativePath: slot.relativePath
            ) else {
                DispatchQueue.main.async {
                    self.slots[index].isEnabled = !newValue
                    self.busySlotID = nil
                    self.statusLog = "KhÃ´ng tÃ¬m tháº¥y á»©ng dá»¥ng Ä‘Ã­ch cho \(slot.name)."
                }
                return
            }

            if newValue {
                guard !slot.bundledFilePath.isEmpty,
                      FileManager.default.fileExists(atPath: slot.bundledFilePath) else {
                    DispatchQueue.main.async {
                        self.slots[index].isEnabled = false
                        self.busySlotID = nil
                        self.statusLog = "\(slot.name) chÆ°a Ä‘Æ°á»£c gáº¯n tá»‡p dá»¯ liá»‡u."
                    }
                    return
                }

                let sourceURL = URL(fileURLWithPath: slot.bundledFilePath)
                do {
                    if FileManager.default.fileExists(atPath: targetURL.path), !FileManager.default.fileExists(atPath: backupFile.path) {
                        try FileManager.default.copyItem(at: targetURL, to: backupFile)
                    }
                    _ = try FileReplacementService.replace(target: targetURL, with: sourceURL)
                    DispatchQueue.main.async {
                        self.slots[index].isEnabled = true
                        self.busySlotID = nil
                        self.statusLog = "ÄÃ£ báº­t \(slot.name) â€” Vuá»‘t táº¯t app Ä‘Ã­ch rá»“i má»Ÿ láº¡i."
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.slots[index].isEnabled = false
                        self.busySlotID = nil
                        self.statusLog = "KhÃ´ng thá»ƒ Ã¡p dá»¥ng \(slot.name)."
                    }
                }
            } else {
                guard FileManager.default.fileExists(atPath: backupFile.path) else {
                    DispatchQueue.main.async {
                        self.slots[index].isEnabled = false
                        self.busySlotID = nil
                        self.statusLog = "ÄÃ£ táº¯t \(slot.name)."
                    }
                    return
                }

                do {
                    _ = try FileReplacementService.replace(target: targetURL, with: backupFile)
                    try? FileManager.default.removeItem(at: backupFile)
                    DispatchQueue.main.async {
                        self.slots[index].isEnabled = false
                        self.busySlotID = nil
                        self.statusLog = "ÄÃ£ táº¯t \(slot.name) â€” ÄÃ£ khÃ´i phá»¥c máº·c Ä‘á»‹nh."
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.slots[index].isEnabled = true
                        self.busySlotID = nil
                        self.statusLog = "KhÃ´ng thá»ƒ khÃ´i phá»¥c \(slot.name)."
                    }
                }
            }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var vm = ModMenuViewModel()

    private var coreStatusText: String {
        if let unsupported = appState.unsupportedMessage {
            return "KhÃ´ng tÆ°Æ¡ng thÃ­ch (\(unsupported))"
        }
        if appState.kernelExploitRunning {
            return "Äang khá»Ÿi táº¡o há»‡ thá»‘ng..."
        }
        if appState.exploitStatus.isSuccess {
            return "Há»‡ thá»‘ng sáºµn sÃ ng"
        }
        if appState.exploitStatus.isFailed {
            return "Khá»Ÿi táº¡o lá»—i â€” Vui lÃ²ng má»Ÿ láº¡i app"
        }
        return "Chá» kÃ­ch hoáº¡t"
    }

    private var coreStatusColor: Color {
        if appState.exploitStatus.isSuccess { return CanxeloTheme.accentBlue }
        if appState.kernelExploitRunning { return .orange }
        if appState.exploitStatus.isFailed || appState.unsupportedMessage != nil { return .red }
        return .gray
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [CanxeloTheme.bgBlack, Color(red: 0.03, green: 0.07, blue: 0.16), CanxeloTheme.bgBlack],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("CANXELO")
                                .font(.system(size: 28, weight: .black, design: .rounded))
                                .tracking(2)
                                .foregroundColor(CanxeloTheme.textPrimary)
                            Text("v1.0 â€¢ Control Panel")
                                .font(.caption)
                                .foregroundColor(CanxeloTheme.textMuted)
                        }
                        Spacer()
                        HStack(spacing: 6) {
                            Circle()
                                .fill(coreStatusColor)
                                .frame(width: 8, height: 8)
                            Text(appState.exploitStatus.isSuccess ? "ONLINE" : "STANDBY")
                                .font(.caption2)
                                .fontWeight(.bold)
                                .foregroundColor(CanxeloTheme.textPrimary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(CanxeloTheme.cardElevated)
                        .overlay(Capsule().stroke(CanxeloTheme.borderBlue, lineWidth: 1))
                        .clipShape(Capsule())
                    }
                    .padding(.top, 8)

                    VStack(alignment: .leading, spacing: 10) {
                        Text(coreStatusText)
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundColor(CanxeloTheme.textPrimary)

                        Text(vm.statusLog)
                            .font(.caption)
                            .foregroundColor(CanxeloTheme.textMuted)
                            .fixedSize(horizontal: false, vertical: true)

                        if !appState.exploitStatus.isSuccess && appState.isSupported {
                            Button(action: { appState.runKernelExploitIfNeeded() }) {
                                HStack {
                                    if appState.kernelExploitRunning {
                                        ProgressView().tint(.white).padding(.trailing, 4)
                                    }
                                    Text(appState.kernelExploitRunning ? "Äang khá»Ÿi táº¡o..." : "KÃ­ch hoáº¡t há»‡ thá»‘ng")
                                        .font(.subheadline)
                                        .fontWeight(.bold)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(
                                    LinearGradient(
                                        colors: [CanxeloTheme.deepBlue, CanxeloTheme.accentBlue],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .foregroundColor(.white)
                                .cornerRadius(12)
                            }
                            .disabled(appState.kernelExploitRunning || appState.exploitStatus.isFailed)
                            .opacity((appState.kernelExploitRunning || appState.exploitStatus.isFailed) ? 0.6 : 1)
                        }
                    }
                    .padding(16)
                    .background(CanxeloTheme.cardNavy)
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(CanxeloTheme.borderBlue, lineWidth: 1))
                    .cornerRadius(16)

                    Text("MODULES")
                        .font(.caption)
                        .fontWeight(.bold)
                        .tracking(1.5)
                        .foregroundColor(CanxeloTheme.textMuted)
                        .padding(.leading, 4)

                    VStack(spacing: 12) {
                        ForEach(vm.slots.indices, id: \.self) { index in
                            let slot = vm.slots[index]
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(slot.name)
                                            .font(.headline)
                                            .foregroundColor(CanxeloTheme.textPrimary)
                                        if vm.busySlotID == slot.id {
                                            ProgressView().scaleEffect(0.75).tint(CanxeloTheme.accentBlue)
                                        }
                                    }
                                    Text(slot.isEnabled ? "Äang báº­t" : "Äang táº¯t")
                                        .font(.caption)
                                        .foregroundColor(slot.isEnabled ? CanxeloTheme.accentBlue : CanxeloTheme.textMuted)
                                }

                                Spacer()

                                Toggle("", isOn: Binding(
                                    get: { vm.slots[index].isEnabled },
                                    set: { newVal in
                                        vm.slots[index].isEnabled = newVal
                                        vm.toggleSlot(at: index, newValue: newVal)
                                    }
                                ))
                                .labelsHidden()
                                .tint(CanxeloTheme.accentBlue)
                                .disabled(!appState.exploitStatus.isSuccess || vm.busySlotID != nil)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 16)
                            .background(CanxeloTheme.cardNavy)
                            .overlay(
                                RoundedRectangle(cornerRadius: 14)
                                    .stroke(slot.isEnabled ? CanxeloTheme.accentBlue : CanxeloTheme.borderBlue, lineWidth: slot.isEnabled ? 1.5 : 1)
                            )
                            .cornerRadius(14)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 30)
            }
        }
        .preferredColorScheme(.dark)
    }
}