import SwiftUI
import CouncilCore

@main
struct CouncilApp: App {
    @State private var environment = AppEnvironment()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Appearance.storageKey) private var appearance = Appearance.defaultValue

    init() {
        // Developer entry points; each takes over the process and exits when done.
        if !SnapshotCommand.runIfRequested(), !DriveCommand.runIfRequested(), !SlotsCommand.runIfRequested(),
           !StallCommand.runIfRequested(), !RenderReplayCommand.runIfRequested() {
            _ = AskCommand.runIfRequested()
        }
        // Samples the process while the main thread is stuck, which is the only moment the stack is any use.
        // On unless COUNCIL_WATCHDOG turns it off: a beachball nobody captured is worth more than the timer
        // this costs. The return value is deliberately dropped — an `App` struct has nowhere to keep it that
        // outlives this call, so the watchdog owns itself for the life of the process and is reached again
        // through `StallWatchdog.running`.
        if !AppEnvironment.isTestHost { StallWatchdog.startUnlessDisabled() }
    }

    var body: some Scene {
        WindowGroup("Open Council") {
            RootView()
                .environment(environment)
                .preferredColorScheme(appearance.colorScheme)
                .frame(minWidth: 900, minHeight: 560)
                .task { [environment] in
                    delegate.liveSessionCount = { [weak environment] in environment?.live?.count ?? 0 }
                    delegate.stopAll = { [weak environment] in environment?.live?.stopAll() }
                    await environment.bootstrap()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 760)
        .commands {
            CouncilCommands { openWindow(id: "environment") }
        }

        Window("Environment", id: "environment") {
            EnvironmentWindow()
                .environment(environment)
                .preferredColorScheme(appearance.colorScheme)
        }
        .defaultSize(width: 720, height: 680)
    }
}
