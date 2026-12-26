# HomeNetWatch · macOS 原生家庭网络监控巡检工具

![macOS](https://img.shields.io/badge/macOS-14.0%2B-000000?logo=apple)
![Swift](https://img.shields.io/badge/Swift-5.9%2B%20%7C%20SwiftUI-F05138?logo=swift)
![License](https://img.shields.io/badge/License-MIT-blue)

**HomeNetWatch** 是一款零第三方依赖、纯原生 SwiftUI + Swift Charts 打造的 macOS 菜单栏与可视化仪表盘应用，专为多节点家庭网络（Mesh / PoE AC+AP）设计，提供 7×24 小时节点连通性监测、网关 ARP 冲突哨兵、定期深度巡检（MTU / DNS / IPv6 / Wi-Fi 射频）、中兴路由器接入设备与信号强度同步、强制漂移重选，以及桌面与飞书/企微/钉钉远程告警推送。

---

## 核心特性

- **菜单栏常驻 + 原生可视化主控台**
  - 顶部菜单栏实时显示网络健康灯（绿 / 橙 / 红）与主路由延迟毫秒数，关闭主控台窗口自动退回菜单栏，不占 Dock。
  - 主控台分层展示：**主路由宽幅横卡 + 2×2 副路由网格 + 3 列外网探测网格 + Swift Charts 实时延迟趋势图**。
- **网关 ARP 冲突哨兵**
  - 定时核验默认网关 IP 的实测 MAC 是否与预期主路由 MAC 一致，第一时间捕获副路由异常脱离 Mesh 冒充网关的 ARP 劫持故障，并直接定位冲突设备。
- **定期深度巡检 & Markdown 报告导出**
  - 自动校验 PPPoE 路径 **MTU 1492** 是否正常通行；
  - 对比主路由 DNS、腾讯 DNSPod、阿里 IPv4/IPv6 DNS 解析耗时；
  - 体检本机活跃网卡、Wi-Fi 制式/信道/频宽/RSSI/SNR/协商速率及公网 IPv6 状态；
  - 支持一键导出结构化 Markdown 巡检报告。
- **全屋终端连接信息、信号强度与 PoE 功耗（原生适配中兴星云/巡天系列）**
  - 静默拉取在线终端列表、所属副路由节点、5GHz/2.4GHz/有线频段、信号强度（dBm）及 PoE 端口实时功耗，拉取完毕自动注销不占用后台登录名额。
  - 点击总览中任意副路由卡片可直达筛选该节点下的全部终端。
- **强制漂移重选 & 漫游策略调控**
  - **本机一键重选最近节点**：调用 macOS `networksetup` 断开重连 Wi-Fi 强制扫描更强 AP；
  - **全屋任意无线终端「踢出重选」**：通过中兴主路由发送 802.11 Deauth 短暂踢出 4 秒并自动重试清空黑名单，专治手机跨房间粘连远端节点；
  - **App 内直调主路由 MESH 漫游阈值**（5GHz / 2.4GHz / 弱信号强制切换）；
  - **终端持续弱信号提醒**：长期粘连弱信号自动提醒（仅提醒、不自动踢断）。
- **多通道告警 & 开机自启动**
  - 支持 macOS 原生系统通知、**飞书群自定义机器人 Webhook（含可选 HMAC-SHA256 签名校验）**、**飞书自建应用机器人（彩色卡片 + 一键拉群）**、企业微信 / 钉钉 / 通用 JSON Webhook；
  - 内置防刷屏告警冷却与 `LaunchAgent` 一键开机自启。

---

## 环境要求

- **macOS 14.0 (Sonoma) 及以上**（Apple Silicon / Intel 均可编译）
- 已安装 Xcode 或 Apple Command Line Tools（`xcode-select --install`）

---

## 一键编译与安装

```bash
git clone https://github.com/smileplus2027-ops/HomeNetWatch.git
cd HomeNetWatch
chmod +x scripts/build_app.sh scripts/make_icon.swift
./scripts/build_app.sh
```

脚本会自动完成以下全部流程：
1. Release 模式编译原生可执行文件；
2. 矢量渲染并打包 `.icns` 应用图标；
3. 组装 `/Applications/HomeNetWatch.app` 并执行本地 Ad-hoc 签名；
4. 写入 `~/Library/LaunchAgents/com.smileplus.HomeNetWatch.plist` 配置开机自启。

启动应用：

```bash
open /Applications/HomeNetWatch.app
```

> 若从 GitHub Releases 直接下载预编译的 `.app`，因未做 Apple 付费开发者公证，首次运行前请执行一次：
> ```bash
> xattr -cr /Applications/HomeNetWatch.app
> ```

---

## 首次使用配置

1. 打开顶部菜单栏图标 → **「打开主控台」** → **「配置与通知」**；
2. **监控节点与 ARP 哨兵**：按你的实际网段修改主路由 IP（如 `192.168.1.1`）、预期主路由 MAC 及各副路由节点 IP；
3. **中兴主路由设备同步（可选）**：开启同步并填写路由器管理员密码（仅保存在本机 `~/Library/Application Support/HomeNetWatch/config.json`，不上传任何第三方服务器）；
4. **远程告警推送（可选）**：
   - 推荐使用 **「自定义 Webhook」**（在电脑端飞书群添加「自定义机器人」复制 Webhook 链接粘贴即可，也兼容企业微信与钉钉）；
   - 也支持 **「飞书应用机器人」**（填写自建应用 `App ID`、`App Secret` 及接收者 ID）。
5. 点击底部 **「保存并立即生效」**。

---

## 项目结构

```text
HomeNetWatch/
├── Package.swift
├── Sources/HomeNetWatch/
│   ├── HomeNetWatchApp.swift     # 应用入口（MenuBarExtra + Dashboard Window）
│   ├── Models.swift              # 配置与监控数据模型
│   ├── ConfigStore.swift         # 本机 JSON 配置与告警日志持久化
│   ├── NetworkProber.swift       # 并发 Ping / ARP / MTU / DNS / Wi-Fi 探测
│   ├── ZTERouterClient.swift     # 中兴星云/巡天路由器原生 API 客户端
│   ├── MonitorEngine.swift       # 核心调度引擎（快巡检 / 深度巡检 / 漫游控制 / 报告导出）
│   ├── AlertManager.swift        # 桌面通知 + 飞书应用机器人 + 多平台 Webhook
│   ├── LaunchAgentManager.swift  # macOS LaunchAgent 开机自启管理
│   ├── MenuBarView.swift         # 顶部菜单栏弹窗视图
│   └── DashboardView.swift       # 主控台（实时总览 / 接入设备 / 深度巡检 / 告警日志 / 设置）
└── scripts/
    ├── make_icon.swift           # 1024px 矢量应用图标生成器
    └── build_app.sh              # 一键 Release 编译、打包、签名与安装脚本
```

---

## 隐私与安全声明

- 所有配置、密码与日志均仅存储在本地目录 `~/Library/Application Support/HomeNetWatch/`，不包含任何遥测或数据上报。
- 远程请求仅发往你主动配置的路由器内网地址、公共 DNS 探测目标及你自己填写的飞书 / Webhook 地址。

## License

[MIT License](LICENSE)
