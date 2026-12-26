import SwiftUI
import AppKit

@MainActor
final class OnboardingFormState: ObservableObject {
    @Published var gatewayIP: String = ""
    @Published var gatewayMAC: String = ""
    @Published var enableRouterSync: Bool = true
    @Published var routerAddress: String = ""
    @Published var routerUsername: String = "admin"
    @Published var routerPassword: String = ""
    @Published var isDetecting: Bool = false
    @Published var isTestingRouter: Bool = false
    @Published var statusText: String = ""
    @Published var statusIsError: Bool = false
    @Published var discoveredTelemetry: RouterTelemetry? = nil
}

struct OnboardingView: View {
    @ObservedObject var engine: MonitorEngine
    @StateObject private var form = OnboardingFormState()
    var autoDetectOnAppear: Bool = true
    var onComplete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Header
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(LinearGradient(colors: [.blue, .teal], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 52, height: 52)
                    Image(systemName: "waveform.path.ecg")
                        .font(.title2.bold())
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("欢迎使用 HomeNetWatch")
                        .font(.title2.bold())
                    Text("开箱即用 · 填写路由器地址与账号密码即可自动发现全屋节点并开启 7×24 监控")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            // Step 1: Auto-detect Gateway & ARP Sentinel
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("1. 家庭网络与网关 ARP 哨兵", systemImage: "lock.shield.fill")
                        .font(.headline)
                    Spacer()
                    Button {
                        Task { await runAutoDetect() }
                    } label: {
                        Label(form.isDetecting ? "识别中…" : "重新自动识别", systemImage: "wand.and.stars")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(form.isDetecting)
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("主路由网关 IP")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("", text: $form.gatewayIP, prompt: Text("例如 192.168.1.1"))
                            .textFieldStyle(.roundedBorder)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("主路由 MAC 地址（用于 ARP 冲突防护）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("", text: $form.gatewayMAC, prompt: Text("自动识别，例如 aa:bb:cc:dd:ee:ff"))
                            .textFieldStyle(.roundedBorder)
                    }
                }
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12))

            // Step 2: Router Admin Credentials (Optional, ZTE Native Support)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("2. 路由器管理后台同步（中兴星云 / 巡天原生支持，可选）", systemImage: "wifi.router")
                        .font(.headline)
                    Spacer()
                    Toggle("启用", isOn: $form.enableRouterSync)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                if form.enableRouterSync {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("路由器管理地址（可直接粘贴浏览器网址）")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                TextField("", text: $form.routerAddress, prompt: Text("例如 http://192.168.5.1 或 192.168.1.1"))
                                    .textFieldStyle(.roundedBorder)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text("管理账号")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                TextField("", text: $form.routerUsername, prompt: Text("默认 admin"))
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 120)
                            }
                        }

                        HStack(alignment: .bottom, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("管理密码（仅保存在本机，绝不上传）")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                SecureField("", text: $form.routerPassword, prompt: Text("输入路由器后台登录密码"))
                                    .textFieldStyle(.roundedBorder)
                            }

                            Button {
                                Task { await testAndDiscover() }
                            } label: {
                                Label(form.isTestingRouter ? "连接中…" : "测试并自动发现节点", systemImage: "magnifyingglass.circle.fill")
                            }
                            .buttonStyle(.bordered)
                            .disabled(form.isTestingRouter || form.routerPassword.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                } else {
                    Text("不登录路由器时，仍可使用全网通用功能：Ping 连通性与延迟趋势、ARP 冲突哨兵、MTU/DNS/Wi-Fi 深度巡检、本机重选节点与飞书/Webhook 告警。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !form.statusText.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: form.statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(form.statusIsError ? Color.red : Color.green)
                        Text(form.statusText)
                            .font(.caption)
                            .foregroundStyle(form.statusIsError ? Color.red : Color.green)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12))

            Spacer()

            // Footer buttons
            HStack {
                Text("配置将保存在本机 Application Support 目录，后续随时可在「配置与通知」修改。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("跳过登录，仅通用监控") {
                    saveAndFinish(useRouterSync: false)
                }
                .buttonStyle(.bordered)

                Button("保存并启动监控") {
                    saveAndFinish(useRouterSync: form.enableRouterSync && !form.routerPassword.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .buttonStyle(.borderedProminent)
                .disabled(form.gatewayIP.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 660, height: 520)
        .onAppear {
            if form.gatewayIP.isEmpty {
                form.gatewayIP = engine.config.gatewayIP
                form.gatewayMAC = engine.config.expectedGatewayMAC
                form.routerAddress = engine.config.routerHost.isEmpty ? engine.config.gatewayIP : engine.config.routerHost
                form.routerUsername = engine.config.routerUsername
                form.routerPassword = engine.config.routerPassword
                if autoDetectOnAppear {
                    Task { await runAutoDetect() }
                }
            }
        }
    }

    private func runAutoDetect() async {
        form.isDetecting = true
        defer { form.isDetecting = false }
        let (gw, mac) = await engine.detectCurrentNetwork()
        if let gw, !gw.isEmpty {
            form.gatewayIP = gw
            if form.routerAddress.isEmpty || form.routerAddress == "192.168.1.1" {
                form.routerAddress = gw
            }
        }
        if let mac, !mac.isEmpty {
            form.gatewayMAC = mac
        }
    }

    private func testAndDiscover() async {
        form.isTestingRouter = true
        form.statusText = ""
        defer { form.isTestingRouter = false }

        let targetHost = AppConfig.normalizeRouterHost(form.routerAddress.isEmpty ? form.gatewayIP : form.routerAddress)
        let res = await ZTERouterClient.fetchTelemetry(
            gatewayIP: targetHost,
            username: form.routerUsername,
            password: form.routerPassword
        )
        switch res {
        case .success(let t):
            form.discoveredTelemetry = t
            form.statusIsError = false
            let apNames = t.meshNodes.map(\.name).joined(separator: " / ")
            form.statusText = "连接成功！检测到「\(t.routerModel)」，发现 \(t.meshNodes.count) 台副路由（\(apNames.isEmpty ? "无" : apNames)）与 \(t.clients.count) 台在线设备，保存后将自动导入全部节点。"
        case .failure(let err):
            form.discoveredTelemetry = nil
            form.statusIsError = true
            form.statusText = "连接失败：\(err.localizedDescription)"
        }
    }

    private func saveAndFinish(useRouterSync: Bool) {
        var cfg = engine.config
        let gw = form.gatewayIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let mac = MACNormalizer.normalize(form.gatewayMAC) ?? form.gatewayMAC.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.gatewayIP = gw.isEmpty ? "192.168.1.1" : gw
        cfg.expectedGatewayMAC = mac
        cfg.routerSyncEnabled = useRouterSync
        cfg.routerHost = AppConfig.normalizeRouterHost(form.routerAddress.isEmpty ? cfg.gatewayIP : form.routerAddress)
        cfg.routerUsername = form.routerUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "admin" : form.routerUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.routerPassword = useRouterSync ? form.routerPassword.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        cfg.hasCompletedOnboarding = true

        // Auto-populate discovered topology if fresh install or discovered
        if let t = form.discoveredTelemetry {
            cfg.nodes = engine.buildNodesFromDiscovery(gatewayIP: cfg.gatewayIP, gatewayMAC: cfg.expectedGatewayMAC, telemetry: t)
        } else if !engine.config.hasCompletedOnboarding {
            cfg.nodes = engine.buildNodesFromDiscovery(gatewayIP: cfg.gatewayIP, gatewayMAC: cfg.expectedGatewayMAC, telemetry: nil)
        }

        engine.saveConfig(cfg)
        onComplete()
    }
}
