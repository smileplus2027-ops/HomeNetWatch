import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Start cleanly in menu bar; switching to .regular whenever Dashboard window opens
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running in menu bar when dashboard window is closed
        NSApp.setActivationPolicy(.accessory)
        return false
    }
}

@main
struct HomeNetWatchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var engine = MonitorEngine()

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(engine: engine)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: menuBarIconName)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(engine.overallHealth.color, .primary)
                Text(engine.gatewayLatencyText)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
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
