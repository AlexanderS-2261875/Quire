import SwiftUI
import AppKit

/// Documents opened before, newest first, with pins. Kept in UserDefaults as plain paths.
@Observable
final class RecentStore {
    static let shared = RecentStore()

    struct Entry: Codable, Identifiable, Hashable {
        var path: String
        var opened: Date
        var pinned = false
        var id: String { path }
        var url: URL { URL(fileURLWithPath: path) }
        var name: String { url.deletingPathExtension().lastPathComponent }
        var exists: Bool { FileManager.default.fileExists(atPath: path) }
        /// ~/UNI/M1/PDS/notes/lecture08
        var folder: String { (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath }
    }

    private(set) var entries: [Entry] = []
    private let key = "recentDocuments"
    private let limit = 60

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = saved
        } else {
            // first run: start from what macOS remembers in File › Open Recent
            entries = NSDocumentController.shared.recentDocumentURLs.enumerated().map {
                Entry(path: $1.path, opened: Date().addingTimeInterval(-Double($0)))
            }
        }
    }

    func note(_ url: URL) {
        guard ProcessInfo.processInfo.environment["QUIRE_DATA_DIR"] == nil else { return } // a test run
        guard url.isFileURL else { return }
        let path = url.standardizedFileURL.path
        let pinned = entries.first { $0.path == path }?.pinned ?? false
        entries.removeAll { $0.path == path }
        entries.insert(Entry(path: path, opened: .now, pinned: pinned), at: 0)
        trim()
        save()
    }

    func togglePin(_ e: Entry) {
        guard let i = entries.firstIndex(of: e) else { return }
        entries[i].pinned.toggle()
        save()
    }

    func remove(_ e: Entry) { entries.removeAll { $0.path == e.path }; save() }

    func clearUnpinned() { entries.removeAll { !$0.pinned }; save() }

    private func trim() {
        var unpinned = 0
        entries = entries.filter { $0.pinned || { unpinned += 1; return unpinned <= limit }() }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: key) }
    }
}

/// Opens the welcome window from places that aren't SwiftUI views (the dock icon, the last window closing).
enum Welcome {
    static let id = "welcome"
    static var open: (() -> Void)?

    static func showIfNoDocuments() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            let docWindows = NSApp.windows.filter { $0.isVisible && $0.windowController?.document != nil }
            if NSDocumentController.shared.documents.isEmpty, docWindows.isEmpty { open?() }
        }
    }
}

final class QuireAppDelegate: NSObject, NSApplicationDelegate {
    // the welcome window replaces the empty document / open panel at launch
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { Welcome.open?() }
        return !flag && Welcome.open == nil
    }
}

struct WelcomeView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openDocument) private var openDocument
    @Environment(\.newDocument) private var newDocument
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var query = ""
    @State private var selection: RecentStore.Entry.ID?
    @State private var failed: String?
    private var store: RecentStore { .shared }

    private var shown: [RecentStore.Entry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return store.entries.filter { e in
            q.isEmpty || e.name.localizedCaseInsensitiveContains(q) || e.folder.localizedCaseInsensitiveContains(q)
        }
    }
    private var pinned: [RecentStore.Entry] { shown.filter(\.pinned) }
    private var recent: [RecentStore.Entry] { shown.filter { !$0.pinned } }

    var body: some View {
        HStack(spacing: 0) {
            intro.frame(width: 300)
            Divider()
            list.frame(width: 460)
        }
        .frame(height: 440)
        .onAppear {
            Welcome.open = { [openWindow] in openWindow(id: Welcome.id) }
            // opened by double-clicking a file, or windows were restored: not needed
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if !NSDocumentController.shared.documents.isEmpty { dismissWindow(id: Welcome.id) }
            }
        }
    }

    private var intro: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            Text("Quire").font(.largeTitle.weight(.semibold))
            Text("LaTeX, with AI at your side").foregroundStyle(.secondary)
            Spacer()
            VStack(spacing: 8) {
                action("New Document", "doc.badge.plus") { newDocument(TeXDocument()); dismissWindow(id: Welcome.id) }
                action("Open…", "folder") { NSDocumentController.shared.openDocument(nil) }
            }
            .padding(.horizontal, 28)
            Spacer().frame(height: 24)
        }
        .frame(maxHeight: .infinity)
        .background(.background)
    }

    private func action(_ title: String, _ icon: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(title, systemImage: icon).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6).padding(.horizontal, 10).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 8))
    }

    private var list: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search recent documents", text: $query)
                    .textFieldStyle(.plain)
                    .onSubmit { if let e = shown.first { open(e) } }
            }
            .padding(10)
            Divider()
            if shown.isEmpty {
                ContentUnavailableView(query.isEmpty ? "No Recent Documents" : "No Matches",
                                       systemImage: "doc.text",
                                       description: Text(query.isEmpty ? "Documents you open appear here." : "Nothing matches “\(query)”."))
                    .frame(maxHeight: .infinity)
            } else {
                List(selection: $selection) {
                    if !pinned.isEmpty {
                        Section("Pinned") { ForEach(pinned) { row($0) } }
                    }
                    if !recent.isEmpty {
                        Section("Recent") { ForEach(recent) { row($0) } }
                    }
                }
                .listStyle(.sidebar)
                .contextMenu(forSelectionType: RecentStore.Entry.ID.self) { ids in
                    if let e = entry(ids.first) {
                        Button("Open") { open(e) }
                        Button(e.pinned ? "Unpin" : "Pin to Top") { store.togglePin(e) }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([e.url]) }
                        Divider()
                        Button("Remove from List") { store.remove(e) }
                    }
                } primaryAction: { ids in
                    if let e = entry(ids.first) { open(e) }
                }
                .onKeyPress(.return) {
                    guard let e = entry(selection) else { return .ignored }
                    open(e)
                    return .handled
                }
            }
            if let failed {
                Text(failed).font(.caption).foregroundStyle(.red).padding(6)
            }
        }
    }

    private func entry(_ id: String?) -> RecentStore.Entry? { id.flatMap { id in store.entries.first { $0.id == id } } }

    private func row(_ e: RecentStore.Entry) -> some View {
        HStack(spacing: 10) {
            Image(systemName: e.pinned ? "pin.fill" : "doc.text")
                .foregroundStyle(e.pinned ? Color.orange : Color.accentColor)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(e.name).fontWeight(.medium).lineLimit(1)
                Text(e.folder).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            Spacer()
            Text(e.opened, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.tertiary)
        }
        .opacity(e.exists ? 1 : 0.45)
        .help(e.exists ? e.url.path : "Moved or deleted: \(e.url.path)")
        .tag(e.id)
        .padding(.vertical, 3)
    }

    private func open(_ e: RecentStore.Entry) {
        guard e.exists else { failed = "\(e.name) was moved or deleted."; return }
        failed = nil
        Task {
            do {
                try await openDocument(at: e.url)
                dismissWindow(id: Welcome.id)
            } catch {
                failed = error.localizedDescription
            }
        }
    }
}
