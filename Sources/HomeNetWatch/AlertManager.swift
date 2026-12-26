import Foundation
import UserNotifications
import CryptoKit
import CFNetwork

struct FeishuChatItem: Identifiable, Sendable {
    var id: String { chatId }
    var chatId: String
    var name: String
}

@MainActor
final class AlertManager {
    static let shared = AlertManager()

    private var lastAlertTimes: [String: Date] = [:]
    private var notificationPermissionGranted = false

    /// Dedicated direct URLSession that bypasses macOS system proxy (e.g. Clash/Mihomo 127.0.0.1:7897)
    /// so domestic Feishu / WeCom / DingTalk APIs never get routed via overseas proxy IPs.
    private let directSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: 0,
            kCFNetworkProxiesHTTPSEnable as String: 0,
            kCFNetworkProxiesSOCKSEnable as String: 0,
            kCFNetworkProxiesProxyAutoConfigEnable as String: 0
        ]
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 15
        return URLSession(configuration: cfg)
    }()

    private init() {}

    func requestNotificationPermission() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            Task { @MainActor in
                self.notificationPermissionGranted = granted
            }
        }
    }

    func shouldThrottle(key: String, cooldownSeconds: Int) -> Bool {
        if let last = lastAlertTimes[key], Date().timeIntervalSince(last) < Double(cooldownSeconds) {
            return true
        }
        lastAlertTimes[key] = Date()
        return false
    }

    func sendDesktopNotification(title: String, body: String, sound: Bool = true) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound {
            content.sound = .default
        }
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req) { _ in }
    }

    // MARK: - Feishu App Bot (OpenAPI: App ID + App Secret)

    private func fetchFeishuTenantToken(appId: String, appSecret: String) async -> Result<String, Error> {
        let aid = appId.trimmingCharacters(in: .whitespacesAndNewlines)
        let sec = appSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !aid.isEmpty, !sec.isEmpty else {
            return .failure(NSError(domain: "Feishu", code: -1, userInfo: [NSLocalizedDescriptionKey: "请先填写 App ID 和 App Secret"]))
        }

        guard let url = URL(string: "https://open.feishu.cn/open-apis/auth/v3/tenant_access_token/internal") else {
            return .failure(NSError(domain: "Feishu", code: -2, userInfo: [NSLocalizedDescriptionKey: "无效接口地址"]))
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 10
        let body: [String: String] = ["app_id": aid, "app_secret": sec]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, _) = try await directSession.data(for: req)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .failure(NSError(domain: "Feishu", code: -3, userInfo: [NSLocalizedDescriptionKey: "飞书鉴权返回无法解析"]))
            }
            let code = (json["code"] as? Int) ?? -1
            if code == 0, let token = json["tenant_access_token"] as? String, !token.isEmpty {
                return .success(token)
            }
            let msg = (json["msg"] as? String) ?? "鉴权失败"
            return .failure(NSError(domain: "Feishu", code: code, userInfo: [NSLocalizedDescriptionKey: "获取 Token 失败 (code=\(code))：\(msg)"]))
        } catch {
            return .failure(error)
        }
    }

    func fetchFeishuChats(appId: String, appSecret: String) async -> Result<[FeishuChatItem], Error> {
        let tokenRes = await fetchFeishuTenantToken(appId: appId, appSecret: appSecret)
        guard case .success(let token) = tokenRes else {
            if case .failure(let err) = tokenRes { return .failure(err) }
            return .failure(NSError(domain: "Feishu", code: -1, userInfo: [NSLocalizedDescriptionKey: "Token 获取失败"]))
        }

        guard let url = URL(string: "https://open.feishu.cn/open-apis/im/v1/chats?page_size=50") else {
            return .failure(NSError(domain: "Feishu", code: -2, userInfo: [NSLocalizedDescriptionKey: "URL 错误"]))
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 10

        do {
            let (data, _) = try await directSession.data(for: req)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .failure(NSError(domain: "Feishu", code: -3, userInfo: [NSLocalizedDescriptionKey: "群列表返回异常"]))
            }
            let code = (json["code"] as? Int) ?? -1
            if code != 0 {
                let msg = (json["msg"] as? String) ?? "code=\(code)"
                return .failure(NSError(domain: "Feishu", code: code, userInfo: [NSLocalizedDescriptionKey: "拉取群列表失败 (code=\(code))：\(msg)"]))
            }
            let dataObj = json["data"] as? [String: Any]
            let rawItems = (dataObj?["items"] as? [[String: Any]]) ?? []
            let chats = rawItems.compactMap { item -> FeishuChatItem? in
                guard let cid = item["chat_id"] as? String else { return nil }
                let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return FeishuChatItem(chatId: cid, name: (name?.isEmpty == false) ? name! : cid)
            }
            return .success(chats)
        } catch {
            return .failure(error)
        }
    }

    func sendFeishuAppMessage(
        appId: String,
        appSecret: String,
        receiveIdType: FeishuReceiveIdType,
        receiveId: String,
        title: String,
        detail: String,
        severity: AlertSeverity
    ) async -> (Bool, String) {
        let rid = receiveId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rid.isEmpty else {
            return (false, "请填写接收者 ID（open_id / chat_id / email）")
        }

        let tokenRes = await fetchFeishuTenantToken(appId: appId, appSecret: appSecret)
        guard case .success(let token) = tokenRes else {
            if case .failure(let err) = tokenRes { return (false, err.localizedDescription) }
            return (false, "Token 获取失败")
        }

        guard let url = URL(string: "https://open.feishu.cn/open-apis/im/v1/messages?receive_id_type=\(receiveIdType.rawValue)") else {
            return (false, "接口 URL 无效")
        }

        let templateColor: String = {
            switch severity {
            case .critical: return "red"
            case .warning: return "orange"
            case .info: return "green"
            }
        }()

        let cardDict: [String: Any] = [
            "config": ["wide_screen_mode": true],
            "header": [
                "template": templateColor,
                "title": [
                    "tag": "plain_text",
                    "content": "📡 HomeNetWatch · \(title)"
                ]
            ],
            "elements": [
                [
                    "tag": "div",
                    "text": [
                        "tag": "lark_md",
                        "content": "**级别**：\(severity.rawValue)\n**详情**：\(detail)\n**时间**：\(Self.formatTime(Date()))"
                    ]
                ],
                ["tag": "hr"],
                [
                    "tag": "note",
                    "elements": [
                        ["tag": "plain_text", "content": "来自 Mac mini 家庭网络监控巡检工具"]
                    ]
                ]
            ]
        ]

        guard let cardData = try? JSONSerialization.data(withJSONObject: cardDict),
              let cardJSON = String(data: cardData, encoding: .utf8) else {
            return (false, "卡片构造失败")
        }

        let payload: [String: Any] = [
            "receive_id": rid,
            "msg_type": "interactive",
            "content": cardJSON
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 10
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        do {
            let (data, _) = try await directSession.data(for: req)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return (false, "飞书接口返回异常")
            }
            let code = (json["code"] as? Int) ?? -1
            if code == 0 {
                let msgId = ((json["data"] as? [String: Any])?["message_id"] as? String) ?? ""
                return (true, "飞书推送成功\(msgId.isEmpty ? "" : " (\(msgId.prefix(12))…)")")
            }
            let msg = (json["msg"] as? String) ?? "错误码 \(code)"
            return (false, "发送失败 (code=\(code))：\(msg)")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    // MARK: - Custom Webhook (Feishu / WeCom / DingTalk / Generic)

    func sendWebhook(urlString: String, secret: String = "", title: String, detail: String, severity: AlertSeverity) async -> (Bool, String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            return (false, "Webhook 地址格式无效")
        }

        let lower = trimmed.lowercased()
        let fullText = "[\(severity.rawValue)] \(title)\n\(detail)\n时间：\(Self.formatTime(Date()))"

        var payload: [String: Any]
        if lower.contains("feishu.cn") || lower.contains("larksuite.com") {
            payload = [
                "msg_type": "text",
                "content": ["text": "📡 HomeNetWatch 家庭网络巡检\n\(fullText)"]
            ]
            let sec = secret.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sec.isEmpty {
                let ts = "\(Int(Date().timeIntervalSince1970))"
                let stringToSign = "\(ts)\n\(sec)"
                let key = SymmetricKey(data: Data(stringToSign.utf8))
                let mac = HMAC<SHA256>.authenticationCode(for: Data(), using: key)
                payload["timestamp"] = ts
                payload["sign"] = Data(mac).base64EncodedString()
            }
        } else if lower.contains("qyapi.weixin.qq.com") || lower.contains("oapi.dingtalk.com") {
            payload = [
                "msgtype": "text",
                "text": ["content": "📡 HomeNetWatch 家庭网络巡检\n\(fullText)"]
            ]
        } else {
            payload = [
                "source": "HomeNetWatch",
                "severity": severity.rawValue,
                "title": title,
                "detail": detail,
                "timestamp": ISO8601DateFormatter().string(from: Date())
            ]
        }

        guard let bodyData = try? JSONSerialization.data(withJSONObject: payload) else {
            return (false, "JSON 序列化失败")
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 8
        req.httpBody = bodyData

        do {
            let sessionToUse = (lower.contains("feishu.cn") || lower.contains("qyapi.weixin.qq.com") || lower.contains("oapi.dingtalk.com"))
                ? directSession
                : URLSession.shared
            let (data, response) = try await sessionToUse.data(for: req)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let code = json["code"] as? Int, code != 0 {
                    let msg = (json["msg"] as? String) ?? "code=\(code)"
                    return (false, "飞书拒收：\(msg)")
                }
                return (true, "推送成功 (HTTP \(http.statusCode))")
            } else if let http = response as? HTTPURLResponse {
                return (false, "HTTP \(http.statusCode)")
            }
            return (true, "已发送")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    static func formatTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: date)
    }
}
