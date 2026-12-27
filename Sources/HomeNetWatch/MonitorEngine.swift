import Foundation
import SwiftUI
import AppKit

@MainActor
final class MonitorEngine: ObservableObject {
    @Published var config: AppConfig
    @Published var nodeStatuses: [NodeStatus] = []
    @Published var arpGuard: ARPGuardResult?
    @Published var latencyHistory: [LatencySample] = []
    @Published var latestAudit: DeepAuditResult?
    @Published var routerTelemetry: RouterTelemetry?
    @Published var routerSyncStatus: String = "等待同步…"
    @Published var isSyncingRouter: Bool = false
    @Published var isReselectingLocalWiFi: Bool = false
    @Published var isUpdatingRoamConfig: Bool = false
    @Published var kickingDeviceMACs: Set<String> = []
    @Published var roamActionMessage: String? = nil
    @Published var events: [AlertEvent] = []
    @Published var isPaused: Bool = false
    @Published var isRunningFastCheck: Bool = false
    @Published var isRunningDeepAudit: Bool = false
    @Published var launchAtLogin: Bool = LaunchAgentManager.isEnabled
    @Published var lastFastCheckAt: Date?

    private var fastTask: Task<Void, Never>?
    private var deepTask: Task<Void, Never>?
    private var routerTask: Task<Void, Never>?
    private var failureCounts: [UUID: Int] = [:]
    private var alertedOfflineNodes: Set<UUID> = []
    private var weakSignalStartTimes: [String: Date] = [:]
    private var wasARPConflict: Bool = false
    private var lastMTUPassed: Bool = true
    private var isSystemSleeping: Bool = false
    private var wakeQuietUntil: Date = .distantPast
    private var currentChartSegment: Int = 0
    private var lastSampleTimestamp: Date? = nil
    private var lastLoopWallClock: Date = Date()
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    init() {
        let loaded = ConfigStore.shared.loadConfig()
        self.config = loaded
        self.events = ConfigStore.shared.loadEvents()
        self.nodeStatuses = loaded.nodes.filter(\.enabled).map {
            NodeStatus(
                node: $0,
                isOnline: true,
                avgLatencyMs: nil,
                jitterMs: nil,
                packetLossPercent: 0,
                observedMAC: nil,
                consecutiveFailures: 0,
                lastCheckedAt: Date(),
                lastError: nil
            )
        }
        AlertManager.shared.requestNotificationPermission()
        registerSleepWakeObservers()
        startLoops()
    }

    private func registerSleepWakeObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        sleepObserver = nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isSystemSleeping = true
                self.currentChartSegment += 1
            }
        }
        wakeObserver = nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isSystemSleeping = false
                self.wakeQuietUntil = Date().addingTimeInterval(15)
                self.currentChartSegment += 1
            }
        }
    }

    private var isInSleepOrWakeQuietWindow: Bool {
        isSystemSleeping || Date() < wakeQuietUntil
    }

    var overallHealth: HealthLevel {
        if let arp = arpGuard, arp.isConflict { return .critical }
        if nodeStatuses.isEmpty { return .unknown }
        if nodeStatuses.contains(where: { !$0.isOnline }) { return .critical }
        if let audit = latestAudit, !audit.mtuPassed1492 { return .warning }
        if nodeStatuses.contains(where: { $0.health == .warning }) { return .warning }
        if lastFastCheckAt == nil { return .unknown }
        return .healthy
    }

    var gatewayLatencyText: String {
        if let arp = arpGuard, arp.isConflict { return "ARP冲突!" }
        if let gw = nodeStatuses.first(where: { $0.node.role == .gateway }) {
            if !gw.isOnline { return "离线" }
            if let ms = gw.avgLatencyMs {
                return String(format: "%.0fms", ms)
            }
        }
        return "--"
    }

    var onlineNodeCount: Int {
        nodeStatuses.filter(\.isOnline).count
    }

    func startLoops() {
        stopLoops()
        lastLoopWallClock = Date()
        fastTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let interval = max(3, self.config.fastIntervalSeconds)
                let wallNow = Date()
                // Detect DarkWake / system sleep clock jump even if workspace notification was deferred
                let gapThreshold = Double(max(75, interval * 4))
                if wallNow.timeIntervalSince(self.lastLoopWallClock) > gapThreshold {
                    self.currentChartSegment += 1
                    self.wakeQuietUntil = wallNow.addingTimeInterval(15)
                }
                self.lastLoopWallClock = wallNow

                if !self.isPaused && !self.isInSleepOrWakeQuietWindow {
                    await self.runFastCheck()
                }
                try? await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
            }
        }
        deepTask = Task { [weak self] in
            guard let self else { return }
            // Wait 2s after launch so fast check populates first
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            while !Task.isCancelled {
                if !self.isPaused && !self.isInSleepOrWakeQuietWindow {
                    await self.runDeepAudit()
                }
                let mins = max(1, self.config.deepIntervalMinutes)
                try? await Task.sleep(nanoseconds: UInt64(mins) * 60 * 1_000_000_000)
            }
        }
        routerTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            while !Task.isCancelled {
                if !self.isPaused && self.config.routerSyncEnabled && !self.isInSleepOrWakeQuietWindow {
                    await self.syncRouterTelemetry()
                }
                let sec = max(15, self.config.routerSyncIntervalSeconds)
                try? await Task.sleep(nanoseconds: UInt64(sec) * 1_000_000_000)
            }
        }
    }

    func stopLoops() {
        fastTask?.cancel()
        deepTask?.cancel()
        routerTask?.cancel()
        fastTask = nil
        deepTask = nil
        routerTask = nil
    }

    func detectCurrentNetwork() async -> (gatewayIP: String?, gatewayMAC: String?) {
        let route = await NetworkProber.fetchDefaultRoute()
        guard let gw = route.gateway, !gw.isEmpty else { return (nil, nil) }
        _ = await NetworkProber.ping(host: gw, isIPv6: false, count: 1)
        let arp = await NetworkProber.fetchARPTable()
        return (gw, arp[gw])
    }

    func buildNodesFromDiscovery(gatewayIP: String, gatewayMAC: String, telemetry: RouterTelemetry?) -> [MonitoredNode] {
        var list: [MonitoredNode] = []
        let gwTitle = telemetry?.routerModel.isEmpty == false ? telemetry!.routerModel : "主路由 (Gateway)"
        list.append(MonitoredNode(name: gwTitle, host: gatewayIP, expectedMAC: gatewayMAC, role: .gateway))

        if let meshes = telemetry?.meshNodes, !meshes.isEmpty {
            var seenMACs: Set<String> = []
            for m in meshes {
                let ip = m.ip.isEmpty || m.ip == gatewayIP ? "" : m.ip
                if !m.mac.isEmpty && seenMACs.contains(m.mac) { continue }
                if !m.mac.isEmpty { seenMACs.insert(m.mac) }
                let hostVal = ip.isEmpty ? m.ip : ip
                guard !hostVal.isEmpty else { continue }
                list.append(MonitoredNode(
                    name: "\(m.name) · 副路由",
                    host: hostVal,
                    expectedMAC: m.mac,
                    role: .meshAP
                ))
            }
        }

        // Always append standard WAN probes
        list.append(MonitoredNode(name: "阿里 DNS (IPv4)", host: "223.5.5.5", role: .wanIPv4))
        list.append(MonitoredNode(name: "腾讯 DNSPod", host: "119.29.29.29", role: .wanIPv4))
        list.append(MonitoredNode(name: "阿里 IPv6", host: "2400:3200::1", role: .wanIPv6))
        return list
    }

    func saveConfig(_ newConfig: AppConfig) {
        var cfg = newConfig
        cfg.hasCompletedOnboarding = true
        cfg.routerHost = AppConfig.normalizeRouterHost(cfg.routerHost)
        let intervalChanged = cfg.fastIntervalSeconds != config.fastIntervalSeconds
            || cfg.deepIntervalMinutes != config.deepIntervalMinutes
            || cfg.routerSyncIntervalSeconds != config.routerSyncIntervalSeconds
            || cfg.routerSyncEnabled != config.routerSyncEnabled
        self.config = cfg
        ConfigStore.shared.saveConfig(cfg)
        if intervalChanged {
            startLoops()
        }
        Task {
            await runFastCheck()
            if cfg.routerSyncEnabled {
                await syncRouterTelemetry()
            }
        }
    }

    func syncRouterTelemetry() async {
        // Never collide with an active router write session (kick / roam update) because ZTE only allows 1 admin session at a time!
        guard !isSyncingRouter && kickingDeviceMACs.isEmpty && !isUpdatingRoamConfig else { return }
        guard config.routerSyncEnabled else {
            routerSyncStatus = "已关闭自动同步"
            return
        }
        // Skip silently if Mac is currently not on the home network
        if let arp = arpGuard, !arp.isHomeNetwork {
            routerSyncStatus = "当前不在家庭网络，跳过同步"
            return
        }
        isSyncingRouter = true
        defer { isSyncingRouter = false }

        let result = await ZTERouterClient.fetchTelemetry(
            gatewayIP: config.effectiveRouterHost,
            username: config.routerUsername,
            password: config.routerPassword
        )
        switch result {
        case .success(let telemetry):
            self.routerTelemetry = telemetry
            self.routerSyncStatus = "已同步 · \(telemetry.clients.count) 台在线设备 (\(AlertManager.formatTime(telemetry.fetchedAt).suffix(8)))"
            evaluateSustainedWeakSignals(clients: telemetry.clients)
        case .failure(let err):
            self.routerSyncStatus = err.localizedDescription
        }
    }

    private func evaluateSustainedWeakSignals(clients: [ConnectedDevice]) {
        guard config.weakSignalAlertEnabled else {
            weakSignalStartTimes.removeAll()
            return
        }
        let now = Date()
        let threshold = config.weakSignalAlertDbm
        let requiredSeconds = Double(max(1, config.weakSignalAlertMinutes) * 60)
        var currentlyWeakMACs: Set<String> = []

        for dev in clients {
            guard let rssi = dev.rssiDbm, !dev.mac.isEmpty else { continue }
            if rssi <= threshold {
                currentlyWeakMACs.insert(dev.mac)
                if let started = weakSignalStartTimes[dev.mac] {
                    if now.timeIntervalSince(started) >= requiredSeconds {
                        triggerAlert(
                            key: "weak-signal-\(dev.mac)",
                            severity: .warning,
                            category: "长期弱信号",
                            title: "\(dev.name) 持续弱信号 (\(rssi) dBm)",
                            detail: "设备 \(dev.name) (\(dev.ip)) 已持续超过 \(config.weakSignalAlertMinutes) 分钟以 \(rssi) dBm 粘连在「\(dev.parentAP)」节点，可在 HomeNetWatch「接入设备」点击「踢出重选」切换至近端节点。"
                        )
                    }
                } else {
                    weakSignalStartTimes[dev.mac] = now
                }
            }
        }
        // Reset streak for recovered or offline devices
        weakSignalStartTimes = weakSignalStartTimes.filter { currentlyWeakMACs.contains($0.key) }
    }

    func reselectLocalWiFi() async {
        guard !isReselectingLocalWiFi else { return }
        isReselectingLocalWiFi = true
        roamActionMessage = "正在断开并重连本机 Mac mini Wi-Fi，强制扫描最近节点…"
        defer { isReselectingLocalWiFi = false }

        let (ok, msg) = await NetworkProber.reselectLocalWiFi()
        roamActionMessage = ok ? "✓ \(msg)" : "✗ \(msg)"
        appendEvent(
            severity: .info,
            category: "漫游重选",
            title: ok ? "已执行本机 Wi-Fi 强制重选节点" : "本机 Wi-Fi 重选失败",
            detail: msg,
            notify: false
        )
        if ok {
            await runFastCheck()
            await syncRouterTelemetry()
            await runDeepAudit()
        }
    }

    func kickClientToRoam(_ device: ConnectedDevice) async {
        if device.isLocalMachine {
            await reselectLocalWiFi()
            return
        }
        guard !device.mac.isEmpty, !kickingDeviceMACs.contains(device.mac) else { return }
        // Wait briefly if a background telemetry poll is mid-flight so we never collide on ZTE's single admin session
        var waited = 0
        while isSyncingRouter && waited < 15 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            waited += 1
        }
        kickingDeviceMACs.insert(device.mac)
        roamActionMessage = "正在临时启用黑名单对「\(device.name)」发送真踢断（约 5 秒后自动解封并还原）…"
        defer { kickingDeviceMACs.remove(device.mac) }

        let (ok, msg) = await ZTERouterClient.kickDeviceToRoam(
            gatewayIP: config.effectiveRouterHost,
            username: config.routerUsername,
            password: config.routerPassword,
            targetMAC: device.mac,
            holdSeconds: 5.0
        )
        roamActionMessage = ok ? "✓ \(device.name)：\(msg)" : "✗ \(device.name)：\(msg)"
        appendEvent(
            severity: ok ? .info : .warning,
            category: "强制漂移",
            title: ok ? "已触发「\(device.name)」踢出重选节点" : "「\(device.name)」踢出重选异常",
            detail: "原接入节点：\(device.parentAP)（\(device.rssiDbm.map { "\($0) dBm" } ?? "无线")）。\(msg)",
            notify: false
        )
        if ok {
            // Release kick lock before syncing telemetry after reconnect
            kickingDeviceMACs.remove(device.mac)
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            await syncRouterTelemetry()
        }
    }

    func emergencyClearBlacklist() async {
        guard !isUpdatingRoamConfig else { return }
        isUpdatingRoamConfig = true
        roamActionMessage = "正在清空主路由全部黑名单规则并关闭黑名单拦截…"
        defer { isUpdatingRoamConfig = false }

        let (ok, msg) = await ZTERouterClient.clearAllBlacklist(
            gatewayIP: config.effectiveRouterHost,
            username: config.routerUsername,
            password: config.routerPassword
        )
        roamActionMessage = ok ? "✓ \(msg)" : "✗ \(msg)"
        appendEvent(
            severity: ok ? .info : .warning,
            category: "安全解封",
            title: ok ? "已清空主路由黑名单" : "清空黑名单失败",
            detail: msg,
            notify: false
        )
    }

    func applyRouterRoamConfig(roam24G: Int, roam5G: Int, forceKick: Bool) async {
        guard !isUpdatingRoamConfig else { return }
        isUpdatingRoamConfig = true
        roamActionMessage = "正在向中兴主路由下发 MESH 漫游参数…"
        defer { isUpdatingRoamConfig = false }

        let cfg = MeshRoamConfig(roam24G: roam24G, roam5G: roam5G, forceKickEnabled: forceKick)
        let (ok, msg) = await ZTERouterClient.updateMeshRoamConfig(
            gatewayIP: config.effectiveRouterHost,
            username: config.routerUsername,
            password: config.routerPassword,
            config: cfg
        )
        roamActionMessage = ok ? "✓ \(msg)" : "✗ \(msg)"
        appendEvent(
            severity: ok ? .info : .warning,
            category: "漫游配置",
            title: ok ? "已更新主路由 MESH 漫游阈值" : "更新主路由漫游阈值失败",
            detail: msg,
            notify: false
        )
        if ok {
            await syncRouterTelemetry()
        }
    }

    func clientCount(forNode node: MonitoredNode) -> Int? {
        guard let clients = routerTelemetry?.clients else { return nil }
        let normNodeMAC = MACNormalizer.normalize(node.expectedMAC)
        if let normNodeMAC, !normNodeMAC.isEmpty {
            return clients.filter { $0.parentMAC == normNodeMAC }.count
        }
        return clients.filter { node.name.contains($0.parentAP) || $0.parentAP.contains(node.name) }.count
    }

    func poeInfo(forNode node: MonitoredNode) -> PoEPortInfo? {
        guard let telemetry = routerTelemetry else { return nil }
        let normNodeMAC = MACNormalizer.normalize(node.expectedMAC)
        if let mesh = telemetry.meshNodes.first(where: { (!($0.mac.isEmpty) && $0.mac == normNodeMAC) || node.name.contains($0.name) }) {
            let port = mesh.lanPort.uppercased()
            return telemetry.poePorts.first(where: { $0.portName.uppercased() == port })
        }
        return nil
    }

    var weakSignalClients: [ConnectedDevice] {
        guard let clients = routerTelemetry?.clients else { return [] }
        let threshold = config.weakSignalThresholdDbm
        return clients.filter { ($0.rssiDbm ?? 0) <= threshold && $0.rssiDbm != nil }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAgentManager.setEnabled(enabled)
            self.launchAtLogin = LaunchAgentManager.isEnabled
            appendEvent(
                severity: .info,
                category: "系统",
                title: enabled ? "已开启开机自启动" : "已关闭开机自启动",
                detail: "LaunchAgent: \(LaunchAgentManager.plistURL.path)",
                notify: false
            )
        } catch {
            self.launchAtLogin = LaunchAgentManager.isEnabled
            appendEvent(
                severity: .warning,
                category: "系统",
                title: "开机自启动设置失败",
                detail: error.localizedDescription,
                notify: false
            )
        }
    }

    func runFastCheck() async {
        guard !isRunningFastCheck else { return }
        isRunningFastCheck = true
        defer { isRunningFastCheck = false }

        let currentConfig = self.config
        let activeNodes = currentConfig.nodes.filter(\.enabled)

        // 1. Concurrent pings for all enabled nodes + default route check
        let routeInfo = await NetworkProber.fetchDefaultRoute()
        let pingResults: [(MonitoredNode, NetworkProber.PingMetrics)] = await withTaskGroup(of: (Int, MonitoredNode, NetworkProber.PingMetrics).self) { group in
            for (idx, node) in activeNodes.enumerated() {
                group.addTask {
                    let metrics = await NetworkProber.ping(host: node.host, isIPv6: node.role.isIPv6, count: 3)
                    return (idx, node, metrics)
                }
            }
            var collected: [(Int, MonitoredNode, NetworkProber.PingMetrics)] = []
            for await item in group {
                collected.append(item)
            }
            return collected.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
        }

        // 2. Fetch ARP table right after pings refreshed local ARP cache
        let arpTable = await NetworkProber.fetchARPTable()
        let arpResult = NetworkProber.checkARPGuard(config: currentConfig, arpTable: arpTable, activeGateway: routeInfo.gateway)
        self.arpGuard = arpResult

        let now = Date()
        // If there was a gap > 2 minutes since previous sample (sleep / pause), start a new line segment so chart does not connect across gap
        let maxGapSeconds = Double(max(120, currentConfig.fastIntervalSeconds * 5))
        if let prev = lastSampleTimestamp, now.timeIntervalSince(prev) > maxGapSeconds {
            currentChartSegment += 1
        }
        lastSampleTimestamp = now
        var updatedStatuses: [NodeStatus] = []

        for (node, metrics) in pingResults {
            let prevFail = failureCounts[node.id] ?? 0
            let newFail = metrics.isOnline ? 0 : (prevFail + 1)
            failureCounts[node.id] = newFail

            let status = NodeStatus(
                node: node,
                isOnline: metrics.isOnline,
                avgLatencyMs: metrics.avgMs,
                jitterMs: metrics.jitterMs,
                packetLossPercent: metrics.lossPercent,
                observedMAC: node.role.isLAN ? arpTable[node.host] : nil,
                consecutiveFailures: newFail,
                lastCheckedAt: now,
                lastError: metrics.error
            )
            updatedStatuses.append(status)

            // Record latency chart sample for key series
            if let ms = metrics.avgMs {
                let firstMeshID = activeNodes.first(where: { $0.role == .meshAP })?.id
                let seriesName: String? = {
                    if node.role == .gateway { return "主路由" }
                    if node.id == firstMeshID { return node.name }
                    if node.role == .wanIPv4 && node.host == "223.5.5.5" { return "外网 IPv4" }
                    if node.role == .wanIPv6 { return "外网 IPv6" }
                    return nil
                }()
                if let sName = seriesName {
                    latencyHistory.append(LatencySample(timestamp: now, series: sName, segmentId: currentChartSegment, latencyMs: ms))
                }
            }

            // Alert logic: 2 consecutive failures -> offline alert; recovery -> info alert
            if arpResult.isHomeNetwork || !node.role.isLAN {
                if newFail == 2 {
                    alertedOfflineNodes.insert(node.id)
                    triggerAlert(
                        key: "offline-\(node.host)",
                        severity: .critical,
                        category: "节点离线",
                        title: "\(node.name) 离线无响应",
                        detail: "地址 \(node.host) 连续 2 次检测 100% 丢包，请检查供电、网线或 Mesh 状态。"
                    )
                } else if metrics.isOnline && alertedOfflineNodes.contains(node.id) {
                    alertedOfflineNodes.remove(node.id)
                    let msText = metrics.avgMs.map { String(format: "%.1f ms", $0) } ?? "--"
                    triggerAlert(
                        key: "recover-\(node.host)",
                        severity: .info,
                        category: "节点恢复",
                        title: "\(node.name) 已恢复在线",
                        detail: "地址 \(node.host) 恢复连通，当前延迟 \(msText)。",
                        bypassCooldown: true
                    )
                }
            }
        }

        // Trim chart history to last 480 samples (~30 min across 4 series at 15s)
        if latencyHistory.count > 480 {
            latencyHistory.removeFirst(latencyHistory.count - 480)
        }

        self.nodeStatuses = updatedStatuses
        self.lastFastCheckAt = now

        // ARP Conflict Sentinel Alert (immediate!)
        if arpResult.isConflict {
            wasARPConflict = true
            let culpritDesc = arpResult.culpritName.map { "疑似冒充设备：\($0)" } ?? "未知设备 MAC：\(arpResult.observedMAC ?? "?")"
            triggerAlert(
                key: "arp-conflict-\(arpResult.observedMAC ?? "unknown")",
                severity: .critical,
                category: "ARP 冲突",
                title: "检测到网关 \(arpResult.gatewayIP) ARP 劫持！",
                detail: "预期主路由 MAC \(arpResult.expectedMAC)，实测变为 \(arpResult.observedMAC ?? "未知")。\(culpritDesc)"
            )
        } else if wasARPConflict && arpResult.isHomeNetwork {
            wasARPConflict = false
            triggerAlert(
                key: "arp-recovered",
                severity: .info,
                category: "ARP 恢复",
                title: "网关 \(arpResult.gatewayIP) ARP 已恢复正常",
                detail: "当前已重新锁定至主路由 MAC \(arpResult.observedMAC ?? arpResult.expectedMAC)。",
                bypassCooldown: true
            )
        }
    }

    func runDeepAudit() async {
        guard !isRunningDeepAudit else { return }
        isRunningDeepAudit = true
        defer { isRunningDeepAudit = false }

        let routeInfo = await NetworkProber.fetchDefaultRoute()
        let iface = routeInfo.interface ?? "en0"
        let gwIP = self.config.gatewayIP

        async let mtuTask = NetworkProber.checkMTU(target: "223.5.5.5")
        async let wifiTask = NetworkProber.fetchWiFiAndInterface(interfaceName: iface)
        async let dnsRouter = NetworkProber.probeDNS(label: "主路由 DNS", server: gwIP)
        async let dnsTencent = NetworkProber.probeDNS(label: "腾讯 DNSPod", server: "119.29.29.29")
        async let dnsAli = NetworkProber.probeDNS(label: "阿里 DNS", server: "223.5.5.5")
        async let dnsAliV6 = NetworkProber.probeDNS(label: "阿里 IPv6 DNS", server: "2400:3200::1")

        let (mtuRes, wifiRes, d1, d2, d3, d4) = await (mtuTask, wifiTask, dnsRouter, dnsTencent, dnsAli, dnsAliV6)
        let dnsList = [d1, d2, d3, d4]

        var notes: [String] = []
        if mtuRes.passed1492 {
            notes.append("PPPoE 路径 MTU 1492 通行正常，无提前分片。")
        } else {
            let det = mtuRes.maxMTU.map { "\($0)" } ?? "未知"
            notes.append("警告：MTU 1492 校验未通过（实测上限 \(det)），建议检查主路由 WAN1 MTU 配置。")
        }
        if wifiRes.hasGlobalIPv6 {
            notes.append("IPv6 公网地址正常（\(wifiRes.ipv6Prefix ?? "")）。")
        } else {
            notes.append("未检测到本机公网 IPv6 地址，建议检查主路由 IPv6 状态。")
        }
        if wifiRes.isWiFi, let rssi = wifiRes.rssiDbm {
            if rssi <= -70 {
                notes.append("本机 Wi-Fi 信号偏弱（\(rssi) dBm），可能粘连在较远节点，建议触发漫游或切换有线。")
            } else {
                notes.append("本机 Wi-Fi 信号良好（\(rssi) dBm，\(wifiRes.channel ?? "")）。")
            }
        } else if !wifiRes.isWiFi {
            notes.append("本机当前通过有线网卡（\(wifiRes.interfaceName)）接入，链路最稳定。")
        }
        if let routerMs = d1.latencyMs {
            if routerMs > 80 {
                notes.append("主路由 DNS 解析偏慢（\(Int(routerMs)) ms），建议检查上游 DNS 状态。")
            } else {
                notes.append("主路由 DNS 响应迅速（\(Int(routerMs)) ms）。")
            }
        }

        let audit = DeepAuditResult(
            timestamp: Date(),
            mtuPassed1492: mtuRes.passed1492,
            detectedMaxMTU: mtuRes.maxMTU,
            dnsResults: dnsList,
            wifi: wifiRes,
            summaryNotes: notes
        )
        self.latestAudit = audit

        if !mtuRes.passed1492 && lastMTUPassed {
            lastMTUPassed = false
            triggerAlert(
                key: "mtu-degraded",
                severity: .warning,
                category: "MTU 巡检",
                title: "路径 MTU 1492 校验失败",
                detail: "当前仅通过 MTU \(mtuRes.maxMTU.map(String.init) ?? "未知")，请检查路由器 WAN1 MTU 是否重置。"
            )
        } else if mtuRes.passed1492 {
            lastMTUPassed = true
        }
    }

    func triggerAlert(
        key: String,
        severity: AlertSeverity,
        category: String,
        title: String,
        detail: String,
        bypassCooldown: Bool = false
    ) {
        if !bypassCooldown && AlertManager.shared.shouldThrottle(key: key, cooldownSeconds: config.alertCooldownSeconds) {
            return
        }
        appendEvent(severity: severity, category: category, title: title, detail: detail, notify: true)
    }

    func appendEvent(severity: AlertSeverity, category: String, title: String, detail: String, notify: Bool) {
        let evt = AlertEvent(timestamp: Date(), severity: severity, category: category, title: title, detail: detail)
        events.insert(evt, at: 0)
        if events.count > 300 {
            events = Array(events.prefix(300))
        }
        ConfigStore.shared.saveEvents(events)

        guard notify else { return }
        if config.desktopNotificationsEnabled {
            AlertManager.shared.sendDesktopNotification(title: "HomeNetWatch · \(title)", body: detail)
        }
        let cfg = config
        switch cfg.pushChannelMode {
        case .disabled:
            break
        case .feishuApp:
            if !cfg.feishuAppId.isEmpty && !cfg.feishuAppSecret.isEmpty && !cfg.feishuReceiveId.isEmpty {
                Task {
                    _ = await AlertManager.shared.sendFeishuAppMessage(
                        appId: cfg.feishuAppId,
                        appSecret: cfg.feishuAppSecret,
                        receiveIdType: cfg.feishuReceiveIdType,
                        receiveId: cfg.feishuReceiveId,
                        title: title,
                        detail: detail,
                        severity: severity
                    )
                }
            }
        case .webhook:
            if !cfg.webhookURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Task {
                    _ = await AlertManager.shared.sendWebhook(
                        urlString: cfg.webhookURL,
                        secret: cfg.webhookSecret,
                        title: title,
                        detail: detail,
                        severity: severity
                    )
                }
            }
        }
    }

    func clearEvents() {
        events.removeAll()
        ConfigStore.shared.saveEvents([])
    }

    func generateMarkdownReport() -> String {
        var md = "# HomeNetWatch 家庭网络巡检报告\n\n"
        md += "- 生成时间：\(AlertManager.formatTime(Date()))\n"
        md += "- 整体状态：\(overallHealth.rawValue)\n"
        if let arp = arpGuard {
            md += "- 网关 ARP 哨兵：\(arp.isConflict ? "异常（被 \(arp.observedMAC ?? "?") 劫持）" : "正常（\(arp.observedMAC ?? "未知")）")\n"
        }
        md += "\n## 一、全屋节点实时状态\n\n"
        md += "| 节点 | 角色 | 地址 | 状态 | 平均延迟 | 抖动 | 丢包率 | 实测 MAC |\n"
        md += "| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n"
        for s in nodeStatuses {
            let lat = s.avgLatencyMs.map { String(format: "%.2f ms", $0) } ?? "--"
            let jit = s.jitterMs.map { String(format: "%.2f ms", $0) } ?? "--"
            let loss = String(format: "%.0f%%", s.packetLossPercent)
            md += "| \(s.node.name) | \(s.node.role.rawValue) | `\(s.node.host)` | \(s.isOnline ? "在线" : "离线") | \(lat) | \(jit) | \(loss) | `\(s.observedMAC ?? "-")` |\n"
        }
        if let telemetry = routerTelemetry {
            md += "\n## 二·附、全屋在线设备与信号强度（\(telemetry.clients.count) 台，同步于 \(AlertManager.formatTime(telemetry.fetchedAt))）\n\n"
            md += "- 实时总速率：下载 `\(telemetry.wanDownRate)` ｜ 上传 `\(telemetry.wanUpRate)`\n\n"
            md += "| 设备名称 | 接入节点 | 频段 | 信号强度 | IP 地址 | MAC 地址 | 在线时长 |\n"
            md += "| :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n"
            for d in telemetry.clients {
                let rssiStr = d.rssiDbm.map { "\($0) dBm (\(d.signalQualityText))" } ?? "有线"
                md += "| \(d.name)\(d.isLocalMachine ? " [本机]" : "") | \(d.parentAP) | \(d.band) | \(rssiStr) | `\(d.ip)` | `\(d.mac)` | \(d.onlineDurationText) |\n"
            }
        }
        if let audit = latestAudit {
            md += "\n## 二、最新深度巡检（\(AlertManager.formatTime(audit.timestamp))）\n\n"
            md += "- **路径 MTU**：\(audit.mtuPassed1492 ? "1492 通过" : "异常（上限 \(audit.detectedMaxMTU.map(String.init) ?? "未知")）")\n"
            md += "- **活跃接口**：`\(audit.wifi.interfaceName)`（\(audit.wifi.isWiFi ? "Wi-Fi \(audit.wifi.phyMode ?? "") · \(audit.wifi.channel ?? "")" : "有线以太网")）\n"
            if let rssi = audit.wifi.rssiDbm {
                md += "- **无线质量**：RSSI `\(rssi) dBm`，噪声 `\(audit.wifi.noiseDbm ?? 0) dBm`，协商速率 `\(audit.wifi.txRateMbps ?? 0) Mbps`\n"
            }
            md += "- **公网 IPv6**：\(audit.wifi.hasGlobalIPv6 ? "已获取 (`\(audit.wifi.ipv6Prefix ?? "")`)" : "未检测到")\n\n"
            md += "### DNS 解析耗时\n"
            for d in audit.dnsResults {
                let ms = d.latencyMs.map { String(format: "%.0f ms", $0) } ?? "超时"
                md += "- \(d.label) (`\(d.server)`): **\(ms)**\n"
            }
            md += "\n### 巡检结论\n"
            for n in audit.summaryNotes {
                md += "- \(n)\n"
            }
        }
        if !events.isEmpty {
            md += "\n## 三、近期告警与事件（最新 20 条）\n\n"
            for e in events.prefix(20) {
                md += "- [\(AlertManager.formatTime(e.timestamp))] **[\(e.severity.rawValue)] \(e.title)** — \(e.detail)\n"
            }
        }
        return md
    }

    func exportReportWithSavePanel() {
        let panel = NSSavePanel()
        panel.title = "导出家庭网络巡检报告"
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmm"
        panel.nameFieldStringValue = "家庭网络巡检报告-\(df.string(from: Date())).md"
        panel.allowedContentTypes = [.plainText]
        if panel.runModal() == .OK, let url = panel.url {
            let report = generateMarkdownReport()
            try? report.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
