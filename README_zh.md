<p align="left">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/branding/secgo-lockup-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="assets/branding/secgo-lockup.svg">
    <img alt="SecGo" src="assets/branding/secgo-lockup.svg" height="44">
  </picture>
</p>

# SecGo — 便利店云端 + 离线自助结账生态系统

[English](README.md) | [中文](README_zh.md)

![CI](https://github.com/AkarinServer/SecGo/actions/workflows/ci.yml/badge.svg)
![Release](https://github.com/AkarinServer/SecGo/actions/workflows/release.yml/badge.svg)

SecGo 是面向小型超市与无人/半无人便利店的一体化自助结账生态系统，采用 **离线优先 + 云端实时同步** 双模架构：断网时店内结账与局域网管理 100% 照常运转，联网时自动接入 Cloudflare Workers 边缘云实现零配置入网、多端实时同步、远程运维与 30 天时光机灾备。

---

## ✨ 四大核心组件

| 组件 | 技术栈 | 职责与亮点 |
| --- | --- | --- |
| **CloudServer** | Cloudflare Workers + Durable Objects (SQLite) | 多门店实时同步中枢、Hibernation WebSocket 亚秒级远控、Google/Microsoft OIDC 认证、阿里云条码缓存代理、终端备份与 30 天 PITR 时光机 |
| **Manager（移动/桌面/Web WASM）** | Flutter (Android / iOS / macOS / Windows / Web SkWasm) | 局域网 + 云端双模管理：原生 OIDC 登录、商品建档与 CSV 批量导入导出、全量 SQL 营收与毛利分析、收款码管理、远程控制与安全权限审计 |
| **Kiosk（自助收银终端）** | Flutter Android（适配 RK3399 1920×1080 一体机） | 连续 USB HID 扫码、无条码选品、语音播报、微信/支付宝收款通知自动核销、支付超时自动取消防占屏、开机零配置直连云端、内置局域网 HTTP `:8081` 服务 |
| **Supervisor（硬件看门狗与运维代理）** | Kotlin Android (Device Owner) | 前台看门狗守护、夜间自动备份与空闲安全重启（延迟队列）、GitHub Releases 静默 App/系统 ROM OTA、云端实时指令执行 |

---

## 🧭 全链路数据与运维流程

1. **开机零配置入网**：Kiosk 与 Supervisor 内置云端接入地址与预置门店密钥，联网启动后按设备 UUID 自动注册并建立 Hibernation WebSocket 长连接，终端直接出现在 Web 控制台。
2. **商品与配置双通道同步**：
   - 店主可在 **Web 控制台**、**手机/桌面 Manager App（外出云端或店内局域网）** 中扫码建档、调价、修改门店配置或上传收款码；
   - 任何一端（LAN 或云端）的变更都会实时双向同步至云端与门店 Kiosk，断网本地 SQLite 仍可独立运行，联网后按字段级时间戳自动合并。
3. **无人值守结账体验**：
   - 顾客扫码/手选商品 -> 展示微信/支付宝收款码 -> 监听到收款通知自动完成核销并扣减库存；
   - 结账完成后增量订单与库存变化实时回传云端；若 5 分钟未支付则弹出 60 秒自动取消倒计时并回到待机屏保。
4. **安全与灾备**：
   - WebSocket 采用一次性 30 秒短期 Ticket 鉴权；局域网 PIN 接口内置防爆破限流；Android 内部收款广播采用包名 + 签名权限隔离；
   - 支持单设备 10 份云端 SQLite 滚动备份、严格同设备远程恢复校验，以及 Durable Object SQLite 30 天任意时间点 / 书签 PITR 回滚。

---

## ▶️ 快速开始

### 1) CloudServer（Cloudflare Workers）
```bash
cd CloudServer
npm ci
npm run typecheck && npm test
npm run dev
```

### 2) Manager（Flutter 原生 / Web WASM）
```bash
cd Manager
cp .env_template .env
flutter pub get
flutter run                # 原生桌面/移动双模
flutter build web --wasm   # 构建 Web WASM 控制台
```

### 3) Kiosk（自助收银端）
```bash
cd Kiosk
cp .env_template .env
flutter pub get
flutter run
```

### 4) Supervisor（Android 运维守护进程）
```bash
cd Supervisor
./gradlew testDebugUnitTest
```

---

## 🚀 自动化发版流程（GitHub Release + OTA）

发版工作流（[`.github/workflows/release.yml`](.github/workflows/release.yml)）支持 **推送 `v*` Tag 自动触发** 或在 GitHub Actions 页面 **手动触发（`workflow_dispatch`）**，合并普通 commit 到 `main` 不会误发版。

### 标准发版步骤
1. **递增版本号与 `versionCode`**（Android 静默 OTA 要求 `versionCode` 严格递增）：
   - `Kiosk/pubspec.yaml`：`version: x.y.z+N`
   - `Manager/pubspec.yaml`：`version: x.y.z+N`
   - `Supervisor/app/build.gradle.kts`：`versionCode` 与 `versionName`
2. **本地四端回归验证**：
   ```bash
   (cd CloudServer && npm run typecheck && npm test)
   (cd Kiosk && flutter analyze --no-pub && flutter test --no-pub)
   (cd Manager && flutter analyze --no-pub && flutter test --no-pub && flutter build web --wasm --no-pub)
   (cd Supervisor && ./gradlew testDebugUnitTest)
   ```
3. **合并到 `main` 并推送版本 Tag**：
   ```bash
   git tag -a v1.2.0 -m "Release v1.2.0"
   git push origin v1.2.0
   ```
4. **GitHub Actions 全自动执行**：
   - 并行校验 `Kiosk`、`Manager`（含 Web WASM）、`CloudServer` 与 `Supervisor`；
   - 使用固定发布签名密钥打包 3 个 Release APK（`SecGo-Kiosk`、`SecGo-Manager`、`SecGo-Supervisor`）；
   - 自动生成 `ota-manifest.json`（门店 Supervisor 检测到后自动静默升级）并发布 GitHub Release（自动生成变更日志）；
   - 如仓库 Secrets 已配置 `AKARIN_KIT_SSH_KEY`（只读 Deploy Key，用于拉取私有依赖 `Akarin-Cloudflare-Kit`）与 `CLOUDFLARE_API_TOKEN` / `CLOUDFLARE_ACCOUNT_ID`，自动执行 CloudServer 校验并部署 `CloudServer` + Web WASM 控制台到 `secgo.akarin.moe`；未配置时可在本地运行 `cd CloudServer && npm run deploy`。

---

## 📁 目录结构

```
CloudServer/   # Cloudflare Workers + Durable Objects 云端中枢与 Web 静态托管
Manager/       # 店主管理端（Android / iOS / macOS / Windows / Flutter Web WASM）
Kiosk/         # 顾客自助结账终端（Flutter Android）
Supervisor/    # Android Device Owner 看门狗、OTA 与云端运维代理
.github/       # CI（Flutter + Web WASM + CloudServer + Supervisor）与自动发布工作流
```

---

## 📝 许可证

MIT — 详见 [LICENSE](LICENSE)。
