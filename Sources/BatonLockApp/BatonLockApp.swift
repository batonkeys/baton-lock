import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onOpenURLs: (([URL]) -> Void)?
    var onWillTerminate: (() -> Void)?
    var hasUndistributedKeys: (() -> Bool)?
    private var pendingURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let handler = onOpenURLs {
            handler(urls)
        } else {
            pendingURLs.append(contentsOf: urls)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard hasUndistributedKeys?() == true else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "You still have unsent Key PDFs"
        alert.informativeText = "Quitting Baton Lock permanently deletes any unsent Key PDFs. Keep Baton Lock open until every trustee has their key."
        alert.addButton(withTitle: "Keep Baton Lock Open")
        alert.addButton(withTitle: "Quit & Delete Unsent Keys")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
    }

    func drainPendingURLs() -> [URL] {
        let urls = pendingURLs
        pendingURLs.removeAll()
        return urls
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct BatonLockApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = VaultModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .preferredColorScheme(.light)
                .onAppear {
                    appDelegate.onOpenURLs = { urls in
                        Task { @MainActor in
                            model.handleIncoming(urls: urls)
                        }
                    }
                    appDelegate.hasUndistributedKeys = {
                        MainActor.assumeIsolated {
                            model.hasUndistributedKeys
                        }
                    }
                    appDelegate.onWillTerminate = {
                        MainActor.assumeIsolated {
                            model.cleanupOnQuit()
                        }
                    }
                    let pending = appDelegate.drainPendingURLs()
                    if !pending.isEmpty {
                        model.handleIncoming(urls: pending)
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Baton Lock") {
                    openWindow(id: "about")
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("Choose Folder or Files to Lock…") {
                    model.chooseItemsToLock()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Open Encrypted Vault (.zip.age) to Unlock…") {
                    model.chooseArchiveToUnlock()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Button("Add Recovery Key PDFs…") {
                    model.chooseKeyFiles()
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("Load .batonsetup File…") {
                    model.chooseSetupManifest()
                }
                .keyboardShortcut("i", modifiers: .command)

                Button("Standalone Custom Key Set (Advanced)") {
                    model.enableStandaloneCustomMode()
                }

                Divider()

                Button("Reset") {
                    model.requestReset()
                }
                .keyboardShortcut(.escape, modifiers: [])
            }
        }

        Window("About Baton Lock", id: "about") {
            AboutView()
                .preferredColorScheme(.light)
        }
        .windowResizability(.contentSize)
    }
}
