#if os(macOS)
import SwiftUI
import AppKit
import SillageCore

@main
@MainActor
struct SillageApp: App {
    @StateObject private var workspace = WorkspaceModel()
    @NSApplicationDelegateAdaptor(SillageApplicationDelegate.self) private var applicationDelegate

    var body: some Scene {
        Window("Sillage", id: "workspace") {
            WorkspaceView(model: workspace)
                .frame(minWidth: 850, minHeight: 560)
                .tint(SillageTheme.accent)
                .onAppear { applicationDelegate.workspace = workspace; NSApp.setActivationPolicy(.regular); NSApp.activate(ignoringOtherApps: true) }
        }
        .defaultSize(width: 1000, height: 720)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Nouveau texte", action: workspace.newDocument).keyboardShortcut("n")
                Button("Ouvrir un texte…", action: workspace.importText).keyboardShortcut("o")
                Button("Exporter le texte…", action: workspace.exportText).keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Analyser un dossier…") { workspace.showBatch = true }
            }
            CommandMenu("Rédaction") {
                Button("Analyser le texte") { workspace.analyzeNow() }.keyboardShortcut("r")
                Button("Coller un texte", action: workspace.pasteText).keyboardShortcut("v", modifiers: [.command, .shift])
                Button("Copier le résultat", action: workspace.copyText).keyboardShortcut("c", modifiers: [.command, .shift])
                Divider()
                Button("Détection suivante") { workspace.nextIssue() }.keyboardShortcut("]", modifiers: [.command])
                Button("Détection précédente") { workspace.nextIssue(direction: -1) }.keyboardShortcut("[", modifiers: [.command])
                Divider()
                Button("Rechercher le mot sélectionné", action: workspace.lookupSelection).keyboardShortcut("d", modifiers: [.command, .shift])
                Button("Lire le texte", action: workspace.speak)
                Button("Arrêter la lecture", action: workspace.stopSpeaking)
                Button("Imprimer…", action: workspace.printText).keyboardShortcut("p")
            }
        }
        Settings {
            PreferencesView(model: workspace)
                .frame(width: 620, height: 540)
        }
    }
}

@MainActor
final class SillageApplicationDelegate: NSObject, NSApplicationDelegate {
    weak var workspace: WorkspaceModel?
    private var terminationTask: Task<Void, Never>?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let workspace else { return .terminateNow }
        if terminationTask == nil {
            terminationTask = Task {
                let canTerminate = await workspace.prepareToTerminate()
                terminationTask = nil
                sender.reply(toApplicationShouldTerminate: canTerminate)
            }
        }
        return .terminateLater
    }
}

enum SillageTheme {
    static let accent = Color(red: 0.15, green: 0.51, blue: 0.70)
    static let suggestion = Color(red: 0.16, green: 0.46, blue: 0.24)
    static let error = Color(red: 0.78, green: 0.20, blue: 0.20)
    static let ink = Color.primary
    static func color(for category: IssueCategory) -> Color {
        switch category.rawValue {
        case "spelling", "grammar": return error
        case "typography": return .blue
        case "style": return .orange
        case "repetition": return .purple
        case "inclusive": return .teal
        default: return .secondary
        }
    }
}
#else
import Foundation
@main
struct SillageUnsupportedPlatform {
    static func main() {
        print("Sillage est une application macOS native. Le cœur Swift et les tests peuvent être exécutés sur cette plateforme.")
    }
}
#endif
