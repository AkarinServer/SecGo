# GEMINI - SecGo Self-Checkout Ecosystem

## Overview
SecGo is an offline-first, cloud-synced self-checkout ecosystem for convenience stores and small supermarkets. Store owners manage inventory, pricing, payment QRs, and fleet operations via the Manager App (Android/iOS/macOS/Windows) or the Cloudflare-hosted Flutter Web WASM Console, while customers scan items and pay via merchant QR codes on dedicated Android kiosk terminals.

The system operates reliably **fully offline on a local network** while automatically syncing with **CloudServer (Cloudflare Workers + Durable Objects)** whenever internet connectivity is available.

## Architecture
The ecosystem consists of four main components:

1. **CloudServer (TypeScript / Cloudflare Workers + Durable Objects SQLite):**
   * **Responsibility:** Multi-store sync hub, real-time Hibernation WebSocket control plane, Google/Microsoft OIDC admin auth & allowlist/session management, cached AliCloud barcode lookup proxy, device backups, and 30-day PITR bookmarks.
   * **Zero-Config Enrollment:** Pre-shared `DEVICE_ENROLL_KEY` enables Kiosk and Supervisor to auto-enroll on first boot by device UUID without manual pairing.

2. **Manager App & Web Console (Flutter):**
   * **Responsibility:** Dual-mode (LAN + Cloud) store owner tool.
   * **Key Features:** Native cross-platform OIDC sign-in, barcode scanning, product CRUD & CSV import/export, full-range SQL revenue & gross-profit analytics, payment QR upload, remote fleet control, and disaster recovery (backups & PITR).
   * **Web Constraint:** `CloudConsoleScreen` and `CloudApiClient` are strictly pure-Dart (zero `dart:io` or `sqflite`) for Flutter Web SkWasm builds.

3. **Kiosk App (Flutter Android):**
   * **Responsibility:** Unattended customer checkout experience + embedded LAN HTTP `:8081` server.
   * **Key Features:** Continuous USB HID scanning, no-barcode grid, voice prompts, Alipay/WeChat notification verification, auto-cancel payment timeout, real-time incremental order/stock sync to Cloud, and upward LAN-to-Cloud config/QR sync.
   * **Hardware Target:** HST-D1 All-in-One Kiosk (RK3399, eDP 1920×1080 LCD, USB HID Barcode Scanner).

4. **Supervisor App (Kotlin Android Device Owner):**
   * **Responsibility:** Unattended hardware reliability daemon.
   * **Key Features:** Foreground kiosk watchdog, deferred idle-safe reboot queue, nightly backup, silent App & ROM OTA via GitHub Releases, and cloud remote command execution.

## Directory Structure
* `/CloudServer`: Cloudflare Workers + Durable Objects backend & Web Console deployment scripts.
* `/Manager`: Flutter multi-platform owner app & Web WASM console.
* `/Kiosk`: Flutter Android self-checkout kiosk app.
* `/Supervisor`: Kotlin Android Device Owner watchdog & OTA daemon.
* `.github/workflows`: CI (`ci.yml`) and release (`release.yml`) automation.
