import SwiftUI
import AppKit

@main
struct QuireApp: App {
    @FocusedValue(\.workspace) private var ws
    @AppStorage("fontSize") private var fontSize = 14.0
    @AppStorage("showAI") private var showAI = true
    @AppStorage("autocomplete") private var autocomplete = false
    @NSApplicationDelegateAdaptor(QuireAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow

    init() { DebugSnapshot.start(); DebugSnapshot.aiSelfTest(); DebugSnapshot.completionSelfTest() }

    var body: some Scene {
        DocumentGroup(newDocument: TeXDocument()) { file in
            EditorView(document: file.$document, fileURL: file.fileURL)
        }
        .defaultSize(width: 1400, height: 900)
        .commands {
            CommandGroup(before: .windowList) {
                Button("Welcome to Quire") { openWindow(id: Welcome.id) }.keyboardShortcut("1", modifiers: [.command, .shift])
                Divider()
            }
            CommandGroup(after: .toolbar) {
                Button("Actual Size") { fontSize = 14 }.keyboardShortcut("0")
                Button("Bigger") { fontSize = min(fontSize + 1, 32) }.keyboardShortcut("+")
                Button("Smaller") { fontSize = max(fontSize - 1, 9) }.keyboardShortcut("-")
                Divider()
            }
            // Edit › Find: goes to whatever has the focus, the editor's find bar or the PDF search
            CommandGroup(after: .textEditing) {
                Menu("Find") {
                    Button("Find…") { TextFinder.send(.showFindInterface) }.keyboardShortcut("f")
                    Button("Find and Replace…") { TextFinder.send(.showReplaceInterface) }.keyboardShortcut("f", modifiers: [.command, .option, .shift])
                    Button("Find Next") { TextFinder.send(.nextMatch) }.keyboardShortcut("g")
                    Button("Find Previous") { TextFinder.send(.previousMatch) }.keyboardShortcut("g", modifiers: [.command, .shift])
                    Button("Use Selection for Find") { TextFinder.send(.setSearchString) }.keyboardShortcut("e")
                }
            }
            CommandMenu("Format") {
                Button("Bold") { ws?.wrap("\\textbf{", "}") }.keyboardShortcut("b")
                Button("Italic") { ws?.wrap("\\textit{", "}") }.keyboardShortcut("i")
                Button("Emphasis") { ws?.wrap("\\emph{", "}") }.keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Monospace") { ws?.wrap("\\texttt{", "}") }.keyboardShortcut("t", modifiers: [.command, .shift])
                Divider()
                Button("Inline Math") { ws?.wrap("$", "$") }.keyboardShortcut("m", modifiers: [.command, .shift])
                Button("Display Math") { ws?.wrap("\\[\n  ", "\n\\]") }.keyboardShortcut("m", modifiers: [.command, .option])
                Divider()
                Button("Comment / Uncomment") { ws?.toggleComment() }.keyboardShortcut("/")
            }
            CommandMenu("Typeset") {
                Button("Typeset") { ws?.compile() }.keyboardShortcut("r")
                Button("Show in PDF") { ws?.showInPDF() }.keyboardShortcut("j", modifiers: [.command, .shift])
                Button("Find in PDF…") { ws?.pdfSearch.open() }.keyboardShortcut("f", modifiers: [.command, .option])
                Button("Show Log") { ws?.showLog = true }.keyboardShortcut("l", modifiers: [.command, .shift])
                Divider()
                Text("Engine")
                ForEach(Engine.allCases) { e in
                    Button((ws?.engine == e ? "✓ " : "    ") + e.label) { ws?.engineOverride = e; ws?.compile() }
                }
            }
            CommandMenu("AI") {
                Button("Write or Edit…") { ws?.openInlineBar() }.keyboardShortcut("k")
                Button("Review Document") { showAI = true; UserDefaults.standard.set("review", forKey: "aiTab"); ws?.runReview() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Chat") { showAI = true; UserDefaults.standard.set("chat", forKey: "aiTab") }
                    .keyboardShortcut("l", modifiers: [.command, .option])
                Button("Sources") { showAI = true; UserDefaults.standard.set("sources", forKey: "aiTab") }
                Button("Use This Document as a Writing Sample") {
                    if let ws { WritingStyle.shared.add(text: ws.text, isLaTeX: true, name: ws.fileName) }
                }
                .disabled(ws == nil)
                Divider()
                Toggle("Autocomplete as You Type", isOn: $autocomplete)
                Toggle("Show AI Panel", isOn: $showAI).keyboardShortcut("i", modifiers: [.command, .option])
            }
        }

        Window("Welcome to Quire", id: Welcome.id) { WelcomeView() }
            .windowStyle(.hiddenTitleBar)
            .windowResizability(.contentSize)
            .defaultPosition(.center)
            .restorationBehavior(.disabled)
            .defaultLaunchBehavior(.presented)

        Settings { SettingsView() }
    }
}

/// Sends a standard find action (the NSTextFinder protocol) to the focused view.
enum TextFinder {
    static func send(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: nil, from: item)
    }
}
