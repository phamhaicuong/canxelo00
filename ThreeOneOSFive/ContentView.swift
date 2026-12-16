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
        if cleanID.isEmpty {
            return URL(fileURLWithPath: cleanRel)
        }

        let mode = containerType.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let trimmedRel = cleanRel.hasPrefix("/") ? String(cleanRel.dropFirst()) : cleanRel

        if mode == "DATA" || mode.isEmpty {
            if let rootPath = ContainerStore.resolveAppContainerPath(bundleID: cleanID) {
                return URL(fileURLWithPath: rootPath, isDirectory: true).appendingPathComponent(trimmedRel)
            }
        }

        guard let baseURL = findContainerRootByScan(bundleID: cleanID, mode: mode) else {
            return nil
        }

        if mode == "BUNDLE" {
            return resolveBundleSubpath(baseURL: baseURL, relativePath: trimmedRel)
        }
        return baseURL.appendingPathComponent(trimmedRel)
    }

    private static func findContainerRootByScan(bundleID: String, mode: String) -> URL? {
        let rootDir: String
        switch mode {
        case "BUNDLE": rootDir = "/var/containers/Bundle/Application"
        case "GROUP":  rootDir = "/var/mobile/Containers/Shared/AppGroup"
        default:       rootDir = ContainerStore.appDataRoot
        }

        let dirs = ContainerStore.enumerateDirectoriesWithTraversalGrant(path: rootDir)
        for dir in dirs {
            if let meta = ContainerStore.readContainerMetadata(containerPath: dir),
               meta.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame {
                return URL(fileURLWithPath: dir, isDirectory: true)
            }
        }
        return nil
    }

    private static func resolveBundleSubpath(baseURL: URL, relativePath: String) -> URL {
        let firstPart = relativePath.components(separatedBy: "/").first ?? ""
        if firstPart.lowercased().hasSuffix(".app") {
            return baseURL.appendingPathComponent(relativePath)
        }
        let handle = ContainerStore.grantContainerAccess(baseURL.path)
        defer { if handle >= 0 { bad_query_release(handle) } }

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
    @Published var statusLog: String = "Sẵn sàng."
    @Published var busySlotID: Int? = nil

    private let enabledKey = "canxelo_enabled_states_v4"
    private let bundleConfigKey = "canxelo_bundle_sig_v4"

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
        let currentSig = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1") + "_" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleBuild") as? String ?? "1")
        var savedStates = loadEnabledStates()
        if UserDefaults.standard.string(forKey: bundleConfigKey) != currentSig {
            savedStates = [:]
            UserDefaults.standard.set(currentSig, forKey: bundleConfigKey)
        }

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
        statusLog = newValue ? "Đang bật \(slot.name)..." : "Đang tắt \(slot.name)..."

        DispatchQueue.global(qos: .userInitiated).async {
            guard let targetURL = ContainerPathResolver.resolveTargetURL(
                bundleID: slot.bundleID,
                containerType: slot.containerType,
                relativePath: slot.relativePath
            ) else {
                DispatchQueue.main.async {
                    self.slots[index].isEnabled = !newValue
                    self.busySlotID = nil
                    self.statusLog = "Không tìm thấy ứng dụng đích (\(slot.bundleID))."
                }
                return
            }

            let parentDir = targetURL.deletingLastPathComponent().path
            let dirHandle = ContainerStore.grantContainerAccess(parentDir)
            let fileHandle = ContainerStore.grantContainerAccess(targetURL.path)
            defer {
                if fileHandle >= 0 { bad_query_release(fileHandle) }
                if dirHandle >= 0 { bad_query_release(dirHandle) }
            }

            if newValue {
                guard !slot.bundledFilePath.isEmpty,
                      FileManager.default.fileExists(atPath: slot.bundledFilePath) else {
                    DispatchQueue.main.async {
                        self.slots[index].isEnabled = false
                        self.busySlotID = nil
                        self.statusLog = "\(slot.name) chưa được gắn tệp dữ liệu."
                    }
                    return
                }

                let sourceURL = URL(fileURLWithPath: slot.bundledFilePath)
                do {
                    try? FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if FileManager.default.fileExists(atPath: targetURL.path) {
                        if !FileManager.default.fileExists(atPath: backupFile.path) {
                            try FileManager.default.copyItem(at: targetURL, to: backupFile)
                        }
                        _ = try FileReplacementService.replace(target: targetURL, with: sourceURL)
                    } else {
                        try FileManager.default.copyItem(at: sourceURL, to: targetURL)
                    }
                    DispatchQueue.main.async {
                        self.slots[index].isEnabled = true
                        self.busySlotID = nil
                        self.statusLog = "Đã bật \(slot.name) — Vuốt tắt app đích rồi mở lại."
                    }
                } catch {
                    let detail = (error as NSError).localizedDescription
                    DispatchQueue.main.async {
                        self.slots[index].isEnabled = false
                        self.busySlotID = nil
                        self.statusLog = "Lỗi \(slot.name): \(detail)"
                    }
                }
            } else {
                guard FileManager.default.fileExists(atPath: backupFile.path) else {
                    try? FileManager.default.removeItem(at: targetURL)
                    DispatchQueue.main.async {
                        self.slots[index].isEnabled = false
                        self.busySlotID = nil
                        self.statusLog = "Đã tắt \(slot.name)."
                    }
                    return
                }

                do {
                    if FileManager.default.fileExists(atPath: targetURL.path) {
                        _ = try FileReplacementService.replace(target: targetURL, with: backupFile)
                    } else {
                        try FileManager.default.copyItem(at: backupFile, to: targetURL)
                    }
                    try? FileManager.default.removeItem(at: backupFile)
                    DispatchQueue.main.async {
                        self.slots[index].isEnabled = false
                        self.busySlotID = nil
                        self.statusLog = "Đã tắt \(slot.name) — Đã khôi phục mặc định."
                    }
                } catch {
                    let detail = (error as NSError).localizedDescription
                    DispatchQueue.main.async {
                        self.slots[index].isEnabled = true
                        self.busySlotID = nil
                        self.statusLog = "Lỗi khôi phục: \(detail)"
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
            return "Không tương thích (\(unsupported))"
        }
        if appState.kernelExploitRunning {
            return "Đang khởi tạo hệ thống..."
        }
        if appState.exploitStatus.isSuccess {
            return "Hệ thống sẵn sàng"
        }
        if appState.exploitStatus.isFailed {
            return "Khởi tạo lỗi — Vui lòng mở lại app"
        }
        return "Chờ kích hoạt"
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
                            Text("v1.0 • Control Panel")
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
                                    Text(appState.kernelExploitRunning ? "Đang khởi tạo..." : "Kích hoạt hệ thống")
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
                                    Text(slot.isEnabled ? "Đang bật" : "Đang tắt")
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
                                .disabled(appState.exploitStatus.isSuccess == false || vm.busySlotID != nil)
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