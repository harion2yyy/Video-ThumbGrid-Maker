import AppKit
import SwiftUI


final class QuitOnCloseAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            NSApp.windows.first?.makeKeyAndOrderFront(nil)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct VideoThumbGridMakerApp: App {
    @NSApplicationDelegateAdaptor(QuitOnCloseAppDelegate.self) private var appDelegate
    @StateObject private var viewModel = AppViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView(viewModel: viewModel)
                .frame(minWidth: 1100, minHeight: 700)
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button(AppStrings.checkForUpdatesMenu) {
                    Task {
                        await viewModel.checkForUpdates()
                    }
                }
                .disabled(viewModel.isCheckingForUpdates)
            }
        }
    }
}
