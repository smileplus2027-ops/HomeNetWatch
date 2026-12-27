import SwiftUI
import Charts
import AppKit

enum DashboardTab: String, CaseIterable, Identifiable {
    case overview = "实时总览"
    case devices = "接入设备"
    case audit = "深度巡检"
    case events = "告警日志"
    case settings = "配置与通知"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .overview: return "waveform.path.ecg"
        case .devices: return "laptopcomputer.and.iphone"
        case .audit: return "stethoscope"
        case .events: return "bell.badge"
        case .settings: return "gearshape"
        }
    }
}

@MainActor
final class DashboardNavState: ObservableObject {
    @Published var selectedTab: DashboardTab = .overview
    @Published var pendingAPFilter: String? = nil
}

struct DashboardView: View {
    @ObservedObject var engine: MonitorEngine
    @StateObject private var nav = DashboardNavState()

    var body: some View {
        NavigationSplitView {
            List(DashboardTab.allCases, selection: $nav.selectedTab) { tab in
                HStack {
                    Label(tab.rawValue, systemImage: tab.icon)
                    Spacer()
                    if tab == .devices, let cnt = engine.routerTelemetry?.clients.count {
                        Text("\(cnt)")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.blue.opacity(0.16))
                            .foregroundStyle(.blue)
                            .clipShape(Capsule())
                    }
                    if tab == .events && !engine.events.isEmpty {
                        Text("\(min(engine.events.count, 99))")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.2))
                            .clipShape(Capsule())
                    }
                }
                .tag(tab)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 220)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Divider()
                    HStack(spacing: 6) {
                        Circle()
                            .fill(engine.isPaused ? .gray : engine.overallHealth.color)
                            .frame(width: 8, height: 8)
                        Text(engine.isPaused ? "已暂停监控" : "每 \(engine.config.fastIntervalSeconds)s 自动巡检")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
        } detail: {
            Group {
                switch nav.selectedTab {
                case .overview:
                    OverviewTabView(engine: engine) { apName in
                        nav.pendingAPFilter = apName
                        nav.selectedTab = .devices
                    }
                case .devices:
                    DevicesTabView(engine: engine, nav: nav)
                case .audit:
                    DeepAuditTabView(engine: engine)
                case .events:
                    EventsTabView(engine: engine)
                case .settings:
                    SettingsTabView(engine: engine)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        Task {
                            await engine.runFastCheck()
                            await engine.syncRouterTelemetry()
                        }
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                    .disabled(engine.isRunningFastCheck)

                    Button {
                        Task { await engine.runDeepAudit() }
                    } label: {
                        Label("深度巡检", systemImage: "stethoscope")
                    }
                    .disabled(engine.isRunningDeepAudit)

                    Button {
                        engine.exportReportWithSavePanel()
                    } label: {
                        Label("导出报告", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .frame(minWidth: 920, minHeight: 620)
        .onDisappear {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

// MARK: - 1. Overview Tab

struct OverviewTabView: View {
    @ObservedObject var engine: MonitorEngine
    var onSelectAP: (String) -> Void = { _ in }

    private let kpiCols = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    private let apCols = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    private let wanCols = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    private var gatewayStatus: NodeStatus? {
        engine.nodeStatuses.first(where: { $0.node.role == .gateway })
    }

    private var meshAPStatuses: [NodeStatus] {
        engine.nodeStatuses.filter { $0.node.role == .meshAP }
    }

    private var wanStatuses: [NodeStatus] {
        engine.nodeStatuses.filter { !$0.node.role.isLAN }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Top KPI cards
                LazyVGrid(columns: kpiCols, spacing: 12) {
                    KPICard(
                        title: "全屋网络状态",
                        value: engine.overallHealth.badgeText,
                        subtitle: "在线节点 \(engine.onlineNodeCount)/\(engine.nodeStatuses.count)",
                        icon: "checkmark.seal.fill",
                        tint: engine.overallHealth.color
                    )

                    KPICard(
                        title: "网关 ARP 哨兵",
                        value: arpTitle,
                        subtitle: engine.arpGuard?.observedMAC ?? engine.config.expectedGatewayMAC,
                        icon: (engine.arpGuard?.isConflict == true) ? "exclamationmark.shield.fill" : "lock.shield.fill",
                        tint: (engine.arpGuard?.isConflict == true) ? .red : .green
                    )

                    KPICard(
                        title: "主路由 / 外网延迟",
                        value: latencySummaryValue,
                        subtitle: "IPv6: \(ipv6LatencyText)",
                        icon: "speedometer",
                        tint: .blue
                    )

                    Button {
                        onSelectAP("全部")
                    } label: {
                        KPICard(
                            title: "在线终端 / 巡检",
                            value: engine.routerTelemetry.map { "\($0.clients.count) 台在线" } ?? (engine.latestAudit.map { $0.mtuPassed1492 ? "MTU 1492 ✓" : "MTU 异常" } ?? "巡检中…"),
                            subtitle: overviewFourthSubtitle,
                            icon: "laptopcomputer.and.iphone",
                            tint: (engine.latestAudit?.mtuPassed1492 ?? true) ? .teal : .orange
                        )
                    }
                    .buttonStyle(.plain)
                }

                // ARP Conflict Urgent Banner
                if let arp = engine.arpGuard, arp.isConflict {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.title2)
                            .foregroundStyle(.red)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("严重告警：检测到网关 \(arp.gatewayIP) 发生 ARP 冲突！")
                                .font(.headline)
                                .foregroundStyle(.red)
                            Text("预期主路由 MAC：\(arp.expectedMAC) ｜ 当前实测 MAC：\(arp.observedMAC ?? "未知")\(arp.culpritName.map { "（\($0)）" } ?? "")")
                                .font(.subheadline)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(Color.red.opacity(0.1))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.red.opacity(0.4), lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                // Section A: Home Router Topology (1 Hero Gateway + 2x2 Equal-Height Mesh APs)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("全屋路由拓扑", systemImage: "point.3.connected.trianglepath.dotted")
                            .font(.title3.bold())
                        Spacer()
                        if let t = engine.lastFastCheckAt {
                            Text("最近巡检：\(AlertManager.formatTime(t))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let gw = gatewayStatus {
                        GatewayHeroCard(
                            status: gw,
                            arpGuard: engine.arpGuard,
                            telemetry: engine.routerTelemetry
                        )
                    }

                    if !meshAPStatuses.isEmpty {
                        LazyVGrid(columns: apCols, spacing: 12) {
                            ForEach(meshAPStatuses) { status in
                                let apShortName = shortAPName(for: status.node.name)
                                Button {
                                    onSelectAP(apShortName)
                                } label: {
                                    MeshAPCard(
                                        status: status,
                                        clientCount: engine.clientCount(forNode: status.node),
                                        poeInfo: engine.poeInfo(forNode: status.node)
                                    )
                                }
                                .buttonStyle(.plain)
                                .help("点击查看接入「\(apShortName)」的设备明细")
                            }
                        }
                    }
                }

                // Section B: External WAN Probes (3-column equal-height row)
                if !wanStatuses.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("外网链路探测", systemImage: "globe.asia.australia.fill")
                            .font(.title3.bold())

                        LazyVGrid(columns: wanCols, spacing: 12) {
                            ForEach(wanStatuses) { status in
                                WANProbeCard(status: status)
                            }
                        }
                    }
                }

                // Section C: Latency Trend Chart
                VStack(alignment: .leading, spacing: 10) {
                    Label("实时延迟趋势（ms）", systemImage: "chart.xyaxis.line")
                        .font(.title3.bold())

                    if engine.latencyHistory.isEmpty {
                        ContentUnavailableView("正在采集首轮延迟数据…", systemImage: "chart.xyaxis.line")
                            .frame(height: 200)
                    } else {
                        Chart(engine.latencyHistory) { sample in
                            LineMark(
                                x: .value("时间", sample.timestamp),
                                y: .value("延迟 (ms)", sample.latencyMs),
                                series: .value("分段", sample.chartSeriesKey)
                            )
                            .foregroundStyle(by: .value("链路", sample.series))
                            .interpolationMethod(.linear)
                        }
                        .chartYAxisLabel("ms")
                        .chartLegend(position: .top, alignment: .leading)
                        .frame(height: 220)
                        .padding(14)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.06), lineWidth: 1))
                    }
                }
            }
            .padding(20)
        }
    }

    private func shortAPName(for fullName: String) -> String {
        if let first = fullName.split(separator: "·").first {
            return first.trimmingCharacters(in: .whitespaces)
        }
        return fullName
    }

    private var arpTitle: String {
        guard let arp = engine.arpGuard else { return "检测中" }
        if arp.isConflict { return "ARP 冲突!" }
        return arp.isHomeNetwork ? "安全锁定" : "非家庭网"
    }

    private var latencySummaryValue: String {
        let gw = engine.nodeStatuses.first(where: { $0.node.role == .gateway })?.avgLatencyMs
        let wan = engine.nodeStatuses.first(where: { $0.node.role == .wanIPv4 })?.avgLatencyMs
        let gStr = gw.map { String(format: "%.1f", $0) } ?? "--"
        let wStr = wan.map { String(format: "%.1f", $0) } ?? "--"
        return "\(gStr) / \(wStr) ms"
    }

    private var ipv6LatencyText: String {
        if let v6 = engine.nodeStatuses.first(where: { $0.node.role == .wanIPv6 })?.avgLatencyMs {
            return String(format: "%.1f ms", v6)
        }
        return "--"
    }

    private var overviewFourthSubtitle: String {
        var parts: [String] = []
        if let t = engine.routerTelemetry {
            parts.append("↓\(t.wanDownRate) ↑\(t.wanUpRate)")
        }
        if let audit = engine.latestAudit {
            parts.append(audit.mtuPassed1492 ? "MTU 1492" : "MTU异常")
        }
        return parts.isEmpty ? "等待同步" : parts.joined(separator: " · ")
    }
}

struct KPICard: View {
    let title: String
    let value: String
    let subtitle: String
    let icon: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Image(systemName: icon)
                    .foregroundStyle(tint)
            }
            Text(value)
                .font(.title3.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.06), lineWidth: 1))
    }
}

struct GatewayHeroCard: View {
    let status: NodeStatus
    let arpGuard: ARPGuardResult?
    let telemetry: RouterTelemetry?

    var body: some View {
        HStack(spacing: 16) {
            // Icon badge
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(status.health.color.opacity(0.14))
                    .frame(width: 44, height: 44)
                Image(systemName: "network")
                    .font(.title2)
                    .foregroundStyle(status.health.color)
            }

            // Title & IP & MAC
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(status.node.name)
                        .font(.headline)
                    Text("主路由 · PoE AC")
                        .font(.caption2.bold())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.12))
                        .foregroundStyle(.blue)
                        .clipShape(Capsule())
                }
                HStack(spacing: 10) {
                    Text(status.node.host)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    if let mac = displayMAC {
                        Text("MAC \(mac)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            Spacer()

            // Metrics strip
            HStack(spacing: 20) {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("延迟 / 抖动")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(latencyPair)
                        .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                }

                Divider().frame(height: 28)

                VStack(alignment: .trailing, spacing: 2) {
                    Text("丢包率")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.0f%%", status.packetLossPercent))
                        .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(status.packetLossPercent > 0 ? Color.red : Color.green)
                }

                if let t = telemetry {
                    Divider().frame(height: 28)

                    VStack(alignment: .trailing, spacing: 2) {
                        Text("PoE 总供电 / 速率")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("\(totalPoE(t)) · ↓\(t.wanDownRate)")
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.teal)
                    }
                }
            }

            // Status pills
            VStack(alignment: .trailing, spacing: 4) {
                Text(status.isOnline ? "在线" : "离线")
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(status.health.color.opacity(0.15))
                    .foregroundStyle(status.health.color)
                    .clipShape(Capsule())

                if let arp = arpGuard {
                    Label(arp.isConflict ? "ARP冲突" : "ARP正常", systemImage: arp.isConflict ? "exclamationmark.shield.fill" : "checkmark.shield.fill")
                        .font(.caption2)
                        .foregroundStyle(arp.isConflict ? Color.red : Color.green)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke((arpGuard?.isConflict == true || !status.isOnline) ? Color.red.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var displayMAC: String? {
        if let m = status.observedMAC, !m.isEmpty { return m }
        return status.node.expectedMAC.isEmpty ? nil : status.node.expectedMAC
    }

    private var latencyPair: String {
        guard status.isOnline, let avg = status.avgLatencyMs else { return "--" }
        let jit = status.jitterMs.map { String(format: "±%.1f", $0) } ?? ""
        return String(format: "%.1fms %@", avg, jit)
    }

    private func totalPoE(_ t: RouterTelemetry) -> String {
        let sum = t.poePorts.compactMap { Double($0.watts) }.reduce(0, +)
        return String(format: "%.1fW", sum)
    }
}

struct MeshAPCard: View {
    let status: NodeStatus
    var clientCount: Int? = nil
    var poeInfo: PoEPortInfo? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(status.health.color.opacity(0.12))
                        .frame(width: 34, height: 34)
                    Image(systemName: "wifi.router")
                        .font(.body)
                        .foregroundStyle(status.health.color)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(status.node.name)
                        .font(.subheadline.bold())
                        .lineLimit(1)
                    Text(status.node.host)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(status.isOnline ? "在线" : "离线")
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(status.health.color.opacity(0.15))
                    .foregroundStyle(status.health.color)
                    .clipShape(Capsule())
            }

            Divider()

            // Metrics
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("延迟 / 抖动")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(latencyPair)
                        .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("丢包率")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.0f%%", status.packetLossPercent))
                        .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(status.packetLossPercent > 0 ? Color.red : Color.green)
                }
            }

            // Uniform footer bar: Device count + PoE port + MAC
            HStack(spacing: 6) {
                Label("\(clientCount ?? 0) 台设备", systemImage: "iphone")
                    .font(.caption2.bold())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.blue.opacity(0.12))
                    .foregroundStyle(.blue)
                    .clipShape(Capsule())

                if let poe = poeInfo {
                    Label("\(poe.portName) · \(poe.watts)W", systemImage: "bolt.fill")
                        .font(.caption2.bold())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.teal.opacity(0.12))
                        .foregroundStyle(.teal)
                        .clipShape(Capsule())
                } else {
                    Label("有线回程", systemImage: "cable.connector")
                        .font(.caption2)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.1))
                        .foregroundStyle(.secondary)
                        .clipShape(Capsule())
                }

                Spacer()

                if let mac = displayMAC {
                    Text(mac.suffix(8))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                }
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(status.isOnline ? Color.primary.opacity(0.06) : Color.red.opacity(0.45), lineWidth: 1)
        )
    }

    private var displayMAC: String? {
        if let m = status.observedMAC, !m.isEmpty { return m }
        return status.node.expectedMAC.isEmpty ? nil : status.node.expectedMAC
    }

    private var latencyPair: String {
        guard status.isOnline, let avg = status.avgLatencyMs else { return "--" }
        let jit = status.jitterMs.map { String(format: "±%.1f", $0) } ?? ""
        return String(format: "%.1fms %@", avg, jit)
    }
}

struct WANProbeCard: View {
    let status: NodeStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(status.health.color.opacity(0.12))
                        .frame(width: 30, height: 30)
                    Image(systemName: status.node.role.symbolName)
                        .font(.subheadline)
                        .foregroundStyle(status.health.color)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(status.node.name)
                        .font(.subheadline.bold())
                        .lineLimit(1)
                    Text(status.node.host)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(status.isOnline ? "在线" : "离线")
                    .font(.caption2.bold())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(status.health.color.opacity(0.15))
                    .foregroundStyle(status.health.color)
                    .clipShape(Capsule())
            }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("延迟 / 抖动")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(latencyPair)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("丢包率")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.0f%%", status.packetLossPercent))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(status.packetLossPercent > 0 ? Color.red : Color.green)
                }
            }

            HStack {
                Text(status.node.role == .wanIPv6 ? "IPv6 公网直连" : "IPv4 骨干网")
                    .font(.caption2)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((status.node.role == .wanIPv6 ? Color.purple : Color.blue).opacity(0.1))
                    .foregroundStyle(status.node.role == .wanIPv6 ? Color.purple : Color.blue)
                    .clipShape(Capsule())
                Spacer()
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(status.isOnline ? Color.primary.opacity(0.06) : Color.red.opacity(0.45), lineWidth: 1)
        )
    }

    private var latencyPair: String {
        guard status.isOnline, let avg = status.avgLatencyMs else { return "--" }
        let jit = status.jitterMs.map { String(format: "±%.1f", $0) } ?? ""
        return String(format: "%.1fms %@", avg, jit)
    }
}

// MARK: - 1.5 Connected Devices & Signal Strength Tab

enum DeviceSortMode: String, CaseIterable, Identifiable {
    case weakestFirst = "信号由弱到强"
    case byAP = "按接入节点"
    case byName = "按设备名称"
    var id: String { rawValue }
}

@MainActor
final class DevicesFilterState: ObservableObject {
    @Published var searchText: String = ""
    @Published var selectedAP: String = "全部"
    @Published var sortMode: DeviceSortMode = .weakestFirst
    @Published var roam24G: Int = -60
    @Published var roam5G: Int = -65
    @Published var forceKick: Bool = true
    @Published var roamLoadedFromRouter: Bool = false
}

struct DevicesTabView: View {
    @ObservedObject var engine: MonitorEngine
    @ObservedObject var nav: DashboardNavState
    @StateObject private var filter = DevicesFilterState()

    private var allClients: [ConnectedDevice] {
        engine.routerTelemetry?.clients ?? []
    }

    private var availableAPs: [String] {
        let names = Set(allClients.map(\.parentAP)).sorted()
        return ["全部"] + names
    }

    private var displayedClients: [ConnectedDevice] {
        var list = allClients
        if filter.selectedAP != "全部" {
            list = list.filter { $0.parentAP == filter.selectedAP }
        }
        let q = filter.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            list = list.filter {
                $0.name.lowercased().contains(q)
                || $0.ip.lowercased().contains(q)
                || $0.mac.lowercased().contains(q)
                || $0.parentAP.lowercased().contains(q)
                || $0.vendor.lowercased().contains(q)
            }
        }
        switch filter.sortMode {
        case .weakestFirst:
            list.sort { a, b in
                let ra = a.rssiDbm ?? 0
                let rb = b.rssiDbm ?? 0
                if ra != rb { return ra < rb }
                return a.name < b.name
            }
        case .byAP:
            list.sort { a, b in
                if a.parentAP != b.parentAP { return a.parentAP < b.parentAP }
                return (a.rssiDbm ?? 0) < (b.rssiDbm ?? 0)
            }
        case .byName:
            list.sort { $0.name.localizedCompare($1.name) == .orderedAscending }
        }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("全屋接入设备与信号强度")
                        .font(.title2.bold())
                    Text(engine.routerSyncStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let t = engine.routerTelemetry {
                    HStack(spacing: 10) {
                        Label("↓ \(t.wanDownRate)", systemImage: "arrow.down.circle.fill")
                            .font(.caption.monospaced())
                            .foregroundStyle(.blue)
                        Label("↑ \(t.wanUpRate)", systemImage: "arrow.up.circle.fill")
                            .font(.caption.monospaced())
                            .foregroundStyle(.teal)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(Capsule())
                }
                Button {
                    Task { await engine.reselectLocalWiFi() }
                } label: {
                    Label(engine.isReselectingLocalWiFi ? "重连中…" : "本机重选节点", systemImage: "arrow.triangle.swap")
                }
                .buttonStyle(.bordered)
                .disabled(engine.isReselectingLocalWiFi)

                Button {
                    Task { await engine.syncRouterTelemetry() }
                } label: {
                    Label(engine.isSyncingRouter ? "同步中…" : "立即同步", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.borderedProminent)
                .disabled(engine.isSyncingRouter)
            }
            .padding([.horizontal, .top], 20)

            // Action feedback banner
            if let banner = engine.roamActionMessage {
                HStack(spacing: 8) {
                    Image(systemName: banner.hasPrefix("✗") ? "exclamationmark.triangle.fill" : (banner.hasPrefix("✓") ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath"))
                        .foregroundStyle(banner.hasPrefix("✗") ? Color.red : (banner.hasPrefix("✓") ? Color.green : Color.blue))
                    Text(banner)
                        .font(.caption)
                    Spacer()
                    Button {
                        engine.roamActionMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 20)
            }

            // Router MESH roaming quick control bar
            HStack(spacing: 14) {
                Label("主路由漫游策略", systemImage: "slider.horizontal.3")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)

                HStack(spacing: 4) {
                    Text("5GHz 阈值")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $filter.roam5G) {
                        Text("-72 dBm").tag(-72)
                        Text("-70 dBm").tag(-70)
                        Text("-68 dBm").tag(-68)
                        Text("-65 dBm").tag(-65)
                        Text("-62 dBm").tag(-62)
                        Text("-60 dBm").tag(-60)
                    }
                    .labelsHidden()
                    .frame(width: 96)
                }

                HStack(spacing: 4) {
                    Text("2.4GHz")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $filter.roam24G) {
                        Text("-65 dBm").tag(-65)
                        Text("-60 dBm").tag(-60)
                        Text("-55 dBm").tag(-55)
                    }
                    .labelsHidden()
                    .frame(width: 92)
                }

                Toggle("弱信号强制切换", isOn: $filter.forceKick)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.caption)

                Spacer()

                Button {
                    Task { await engine.emergencyClearBlacklist() }
                } label: {
                    Text("清空黑名单")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(engine.isUpdatingRoamConfig || !engine.config.routerSyncEnabled)
                .help("安全兜底：一键移除主路由所有黑名单规则并关闭黑名单拦截")

                Button {
                    Task {
                        await engine.applyRouterRoamConfig(
                            roam24G: filter.roam24G,
                            roam5G: filter.roam5G,
                            forceKick: filter.forceKick
                        )
                    }
                } label: {
                    Text(engine.isUpdatingRoamConfig ? "下发中…" : "下发至主路由")
                        .font(.caption.bold())
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(engine.isUpdatingRoamConfig || !engine.config.routerSyncEnabled)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.06), lineWidth: 1))
            .padding(.horizontal, 20)

            // Summary KPI strip
            if !allClients.isEmpty {
                let count5G = allClients.filter { $0.band == "5GHz" }.count
                let count24G = allClients.filter { $0.band == "2.4GHz" }.count
                let countWired = allClients.filter { $0.band == "有线" }.count
                let weakCount = engine.weakSignalClients.count

                HStack(spacing: 12) {
                    KPICard(title: "在线终端总数", value: "\(allClients.count) 台", subtitle: "来自主路由实时表", icon: "laptopcomputer.and.iphone", tint: .blue)
                    KPICard(title: "5GHz 高速频段", value: "\(count5G) 台", subtitle: "2.4GHz: \(count24G) 台 · 有线: \(countWired) 台", icon: "wifi", tint: .teal)
                    KPICard(title: "弱信号预警 (≤\(engine.config.weakSignalThresholdDbm)dBm)", value: "\(weakCount) 台", subtitle: weakCount == 0 ? "所有终端信号良好" : "建议检查对应房间节点", icon: "wifi.exclamationmark", tint: weakCount == 0 ? .green : .orange)
                    KPICard(title: "PoE 总供电", value: totalPoEWattageText, subtitle: "\(engine.routerTelemetry?.poePorts.count ?? 0) 个 2.5G PoE 口", icon: "bolt.fill", tint: .indigo)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
            }

            // Filter & Search bar
            HStack(spacing: 10) {
                TextField("搜索设备名 / IP / MAC / 节点…", text: $filter.searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)

                Picker("接入节点", selection: $filter.selectedAP) {
                    ForEach(availableAPs, id: \.self) { ap in
                        Text(ap).tag(ap)
                    }
                }
                .frame(width: 150)

                Picker("排序", selection: $filter.sortMode) {
                    ForEach(DeviceSortMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .frame(width: 165)

                Spacer()
                Text("显示 \(displayedClients.count) 台")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)

            // Device list
            if allClients.isEmpty {
                ContentUnavailableView(
                    engine.isSyncingRouter ? "正在从中兴主路由同步接入设备…" : "暂无设备连接数据",
                    systemImage: "wifi.router",
                    description: Text("请确认「配置与通知」中已启用中兴路由器同步并填写正确管理员密码。")
                )
            } else {
                List(displayedClients) { dev in
                    DeviceRowView(
                        device: dev,
                        weakThreshold: engine.config.weakSignalThresholdDbm,
                        isKicking: dev.isLocalMachine ? engine.isReselectingLocalWiFi : engine.kickingDeviceMACs.contains(dev.mac),
                        onForceRoam: {
                            Task { await engine.kickClientToRoam(dev) }
                        }
                    )
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
        .onAppear {
            if let target = nav.pendingAPFilter {
                filter.selectedAP = availableAPs.contains(target) ? target : "全部"
                nav.pendingAPFilter = nil
            }
            if !filter.roamLoadedFromRouter, let r = engine.routerTelemetry?.roamConfig {
                filter.roam24G = r.roam24G
                filter.roam5G = r.roam5G
                filter.forceKick = r.forceKickEnabled
                filter.roamLoadedFromRouter = true
            }
        }
    }

    private var totalPoEWattageText: String {
        guard let ports = engine.routerTelemetry?.poePorts, !ports.isEmpty else { return "--" }
        let sum = ports.compactMap { Double($0.watts) }.reduce(0, +)
        return String(format: "%.1f W", sum)
    }
}

struct DeviceRowView: View {
    let device: ConnectedDevice
    let weakThreshold: Int
    var isKicking: Bool = false
    var onForceRoam: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            // Device icon
            Image(systemName: deviceIcon)
                .font(.title3)
                .foregroundStyle(device.isLocalMachine ? Color.blue : Color.secondary)
                .frame(width: 28)

            // Name + vendor + IP/MAC
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(device.name)
                        .font(.subheadline.bold())
                        .lineLimit(1)
                    if device.isLocalMachine {
                        Text("本机")
                            .font(.caption2.bold())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.blue.opacity(0.16))
                            .foregroundStyle(.blue)
                            .clipShape(Capsule())
                    }
                    if !device.vendor.isEmpty {
                        Text(device.vendor)
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.12))
                            .foregroundStyle(.secondary)
                            .clipShape(Capsule())
                    }
                }
                HStack(spacing: 10) {
                    Text(device.ip)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Text(device.mac)
                        .font(.caption.monospaced())
                        .foregroundStyle(.tertiary)
                    Text("在线 \(device.onlineDurationText)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            // Parent AP badge
            Label(device.parentAP, systemImage: "wifi.router")
                .font(.caption.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(apTint.opacity(0.13))
                .foregroundStyle(apTint)
                .clipShape(Capsule())

            // Band badge
            Text(device.band)
                .font(.caption2.bold())
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(bandColor.opacity(0.14))
                .foregroundStyle(bandColor)
                .clipShape(Capsule())
                .frame(width: 56)

            // Signal strength bars + dBm
            HStack(spacing: 6) {
                SignalBarsView(bars: device.signalBars, color: rssiColor)
                if let rssi = device.rssiDbm {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("\(rssi) dBm")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(rssiColor)
                            .fixedSize(horizontal: true, vertical: false)
                        Text(device.signalQualityText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(minWidth: 74, alignment: .trailing)
                } else {
                    Text("有线直连")
                        .font(.caption.bold())
                        .foregroundStyle(.green)
                        .frame(minWidth: 74, alignment: .trailing)
                }
            }

            // Force Roam action button for wireless devices
            if device.rssiDbm != nil || device.isLocalMachine {
                let isWeak = (device.rssiDbm ?? 0) <= weakThreshold && device.rssiDbm != nil
                Button {
                    onForceRoam()
                } label: {
                    if isKicking {
                        HStack(spacing: 4) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("重选中")
                                .font(.caption2)
                        }
                    } else {
                        Label(device.isLocalMachine ? "重选节点" : "踢出重选", systemImage: "arrow.triangle.swap")
                            .font(.caption2.bold())
                    }
                }
                .buttonStyle(.bordered)
                .tint(isWeak ? .orange : .blue)
                .controlSize(.small)
                .disabled(isKicking)
                .help(device.isLocalMachine ? "断开并重连本机 Wi-Fi，强制扫描最近节点" : "通过主路由短暂踢出 4 秒并自动解封，迫使设备重选最近节点")
            } else {
                Spacer().frame(width: 78)
            }
        }
        .padding(.vertical, 4)
    }

    private var deviceIcon: String {
        let lower = (device.name + " " + device.deviceType + " " + device.vendor).lowercased()
        if lower.contains("iphone") || lower.contains("phone") || lower.contains("redmi") || lower.contains("mi") {
            return "iphone"
        }
        if lower.contains("ipad") || lower.contains("pad") {
            return "ipad"
        }
        if lower.contains("mac") || device.isLocalMachine {
            return "desktopcomputer"
        }
        if lower.contains("light") || lower.contains("mibt") || lower.contains("iot") {
            return "lightbulb"
        }
        return "laptopcomputer"
    }

    private var apTint: Color {
        let palette: [Color] = [.blue, .indigo, .purple, .teal, .cyan, .mint]
        let hash = device.parentAP.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return palette[abs(hash) % palette.count]
    }

    private var bandColor: Color {
        switch device.band {
        case "5GHz": return .blue
        case "2.4GHz": return .orange
        case "有线": return .green
        default: return .secondary
        }
    }

    private var rssiColor: Color {
        guard let rssi = device.rssiDbm else { return .green }
        if rssi > -62 { return .green }
        if rssi > weakThreshold { return .orange }
        return .red
    }
}

struct SignalBarsView: View {
    let bars: Int
    let color: Color

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...4, id: \.self) { idx in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(idx <= bars ? color : Color.secondary.opacity(0.22))
                    .frame(width: 3.5, height: CGFloat(4 + idx * 3))
            }
        }
        .frame(height: 17, alignment: .bottom)
    }
}

// MARK: - 2. Deep Audit Tab

struct DeepAuditTabView: View {
    @ObservedObject var engine: MonitorEngine

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("深度网络巡检")
                            .font(.title2.bold())
                        Text("每 \(engine.config.deepIntervalMinutes) 分钟自动执行：PPPoE MTU 1492 校验、多路 DNS 测速、本机无线/IPv6 体检")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await engine.runDeepAudit() }
                    } label: {
                        Label(engine.isRunningDeepAudit ? "巡检中…" : "立即深度巡检", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(engine.isRunningDeepAudit)
                }

                if let audit = engine.latestAudit {
                    // Diagnosis summary notes
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("巡检结论")
                                .font(.headline)
                            Spacer()
                            Text("执行时间：\(AlertManager.formatTime(audit.timestamp))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(audit.summaryNotes, id: \.self) { note in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: note.contains("警告") || note.contains("偏弱") || note.contains("偏慢") ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                                    .foregroundStyle(note.contains("警告") || note.contains("偏弱") || note.contains("偏慢") ? .orange : .green)
                                Text(note)
                                    .font(.subheadline)
                            }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                    // Two-column detail: MTU & Interface + DNS Chart
                    HStack(alignment: .top, spacing: 14) {
                        // Left: MTU + Wi-Fi / Interface
                        VStack(alignment: .leading, spacing: 10) {
                            Text("链路与本机网卡体检")
                                .font(.headline)
                            Divider()
                            AuditRow(label: "路径 MTU 1492", value: audit.mtuPassed1492 ? "通过 (1492)" : "未通过 (实测 \(audit.detectedMaxMTU.map(String.init) ?? "未知"))", ok: audit.mtuPassed1492)
                            AuditRow(label: "活跃网卡", value: "\(audit.wifi.interfaceName) (\(audit.wifi.isWiFi ? "Wi-Fi" : "有线以太网"))", ok: true)
                            AuditRow(label: "公网 IPv6", value: audit.wifi.hasGlobalIPv6 ? (audit.wifi.ipv6Prefix ?? "已获取") : "未获取", ok: audit.wifi.hasGlobalIPv6)
                            if audit.wifi.isWiFi {
                                AuditRow(label: "Wi-Fi 制式", value: audit.wifi.phyMode ?? "--", ok: true)
                                AuditRow(label: "信道与频宽", value: audit.wifi.channel ?? "--", ok: true)
                                if let rssi = audit.wifi.rssiDbm {
                                    let snrStr = audit.wifi.snrDb.map { " (SNR \($0) dB)" } ?? ""
                                    AuditRow(label: "信号强度 RSSI", value: "\(rssi) dBm\(snrStr)", ok: rssi > -70)
                                }
                                if let tx = audit.wifi.txRateMbps {
                                    let mcs = audit.wifi.mcsIndex.map { " · MCS \($0)" } ?? ""
                                    AuditRow(label: "协商速率", value: "\(tx) Mbps\(mcs)", ok: tx >= 300)
                                }
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 10))

                        // Right: DNS Comparison Bar Chart
                        VStack(alignment: .leading, spacing: 10) {
                            Text("DNS 解析耗时对比 (ms)")
                                .font(.headline)
                            Divider()
                            Chart(audit.dnsResults) { item in
                                BarMark(
                                    x: .value("耗时 (ms)", item.latencyMs ?? 0),
                                    y: .value("服务器", item.label)
                                )
                                .foregroundStyle(item.ok ? Color.blue.gradient : Color.red.gradient)
                                .annotation(position: .trailing) {
                                    Text(item.latencyMs.map { "\(Int($0)) ms" } ?? "超时")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(height: 170)

                            ForEach(audit.dnsResults, id: \.server) { item in
                                HStack {
                                    Text(item.label)
                                        .font(.caption)
                                    Text("(\(item.server))")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(item.latencyMs.map { "\(Int($0)) ms" } ?? "超时")
                                        .font(.caption.monospaced().bold())
                                        .foregroundStyle(item.ok ? Color.primary : Color.red)
                                }
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                } else {
                    ContentUnavailableView("正在等待首次深度巡检完成…", systemImage: "stethoscope")
                        .frame(height: 260)
                }
            }
            .padding(20)
        }
    }
}

struct AuditRow: View {
    let label: String
    let value: String
    let ok: Bool

    var body: some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                .foregroundStyle(ok ? Color.primary : Color.orange)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

// MARK: - 3. Events Tab

@MainActor
final class EventsFilterState: ObservableObject {
    @Published var filterSeverity: AlertSeverity? = nil
}

struct EventsTabView: View {
    @ObservedObject var engine: MonitorEngine
    @StateObject private var state = EventsFilterState()

    private var filtered: [AlertEvent] {
        guard let sev = state.filterSeverity else { return engine.events }
        return engine.events.filter { $0.severity == sev }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("告警与事件日志")
                    .font(.title2.bold())
                Spacer()
                Picker("级别", selection: $state.filterSeverity) {
                    Text("全部").tag(AlertSeverity?.none)
                    Text("严重").tag(AlertSeverity?.some(.critical))
                    Text("警告").tag(AlertSeverity?.some(.warning))
                    Text("恢复/信息").tag(AlertSeverity?.some(.info))
                }
                .pickerStyle(.segmented)
                .frame(width: 260)

                Button("清空日志", role: .destructive) {
                    engine.clearEvents()
                }
                .disabled(engine.events.isEmpty)
            }
            .padding([.horizontal, .top], 20)

            if filtered.isEmpty {
                ContentUnavailableView("暂无告警记录", systemImage: "checkmark.shield", description: Text("全屋网络运行平稳，一旦发生节点掉线、ARP 冲突或 MTU 退化将自动记入此处。"))
            } else {
                List(filtered) { evt in
                    HStack(alignment: .top, spacing: 10) {
                        Circle()
                            .fill(evt.severity.color)
                            .frame(width: 9, height: 9)
                            .padding(.top, 5)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text("[\(evt.category)] \(evt.title)")
                                    .font(.subheadline.bold())
                                Spacer()
                                Text(AlertManager.formatTime(evt.timestamp))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Text(evt.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
}

// MARK: - 4. Settings Tab

@MainActor
final class SettingsFormState: ObservableObject {
    @Published var draft: AppConfig = AppConfig()
    @Published var pushTestStatus: String = ""
    @Published var isTestingPush: Bool = false
    @Published var feishuChats: [FeishuChatItem] = []
    @Published var isLoadingChats: Bool = false
    @Published var newNodeName: String = ""
    @Published var newNodeHost: String = ""
    @Published var newNodeMAC: String = ""
    @Published var newNodeRole: NodeRole = .meshAP
}

struct SettingsTabView: View {
    @ObservedObject var engine: MonitorEngine
    @StateObject private var form = SettingsFormState()

    var body: some View {
        Form {
            Section("巡检频率与自启动") {
                Picker("基础连通 / ARP 监测间隔", selection: $form.draft.fastIntervalSeconds) {
                    Text("5 秒（高频排查）").tag(5)
                    Text("15 秒（均衡推荐）").tag(15)
                    Text("30 秒").tag(30)
                    Text("60 秒（超低开销）").tag(60)
                }
                Picker("深度巡检间隔（MTU / DNS / Wi-Fi）", selection: $form.draft.deepIntervalMinutes) {
                    Text("5 分钟").tag(5)
                    Text("10 分钟（均衡推荐）").tag(10)
                    Text("30 分钟").tag(30)
                    Text("60 分钟").tag(60)
                }
                Toggle("随 Mac mini 开机自动启动（LaunchAgent）", isOn: Binding(
                    get: { engine.launchAtLogin },
                    set: { engine.setLaunchAtLogin($0) }
                ))
            }

            Section("中兴主路由设备与信号同步") {
                Toggle("自动拉取全屋在线设备、信号强度与 PoE 功耗", isOn: $form.draft.routerSyncEnabled)
                LabeledContent("路由器管理地址") {
                    TextField("", text: $form.draft.routerHost, prompt: Text("例如 http://192.168.5.1 或留空沿用网关 IP"))
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 340)
                }
                .disabled(!form.draft.routerSyncEnabled)
                LabeledContent("管理账号") {
                    TextField("", text: $form.draft.routerUsername, prompt: Text("默认 admin"))
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 200)
                }
                .disabled(!form.draft.routerSyncEnabled)
                LabeledContent("路由器管理密码") {
                    SecureField("", text: $form.draft.routerPassword, prompt: Text("输入主路由管理密码"))
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 320)
                }
                .disabled(!form.draft.routerSyncEnabled)
                Picker("同步间隔", selection: $form.draft.routerSyncIntervalSeconds) {
                    Text("15 秒").tag(15)
                    Text("30 秒（推荐）").tag(30)
                    Text("60 秒").tag(60)
                    Text("120 秒").tag(120)
                }
                .disabled(!form.draft.routerSyncEnabled)
                Stepper("弱信号高亮阈值：\(form.draft.weakSignalThresholdDbm) dBm", value: $form.draft.weakSignalThresholdDbm, in: -85 ... -55, step: 1)
                Toggle("终端持续弱信号自动提醒（发桌面 / 飞书通知，不自动踢出）", isOn: $form.draft.weakSignalAlertEnabled)
                if form.draft.weakSignalAlertEnabled {
                    Stepper("弱信号告警阈值：\(form.draft.weakSignalAlertDbm) dBm", value: $form.draft.weakSignalAlertDbm, in: -92 ... -65, step: 1)
                    Stepper("持续时长触发：\(form.draft.weakSignalAlertMinutes) 分钟", value: $form.draft.weakSignalAlertMinutes, in: 1 ... 30, step: 1)
                }
                HStack(spacing: 10) {
                    Button("立即测试同步") {
                        engine.saveConfig(form.draft)
                    }
                    .disabled(!form.draft.routerSyncEnabled)

                    Button("自动导入全部副路由节点") {
                        Task {
                            let host = AppConfig.normalizeRouterHost(form.draft.routerHost.isEmpty ? form.draft.gatewayIP : form.draft.routerHost)
                            let res = await ZTERouterClient.fetchTelemetry(
                                gatewayIP: host,
                                username: form.draft.routerUsername,
                                password: form.draft.routerPassword
                            )
                            if case .success(let t) = res {
                                form.draft.nodes = engine.buildNodesFromDiscovery(
                                    gatewayIP: form.draft.gatewayIP,
                                    gatewayMAC: form.draft.expectedGatewayMAC,
                                    telemetry: t
                                )
                                engine.saveConfig(form.draft)
                            }
                        }
                    }
                    .disabled(!form.draft.routerSyncEnabled || form.draft.routerPassword.isEmpty)

                    Text(engine.routerSyncStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("网关 ARP 冲突哨兵") {
                LabeledContent("主路由网关 IP") {
                    TextField("", text: $form.draft.gatewayIP, prompt: Text("例如 192.168.1.1"))
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260)
                }
                LabeledContent("主路由预期 MAC") {
                    TextField("", text: $form.draft.expectedGatewayMAC, prompt: Text("例如 aa:bb:cc:dd:ee:ff"))
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260)
                }
                Button("自动识别本机当前网关与 MAC") {
                    Task {
                        let (gw, mac) = await engine.detectCurrentNetwork()
                        if let gw { form.draft.gatewayIP = gw }
                        if let mac { form.draft.expectedGatewayMAC = mac }
                    }
                }
                Stepper("告警防刷屏冷却：\(form.draft.alertCooldownSeconds) 秒", value: $form.draft.alertCooldownSeconds, in: 30...3600, step: 30)
            }

            Section("桌面通知与飞书 / Webhook 推送") {
                Toggle("启用 macOS 原生桌面通知", isOn: $form.draft.desktopNotificationsEnabled)
                Button("发送测试桌面通知") {
                    AlertManager.shared.requestNotificationPermission()
                    AlertManager.shared.sendDesktopNotification(
                        title: "HomeNetWatch 测试通知",
                        body: "家庭网络巡检告警通道工作正常（主路由 \(form.draft.gatewayIP)）。"
                    )
                }

                Picker("远程告警推送方式", selection: $form.draft.pushChannelMode) {
                    ForEach(PushChannelMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                if form.draft.pushChannelMode == .feishuApp {
                    LabeledContent("飞书 App ID") {
                        TextField("", text: $form.draft.feishuAppId, prompt: Text("cli_xxxxxxxxxxxxxxxx"))
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 360)
                    }
                    LabeledContent("飞书 App Secret") {
                        SecureField("", text: $form.draft.feishuAppSecret, prompt: Text("输入飞书自建应用 App Secret"))
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 360)
                    }
                    Picker("消息接收类型", selection: $form.draft.feishuReceiveIdType) {
                        ForEach(FeishuReceiveIdType.allCases) { t in
                            Text(t.displayName).tag(t)
                        }
                    }
                    LabeledContent("接收者 ID") {
                        TextField("", text: $form.draft.feishuReceiveId, prompt: Text(receiveIdPlaceholder))
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 360)
                    }

                    // Convenient helper: fetch chats the bot is in
                    HStack(spacing: 10) {
                        Button(form.isLoadingChats ? "拉取中…" : "一键拉取机器人所在群") {
                            form.isLoadingChats = true
                            form.pushTestStatus = ""
                            let aid = form.draft.feishuAppId
                            let sec = form.draft.feishuAppSecret
                            Task {
                                let res = await AlertManager.shared.fetchFeishuChats(appId: aid, appSecret: sec)
                                form.isLoadingChats = false
                                switch res {
                                case .success(let chats):
                                    form.feishuChats = chats
                                    if chats.isEmpty {
                                        form.pushTestStatus = "✗ 机器人尚未加入任何群，请先将应用机器人拉入群聊（或直接填个人 open_id）"
                                    } else {
                                        form.pushTestStatus = "✓ 已拉取 \(chats.count) 个群，请在右侧选择自动填入"
                                    }
                                case .failure(let err):
                                    form.pushTestStatus = "✗ \(err.localizedDescription)"
                                }
                            }
                        }
                        .disabled(form.isLoadingChats || form.draft.feishuAppId.isEmpty || form.draft.feishuAppSecret.isEmpty)

                        if !form.feishuChats.isEmpty {
                            Menu("选择群并填入 chat_id") {
                                ForEach(form.feishuChats) { chat in
                                    Button("\(chat.name) (\(chat.chatId.prefix(10))…)") {
                                        form.draft.feishuReceiveIdType = .chatId
                                        form.draft.feishuReceiveId = chat.chatId
                                    }
                                }
                            }
                        }
                    }

                    HStack(spacing: 10) {
                        Button(form.isTestingPush ? "发送中…" : "发送飞书测试卡片") {
                            form.isTestingPush = true
                            form.pushTestStatus = "正在鉴权并发送…"
                            let cfg = form.draft
                            Task {
                                let (ok, msg) = await AlertManager.shared.sendFeishuAppMessage(
                                    appId: cfg.feishuAppId,
                                    appSecret: cfg.feishuAppSecret,
                                    receiveIdType: cfg.feishuReceiveIdType,
                                    receiveId: cfg.feishuReceiveId,
                                    title: "飞书应用机器人连通测试",
                                    detail: "Mac mini 家庭网络监控巡检告警通道已打通（网关 \(cfg.gatewayIP)）。",
                                    severity: .info
                                )
                                form.isTestingPush = false
                                form.pushTestStatus = ok ? "✓ \(msg)" : "✗ \(msg)"
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(form.isTestingPush || form.draft.feishuAppId.isEmpty || form.draft.feishuAppSecret.isEmpty || form.draft.feishuReceiveId.isEmpty)

                        if !form.pushTestStatus.isEmpty {
                            Text(form.pushTestStatus)
                                .font(.caption)
                                .foregroundStyle(form.pushTestStatus.hasPrefix("✓") ? Color.green : Color.red)
                                .textSelection(.enabled)
                        }
                    }
                    Text("提示：需确保飞书应用已开通「机器人」能力与「以应用身份发消息 (im:message:send_as_bot)」权限；如发群聊请先把机器人拉进目标群。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if form.draft.pushChannelMode == .webhook {
                    LabeledContent("Webhook 地址") {
                        TextField("", text: $form.draft.webhookURL, prompt: Text("粘贴飞书 / 企微 / 钉钉 Webhook 完整链接"))
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 420)
                    }
                    LabeledContent("签名密钥（可选）") {
                        SecureField("", text: $form.draft.webhookSecret, prompt: Text("若飞书群机器人开启了签名校验，填此处"))
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 360)
                    }
                    HStack(spacing: 10) {
                        Button(form.isTestingPush ? "发送中…" : "发送测试 Webhook") {
                            form.isTestingPush = true
                            form.pushTestStatus = "发送中…"
                            let url = form.draft.webhookURL
                            let sec = form.draft.webhookSecret
                            Task {
                                let (ok, msg) = await AlertManager.shared.sendWebhook(
                                    urlString: url,
                                    secret: sec,
                                    title: "Webhook 连通性测试",
                                    detail: "来自 Mac mini 的 HomeNetWatch 家庭网络监控告警测试。",
                                    severity: .info
                                )
                                form.isTestingPush = false
                                form.pushTestStatus = ok ? "✓ \(msg)" : "✗ \(msg)"
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(form.isTestingPush || form.draft.webhookURL.trimmingCharacters(in: .whitespaces).isEmpty)

                        if !form.pushTestStatus.isEmpty {
                            Text(form.pushTestStatus)
                                .font(.caption)
                                .foregroundStyle(form.pushTestStatus.hasPrefix("✓") ? Color.green : Color.red)
                                .textSelection(.enabled)
                        }
                    }
                }
            }

            Section("监控节点列表") {
                ForEach($form.draft.nodes) { $node in
                    HStack(spacing: 8) {
                        Toggle("", isOn: $node.enabled)
                            .labelsHidden()
                        TextField("名称", text: $node.name)
                            .frame(width: 150)
                        TextField("IP / 域名", text: $node.host)
                            .frame(width: 130)
                        TextField("预期 MAC（可选）", text: $node.expectedMAC)
                        Picker("", selection: $node.role) {
                            ForEach(NodeRole.allCases) { r in
                                Text(r.rawValue).tag(r)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 95)

                        Button(role: .destructive) {
                            form.draft.nodes.removeAll { $0.id == node.id }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                }

                HStack(spacing: 8) {
                    TextField("新节点名称", text: $form.newNodeName)
                        .frame(width: 140)
                    TextField("IP 地址", text: $form.newNodeHost)
                        .frame(width: 120)
                    TextField("MAC（可选）", text: $form.newNodeMAC)
                    Picker("", selection: $form.newNodeRole) {
                        ForEach(NodeRole.allCases) { r in
                            Text(r.rawValue).tag(r)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 95)
                    Button("添加") {
                        guard !form.newNodeName.isEmpty, !form.newNodeHost.isEmpty else { return }
                        form.draft.nodes.append(MonitoredNode(name: form.newNodeName, host: form.newNodeHost, expectedMAC: form.newNodeMAC, role: form.newNodeRole))
                        form.newNodeName = ""
                        form.newNodeHost = ""
                        form.newNodeMAC = ""
                    }
                    .disabled(form.newNodeName.isEmpty || form.newNodeHost.isEmpty)
                }
            }

            Section {
                HStack {
                    Button("打开快速配置向导") {
                        AppDelegate.shared?.showOnboardingWindow(engine: engine)
                    }
                    Button("恢复默认配置") {
                        form.draft = AppConfig()
                    }
                    Spacer()
                    Button("保存并立即生效") {
                        engine.saveConfig(form.draft)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            form.draft = engine.config
        }
    }

    private var receiveIdPlaceholder: String {
        switch form.draft.feishuReceiveIdType {
        case .openId: return "例如 ou_xxxxxxxxxxxxxxxx"
        case .chatId: return "例如 oc_xxxxxxxxxxxxxxxx（也可点下方一键拉取）"
        case .userId: return "输入飞书 user_id"
        case .email: return "例如 name@company.com"
        }
    }
}
