import SwiftUI
import AppKit

// No @State or @Observable on purpose, so Command Line Tools are enough to build.
// Layout follows Apple's Liquid Glass rule: glass on controls (the bottom bar),
// plain material on the content (the groups and rows).

struct Category: Identifiable {
    let id: String          // also the title
    let detail: String
    let icon: String
    let paths: [String]     // relative to the home folder
    let defaultOn: Bool
    var selected: Bool
    var size: Int64 = 0
    var denied = false

    init(_ id: String, _ detail: String, _ icon: String, _ paths: [String], on: Bool = true) {
        self.id = id
        self.detail = detail
        self.icon = icon
        self.paths = paths
        self.defaultOn = on
        self.selected = on
    }
}

struct CleanGroup: Identifiable {
    let id: String
    let icon: String
    let color: Color
    var items: [Category]
    var expanded = true

    var size: Int64 { items.reduce(0) { $0 + $1.size } }
    var allSelected: Bool { items.allSatisfy { $0.selected } }
    var noneSelected: Bool { !items.contains { $0.selected } }

    mutating func setAll(_ value: Bool) {
        for i in items.indices { items[i].selected = value }
    }
}

enum Disk {
    static let fm = FileManager.default

    /// Items directly inside the category folders. Apple caches and missing folders are skipped.
    static func items(_ paths: [String]) -> (urls: [URL], denied: Bool) {
        var urls: [URL] = []
        var denied = false
        for path in paths {
            let root = fm.homeDirectoryForCurrentUser.appendingPathComponent(path)
            guard let attrs = try? fm.attributesOfItem(atPath: root.path),
                  attrs[.type] as? FileAttributeType == .typeDirectory else { continue }
            do {
                let found = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                urls += found.filter { !$0.lastPathComponent.hasPrefix("com.apple.") }
            } catch {
                denied = true
            }
        }
        return (urls, denied)
    }

    static func size(_ url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey]
        func one(_ u: URL) -> Int64 {
            Int64((try? u.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0)
        }
        var total = one(url)
        if let walker = fm.enumerator(at: url, includingPropertiesForKeys: Array(keys)) {
            for case let child as URL in walker { total += one(child) }
        }
        return total
    }

    static func measure(_ paths: [String]) -> (size: Int64, denied: Bool) {
        let found = items(paths)
        return (found.urls.reduce(0) { $0 + size($1) }, found.denied)
    }

    static func remove(_ paths: [String]) {
        for url in items(paths).urls { try? fm.removeItem(at: url) }
    }

    static func freeSpace() -> Int64 {
        let values = try? fm.homeDirectoryForCurrentUser
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }
}

func format(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

final class Model: ObservableObject {
    @Published var groups: [CleanGroup] = Model.makeGroups()
    @Published var busy = false
    @Published var status = ""
    @Published var freed: Int64?
    @Published var free: Int64 = Disk.freeSpace()
    @Published var confirming = false

    static func makeGroups() -> [CleanGroup] {
        let caches: [Category] = [
            Category("App caches", "Temporary files apps rebuild on demand", "square.stack.3d.up.fill", ["Library/Caches"]),
            Category("Saved window states", "Window positions apps restore at launch", "macwindow", ["Library/Saved Application State"]),
            Category("Command-line caches", "~/.cache: pip, Hugging Face models and similar", "terminal.fill", [".cache"], on: false)
        ]
        let dev: [Category] = [
            Category("Xcode DerivedData", "Build products and indexes", "hammer.fill", ["Library/Developer/Xcode/DerivedData"]),
            Category("Previews and simulator caches", "Rebuilt the next time you run them", "iphone", ["Library/Developer/Xcode/UserData/Previews", "Library/Developer/CoreSimulator/Caches"]),
            Category("Device support files", "Copied from devices; slow to recreate", "cable.connector", ["Library/Developer/Xcode/iOS DeviceSupport"], on: false),
            Category("Cargo downloads", "Crates and git checkouts, fetched again when needed", "shippingbox.fill", [".cargo/registry/cache", ".cargo/registry/src", ".cargo/git/checkouts"]),
            Category("npm cache", "Downloaded packages", "cube.fill", [".npm/_cacache"]),
            Category("Gradle caches", "Downloaded dependencies", "gearshape.2.fill", [".gradle/caches"])
        ]
        let junk: [Category] = [
            Category("Logs", "Old diagnostic reports", "doc.text.fill", ["Library/Logs"]),
            Category("Crash reports", "Crash logs kept by the system", "exclamationmark.triangle.fill", ["Library/Application Support/CrashReporter"]),
            Category("Trash", "Deleted files, gone for good", "trash.fill", [".Trash"], on: false)
        ]
        let devices: [Category] = [
            Category("iPhone and iPad updates", "Downloaded firmware files", "arrow.down.app.fill", ["Library/iTunes/iPhone Software Updates", "Library/iTunes/iPad Software Updates"]),
            Category("Mail attachment copies", "Copies of opened attachments; originals stay in Mail", "paperclip", ["Library/Containers/com.apple.mail/Data/Library/Mail Downloads"], on: false)
        ]
        return [
            CleanGroup(id: "Caches", icon: "archivebox.fill", color: .blue, items: caches),
            CleanGroup(id: "Developer", icon: "chevron.left.forwardslash.chevron.right", color: .orange, items: dev),
            CleanGroup(id: "Junk files", icon: "sparkles", color: .pink, items: junk),
            CleanGroup(id: "Mail and devices", icon: "envelope.fill", color: .teal, items: devices)
        ]
    }

    var selectedSize: Int64 {
        groups.reduce(0) { total, g in
            total + g.items.filter { $0.selected }.reduce(0) { $0 + $1.size }
        }
    }

    var selectedCount: Int {
        groups.reduce(0) { $0 + $1.items.filter { $0.selected }.count }
    }

    var maxSize: Int64 {
        groups.flatMap { $0.items }.map { $0.size }.max() ?? 0
    }

    func selectAll(_ value: Bool) {
        for g in groups.indices { groups[g].setAll(value) }
    }

    func selectRecommended() {
        for g in groups.indices {
            for i in groups[g].items.indices {
                groups[g].items[i].selected = groups[g].items[i].defaultOn
            }
        }
    }

    func scan() {
        freed = nil
        run(clean: false)
    }

    func clean() { run(clean: true) }

    private func run(clean: Bool) {
        guard !busy else { return }
        busy = true
        let snapshot = groups
        DispatchQueue.global(qos: .userInitiated).async {
            var total: Int64 = 0
            for (gi, group) in snapshot.enumerated() {
                for (ci, c) in group.items.enumerated() where !clean || c.selected {
                    DispatchQueue.main.async { self.status = (clean ? "Cleaning " : "Scanning ") + c.id }
                    var result = Disk.measure(c.paths)
                    if clean {
                        let before = result.size
                        Disk.remove(c.paths)
                        result = Disk.measure(c.paths)
                        total += max(0, before - result.size)
                    }
                    DispatchQueue.main.async {
                        self.groups[gi].items[ci].size = result.size
                        self.groups[gi].items[ci].denied = result.denied
                    }
                }
            }
            let space = Disk.freeSpace()
            DispatchQueue.main.async {
                if clean { self.freed = total }
                self.free = space
                self.busy = false
                self.status = ""
            }
        }
    }

    func openAISettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - Content layer (material, no glass)

struct Row: View {
    @Binding var category: Category
    let color: Color
    let maxSize: Int64

    var body: some View {
        HStack(spacing: 10) {
            Toggle(category.id, isOn: $category.selected)
                .toggleStyle(.checkbox)
                .labelsHidden()
            Image(systemName: category.icon)
                .foregroundStyle(color)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(category.id)
                Text(category.denied ? "No access: grant Full Disk Access" : category.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            sizeBar
            Text(category.denied ? "?" : format(category.size))
                .monospacedDigit()
                .frame(width: 72, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    private var sizeBar: some View {
        let fraction = maxSize > 0 ? min(1, Double(category.size) / Double(maxSize)) : 0
        return Capsule()
            .fill(.quaternary)
            .frame(width: 56, height: 4)
            .overlay(alignment: .leading) {
                Capsule().fill(color).frame(width: 56 * fraction, height: 4)
            }
    }
}

struct GroupCard: View {
    @Binding var group: CleanGroup
    let maxSize: Int64

    var body: some View {
        VStack(spacing: 0) {
            header
            if group.expanded {
                Divider().padding(.horizontal, 14)
                VStack(spacing: 2) {
                    ForEach($group.items) { $c in
                        Row(category: $c, color: group.color, maxSize: maxSize)
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .background(.regularMaterial, in: .rect(cornerRadius: 20))
    }

    private var checkSymbol: String {
        if group.allSelected { return "checkmark.square.fill" }
        return group.noneSelected ? "square" : "minus.square.fill"
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button { group.setAll(!group.allSelected) } label: {
                Image(systemName: checkSymbol)
                    .font(.title3)
                    .foregroundStyle(group.noneSelected ? Color.secondary : group.color)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Select all in \(group.id)")

            Button { withAnimation(.smooth) { group.expanded.toggle() } } label: {
                HStack(spacing: 12) {
                    Image(systemName: group.icon)
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(group.color.gradient, in: .rect(cornerRadius: 9))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(group.id).font(.headline)
                        Text("\(group.items.count) locations")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(format(group.size)).font(.headline).monospacedDigit()
                    Image(systemName: "chevron.right")
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(group.expanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(14)
    }
}

struct ContentView: View {
    @StateObject private var model = Model()

    var body: some View {
        VStack(spacing: 16) {
            header
            ScrollView {
                VStack(spacing: 12) {
                    ForEach($model.groups) { $g in
                        GroupCard(group: $g, maxSize: model.maxSize)
                    }
                }
                .padding(.horizontal, 2)
            }
            .scrollIndicators(.hidden)
            .frame(height: 400)
            .disabled(model.busy)
            controls
        }
        .padding(20)
        .frame(width: 560)
        .containerBackground(for: .window) { backdrop }
        .onAppear { model.scan() }
        .alert("Permanently delete \(model.selectedCount) selected locations?", isPresented: $model.confirming) {
            Button("Delete", role: .destructive) { model.clean() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("About \(format(model.selectedSize)). Quit other apps first. This cannot be undone.")
        }
    }

    // soft colour behind the window gives the glass controls something to pick up
    private var backdrop: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            Circle().fill(.indigo.opacity(0.40)).frame(width: 340).blur(radius: 90).offset(x: -190, y: -260)
            Circle().fill(.teal.opacity(0.34)).frame(width: 300).blur(radius: 90).offset(x: 200, y: 60)
            Circle().fill(.pink.opacity(0.24)).frame(width: 280).blur(radius: 90).offset(x: -140, y: 290)
        }
    }

    private var header: some View {
        let shown = model.freed ?? model.selectedSize
        return VStack(spacing: 4) {
            Text(format(shown))
                .font(.system(size: 54, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(model.freed == nil ? Color.primary : Color.green)
                .contentTransition(.numericText())
                .animation(.smooth, value: shown)
            HStack(spacing: 6) {
                if model.busy { ProgressView().controlSize(.small) }
                Text(model.busy ? model.status : (model.freed == nil ? "selected to clean" : "freed"))
            }
            .foregroundStyle(.secondary)
            .frame(height: 20)
            if model.free > 0 {
                Text("\(format(model.free)) free on this Mac")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 6)
    }

    // Functional layer: system glass button styles
    private var controls: some View {
        HStack(spacing: 10) {
            Menu {
                Button("Recommended") { model.selectRecommended() }
                Button("Everything") { model.selectAll(true) }
                Button("Nothing") { model.selectAll(false) }
            } label: {
                Label("Select", systemImage: "checklist")
            }
            .menuStyle(.button)
            .buttonStyle(.glass)

            Button("Rescan", systemImage: "arrow.clockwise") { model.scan() }
                .buttonStyle(.glass)

            Button("Siri and AI", systemImage: "sparkles") { model.openAISettings() }
                .buttonStyle(.glass)
                .help("Open the Apple Intelligence and Siri settings to turn them off")

            Spacer()

            Button("Clean \(format(model.selectedSize))") { model.confirming = true }
                .buttonStyle(.glassProminent)
                .tint(.indigo)
                .disabled(model.selectedSize == 0)
        }
        .controlSize(.large)
        .disabled(model.busy)
    }
}

@main
struct MacCleanerApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
            .windowStyle(.hiddenTitleBar)
            .windowResizability(.contentSize)
    }
}
