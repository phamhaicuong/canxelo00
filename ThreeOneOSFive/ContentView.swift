import SwiftUI
import UniformTypeIdentifiers

private enum CanxeloTheme {
    static let bgBlack      = Color(red: 0.02, green: 0.03, blue: 0.06)   // #05080F
    static let cardNavy     = Color(red: 0.05, green: 0.09, blue: 0.17)   // #0D172B
    static let cardElevated = Color(red: 0.07, green: 0.13, blue: 0.24)   // #12213D
    static let deepBlue     = Color(red: 0.09, green: 0.25, blue: 0.58)   // #174094
    static let accentBlue   = Color(red: 0.15, green: 0.39, blue: 0.92)   // #2563EB
    static let borderBlue   = Color(red: 0.14, green: 0.27, blue: 0.52).opacity(0.45)
    static let textPrimary  = Color.white
    static let textMuted    = Color(red: 0.58, green: 0.68, blue: 0.84)
}

struct ModSlot: Identifiable, Codable {
    let id: Int
    var name: String
    var sourceFile: String
    var targetPath: String
    var isEnabled: Bool
}

final class ModMenuViewModel: ObservableObject {
    @Published var slots: [ModSlot] = [] {
        didSet { saveSlots() }
    }
    @Published var statusLog: String = "Sẵn sàng."
    @Published var busySlotID: Int? = nil

    private let storageKey = "canxelo_4_demo_slots_v1"

    init() {
        loadSlots()
    }

    private func loadSlots() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([ModSlot].self, from: data) {
            self.slots = decoded
        } else {
            self.slots = [
                ModSlot(id: 1, name: "Demo 1", sourceFile: "", targetPath: "", isEnabled: false),
                ModSlot(id: 2, name: "Demo 2", sourceFile: "", targetPath: "", isEnabled: false),
                ModSlot(id: 3, name: "Demo 3", sourceFile: "", targetPath: "", isEnabled: false),
                ModSlot(id: 4, name: "Demo 4", sourceFile: "", targetPath: "", isEnabled: false)
            ]
        }
    }

    private func saveSlots() {
        if let encoded = try? JSONEncoder().encode(slots) {
            UserDefaults.standard.set(encoded, forKey: storageKey)
        }
    }

    var importedSourcesDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("CanxeloSources", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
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

    private func resolveSourceURL(named filename: String) -> URL? {
        let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let imported = importedSourcesDir.appendingPathComponent(trimmed)
        if FileManager.default.fileExists(atPath: imported.path) {
            return imported
        }

        let ns = trimmed as NSString
        let name = ns.deletingPathExtension
        let ext = ns.pathExtension.isEmpty ? nil : ns.pathExtension
        if let bundleURL = Bundle.main.url(forResource: name, withExtension: ext) {
            return bundleURL
        }
        return nil
    }

    func importFile(from pickedURL: URL, forSlotIndex index: Int) {
        let accessed = pickedURL.startAccessingSecurityScopedResource()
        defer { if accessed { pickedURL.stopAccessingSecurityScopedResource() } }

        let destURL = importedSourcesDir.appendingPathComponent(pickedURL.lastPathComponent)
        do {
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: pickedURL, to: destURL)
            slots[index].sourceFile = pickedURL.lastPathComponent
            statusLog = "Đã cập nhật dữ liệu cho \(slots[index].name)."
        } catch {
            statusLog = "Không thể nạp tệp."
        }
    }

    func toggleSlot(at index: Int, newValue: Bool) {
        guard busySlotID == nil else { return }
        let slot = slots[index]
        let cleanTarget = slot.targetPath.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanTarget.isEmpty else {
            statusLog = "\(slot.name) chưa có dữ liệu thiết lập."
            slots[index].isEnabled = !newValue
            return
        }

        let targetURL = URL(fileURLWithPath: cleanTarget)
        let backupFile = backupURL(for: slot.id)
        busySlotID = slot.id

        if newValue {
            guard let sourceURL = resolveSourceURL(named: slot.sourceFile) else {
                statusLog = "\(slot.name) thiếu tệp nguồn."
                slots[index].isEnabled = false
                busySlotID = nil
                return
            }

            statusLog = "Đang bật \(slot.name)..."
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    if !FileManager.default.fileExists(atPath: backupFile.path) {
                        try FileManager.default.copyItem(at: targetURL, to: backupFile)
                    }
                    _ = try FileReplacementService.replace(target: targetURL, with: sourceURL)
                    DispatchQueue.main.async {
                        self.slots[index].isEnabled = true
                        self.busySlotID = nil
                        self.statusLog = "Đã bật \(slot.name)."
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.slots[index].isEnabled = false
                        self.busySlotID = nil
                        self.statusLog = "Thao tác thất bại (\(slot.name))."
                    }
                }
            }
        } else {
            guard FileManager.default.fileExists(atPath: backupFile.path) else {
                statusLog = "Đã tắt \(slot.name)."
                slots[index].isEnabled = false
                busySlotID = nil
                return
            }

            statusLog = "Đang tắt \(slot.name)..."
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    _ = try FileReplacementService.replace(target: targetURL, with: backupFile)
                    try? FileManager.default.removeItem(at: backupFile)
                    DispatchQueue.main.async {
                        self.slots[index].isEnabled = false
                        self.busySlotID = nil
                        self.statusLog = "Đã tắt \(slot.name)."
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.slots[index].isEnabled = true
                        self.busySlotID = nil
                        self.statusLog = "Không thể khôi phục \(slot.name)."
                    }
                }
            }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var vm = ModMenuViewModel()
    @State private var editingSlotIndex: Int? = nil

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
                    // Header Canxelo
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
                        .overlay(
                            Capsule().stroke(CanxeloTheme.borderBlue, lineWidth: 1)
                        )
                        .clipShape(Capsule())
                    }
                    .padding(.top, 8)

                    // Status Card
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
                                        ProgressView()
                                            .tint(.white)
                                            .padding(.trailing, 4)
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
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(CanxeloTheme.borderBlue, lineWidth: 1)
                    )
                    .cornerRadius(16)

                    // 4 Demo Toggles (Clean, không nút cấu hình)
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
                            .contentShape(Rectangle())
                            .onLongPressGesture(minimumDuration: 0.9) {
                                guard !slot.isEnabled else { return }
                                editingSlotIndex = index
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 30)
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: Binding(
            get: { editingSlotIndex != nil },
            set: { if !$0 { editingSlotIndex = nil } }
        )) {
            if let idx = editingSlotIndex {
                EditSlotView(
                    slot: $vm.slots[idx],
                    onImportFile: { url in vm.importFile(from: url, forSlotIndex: idx) }
                )
            }
        }
    }
}

struct EditSlotView: View {
    @Binding var slot: ModSlot
    let onImportFile: (URL) -> Void

    @Environment(\.presentationMode) private var presentationMode
    @State private var showingImporter = false

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Tên hiển thị")) {
                    TextField("Demo \(slot.id)", text: $slot.name)
                }

                Section(header: Text("Tệp nguồn")) {
                    TextField("VD: ringtone.m4a", text: $slot.sourceFile)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)

                    Button("Chọn tệp từ thiết bị") {
                        showingImporter = true
                    }
                    .foregroundColor(CanxeloTheme.accentBlue)
                }

                Section(header: Text("Đường dẫn đích")) {
                    TextField("/var/mobile/Containers/...", text: $slot.targetPath)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }
            }
            .navigationTitle(slot.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") { presentationMode.wrappedValue.dismiss() }
                        .foregroundColor(CanxeloTheme.accentBlue)
                }
            }
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: [.data],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let first = urls.first {
                    onImportFile(first)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}