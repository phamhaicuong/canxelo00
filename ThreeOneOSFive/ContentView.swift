import SwiftUI
import UIKit
import UserNotifications
import CryptoKit

// BEGIN_CORE_VAULT_KEY
private enum CoreVaultKey {
    static let a: [UInt8] = [UInt8](repeating: 0, count: 32)
    static let b: [UInt8] = [UInt8](repeating: 0, count: 32)
}
// END_CORE_VAULT_KEY

private enum CoreVaultLoader {
    private static let magic = Data("CXLO".utf8)

    static func load(from url: URL, savedStates: [Int: Bool]) -> [ModSlot]? {
        guard let encrypted = try? Data(contentsOf: url),
              CoreVaultKey.a.count == 32,
              CoreVaultKey.b.count == 32 else {
            return nil
        }

        let rawKey = Data(zip(CoreVaultKey.a, CoreVaultKey.b).map(^))
        let key = SymmetricKey(data: rawKey)
        guard let box = try? AES.GCM.SealedBox(combined: encrypted),
              let plaintext = try? AES.GCM.open(box, using: key, authenticating: magic) else {
            return nil
        }

        var offset = 0
        guard plaintext.count >= 8,
              plaintext[0..<4] == magic else {
            return nil
        }
        offset += 4

        guard let count = readUInt32(plaintext, offset: &offset) else { return nil }
        var result: [ModSlot] = []
        for _ in 0..<count {
            guard let slotID = readUInt32(plaintext, offset: &offset),
                  let name = readString(plaintext, offset: &offset),
                  let bundleID = readString(plaintext, offset: &offset),
                  let containerType = readString(plaintext, offset: &offset),
                  let relativePath = readString(plaintext, offset: &offset),
                  let autoRestore = readDouble(plaintext, offset: &offset),
                  let modData = readData(plaintext, offset: &offset) else {
                return nil
            }
            let id = Int(slotID)
            result.append(ModSlot(
                id: id,
                name: name,
                bundleID: bundleID,
                containerType: containerType,
                relativePath: relativePath,
                bundledFilePath: "",
                bundledData: modData.isEmpty ? nil : modData,
                autoRestoreSeconds: autoRestore,
                isEnabled: savedStates[id] ?? false
            ))
        }
        return result
    }

    private static func readUInt32(_ data: Data, offset: inout Int) -> UInt32? {
        guard offset + 4 <= data.count else { return nil }
        var val: UInt32 = 0
        _ = withUnsafeMutableBytes(of: &val) { data.copyBytes(to: $0, from: offset..<(offset + 4)) }
        offset += 4
        return UInt32(littleEndian: val)
    }

    private static func readDouble(_ data: Data, offset: inout Int) -> Double? {
        guard offset + 8 <= data.count else { return nil }
        var bits: UInt64 = 0
        _ = withUnsafeMutableBytes(of: &bits) { data.copyBytes(to: $0, from: offset..<(offset + 8)) }
        offset += 8
        return Double(bitPattern: UInt64(littleEndian: bits))
    }

    private static func readData(_ data: Data, offset: inout Int) -> Data? {
        guard let len = readUInt32(data, offset: &offset) else { return nil }
        let count = Int(len)
        guard count >= 0, offset + count <= data.count else { return nil }
        let slice = data.subdata(in: offset..<(offset + count))
        offset += count
        return slice
    }

    private static func readString(_ data: Data, offset: inout Int) -> String? {
        guard let slice = readData(data, offset: &offset) else { return nil }
        return String(data: slice, encoding: .utf8)
    }
}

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
    var bundledData: Data? = nil
    var autoRestoreSeconds: Double = 0
    var isEnabled: Bool
}

final class ModMenuViewModel: ObservableObject {
    @Published var slots: [ModSlot] = [] {
        didSet { saveEnabledStates() }
    }
    @Published var statusLog: String = "Sẵn sàng."
    @Published var busySlotID: Int? = nil

    private let enabledKey = "canxelo_enabled_states_v4"
    private let autoRestoredKey = "canxelo_auto_restored_v4"
    private let bundleConfigKey = "canxelo_bundle_sig_v4"
    private var autoRestoredSlotIDs: Set<Int> = [] {
        didSet { saveAutoRestoredStates() }
    }
    private var pendingRestoreTasks: [Int: DispatchWorkItem] = [:]
    private var backgroundTasks: [Int: UIBackgroundTaskIdentifier] = [:]

    init() {
        loadSlots()
        recoverLeftoverBackupsIfNeeded()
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

    private func loadAutoRestoredStates() -> Set<Int> {
        guard let data = UserDefaults.standard.data(forKey: autoRestoredKey),
              let ids = try? JSONDecoder().decode(Set<Int>.self, from: data) else {
            return []
        }
        return ids
    }

    private func saveAutoRestoredStates() {
        if let data = try? JSONEncoder().encode(autoRestoredSlotIDs) {
            UserDefaults.standard.set(data, forKey: autoRestoredKey)
        }
    }

    private func loadSlots() {
        let baseDir = Bundle.main.bundleURL.appendingPathComponent("MOD_CUA_TOI", isDirectory: true)
        let currentSig = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1") + "_" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleBuild") as? String ?? "1")
        var savedStates = loadEnabledStates()
        var savedAutoRestored = loadAutoRestoredStates()
        if UserDefaults.standard.string(forKey: bundleConfigKey) != currentSig {
            savedStates = [:]
            savedAutoRestored = []
            UserDefaults.standard.set(currentSig, forKey: bundleConfigKey)
        }
        self.autoRestoredSlotIDs = savedAutoRestored

        let vaultURL = Bundle.main.bundleURL.appendingPathComponent("core.dat")
        if FileManager.default.fileExists(atPath: vaultURL.path) {
            self.slots = CoreVaultLoader.load(from: vaultURL, savedStates: savedStates) ?? []
            return
        }

        var loaded: [ModSlot] = []
        for i in 1...8 {
            let slotDir = baseDir.appendingPathComponent("Slot_\(i)", isDirectory: true)
            var name = "Demo \(i)"
            var bundleID = ""
            var containerType = "DATA"
            var relativePath = ""
            var bundledPath = ""
            var autoRestoreSeconds: Double = 0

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
                        case "TU_KHOI_PHUC", "AUTO_RESTORE":
                            let cleaned = val.lowercased().replacingOccurrences(of: "s", with: "").trimmingCharacters(in: .whitespaces)
                            if let sec = Double(cleaned), sec > 0 {
                                autoRestoreSeconds = sec
                            }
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
                autoRestoreSeconds: autoRestoreSeconds,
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

    private func recoverLeftoverBackupsIfNeeded() {
        let pendingSlots = slots.filter { FileManager.default.fileExists(atPath: backupURL(for: $0.id).path) }
        guard !pendingSlots.isEmpty else { return }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            var recoveredIDs: [Int] = []

            for slot in pendingSlots {
                let backupFile = self.backupURL(for: slot.id)
                guard FileManager.default.fileExists(atPath: backupFile.path),
                      let targetURL = ContainerPathResolver.resolveTargetURL(
                        bundleID: slot.bundleID,
                        containerType: slot.containerType,
                        relativePath: slot.relativePath
                      ) else {
                    continue
                }

                let parentDir = targetURL.deletingLastPathComponent().path
                let dirHandle = ContainerStore.grantContainerAccess(parentDir)
                let fileHandle = ContainerStore.grantContainerAccess(targetURL.path)
                defer {
                    if fileHandle >= 0 { bad_query_release(fileHandle) }
                    if dirHandle >= 0 { bad_query_release(dirHandle) }
                }

                if (try? self.restoreFile(targetURL: targetURL, backupFile: backupFile)) != nil {
                    recoveredIDs.append(slot.id)
                }
            }

            guard !recoveredIDs.isEmpty else { return }
            DispatchQueue.main.async {
                for id in recoveredIDs {
                    self.autoRestoredSlotIDs.remove(id)
                    if let idx = self.slots.firstIndex(where: { $0.id == id }) {
                        self.slots[idx].isEnabled = false
                    }
                }
                self.statusLog = "Đã dọn sạch phiên trước."
            }
        }
    }

    private func cancelPendingAutoRestore(for slotID: Int) {
        pendingRestoreTasks[slotID]?.cancel()
        pendingRestoreTasks.removeValue(forKey: slotID)
        if let bgID = backgroundTasks.removeValue(forKey: slotID), bgID != .invalid {
            UIApplication.shared.endBackgroundTask(bgID)
        }
    }

    @discardableResult
    private func restoreFile(targetURL: URL, backupFile: URL) throws -> Bool {
        if FileManager.default.fileExists(atPath: backupFile.path) {
            if FileManager.default.fileExists(atPath: targetURL.path) {
                _ = try FileReplacementService.replace(target: targetURL, with: backupFile)
            } else {
                try FileManager.default.copyItem(at: backupFile, to: targetURL)
            }
            try? FileManager.default.removeItem(at: backupFile)
            return true
        } else {
            try? FileManager.default.removeItem(at: targetURL)
            return false
        }
    }

    private func sendReadyNotification(slotName: String) {
        let content = UNMutableNotificationContent()
        content.title = "\(slotName) — Sẵn sàng"
        content.body = "Vào chơi đi :))"
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "canxelo_ready_\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    private func scheduleAutoRestore(for slot: ModSlot, backupFile: URL) {
        let delay = slot.autoRestoreSeconds
        guard delay > 0 else { return }

        cancelPendingAutoRestore(for: slot.id)

        let bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "CanxeloAutoRestore_\(slot.id)") { [weak self] in
            DispatchQueue.main.async {
                if let id = self?.backgroundTasks.removeValue(forKey: slot.id), id != .invalid {
                    UIApplication.shared.endBackgroundTask(id)
                }
            }
        }
        backgroundTasks[slot.id] = bgTaskID

        var workItem: DispatchWorkItem!
        workItem = DispatchWorkItem { [weak self] in
            guard let self, !workItem.isCancelled else { return }

            guard let targetURL = ContainerPathResolver.resolveTargetURL(
                bundleID: slot.bundleID,
                containerType: slot.containerType,
                relativePath: slot.relativePath
            ) else {
                DispatchQueue.main.async {
                    self.cancelPendingAutoRestore(for: slot.id)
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

            do {
                _ = try self.restoreFile(targetURL: targetURL, backupFile: backupFile)
                self.sendReadyNotification(slotName: slot.name)
                DispatchQueue.main.async {
                    self.autoRestoredSlotIDs.insert(slot.id)
                    self.statusLog = "\(slot.name) đã sẵn sàng — Vào chơi đi :))"
                    self.cancelPendingAutoRestore(for: slot.id)
                }
            } catch {
                let detail = (error as NSError).localizedDescription
                DispatchQueue.main.async {
                    self.statusLog = "Lỗi xử lý \(slot.name): \(detail)"
                    self.cancelPendingAutoRestore(for: slot.id)
                }
            }
        }

        pendingRestoreTasks[slot.id] = workItem
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    func toggleSlot(at index: Int, newValue: Bool) {
        guard busySlotID == nil else { return }
        let slot = slots[index]
        let backupFile = backupURL(for: slot.id)

        if !newValue {
            cancelPendingAutoRestore(for: slot.id)
            if autoRestoredSlotIDs.contains(slot.id) {
                autoRestoredSlotIDs.remove(slot.id)
                self.slots[index].isEnabled = false
                self.statusLog = "Đã tắt \(slot.name)."
                return
            }
        }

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
                let hasBundledFile = !slot.bundledFilePath.isEmpty && FileManager.default.fileExists(atPath: slot.bundledFilePath)
                guard slot.bundledData != nil || hasBundledFile else {
                    DispatchQueue.main.async {
                        self.slots[index].isEnabled = false
                        self.busySlotID = nil
                        self.statusLog = "\(slot.name) chưa được gắn tệp dữ liệu."
                    }
                    return
                }

                do {
                    try? FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if FileManager.default.fileExists(atPath: targetURL.path) {
                        if !FileManager.default.fileExists(atPath: backupFile.path) {
                            try FileManager.default.copyItem(at: targetURL, to: backupFile)
                        }
                        if let data = slot.bundledData {
                            _ = try FileReplacementService.replace(target: targetURL, withData: data)
                        } else {
                            let sourceURL = URL(fileURLWithPath: slot.bundledFilePath)
                            _ = try FileReplacementService.replace(target: targetURL, with: sourceURL)
                        }
                    } else if let data = slot.bundledData {
                        try data.write(to: targetURL, options: .atomic)
                    } else {
                        let sourceURL = URL(fileURLWithPath: slot.bundledFilePath)
                        try FileManager.default.copyItem(at: sourceURL, to: targetURL)
                    }
                    DispatchQueue.main.async {
                        self.autoRestoredSlotIDs.remove(slot.id)
                        self.slots[index].isEnabled = true
                        self.busySlotID = nil
                        if slot.autoRestoreSeconds > 0 {
                            self.statusLog = "Đã bật \(slot.name) — Đang đồng bộ, vui lòng chờ thông báo..."
                            self.scheduleAutoRestore(for: slot, backupFile: backupFile)
                        } else {
                            self.statusLog = "Đã bật \(slot.name) — Vuốt tắt app đích rồi mở lại."
                        }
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
                do {
                    let restoredFromBackup = try self.restoreFile(targetURL: targetURL, backupFile: backupFile)
                    DispatchQueue.main.async {
                        self.autoRestoredSlotIDs.remove(slot.id)
                        self.slots[index].isEnabled = false
                        self.busySlotID = nil
                        self.statusLog = "Đã tắt \(slot.name)."
                    }
                } catch {
                    let detail = (error as NSError).localizedDescription
                    DispatchQueue.main.async {
                        self.slots[index].isEnabled = true
                        self.busySlotID = nil
                        self.statusLog = "Lỗi tắt \(slot.name): \(detail)"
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
                            Text("v1.1 • Control Panel")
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

                    Text("Lưu ý: Chỉ bật khi vào game mới, không bật nếu game đang vào lại trận dở.")
                        .font(.caption2)
                        .foregroundColor(.orange.opacity(0.9))
                        .padding(.horizontal, 4)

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