import Foundation
import SwiftUI

// MARK: - Enums

enum NodeRole: String, Codable, CaseIterable, Identifiable, Sendable {
    case gateway = "主路由"
    case meshAP = "副路由"
    case wanIPv4 = "外网 IPv4"
    case wanIPv6 = "外网 IPv6"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .gateway: return "network"
        case .meshAP: return "wifi.router"
        case .wanIPv4: return "globe"
        case .wanIPv6: return "globe.asia.australia"
        }
    }

    var isIPv6: Bool { self == .wanIPv6 }
    var isLAN: Bool { self == .gateway || self == .meshAP }
}

enum HealthLevel: String, Codable, Sendable {
    case healthy = "正常"
    case warning = "告警"
    case critical = "异常"
    case unknown = "检测中"

    var color: Color {
        switch self {
        case .healthy: return .green
        case .warning: return .orange
        case .critical: return .red
        case .unknown: return .secondary
        }
    }

    var badgeText: String { rawValue }
}

enum AlertSeverity: String, Codable, Sendable {
    case info = "恢复/信息"
    case warning = "警告"
    case critical = "严重"

    var color: Color {
        switch self {
        case .info: return .blue
        case .warning: return .orange
        case .critical: return .red
        }
    }
}

// MARK: - Configuration Models

struct MonitoredNode: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var name: String
    var host: String
    var expectedMAC: String = ""
    var role: NodeRole
    var enabled: Bool = true
}

enum PushChannelMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case disabled = "关闭远程推送"
    case feishuApp = "飞书应用机器人"
    case webhook = "自定义 Webhook"

    var id: String { rawValue }
}

enum FeishuReceiveIdType: String, Codable, CaseIterable, Identifiable, Sendable {
    case openId = "open_id"
    case chatId = "chat_id"
    case userId = "user_id"
    case email = "email"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openId: return "个人 open_id (ou_...)"
        case .chatId: return "群聊 chat_id (oc_...)"
        case .userId: return "用户 user_id"
        case .email: return "飞书邮箱 email"
        }
    }
}

struct AppConfig: Codable, Equatable, Sendable {
    var hasCompletedOnboarding: Bool = false
    var fastIntervalSeconds: Int = 15
    var deepIntervalMinutes: Int = 10
    var gatewayIP: String = "192.168.1.1"
    var expectedGatewayMAC: String = ""
    var expectedMTU: Int = 1492
    var latencyWarningMs: Double = 30.0
    var desktopNotificationsEnabled: Bool = true
    var pushChannelMode: PushChannelMode = .disabled
    var feishuAppId: String = ""
    var feishuAppSecret: String = ""
    var feishuReceiveIdType: FeishuReceiveIdType = .openId
    var feishuReceiveId: String = ""
    var webhookEnabled: Bool = false
    var webhookURL: String = ""
    var webhookSecret: String = ""
    var alertCooldownSeconds: Int = 300
    var routerSyncEnabled: Bool = false
    var routerHost: String = ""
    var routerUsername: String = "admin"
    var routerPassword: String = ""
    var routerSyncIntervalSeconds: Int = 30
    var weakSignalThresholdDbm: Int = -72
    var weakSignalAlertEnabled: Bool = true
    var weakSignalAlertDbm: Int = -78
    var weakSignalAlertMinutes: Int = 2
    var nodes: [MonitoredNode] = AppConfig.defaultNodes

    var effectiveRouterHost: String {
        let cleaned = Self.normalizeRouterHost(routerHost)
        return cleaned.isEmpty ? gatewayIP : cleaned
    }

    static func normalizeRouterHost(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "" }
        if !s.contains("://") {
            s = "http://\(s)"
        }
        if let url = URL(string: s), let host = url.host, !host.isEmpty {
            if let port = url.port {
                return "\(host):\(port)"
            }
            return host
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppConfig()
        // If upgrading from an older config.json that didn't have hasCompletedOnboarding, treat as already configured
        hasCompletedOnboarding = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? true
        fastIntervalSeconds = try c.decodeIfPresent(Int.self, forKey: .fastIntervalSeconds) ?? d.fastIntervalSeconds
        deepIntervalMinutes = try c.decodeIfPresent(Int.self, forKey: .deepIntervalMinutes) ?? d.deepIntervalMinutes
        gatewayIP = try c.decodeIfPresent(String.self, forKey: .gatewayIP) ?? d.gatewayIP
        expectedGatewayMAC = try c.decodeIfPresent(String.self, forKey: .expectedGatewayMAC) ?? d.expectedGatewayMAC
        expectedMTU = try c.decodeIfPresent(Int.self, forKey: .expectedMTU) ?? d.expectedMTU
        latencyWarningMs = try c.decodeIfPresent(Double.self, forKey: .latencyWarningMs) ?? d.latencyWarningMs
        desktopNotificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .desktopNotificationsEnabled) ?? d.desktopNotificationsEnabled
        webhookEnabled = try c.decodeIfPresent(Bool.self, forKey: .webhookEnabled) ?? d.webhookEnabled
        webhookURL = try c.decodeIfPresent(String.self, forKey: .webhookURL) ?? d.webhookURL
        webhookSecret = try c.decodeIfPresent(String.self, forKey: .webhookSecret) ?? d.webhookSecret
        feishuAppId = try c.decodeIfPresent(String.self, forKey: .feishuAppId) ?? d.feishuAppId
        feishuAppSecret = try c.decodeIfPresent(String.self, forKey: .feishuAppSecret) ?? d.feishuAppSecret
        feishuReceiveIdType = try c.decodeIfPresent(FeishuReceiveIdType.self, forKey: .feishuReceiveIdType) ?? d.feishuReceiveIdType
        feishuReceiveId = try c.decodeIfPresent(String.self, forKey: .feishuReceiveId) ?? d.feishuReceiveId
        if let savedMode = try c.decodeIfPresent(PushChannelMode.self, forKey: .pushChannelMode) {
            pushChannelMode = savedMode
        } else if webhookEnabled {
            pushChannelMode = .webhook
        } else {
            pushChannelMode = d.pushChannelMode
        }
        alertCooldownSeconds = try c.decodeIfPresent(Int.self, forKey: .alertCooldownSeconds) ?? d.alertCooldownSeconds
        routerSyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .routerSyncEnabled) ?? d.routerSyncEnabled
        routerHost = try c.decodeIfPresent(String.self, forKey: .routerHost) ?? d.routerHost
        routerUsername = try c.decodeIfPresent(String.self, forKey: .routerUsername) ?? d.routerUsername
        routerPassword = try c.decodeIfPresent(String.self, forKey: .routerPassword) ?? d.routerPassword
        routerSyncIntervalSeconds = try c.decodeIfPresent(Int.self, forKey: .routerSyncIntervalSeconds) ?? d.routerSyncIntervalSeconds
        weakSignalThresholdDbm = try c.decodeIfPresent(Int.self, forKey: .weakSignalThresholdDbm) ?? d.weakSignalThresholdDbm
        weakSignalAlertEnabled = try c.decodeIfPresent(Bool.self, forKey: .weakSignalAlertEnabled) ?? d.weakSignalAlertEnabled
        weakSignalAlertDbm = try c.decodeIfPresent(Int.self, forKey: .weakSignalAlertDbm) ?? d.weakSignalAlertDbm
        weakSignalAlertMinutes = try c.decodeIfPresent(Int.self, forKey: .weakSignalAlertMinutes) ?? d.weakSignalAlertMinutes
        nodes = try c.decodeIfPresent([MonitoredNode].self, forKey: .nodes) ?? d.nodes
    }

    static let defaultNodes: [MonitoredNode] = [
        MonitoredNode(name: "主路由 (Gateway)", host: "192.168.1.1", expectedMAC: "", role: .gateway),
        MonitoredNode(name: "副路由 · AP-1", host: "192.168.1.2", expectedMAC: "", role: .meshAP),
        MonitoredNode(name: "副路由 · AP-2", host: "192.168.1.3", expectedMAC: "", role: .meshAP),
        MonitoredNode(name: "阿里 DNS (IPv4)", host: "223.5.5.5", role: .wanIPv4),
        MonitoredNode(name: "腾讯 DNSPod", host: "119.29.29.29", role: .wanIPv4),
        MonitoredNode(name: "阿里 IPv6", host: "2400:3200::1", role: .wanIPv6),
    ]
}

// MARK: - Live Telemetry Models

struct NodeStatus: Identifiable, Sendable {
    var id: UUID { node.id }
    var node: MonitoredNode
    var isOnline: Bool
    var avgLatencyMs: Double?
    var jitterMs: Double?
    var packetLossPercent: Double
    var observedMAC: String?
    var consecutiveFailures: Int
    var lastCheckedAt: Date
    var lastError: String?

    var health: HealthLevel {
        if !isOnline { return .critical }
        if packetLossPercent > 0 { return .warning }
        if let lat = avgLatencyMs {
            let warnThreshold: Double = node.role.isLAN ? 15.0 : 50.0
            if lat > warnThreshold { return .warning }
        }
        return .healthy
    }
}

struct ARPGuardResult: Sendable {
    var gatewayIP: String
    var expectedMAC: String
    var observedMAC: String?
    var isHomeNetwork: Bool
    var activeGatewayIP: String?
    var isConflict: Bool
    var culpritName: String?
    var duplicateIPsForGatewayMAC: [String]
    var checkedAt: Date
}

struct LatencySample: Identifiable, Sendable {
    var id: UUID = UUID()
    var timestamp: Date
    var series: String
    var segmentId: Int = 0
    var latencyMs: Double

    var chartSeriesKey: String {
        "\(series)#\(segmentId)"
    }
}

struct WiFiSnapshot: Sendable {
    var interfaceName: String
    var isWiFi: Bool
    var phyMode: String?
    var channel: String?
    var rssiDbm: Int?
    var noiseDbm: Int?
    var txRateMbps: Int?
    var mcsIndex: Int?
    var hasGlobalIPv6: Bool
    var ipv6Prefix: String?

    var snrDb: Int? {
        guard let r = rssiDbm, let n = noiseDbm else { return nil }
        return r - n
    }
}

struct DNSProbeResult: Identifiable, Sendable {
    var id: String { server }
    var label: String
    var server: String
    var latencyMs: Double?
    var ok: Bool
}

struct DeepAuditResult: Sendable {
    var timestamp: Date
    var mtuPassed1492: Bool
    var detectedMaxMTU: Int?
    var dnsResults: [DNSProbeResult]
    var wifi: WiFiSnapshot
    var summaryNotes: [String]
}

struct AlertEvent: Identifiable, Codable, Sendable {
    var id: UUID = UUID()
    var timestamp: Date
    var severity: AlertSeverity
    var category: String
    var title: String
    var detail: String
}

// MARK: - Helpers

enum MACNormalizer {
    static func normalize(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let parts = raw.lowercased().split(separator: ":")
        guard parts.count == 6 else { return nil }
        let padded = parts.map { part -> String in
            part.count == 1 ? "0\(part)" : String(part)
        }
        return padded.joined(separator: ":")
    }
}
