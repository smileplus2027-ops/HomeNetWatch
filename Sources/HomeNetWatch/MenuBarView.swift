import SwiftUI
import AppKit

struct MenuBarView: View {
    @ObservedObject var engine: MonitorEngine
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header
            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(engine.overallHealth.color)
                        .frame(width: 9, height: 9)
                    Text("HomeNetWatch")
                        .font(.headline)
                    Text(engine.overallHealth.badgeText)
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(engine.overallHealth.color.opacity(0.16))
                        .foregroundStyle(engine.overallHealth.color)
                        .clipShape(Capsule())
                }
                Spacer()
                Button {
                    Task {
                        await engine.runFastCheck()
                        await engine.syncRouterTelemetry()
                    }
                } label: {
                    Image(systemName: engine.isRunningFastCheck ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("立即刷新节点与设备状态")
            }

            // ARP Sentinel banner
            if let arp = engine.arpGuard {
                HStack(spacing: 6) {
                    Image(systemName: arp.isConflict ? "exclamationmark.shield.fill" : "checkmark.shield.fill")
                        .foregroundStyle(arp.isConflict ? .red : (arp.isHomeNetwork ? .green : .secondary))
                    VStack(alignment: .leading, spacing: 1) {
                        if arp.isConflict {
                            Text("网关 ARP 冲突！\(arp.culpritName ?? (arp.observedMAC ?? ""))")
                                .font(.caption.bold())
                                .foregroundStyle(.red)
                        } else if arp.isHomeNetwork {
                            Text("ARP 哨兵正常 · 主路由 MAC 已锁定")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("当前不在家庭网段 (网关 \(arp.activeGatewayIP ?? "未知"))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(arp.isConflict ? Color.red.opacity(0.12) : Color.secondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 7))
            }

            Divider()

            // Node status list
            VStack(spacing: 5) {
                ForEach(engine.nodeStatuses) { st in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(st.health.color)
                            .frame(width: 7, height: 7)
                        Text(st.node.name)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                        if st.node.role == .meshAP, let cnt = engine.clientCount(forNode: st.node) {
                            Text("\(cnt)台")
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.blue.opacity(0.12))
                                .foregroundStyle(.blue)
                                .clipShape(Capsule())
                        }
                        Spacer()
                        if st.isOnline {
                            if st.packetLossPercent > 0 {
                                Text(String(format: "丢包%.0f%%", st.packetLossPercent))
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            }
                            Text(st.avgLatencyMs.map { String(format: "%.1f ms", $0) } ?? "--")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.secondary)
                        } else {
                            Text("离线")
                                .font(.caption.bold())
                                .foregroundStyle(.red)
                        }
                    }
                }
            }

            // Live WAN throughput & connected clients summary
            if let t = engine.routerTelemetry {
                Divider()
                HStack(spacing: 8) {
                    Label("\(t.clients.count) 台在线", systemImage: "laptopcomputer.and.iphone")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("↓\(t.wanDownRate)  ↑\(t.wanUpRate)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                let weak = engine.weakSignalClients
                if !weak.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text("\(weak.count) 台弱信号：\(weak.prefix(2).map { "\($0.name)(\($0.rssiDbm ?? 0)dBm)" }.joined(separator: "、"))")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                }
            }

            // Mini Deep Audit summary
            if let audit = engine.latestAudit {
                Divider()
                HStack(spacing: 10) {
                    Label(audit.mtuPassed1492 ? "MTU 1492" : "MTU异常", systemImage: audit.mtuPassed1492 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(audit.mtuPassed1492 ? .green : .orange)
                    if let routerDns = audit.dnsResults.first?.latencyMs {
                        Label("DNS \(Int(routerDns))ms", systemImage: "bolt.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let rssi = audit.wifi.rssiDbm {
                        Label("\(rssi) dBm", systemImage: "wifi")
                            .font(.caption)
                            .foregroundStyle(rssi <= -70 ? .orange : .secondary)
                    } else if !audit.wifi.isWiFi {
                        Label("有线", systemImage: "cable.connector")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }
            }

            Divider()

            // Action Buttons
            HStack(spacing: 8) {
                Button {
                    NSApp.setActivationPolicy(.regular)
                    openWindow(id: "dashboard")
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    Label("打开主控台", systemImage: "macwindow")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)

                Button {
                    Task { await engine.runDeepAudit() }
                } label: {
                    Label(engine.isRunningDeepAudit ? "巡检中…" : "深度巡检", systemImage: "stethoscope")
                }
                .buttonStyle(.bordered)
                .disabled(engine.isRunningDeepAudit)
            }

            Button {
                Task { await engine.reselectLocalWiFi() }
            } label: {
                Label(engine.isReselectingLocalWiFi ? "正在重连本机 Wi-Fi…" : "本机强制重选最近节点", systemImage: "arrow.triangle.swap")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(engine.isReselectingLocalWiFi)

            HStack {
                Button(engine.isPaused ? "恢复监控" : "暂停监控") {
                    engine.isPaused.toggle()
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)

                Spacer()

                if let t = engine.lastFastCheckAt {
                    Text("更新于 \(Self.shortTime(t))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Spacer()

                Button("退出") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private static func shortTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
    }
}
