import SwiftUI
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?
    private var onboardingWindow: NSWindow?
    weak var engine: MonitorEngine?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        if let engine, !engine.config.hasCompletedOnboarding {
            showOnboardingWindow(engine: engine)
        } else {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        NSApp.setActivationPolicy(.accessory)
        return false
    }

    func showOnboardingWindow(engine: MonitorEngine) {
        if let existing = onboardingWindow {
            NSApp.setActivationPolicy(.regular)
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = OnboardingView(engine: engine) { [weak self] in
            self?.onboardingWindow?.close()
            self?.onboardingWindow = nil
        }
        let hosting = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: hosting)
        win.title = "HomeNetWatch · 快速配置向导"
        win.styleMask = [.titled, .closable]
        win.isReleasedWhenClosed = false
        win.center()
        self.onboardingWindow = win
        NSApp.setActivationPolicy(.regular)
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@main
struct HomeNetWatchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var engine = MonitorEngine()

    init() {
        // Attach engine reference once App launches
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(engine: engine)
                .onAppear {
                    appDelegate.engine = engine
                }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: menuBarIconName)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(engine.overallHealth.color, .primary)
                Text(engine.gatewayLatencyText)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
            }
            .onAppear {
                appDelegate.engine = engine
                if !engine.config.hasCompletedOnboarding {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        appDelegate.showOnboardingWindow(engine: engine)
                    }
                }
            }
        }
        .menuBarExtraStyle(.window)

        Window("HomeNetWatch · 家庭网络监控巡检台", id: "dashboard") {
            DashboardView(engine: engine)
        }
        .defaultSize(width: 1020, height: 680)
    }

    private var menuBarIconName: String {
        if engine.isPaused { return "pause.circle.fill" }
        switch engine.overallHealth {
        case .healthy: return "wifi.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .critical: return "wifi.exclamationmark"
        case .unknown: return "wifi.circle"
        }
    }
}
