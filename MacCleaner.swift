import AppKit
import SwiftUI

// No @State or @Observable on purpose, so Command Line Tools are enough to build.

struct Category: Identifiable {
    let id: String  // also the title
    let detail: String
    let icon: String
    let color: Color
    let paths: [String]  // relative to the home folder
    var selected = true
    var size: Int64 = 0
    var denied = false
}

enum Disk {
    static let fm = FileManager.default

    /// Items directly inside the category folders. Apple caches and symlinked roots are skipped.
    static func items(_ paths: [String]) -> (urls: [URL], denied: Bool) {
        var urls: [URL] = []
        var denied = false
        for path in paths {
            let root = fm.homeDirectoryForCurrentUser.appendingPathComponent(path)
            guard let attrs = try? fm.attributesOfItem(atPath: root.path),
                attrs[.type] as? FileAttributeType == .typeDirectory
            else { continue }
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
}

func format(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

final class Model: ObservableObject {
    @Published var categories = [
        Category(
            id: "App caches", detail: "Temporary files apps rebuild",
            icon: "square.stack.3d.up.fill", color: .blue, paths: ["Library/Caches"]),
        Category(
            id: "Logs", detail: "Old diagnostic reports", icon: "doc.text.fill", color: .orange,
            paths: ["Library/Logs"]),
        Category(
            id: "Xcode derived data", detail: "Build products and indexes", icon: "hammer.fill",
            color: .cyan, paths: ["Library/Developer/Xcode/DerivedData"]),
        Category(
            id: "Cargo downloads", detail: "Crates, downloaded again when needed",
            icon: "shippingbox.fill", color: .brown,
            paths: [".cargo/registry/cache", ".cargo/registry/src"]),
        Category(
            id: "Npm cache", detail: "Downloaded packages", icon: "cube.fill", color: .red,
            paths: [".npm/_cacache"]),
        Category(
            id: "Trash", detail: "Deleted files, gone for good", icon: "trash.fill", color: .gray,
            paths: [".Trash"], selected: false),
    ]
    @Published var busy = false
    @Published var status = ""
    @Published var freed: Int64?
    @Published var confirming = false

    var selectedSize: Int64 { categories.filter { $0.selected }.reduce(0) { $0 + $1.size } }

    func scan() {
        freed = nil
        run(clean: false)
    }

    func clean() { run(clean: true) }

    private func run(clean: Bool) {
        guard !busy else { return }
        busy = true
        let snapshot = categories
        DispatchQueue.global(qos: .userInitiated).async {
            var total: Int64 = 0
            for (i, c) in snapshot.enumerated() where !clean || c.selected {
                DispatchQueue.main.async {
                    self.status = (clean ? "Cleaning " : "Scanning ") + c.id
                }
                var result = Disk.measure(c.paths)
                if clean {
                    let before = result.size
                    Disk.remove(c.paths)
                    result = Disk.measure(c.paths)
                    total += max(0, before - result.size)
                }
                DispatchQueue.main.async {
                    self.categories[i].size = result.size
                    self.categories[i].denied = result.denied
                }
            }
            DispatchQueue.main.async {
                if clean { self.freed = total }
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

struct Row: View {
    @Binding var category: Category

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: category.icon)
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(category.color.gradient, in: .rect(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(category.id).font(.headline)
                Text(category.denied ? "No access: grant Full Disk Access" : category.detail)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(category.denied ? "?" : format(category.size)).monospacedDigit()
            Toggle(category.id, isOn: $category.selected).toggleStyle(.checkbox).labelsHidden()
        }
        .padding(12)
        .glassEffect(
            category.selected ? .regular.tint(category.color.opacity(0.18)) : .regular,
            in: .rect(cornerRadius: 18)
        )
        .animation(.smooth, value: category.selected)
    }
}

struct ContentView: View {
    @StateObject private var model = Model()

    var body: some View {
        VStack(spacing: 14) {
            header
            GlassEffectContainer(spacing: 4) {
                VStack(spacing: 10) {
                    ForEach($model.categories) { $c in Row(category: $c) }
                }
            }
            .disabled(model.busy)
            Button("Apple Intelligence and Siri settings…") { model.openAISettings() }
                .buttonStyle(.glass)
            HStack {
                Button("Rescan", systemImage: "arrow.clockwise") { model.scan() }
                    .buttonStyle(.glass)
                Spacer()
                Button("Clean \(format(model.selectedSize))") { model.confirming = true }
                    .buttonStyle(.glassProminent)
                    .tint(.indigo)
                    .disabled(model.selectedSize == 0)
            }
            .controlSize(.large)
            .disabled(model.busy)
        }
        .padding(20)
        .frame(width: 480)
        .containerBackground(for: .window) { backdrop }
        .onAppear { model.scan() }
        .alert("Permanently delete the selected files?", isPresented: $model.confirming) {
            Button("Delete", role: .destructive) { model.clean() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Quit other apps first. This cannot be undone.")
        }
    }

    // soft colour behind the window gives the glass something to refract
    private var backdrop: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            Circle().fill(.indigo.opacity(0.45)).frame(width: 340).blur(radius: 90).offset(
                x: -170, y: -230)
            Circle().fill(.teal.opacity(0.40)).frame(width: 300).blur(radius: 90).offset(
                x: 180, y: 40)
            Circle().fill(.pink.opacity(0.28)).frame(width: 280).blur(radius: 90).offset(
                x: -120, y: 260)
        }
    }

    private var header: some View {
        VStack(spacing: 6) {
            Image(systemName: model.freed == nil ? "trash" : "checkmark.circle.fill")
                .font(.system(size: 30))
                .foregroundStyle(model.freed == nil ? Color.indigo : Color.green)
            Text(format(model.freed ?? model.selectedSize))
                .font(.system(size: 40, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(.smooth, value: model.freed ?? model.selectedSize)
            HStack(spacing: 6) {
                if model.busy { ProgressView().controlSize(.small) }
                Text(
                    model.busy ? model.status : (model.freed == nil ? "selected to clean" : "freed")
                )
                .foregroundStyle(.secondary)
            }
            .frame(height: 20)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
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
