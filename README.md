<p align="left">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/branding/secgo-lockup-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="assets/branding/secgo-lockup.svg">
    <img alt="SecGo" src="assets/branding/secgo-lockup.svg" height="44">
  </picture>
</p>

# SecGo — Offline-First + Cloud-Synced Self-Checkout Ecosystem

[English](README.md) | [中文](README_zh.md)

![CI](https://github.com/AkarinServer/SecGo/actions/workflows/ci.yml/badge.svg)
![Release](https://github.com/AkarinServer/SecGo/actions/workflows/release.yml/badge.svg)

SecGo is a complete self-checkout ecosystem for convenience stores and small supermarkets built on an **offline-first, cloud-synced** dual-mode architecture. Checkout and local LAN management keep working 100% offline, while online connectivity automatically links kiosks to Cloudflare Workers for zero-config enrollment, real-time multi-device sync, remote fleet control, and 30-day Point-in-Time Recovery (PITR).

---

## ✨ Core Components

| Component | Stack | Highlights |
| --- | --- | --- |
| **CloudServer** | Cloudflare Workers + Durable Objects (SQLite) | Multi-store sync hub, Hibernation WebSocket sub-second remote control, Google/Microsoft OIDC auth, cached AliCloud barcode proxy, rolling device backups & 30-day PITR |
| **Manager (Mobile / Desktop / Web WASM)** | Flutter (Android / iOS / macOS / Windows / Web SkWasm) | Dual LAN + Cloud mode, native cross-platform OIDC sign-in, inventory & CSV import/export, SQL-aggregated revenue & profit analytics, payment QR management, security & session audit |
| **Kiosk (Self-Checkout Terminal)** | Flutter Android (HST-D1 RK3399 1920×1080) | Continuous USB HID scanning, no-barcode catalog, voice prompts, Alipay/WeChat notification auto-verification, auto-cancel payment timeout, zero-config cloud auto-enrollment, LAN HTTP `:8081` server |
| **Supervisor (Watchdog & Ops Agent)** | Kotlin Android (Device Owner) | Foreground watchdog, nightly backup & deferred idle-safe reboot queue, GitHub Releases silent App/ROM OTA, cloud remote command execution |

---

## 🧭 End-to-End Architecture

1. **Zero-Config Auto-Enrollment**: Kiosk and Supervisor ship with built-in cloud endpoint and pre-shared store enrollment key, automatically enrolling by device UUID on boot and opening a Hibernation WebSocket channel.
2. **Real-Time Bidirectional Sync (LAN ↔ Cloud)**:
   - Owners manage inventory, store config, and payment QRs from the **Web Console** or **Native Manager App** (both inside and outside the store LAN).
   - LAN edits on Kiosk push upward to Cloud immediately; checkout completions push incremental orders and decremented stock immediately; offline edits merge cleanly via field-level timestamps.
3. **Unattended Kiosk Reliability & Security**:
   - 5-minute payment timeout triggers a 60-second auto-cancel countdown to clear abandoned carts and return to standby screensaver.
   - Single-use 30s WebSocket tickets for browsers, per-IP PIN brute-force rate limiting on LAN `:8081`, and signature-permission-protected Android notification broadcasts.
   - Rolling 10-backup retention per device, strict same-device restore guards, and persistent 30-day PITR bookmarks / timestamp restores.

---

## ▶️ Quick Start

### 1) CloudServer (Cloudflare Workers)
```bash
cd CloudServer
npm ci
npm run typecheck && npm test
npm run dev
```

### 2) Manager (Native & Web WASM)
```bash
cd Manager
cp .env_template .env
flutter pub get
flutter run                # Native Android / iOS / macOS / Windows
flutter build web --wasm   # Build Web WASM Console
```

### 3) Kiosk
```bash
cd Kiosk
cp .env_template .env
flutter pub get
flutter run
```

### 4) Supervisor
```bash
cd Supervisor
./gradlew testDebugUnitTest
```

---

## 🚀 Automated Release Workflow (GitHub Release + OTA)

The release workflow ([`.github/workflows/release.yml`](.github/workflows/release.yml)) runs on **`v*` tag push** or manual **`workflow_dispatch`** (normal pushes to `main` only run CI and will not cut a release).

### Standard Release Steps
1. **Bump app versions and Android `versionCode`** (unattended OTA requires strictly increasing `versionCode`):
   - `Kiosk/pubspec.yaml`: `version: x.y.z+N`
   - `Manager/pubspec.yaml`: `version: x.y.z+N`
   - `Supervisor/app/build.gradle.kts`: `versionCode` & `versionName`
2. **Run full 4-component verification**:
   ```bash
   (cd CloudServer && npm run typecheck && npm test)
   (cd Kiosk && flutter analyze --no-pub && flutter test --no-pub)
   (cd Manager && flutter analyze --no-pub && flutter test --no-pub && flutter build web --wasm --no-pub)
   (cd Supervisor && ./gradlew testDebugUnitTest)
   ```
3. **Merge into `main` and push the release tag**:
   ```bash
   git tag -a v1.2.0 -m "Release v1.2.0"
   git push origin v1.2.0
   ```
4. **GitHub Actions handles the rest automatically**:
   - Verifies `Kiosk`, `Manager` (including Flutter Web WASM), `CloudServer`, and `Supervisor` in parallel;
   - Builds signed release APKs (`SecGo-Kiosk`, `SecGo-Manager`, `SecGo-Supervisor`) using the fixed release keystore secrets;
   - Generates `ota-manifest.json` for unattended Supervisor app OTA and publishes a GitHub Release with auto-generated release notes;
   - Automatically runs CloudServer checks and deploys `CloudServer` + Web WASM Console if `AKARIN_KIT_SSH_KEY` (read-only Deploy Key for private `Akarin-Cloudflare-Kit`) and `CLOUDFLARE_API_TOKEN` / `CLOUDFLARE_ACCOUNT_ID` are configured in repository Secrets (otherwise deploy locally via `cd CloudServer && npm run deploy`).

---

## 📁 Repository Layout

```
CloudServer/   # Cloudflare Workers + Durable Objects cloud hub & static web host
Manager/       # Owner console & app (Mobile / Desktop / Flutter Web WASM)
Kiosk/         # Customer self-checkout kiosk app (Flutter Android)
Supervisor/    # Android Device Owner watchdog, OTA & cloud ops daemon
.github/       # CI (Flutter + Web WASM + CloudServer + Supervisor) & release workflows
```

---

## 📝 License

MIT — see [LICENSE](LICENSE).
