import Foundation
import CryptoKit

// MARK: - Router Telemetry Models

struct ConnectedDevice: Identifiable, Sendable {
    var id: String { mac.isEmpty ? ip + name : mac }
    var name: String
    var hostName: String
    var ip: String
    var mac: String
    var parentAP: String
    var parentMAC: String
    var band: String          // "5GHz" | "2.4GHz" | "有线"
    var rssiDbm: Int?         // nil for wired
    var vendor: String
    var deviceType: String
    var onlineSeconds: Int
    var downSpeedKB: Int
    var upSpeedKB: Int
    var isMeshNode: Bool
    var lanPort: String
    var isLocalMachine: Bool

    var signalLevel: HealthLevel {
        guard let rssi = rssiDbm else { return .healthy } // wired
        if rssi >= -62 { return .healthy }
        if rssi >= -72 { return .warning }
        return .critical
    }

    var signalQualityText: String {
        guard let rssi = rssiDbm else { return "有线" }
        if rssi >= -55 { return "极佳" }
        if rssi >= -65 { return "良好" }
        if rssi >= -72 { return "一般" }
        return "偏弱"
    }

    var signalBars: Int {
        guard let rssi = rssiDbm else { return 4 }
        if rssi >= -55 { return 4 }
        if rssi >= -65 { return 3 }
        if rssi >= -74 { return 2 }
        return 1
    }

    var onlineDurationText: String {
        let s = max(0, onlineSeconds)
        let d = s / 86400
        let h = (s % 86400) / 3600
        let m = (s % 3600) / 60
        if d > 0 { return "\(d)天\(h)时" }
        if h > 0 { return "\(h)时\(m)分" }
        return "\(m)分钟"
    }
}

struct PoEPortInfo: Identifiable, Sendable {
    var id: String { portName }
    var portName: String      // LAN1..LAN4
    var watts: String         // "5.4"
    var connectedAPName: String?
}

struct MeshRoamConfig: Equatable, Sendable {
    var roam24G: Int
    var roam5G: Int
    var forceKickEnabled: Bool
}

struct RouterTelemetry: Sendable {
    var routerModel: String
    var wanUpRate: String
    var wanDownRate: String
    var wanSpeedMbps: String
    var clients: [ConnectedDevice]
    var meshNodes: [ConnectedDevice]
    var poePorts: [PoEPortInfo]
    var roamConfig: MeshRoamConfig?
    var fetchedAt: Date
    var note: String?
}

// MARK: - Simple ZTE XML Parser

private final class ZTEXMLParser: NSObject, XMLParserDelegate {
    private var currentObject: String?
    private var inInstance = false
    private var currentTag: String?
    private var currentText = ""
    private var pendingParaName: String?
    private var currentInstanceDict: [String: String] = [:]

    var objects: [String: [[String: String]]] = [:]

    func parse(data: Data) -> [String: [[String: String]]] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return objects
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String] = [:]) {
        currentText = ""
        if elementName.hasPrefix("OBJ_") {
            currentObject = elementName
        } else if elementName == "Instance" {
            inInstance = true
            currentInstanceDict = [:]
            pendingParaName = nil
        } else if inInstance && (elementName == "ParaName" || elementName == "ParaValue") {
            currentTag = elementName
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "ParaName" && inInstance {
            pendingParaName = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            currentTag = nil
        } else if elementName == "ParaValue" && inInstance {
            if let key = pendingParaName {
                currentInstanceDict[key] = currentText
            }
            pendingParaName = nil
            currentTag = nil
        } else if elementName == "Instance" && inInstance {
            if let obj = currentObject {
                objects[obj, default: []].append(currentInstanceDict)
            }
            inInstance = false
        } else if elementName == currentObject {
            currentObject = nil
        }
    }
}

// MARK: - ZTE Router Authenticated Client

enum ZTERouterClient {
    enum ClientError: LocalizedError {
        case missingPassword
        case invalidURL
        case tokenFetchFailed
        case loginBusyOrFailed(String)
        case networkError(String)

        var errorDescription: String? {
            switch self {
            case .missingPassword: return "未配置路由器管理密码"
            case .invalidURL: return "路由器地址无效"
            case .tokenFetchFailed: return "获取登录令牌失败"
            case .loginBusyOrFailed(let msg): return msg
            case .networkError(let msg): return msg
            }
        }
    }

    private static func buildBaseURL(from routerAddress: String) -> URL? {
        let host = AppConfig.normalizeRouterHost(routerAddress)
        guard !host.isEmpty else { return nil }
        return URL(string: "http://\(host)")
    }

    static func fetchTelemetry(gatewayIP: String, username: String = "admin", password: String) async -> Result<RouterTelemetry, ClientError> {
        let pwd = password.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "admin" : username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pwd.isEmpty else { return .failure(.missingPassword) }
        guard let baseURL = buildBaseURL(from: gatewayIP) else { return .failure(.invalidURL) }

        // Isolated ephemeral session automatically has its own in-memory HTTPCookieStorage
        let sessionCfg = URLSessionConfiguration.ephemeral
        sessionCfg.timeoutIntervalForRequest = 6
        sessionCfg.timeoutIntervalForResource = 12
        sessionCfg.httpShouldSetCookies = true
        sessionCfg.httpCookieAcceptPolicy = .always
        let session = URLSession(configuration: sessionCfg)
        defer { session.invalidateAndCancel() }

        do {
            // 1. Fetch login_token_json
            guard let tokenURL = URL(string: "/?_type=loginsceneData&_tag=login_token_json&_=\(Int(Date().timeIntervalSince1970 * 1000))", relativeTo: baseURL) else {
                return .failure(.invalidURL)
            }
            let (tokenData, _) = try await session.data(from: tokenURL)
            guard let tokenObj = try? JSONSerialization.jsonObject(with: tokenData) as? [String: Any],
                  let sessionToken = tokenObj["_sessionToken"] as? String,
                  let loginToken = tokenObj["logintoken"] as? String,
                  !loginToken.isEmpty else {
                return .failure(.tokenFetchFailed)
            }

            // 2. Compute SHA256(password + logintoken)
            let hashedPwd = sha256Hex(pwd + loginToken)

            // 3. POST login_entry
            guard let loginURL = URL(string: "/?_type=loginData&_tag=login_entry", relativeTo: baseURL) else {
                return .failure(.invalidURL)
            }
            var loginReq = URLRequest(url: loginURL)
            loginReq.httpMethod = "POST"
            loginReq.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            let encUser = user.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? user
            let formBody = "Username=\(encUser)&Password=\(hashedPwd)&action=login&Frm_Logintoken=&captchaCode=&_sessionTOKEN=\(sessionToken)"
            loginReq.httpBody = formBody.data(using: .utf8)

            let (loginData, _) = try await session.data(for: loginReq)
            if let loginJSON = try? JSONSerialization.jsonObject(with: loginData) as? [String: Any] {
                let errType = (loginJSON["loginErrType"] as? String) ?? ""
                let errMsg = (loginJSON["loginErrMsg"] as? String) ?? ""
                let needRefresh = (loginJSON["login_need_refresh"] as? Bool) ?? false
                if !needRefresh && (!errType.isEmpty || !errMsg.isEmpty) {
                    // Polite behavior: do NOT force-kick if user has another browser logged in
                    if errType.lowercased().contains("already") || errMsg.contains("其他终端") || errMsg.contains("已登录") {
                        return .failure(.loginBusyOrFailed("路由器后台正由浏览器登录中，跳过本次自动同步"))
                    }
                    return .failure(.loginBusyOrFailed(errMsg.isEmpty ? "登录验证失败 (\(errType))" : errMsg))
                }
            }

            // 4. Fetch device list, home basic info, PoE ports, and MESH roam threshold concurrently
            let ts = Int(Date().timeIntervalSince1970 * 1000)
            guard let lanURL = URL(string: "/?_type=vueData&_tag=localnet_lan_info_lua&_=\(ts)", relativeTo: baseURL),
                  let homeURL = URL(string: "/?_type=vueData&_tag=vue_home_device_data&_=\(ts + 1)", relativeTo: baseURL),
                  let ethURL = URL(string: "/?_type=vuejsonData&_tag=vue_eth_portname&_=\(ts + 2)", relativeTo: baseURL),
                  let roamURL = URL(string: "/?_type=vueData&_tag=mesh_threshold_data&_=\(ts + 3)", relativeTo: baseURL) else {
                return .failure(.invalidURL)
            }

            async let lanFetch = session.data(from: lanURL)
            async let homeFetch = session.data(from: homeURL)
            async let ethFetch = session.data(from: ethURL)
            async let roamFetch = session.data(from: roamURL)

            let ((lanData, _), (homeData, _), (ethData, _), (roamData, _)) = try await (lanFetch, homeFetch, ethFetch, roamFetch)

            // Parse MESH roam threshold
            let roamObjs = ZTEXMLParser().parse(data: roamData)
            var parsedRoam: MeshRoamConfig? = nil
            for (_, instances) in roamObjs {
                if let inst = instances.first(where: { $0["RoamRssiLmt5G"] != nil }) {
                    let r24 = Int(inst["RoamRssiLmt24G"] ?? "-60") ?? -60
                    let r5 = Int(inst["RoamRssiLmt5G"] ?? "-65") ?? -65
                    let kick = (inst["EnRoamKick"] == "1") || (inst["EnBtmKickoff"] == "1")
                    parsedRoam = MeshRoamConfig(roam24G: r24, roam5G: r5, forceKickEnabled: kick)
                    break
                }
            }

            // Parse home basic info
            let homeObjs = ZTEXMLParser().parse(data: homeData)
            let basic = homeObjs["OBJ_HOME_BASICINFO_ID"]?.first ?? [:]
            let routerModel = basic["DevName"] ?? "中兴星云主路由"
            let wanUp = basic["WANUpRate"] ?? "--"
            let wanDown = basic["WANDownRate"] ?? "--"
            let wanSpeed = basic["WANSpeed"] ?? ""

            // Parse connected devices & Mesh nodes
            let lanObjs = ZTEXMLParser().parse(data: lanData)
            let instances = lanObjs["OBJ_LAN_INFO_ID"] ?? []

            var clients: [ConnectedDevice] = []
            var meshNodes: [ConnectedDevice] = []
            var portToAP: [String: String] = [:]

            for inst in instances {
                guard inst["Active"] == "1" else { continue }
                let mac = MACNormalizer.normalize(inst["MACAddress"]) ?? (inst["MACAddress"] ?? "").lowercased()
                let localMac = MACNormalizer.normalize(inst["LocalMacAddr"]) ?? ""
                let ip = inst["IPAddress"] ?? ""
                let devMeshType = inst["DevMeshType"] ?? "0"
                let isMesh = (devMeshType == "2")

                let devName = (inst["DevName"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let hostName = (inst["HostName"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let displayName: String = {
                    if !devName.isEmpty { return devName }
                    if !hostName.isEmpty { return hostName }
                    let suffix = mac.split(separator: ":").suffix(2).joined().uppercased()
                    return suffix.isEmpty ? "未知设备" : "未知设备-\(suffix)"
                }()

                let ifAlias = (inst["IFAliasName"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let directBand = inst["DirectBand"] ?? ""
                let bandVal = (inst["Band"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

                let band: String = {
                    if isMesh { return "有线回程" }
                    if directBand == "2" || ifAlias.uppercased().contains("SSID5") || bandVal.contains("5") {
                        return "5GHz"
                    }
                    if directBand == "1" || ifAlias.uppercased().contains("SSID1") || bandVal.contains("2.4") {
                        return "2.4GHz"
                    }
                    if ifAlias.uppercased().hasPrefix("LAN") || directBand == "0" {
                        return "有线"
                    }
                    return "无线"
                }()

                let directRssiInt = Int((inst["DirectRssi"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
                let rssiInt = Int((inst["Rssi"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
                let effectiveRssi: Int? = {
                    if band == "有线" || isMesh { return nil }
                    if let dr = directRssiInt, dr < 0 { return dr }
                    if let r = rssiInt, r < 0 { return r }
                    return nil
                }()

                let parentAP = (inst["ParentDeviceName"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let parentMAC = MACNormalizer.normalize(inst["ParentDeviceMac"]) ?? ""
                let vendor = (inst["DisplayedVendor"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let devType = (inst["DisplayedType"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let onlineSec = Int(inst["OnlineTimes"] ?? "0") ?? 0
                let downKB = Int(inst["DownloadSpeed"] ?? "0") ?? 0
                let upKB = Int(inst["UploadSpeed"] ?? "0") ?? 0

                let item = ConnectedDevice(
                    name: displayName,
                    hostName: hostName,
                    ip: ip,
                    mac: mac,
                    parentAP: parentAP.isEmpty ? "主路由" : parentAP,
                    parentMAC: parentMAC,
                    band: band,
                    rssiDbm: effectiveRssi,
                    vendor: vendor,
                    deviceType: devType,
                    onlineSeconds: onlineSec,
                    downSpeedKB: downKB,
                    upSpeedKB: upKB,
                    isMeshNode: isMesh,
                    lanPort: ifAlias,
                    isLocalMachine: (!localMac.isEmpty && mac == localMac)
                )

                if isMesh {
                    meshNodes.append(item)
                    if ifAlias.uppercased().hasPrefix("LAN") {
                        portToAP[ifAlias.uppercased()] = displayName
                    }
                } else {
                    clients.append(item)
                }
            }

            // Sort clients: weakest RSSI first or grouped cleanly (default: by AP then RSSI)
            clients.sort { a, b in
                if a.isLocalMachine != b.isLocalMachine { return a.isLocalMachine }
                if a.parentAP != b.parentAP { return a.parentAP < b.parentAP }
                return (a.rssiDbm ?? 0) < (b.rssiDbm ?? 0)
            }

            // Parse PoE ports JSON
            var poePorts: [PoEPortInfo] = []
            if let ethJSON = try? JSONSerialization.jsonObject(with: ethData) as? [String: Any],
               let dataObj = ethJSON["data"] as? [String: Any],
               let ports = dataObj["OBJ_ETHPORT_INFO_ID"] as? [[String: Any]] {
                for p in ports {
                    let alias = (p["EthPortAliasName"] as? String) ?? ""
                    let poeCap = (p["PortPoeCap"] as? String) ?? "0"
                    let watts = (p["PortPoePower"] as? String) ?? ""
                    if poeCap == "1" || alias.hasPrefix("LAN") {
                        poePorts.append(PoEPortInfo(
                            portName: alias,
                            watts: watts.isEmpty ? "0" : watts,
                            connectedAPName: portToAP[alias.uppercased()]
                        ))
                    }
                }
            }

            // Immediately logout synchronously before returning (best effort)
            if let logoutURL = URL(string: "/?_type=loginData&_tag=logout_entry", relativeTo: baseURL) {
                var req = URLRequest(url: logoutURL)
                req.httpMethod = "POST"
                req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                req.httpBody = "IF_LogOff=1".data(using: .utf8)
                _ = try? await session.data(for: req)
            }

            return .success(RouterTelemetry(
                routerModel: routerModel,
                wanUpRate: wanUp,
                wanDownRate: wanDown,
                wanSpeedMbps: wanSpeed,
                clients: clients,
                meshNodes: meshNodes,
                poePorts: poePorts,
                roamConfig: parsedRoam,
                fetchedAt: Date(),
                note: nil
            ))
        } catch {
            return .failure(.networkError(error.localizedDescription))
        }
    }

    // MARK: - Authenticated Write Helper

    private static func createLoggedInSession(gatewayIP: String, username: String = "admin", password: String) async -> Result<(URLSession, URL, String), ClientError> {
        let pwd = password.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "admin" : username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pwd.isEmpty else { return .failure(.missingPassword) }
        guard let baseURL = buildBaseURL(from: gatewayIP) else { return .failure(.invalidURL) }

        let sessionCfg = URLSessionConfiguration.ephemeral
        sessionCfg.timeoutIntervalForRequest = 8
        sessionCfg.timeoutIntervalForResource = 20
        sessionCfg.httpShouldSetCookies = true
        sessionCfg.httpCookieAcceptPolicy = .always
        let session = URLSession(configuration: sessionCfg)

        do {
            guard let tokenURL = URL(string: "/?_type=loginsceneData&_tag=login_token_json&_=\(Int(Date().timeIntervalSince1970 * 1000))", relativeTo: baseURL) else {
                session.invalidateAndCancel()
                return .failure(.invalidURL)
            }
            let (tokenData, _) = try await session.data(from: tokenURL)
            guard let tokenObj = try? JSONSerialization.jsonObject(with: tokenData) as? [String: Any],
                  let sessionToken = tokenObj["_sessionToken"] as? String,
                  let loginToken = tokenObj["logintoken"] as? String,
                  !loginToken.isEmpty else {
                session.invalidateAndCancel()
                return .failure(.tokenFetchFailed)
            }

            let hashedPwd = sha256Hex(pwd + loginToken)
            guard let loginURL = URL(string: "/?_type=loginData&_tag=login_entry", relativeTo: baseURL) else {
                session.invalidateAndCancel()
                return .failure(.invalidURL)
            }
            var loginReq = URLRequest(url: loginURL)
            loginReq.httpMethod = "POST"
            loginReq.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            let encUser = user.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? user
            loginReq.httpBody = "Username=\(encUser)&Password=\(hashedPwd)&action=login&Frm_Logintoken=&captchaCode=&_sessionTOKEN=\(sessionToken)".data(using: .utf8)

            let (loginData, _) = try await session.data(for: loginReq)
            var activeToken = sessionToken
            if let loginJSON = try? JSONSerialization.jsonObject(with: loginData) as? [String: Any] {
                if let st = loginJSON["sess_token"] as? String, !st.isEmpty {
                    activeToken = st
                }
                let errType = (loginJSON["loginErrType"] as? String) ?? ""
                let errMsg = (loginJSON["loginErrMsg"] as? String) ?? ""
                let needRefresh = (loginJSON["login_need_refresh"] as? Bool) ?? false
                if !needRefresh && (!errType.isEmpty || !errMsg.isEmpty) {
                    session.invalidateAndCancel()
                    if errType.lowercased().contains("already") || errMsg.contains("其他终端") || errMsg.contains("已登录") {
                        return .failure(.loginBusyOrFailed("路由器后台正由浏览器登录中，请先退出网页后台后再试"))
                    }
                    return .failure(.loginBusyOrFailed(errMsg.isEmpty ? "登录失败 (\(errType))" : errMsg))
                }
            }
            return .success((session, baseURL, activeToken))
        } catch {
            session.invalidateAndCancel()
            return .failure(.networkError(error.localizedDescription))
        }
    }

    private static func logout(session: URLSession, baseURL: URL) async {
        if let logoutURL = URL(string: "/?_type=loginData&_tag=logout_entry", relativeTo: baseURL) {
            var req = URLRequest(url: logoutURL)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = "IF_LogOff=1".data(using: .utf8)
            _ = try? await session.data(for: req)
        }
        session.invalidateAndCancel()
    }

    private static func fetchFreshSessionToken(session: URLSession, baseURL: URL) async -> String? {
        guard let url = URL(string: "/?_type=vuejsonData&_tag=aclrule_data&_=\(Int(Date().timeIntervalSince1970 * 1000))", relativeTo: baseURL),
              let (data, _) = try? await session.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tok = json["_sessionToken"] as? String, !tok.isEmpty else {
            return nil
        }
        return tok
    }

    // MARK: - Update Router MESH Roaming Threshold

    static func updateMeshRoamConfig(gatewayIP: String, username: String = "admin", password: String, config: MeshRoamConfig) async -> (Bool, String) {
        let loginRes = await createLoggedInSession(gatewayIP: gatewayIP, username: username, password: password)
        guard case .success(let (session, baseURL, fallbackToken)) = loginRes else {
            if case .failure(let err) = loginRes { return (false, err.localizedDescription) }
            return (false, "登录主路由失败")
        }

        let token = await fetchFreshSessionToken(session: session, baseURL: baseURL) ?? fallbackToken
        let kickFlag = config.forceKickEnabled ? "1" : "0"
        let body = "IF_ACTION=Apply&_InstID=IGD&RoamRssiLmt24G=\(config.roam24G)&RoamRssiLmt5G=\(config.roam5G)&EnLegacyStaRoam=\(kickFlag)&EnBtmKickoff=\(kickFlag)&EnRoamKick=\(kickFlag)&_sessionTOKEN=\(token)"

        var ok = false
        var msg = "下发失败"
        if let url = URL(string: "/?_type=vueData&_tag=mesh_threshold_data", relativeTo: baseURL) {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = body.data(using: .utf8)
            do {
                let (data, _) = try await session.data(for: req)
                let text = String(data: data, encoding: .utf8) ?? ""
                if text.contains("<IF_ERRORID>0</IF_ERRORID>") || text.contains("SUCC") {
                    ok = true
                    msg = "已下发至主路由：5GHz \(config.roam5G) dBm · 弱信号强制切换\(config.forceKickEnabled ? "已开启" : "已关闭")"
                } else {
                    msg = "主路由返回异常"
                }
            } catch {
                msg = error.localizedDescription
            }
        }

        await logout(session: session, baseURL: baseURL)
        return (ok, msg)
    }

    // MARK: - Force Client Deauth Kick & Auto-Unblock (temporarily enables AccControlMode=1 if off, then restores)

    static func kickDeviceToRoam(gatewayIP: String, username: String = "admin", password: String, targetMAC: String, holdSeconds: Double = 5.0) async -> (Bool, String) {
        guard let normMAC = MACNormalizer.normalize(targetMAC) else {
            return (false, "目标设备 MAC 格式无效")
        }
        let loginRes = await createLoggedInSession(gatewayIP: gatewayIP, username: username, password: password)
        guard case .success(let (session, baseURL, _)) = loginRes else {
            if case .failure(let err) = loginRes { return (false, err.localizedDescription) }
            return (false, "登录主路由失败")
        }

        func fetchACLMode(on sess: URLSession) async -> (ok: Bool, mode: String?, token: String?) {
            guard let url = URL(string: "/?_type=vuejsonData&_tag=aclmode_data&_=\(Int(Date().timeIntervalSince1970 * 1000))", relativeTo: baseURL),
                  let (data, _) = try? await sess.data(from: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tok = json["_sessionToken"] as? String, !tok.isEmpty,
                  let dataObj = json["data"] as? [String: Any],
                  let list = dataObj["OBJ_ACCESSCONTROL_ID"] as? [[String: Any]] else {
                return (false, nil, nil)
            }
            let mode = list.first?["AccControlMode"] as? String
            return (true, mode, tok)
        }

        func setACLMode(_ mode: String, on sess: URLSession) async -> Bool {
            let state = await fetchACLMode(on: sess)
            guard state.ok, let tok = state.token,
                  let url = URL(string: "/?_type=vuejsonData&_tag=aclmode_data", relativeTo: baseURL) else {
                return false
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = "IF_ACTION=Apply&AccControlMode=\(mode)&_sessionTOKEN=\(tok)".data(using: .utf8)
            guard let (data, _) = try? await sess.data(for: req),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return false
            }
            let code = (json["code"] as? String) ?? "\(json["code"] ?? "")"
            return code == "0" || (json["errPara"] as? String) == "SUCC"
        }

        func fetchACLState(on sess: URLSession) async -> (ok: Bool, token: String?, matchingInstIDs: [String]) {
            guard let url = URL(string: "/?_type=vuejsonData&_tag=aclrule_data&_=\(Int(Date().timeIntervalSince1970 * 1000))", relativeTo: baseURL),
                  let (data, _) = try? await sess.data(from: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tok = json["_sessionToken"] as? String, !tok.isEmpty,
                  let dataObj = json["data"] as? [String: Any],
                  let list = dataObj["OBJ_ACLCFG_ID"] as? [[String: Any]] else {
                return (false, nil, [])
            }
            let ids = list.compactMap { item -> String? in
                let macStr = (item["MACAddress"] as? String) ?? ""
                guard MACNormalizer.normalize(macStr) == normMAC else { return nil }
                return item["_InstID"] as? String
            }
            return (true, tok, ids)
        }

        // 0. Inspect current AccControlMode (0=Off, 1=Blacklist, 2=Whitelist)
        var activeSession = session
        let modeInfo = await fetchACLMode(on: activeSession)
        guard modeInfo.ok, let originalMode = modeInfo.mode else {
            await logout(session: activeSession, baseURL: baseURL)
            return (false, "读取主路由防蹭网模式失败，已安全中止")
        }
        if originalMode == "2" {
            await logout(session: activeSession, baseURL: baseURL)
            return (false, "主路由当前处于白名单模式，为避免影响其他设备已取消黑名单踢出")
        }

        // Temporarily enable Blacklist mode (1) if it was off (0) so Deauth + Ban actually take effect
        var enabledTempMode = false
        if originalMode != "1" {
            enabledTempMode = await setACLMode("1", on: activeSession)
            try? await Task.sleep(nanoseconds: 350_000_000)
        }

        // 1. Add Ban + DELAUTH rule to immediately send 802.11 Deauth frame and kick client off sticky AP
        let initial = await fetchACLState(on: activeSession)
        guard initial.ok, let applyToken = initial.token else {
            if enabledTempMode { _ = await setACLMode(originalMode, on: activeSession) }
            await logout(session: activeSession, baseURL: baseURL)
            return (false, "获取路由器会话令牌失败")
        }

        if let url = URL(string: "/?_type=vuejsonData&_tag=aclrule_data", relativeTo: baseURL) {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            let encodedMAC = normMAC.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? normMAC
            let body = "_InstID=-1&IF_ACTION=Apply&ACLPolicy=Ban&Name=\(encodedMAC)&MACAddress=\(encodedMAC)&Interface=DEV.WIFI.AP1&ACTION_TYPE=DELAUTH&_sessionTOKEN=\(applyToken)"
            req.httpBody = body.data(using: .utf8)
            _ = try? await activeSession.data(for: req)
        }

        // 2. Hold briefly so client drops sticky AP, clears BSSID cache, and starts a fresh multi-AP scan
        try? await Task.sleep(nanoseconds: UInt64(holdSeconds * 1_000_000_000))

        // 3. Delete matching ACL rule(s) with strict ok-verification AND automatic fresh re-login if session expired!
        var cleared = false
        for attempt in 0..<4 {
            var state = await fetchACLState(on: activeSession)
            if !state.ok {
                // Session was expired or interrupted: re-login cleanly to guarantee unblock!
                await logout(session: activeSession, baseURL: baseURL)
                try? await Task.sleep(nanoseconds: 300_000_000)
                if case .success(let (newSess, _, _)) = await createLoggedInSession(gatewayIP: gatewayIP, username: username, password: password) {
                    activeSession = newSess
                    state = await fetchACLState(on: activeSession)
                }
            }
            guard state.ok else {
                try? await Task.sleep(nanoseconds: UInt64(500 + attempt * 300) * 1_000_000)
                continue
            }
            if state.matchingInstIDs.isEmpty {
                cleared = true
                break
            }
            guard let delToken = state.token,
                  let url = URL(string: "/?_type=vuejsonData&_tag=aclrule_data", relativeTo: baseURL) else {
                continue
            }
            var curTok = delToken
            for instID in state.matchingInstIDs {
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
                let encID = instID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? instID
                req.httpBody = "IF_ACTION=Delete&_InstID=\(encID)&_sessionTOKEN=\(curTok)".data(using: .utf8)
                if let (delData, _) = try? await activeSession.data(for: req),
                   let delJSON = try? JSONSerialization.jsonObject(with: delData) as? [String: Any],
                   let nextTok = delJSON["_sessionToken"] as? String, !nextTok.isEmpty {
                    curTok = nextTok
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            let verify = await fetchACLState(on: activeSession)
            if verify.ok && verify.matchingInstIDs.isEmpty {
                cleared = true
                break
            }
        }

        // 4. Always restore original AccControlMode (e.g., back to "0") and verify!
        var modeRestored = !enabledTempMode
        if enabledTempMode {
            for _ in 0..<3 {
                _ = await setACLMode(originalMode, on: activeSession)
                let check = await fetchACLMode(on: activeSession)
                if check.ok && check.mode == originalMode {
                    modeRestored = true
                    break
                }
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
        }

        await logout(session: activeSession, baseURL: baseURL)

        if cleared && modeRestored {
            return (true, "已真踢断并在 \(Int(holdSeconds)) 秒后确认清空黑名单且还原防蹭网模式，设备正在重连近端节点")
        } else {
            return (false, "已触发踢出，但自动解封/还原校验未完全通过，请点「清空黑名单」或检查路由器「防无线蹭网」")
        }
    }

    /// Emergency one-click helper: removes all Ban rules and turns off Blacklist mode (AccControlMode=0).
    static func clearAllBlacklist(gatewayIP: String, username: String = "admin", password: String) async -> (Bool, String) {
        let loginRes = await createLoggedInSession(gatewayIP: gatewayIP, username: username, password: password)
        guard case .success(let (session, baseURL, _)) = loginRes else {
            if case .failure(let err) = loginRes { return (false, err.localizedDescription) }
            return (false, "登录主路由失败")
        }
        guard let ruleURL = URL(string: "/?_type=vuejsonData&_tag=aclrule_data&_=\(Int(Date().timeIntervalSince1970 * 1000))", relativeTo: baseURL),
              let postRuleURL = URL(string: "/?_type=vuejsonData&_tag=aclrule_data", relativeTo: baseURL),
              let modeURL = URL(string: "/?_type=vuejsonData&_tag=aclmode_data&_=\(Int(Date().timeIntervalSince1970 * 1000))", relativeTo: baseURL),
              let postModeURL = URL(string: "/?_type=vuejsonData&_tag=aclmode_data", relativeTo: baseURL) else {
            await logout(session: session, baseURL: baseURL)
            return (false, "路由器地址无效")
        }

        var deletedCount = 0
        if let (data, _) = try? await session.data(from: ruleURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           var tok = json["_sessionToken"] as? String,
           let dataObj = json["data"] as? [String: Any],
           let list = dataObj["OBJ_ACLCFG_ID"] as? [[String: Any]] {
            for item in list {
                guard (item["ACLPolicy"] as? String) == "Ban",
                      let instID = item["_InstID"] as? String else { continue }
                var req = URLRequest(url: postRuleURL)
                req.httpMethod = "POST"
                req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
                let encID = instID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? instID
                req.httpBody = "IF_ACTION=Delete&_InstID=\(encID)&_sessionTOKEN=\(tok)".data(using: .utf8)
                if let (d, _) = try? await session.data(for: req),
                   let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                   let nt = j["_sessionToken"] as? String, !nt.isEmpty {
                    tok = nt
                }
                deletedCount += 1
            }
        }

        if let (mData, _) = try? await session.data(from: modeURL),
           let mJSON = try? JSONSerialization.jsonObject(with: mData) as? [String: Any],
           let mTok = mJSON["_sessionToken"] as? String,
           let mObj = mJSON["data"] as? [String: Any],
           let mList = mObj["OBJ_ACCESSCONTROL_ID"] as? [[String: Any]],
           (mList.first?["AccControlMode"] as? String) == "1" {
            var req = URLRequest(url: postModeURL)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = "IF_ACTION=Apply&AccControlMode=0&_sessionTOKEN=\(mTok)".data(using: .utf8)
            _ = try? await session.data(for: req)
        }

        await logout(session: session, baseURL: baseURL)
        return (true, "已清空 \(deletedCount) 条黑名单规则并关闭黑名单拦截模式")
    }

    private static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
