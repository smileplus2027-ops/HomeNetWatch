import Foundation

struct CommandResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

enum ShellRunner {
    static func run(_ executable: String, args: [String], timeoutSeconds: Double = 6.0) async -> CommandResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = args

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                var finished = false
                let lock = NSLock()

                let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                timer.schedule(deadline: .now() + timeoutSeconds)
                timer.setEventHandler {
                    lock.lock()
                    let alreadyDone = finished
                    lock.unlock()
                    if !alreadyDone && proc.isRunning {
                        proc.terminate()
                    }
                }
                timer.resume()

                do {
                    try proc.run()
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()

                    lock.lock()
                    finished = true
                    lock.unlock()
                    timer.cancel()

                    let stdout = String(data: outData, encoding: .utf8) ?? ""
                    let stderr = String(data: errData, encoding: .utf8) ?? ""
                    continuation.resume(returning: CommandResult(exitCode: proc.terminationStatus, stdout: stdout, stderr: stderr))
                } catch {
                    lock.lock()
                    finished = true
                    lock.unlock()
                    timer.cancel()
                    continuation.resume(returning: CommandResult(exitCode: -1, stdout: "", stderr: error.localizedDescription))
                }
            }
        }
    }
}

enum NetworkProber {
    struct PingMetrics: Sendable {
        var isOnline: Bool
        var avgMs: Double?
        var jitterMs: Double?
        var lossPercent: Double
        var error: String?
    }

    static func ping(host: String, isIPv6: Bool, count: Int = 3) async -> PingMetrics {
        let bin = isIPv6 ? "/sbin/ping6" : "/sbin/ping"
        let args: [String] = isIPv6
            ? ["-c", "\(count)", "-i", "0.2", host]
            : ["-c", "\(count)", "-i", "0.2", "-W", "800", host]

        let res = await ShellRunner.run(bin, args: args, timeoutSeconds: 4.5)
        let combined = res.stdout + "\n" + res.stderr

        // Parse packet loss
        var loss = 100.0
        if let lossRange = combined.range(of: #"([0-9]+(?:\.[0-9]+)?)% packet loss"#, options: .regularExpression) {
            let match = String(combined[lossRange]).replacingOccurrences(of: "% packet loss", with: "")
            if let val = Double(match) { loss = val }
        }

        // Parse round-trip min/avg/max/stddev = a/b/c/d ms
        var avg: Double?
        var stddev: Double?
        if let rttLine = combined.split(separator: "\n").first(where: { $0.contains("round-trip") }) {
            let parts = rttLine.split(separator: "=")
            if parts.count >= 2 {
                let nums = parts[1]
                    .trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: " ms", with: "")
                    .split(separator: "/")
                if nums.count >= 4 {
                    avg = Double(nums[1])
                    stddev = Double(nums[3])
                }
            }
        }

        let online = (loss < 100.0) && (avg != nil)
        return PingMetrics(
            isOnline: online,
            avgMs: avg,
            jitterMs: stddev,
            lossPercent: loss,
            error: online ? nil : (res.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "请求超时" : res.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        )
    }

    static func fetchDefaultRoute() async -> (gateway: String?, interface: String?) {
        let res = await ShellRunner.run("/sbin/route", args: ["-n", "get", "default"], timeoutSeconds: 3.0)
        var gw: String?
        var iface: String?
        for line in res.stdout.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("gateway:") {
                gw = trimmed.replacingOccurrences(of: "gateway:", with: "").trimmingCharacters(in: .whitespaces)
            } else if trimmed.hasPrefix("interface:") {
                iface = trimmed.replacingOccurrences(of: "interface:", with: "").trimmingCharacters(in: .whitespaces)
            }
        }
        return (gw, iface)
    }

    static func fetchARPTable() async -> [String: String] {
        let res = await ShellRunner.run("/usr/sbin/arp", args: ["-an"], timeoutSeconds: 3.0)
        var table: [String: String] = [:]
        // Example: ? (192.168.1.1) at aa:bb:cc:dd:ee:ff on en0 ifscope [ethernet]
        let regex = try? NSRegularExpression(pattern: #"\(([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)\)\s+at\s+([0-9a-fA-F:]+)"#)
        for line in res.stdout.split(separator: "\n") {
            let s = String(line)
            guard let regex,
                  let m = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
                  let ipRange = Range(m.range(at: 1), in: s),
                  let macRange = Range(m.range(at: 2), in: s) else { continue }
            let ip = String(s[ipRange])
            if let normMAC = MACNormalizer.normalize(String(s[macRange])) {
                table[ip] = normMAC
            }
        }
        return table
    }

    static func checkARPGuard(config: AppConfig, arpTable: [String: String], activeGateway: String?) -> ARPGuardResult {
        let expected = MACNormalizer.normalize(config.expectedGatewayMAC) ?? config.expectedGatewayMAC.lowercased()
        let isHome = (activeGateway == config.gatewayIP)
        let observed = arpTable[config.gatewayIP]

        var conflict = false
        var culprit: String?
        var dupIPs: [String] = []

        if isHome, let observed, !expected.isEmpty {
            if observed != expected {
                conflict = true
                if let matchedNode = config.nodes.first(where: { MACNormalizer.normalize($0.expectedMAC) == observed }) {
                    culprit = "\(matchedNode.name) (\(matchedNode.host))"
                }
            }
            dupIPs = arpTable.filter { $0.key != config.gatewayIP && $0.value == observed }.map { $0.key }.sorted()
        }

        return ARPGuardResult(
            gatewayIP: config.gatewayIP,
            expectedMAC: expected,
            observedMAC: observed,
            isHomeNetwork: isHome,
            activeGatewayIP: activeGateway,
            isConflict: conflict,
            culpritName: culprit,
            duplicateIPsForGatewayMAC: dupIPs,
            checkedAt: Date()
        )
    }

    static func checkMTU(target: String = "223.5.5.5") async -> (passed1492: Bool, maxMTU: Int?) {
        // Send 3 packets per candidate (macOS ping exits 0 if >=1 reply received) to prevent single-packet transient false alarms
        let candidates: [(payload: Int, mtu: Int)] = [(1464, 1492), (1452, 1480), (1420, 1448)]
        for c in candidates {
            let res = await ShellRunner.run("/sbin/ping", args: ["-c", "3", "-i", "0.25", "-t", "2", "-D", "-s", "\(c.payload)", target], timeoutSeconds: 5.0)
            if res.exitCode == 0 {
                return (c.mtu >= 1492, c.mtu)
            }
        }
        return (false, nil)
    }

    static func probeDNS(label: String, server: String, domain: String = "www.bilibili.com") async -> DNSProbeResult {
        let res = await ShellRunner.run("/usr/bin/dig", args: ["+tries=1", "+time=2", "@\(server)", domain], timeoutSeconds: 3.5)
        if let line = res.stdout.split(separator: "\n").first(where: { $0.contains("Query time:") }) {
            let parts = line.split(separator: " ")
            if let idx = parts.firstIndex(of: "time:"), idx + 1 < parts.count, let ms = Double(parts[idx + 1]) {
                return DNSProbeResult(label: label, server: server, latencyMs: ms, ok: true)
            }
        }
        return DNSProbeResult(label: label, server: server, latencyMs: nil, ok: false)
    }

    static func fetchWiFiAndInterface(interfaceName: String) async -> WiFiSnapshot {
        // Check IPv6 global address on active interface
        let ifRes = await ShellRunner.run("/sbin/ifconfig", args: [interfaceName], timeoutSeconds: 3.0)
        var globalV6: String?
        for line in ifRes.stdout.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("inet6 ") && !t.contains("fe80:") && !t.contains("::1") && !t.contains("fd") {
                let parts = t.split(separator: " ")
                if parts.count >= 2 {
                    globalV6 = String(parts[1])
                    break
                }
            }
        }

        // Check Wi-Fi details via system_profiler
        let airRes = await ShellRunner.run("/usr/sbin/system_profiler", args: ["SPAirPortDataType"], timeoutSeconds: 6.0)
        var phy: String?
        var channel: String?
        var rssi: Int?
        var noise: Int?
        var txRate: Int?
        var mcs: Int?
        var inCurrent = false

        for line in airRes.stdout.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t == "Current Network Information:" {
                inCurrent = true
                continue
            }
            if t == "Other Local Wi-Fi Networks:" {
                break
            }
            guard inCurrent else { continue }
            if t.hasPrefix("PHY Mode:") {
                phy = t.replacingOccurrences(of: "PHY Mode:", with: "").trimmingCharacters(in: .whitespaces)
            } else if t.hasPrefix("Channel:") {
                channel = t.replacingOccurrences(of: "Channel:", with: "").trimmingCharacters(in: .whitespaces)
            } else if t.hasPrefix("Signal / Noise:") {
                let raw = t.replacingOccurrences(of: "Signal / Noise:", with: "")
                let comps = raw.split(separator: "/")
                if comps.count == 2 {
                    rssi = Int(comps[0].replacingOccurrences(of: "dBm", with: "").trimmingCharacters(in: .whitespaces))
                    noise = Int(comps[1].replacingOccurrences(of: "dBm", with: "").trimmingCharacters(in: .whitespaces))
                }
            } else if t.hasPrefix("Transmit Rate:") {
                txRate = Int(t.replacingOccurrences(of: "Transmit Rate:", with: "").trimmingCharacters(in: .whitespaces))
            } else if t.hasPrefix("MCS Index:") {
                mcs = Int(t.replacingOccurrences(of: "MCS Index:", with: "").trimmingCharacters(in: .whitespaces))
            }
        }

        let isWiFi = (phy != nil || channel != nil)
        return WiFiSnapshot(
            interfaceName: interfaceName,
            isWiFi: isWiFi,
            phyMode: phy,
            channel: channel,
            rssiDbm: rssi,
            noiseDbm: noise,
            txRateMbps: txRate,
            mcsIndex: mcs,
            hasGlobalIPv6: globalV6 != nil,
            ipv6Prefix: globalV6
        )
    }

    static func findWiFiDeviceName() async -> String? {
        let res = await ShellRunner.run("/usr/sbin/networksetup", args: ["-listallhardwareports"], timeoutSeconds: 4.0)
        var nextIsWiFi = false
        for line in res.stdout.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("Hardware Port:") && (t.contains("Wi-Fi") || t.contains("AirPort")) {
                nextIsWiFi = true
            } else if nextIsWiFi && t.hasPrefix("Device:") {
                return t.replacingOccurrences(of: "Device:", with: "").trimmingCharacters(in: .whitespaces)
            } else if t.hasPrefix("Hardware Port:") {
                nextIsWiFi = false
            }
        }
        return nil
    }

    static func reselectLocalWiFi() async -> (Bool, String) {
        guard let dev = await findWiFiDeviceName() else {
            return (false, "未找到本机 Wi-Fi 网卡")
        }
        let offRes = await ShellRunner.run("/usr/sbin/networksetup", args: ["-setairportpower", dev, "off"], timeoutSeconds: 5.0)
        guard offRes.exitCode == 0 else {
            return (false, "关闭 Wi-Fi 失败：\(offRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        try? await Task.sleep(nanoseconds: 1_800_000_000)
        let onRes = await ShellRunner.run("/usr/sbin/networksetup", args: ["-setairportpower", dev, "on"], timeoutSeconds: 5.0)
        guard onRes.exitCode == 0 else {
            return (false, "重新开启 Wi-Fi 失败：\(onRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        // Give macOS a few seconds to scan & associate with strongest nearby AP
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        return (true, "本机 Wi-Fi (\(dev)) 已完成断开重连，正在刷新最新接入节点与信号")
    }
}
