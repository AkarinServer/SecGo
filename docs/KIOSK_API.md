# SecGo Kiosk Management API (`v1.2`)

This document defines the HTTP JSON API exposed by the Kiosk terminal (`port 8081` by default).  
Both the **Manager App** and any future **Web Management Console / Cloud Proxy** manage Kiosk devices exclusively through this API.

---

## 1. Transport, Auth & CORS

- **Base URL**: `http://<kiosk_ip>:8081`
- **Authentication**: Every request (except `OPTIONS` preflight) requires:
  ```http
  Authorization: Bearer <admin_pin>
  ```
- **CORS**: Enabled on all routes (`Access-Control-Allow-Origin: *`, methods `GET, POST, PUT, PATCH, DELETE, OPTIONS`) so browser-based Web consoles can connect directly or through a reverse proxy.
- **Error Format**:
  ```json
  {
    "error": "Human readable message",
    "code": "MACHINE_ERROR_CODE"
  }
  ```
- **LAN Discovery (UDP)**: Broadcast `"SECGO_DISCOVER_V1"` to UDP port `45678`; Kiosk replies with:
  ```json
  {
    "type": "secgo_kiosk",
    "deviceId": "...",
    "kioskId": "A8DC",
    "storeName": "百惠便利店",
    "ip": "192.168.31.137",
    "port": 8081
  }
  ```

---

## 2. Status & Diagnostics

### `GET /status`
Lightweight health check & identity probe.
```json
{
  "status": "online",
  "api_version": "1.2",
  "device": "kiosk",
  "device_id": "0c168354-...",
  "kiosk_id": "A8DC",
  "store_name": "百惠便利店",
  "ip": "192.168.31.137",
  "port": 8081
}
```

### `GET /diagnostics`
Single-call full control-center snapshot.
```json
{
  "api_version": "1.2",
  "timestamp_ms": 1797764000000,
  "device": { "device_id": "...", "kiosk_id": "A8DC", "store_name": "百惠便利店", "ip": "192.168.31.137", "port": 8081, "server_running": true },
  "inventory": { "sku_count": 370, "no_barcode_count": 12 },
  "today": { "paid_order_count": 28, "revenue": 215.5 },
  "payment": { "configured_providers": ["alipay", "wechat"], "has_pending_payment": false, "pending_order_id": null },
  "notifications": {
    "listener_enabled": true,
    "alipay": { "enabled": true, "hasAlipay": true, "updatedAtMs": 0 },
    "wechat": { "enabled": true, "hasWechat": true, "updatedAtMs": 0 }
  },
  "network": { "ip": "192.168.31.137", "port": 8081, "hotspot_enabled": false, "hotspot_mode": null, "hotspot_ssid": null, "mobile_data_enabled": false },
  "ota": { "...": "Supervisor OTA snapshot" },
  "config": { "...": "Full store config object" }
}
```

---

## 3. Store & Display Configuration

### `GET /config`
Returns current persisted configuration.

### `POST /config` / `PUT /config`
Partially or fully updates configuration (immediately applied and mirrored to SQLite `app_meta`).

| Field | Type | Values / Default |
|---|---|---|
| `storeName` | string | Store display name |
| `kioskId` | string | Terminal unit tag (e.g. `01`, `A8DC`) |
| `welcomeMessage` | string | Standby screen CTA copy |
| `scanMode` | string | `usb_hid` \| `camera` \| `manual_only` |
| `voiceEnabled` | bool | Scan beeps & TTS checkout/payment announcements |
| `bagEnabled` | bool | Show right-console quick shopping bag key |
| `bagPrice` | number | Unit price (CNY) |
| `idleTimeoutMinutes` | int | `1..60` (idle retention warning & standby timeout) |
| `backgroundServerEnabled` | bool | Keep HTTP + UDP sync server always on |
| `themeMode` | string | `light` \| `dark` \| `system` |
| `standbyDimEnabled` | bool | Dim LCD backlight to 8% during standby |
| `homeAppPackage` | string? | Optional package launched on exit (`""` clears) |
| `homeAppLabel` | string? | Optional display label for home app |

---

## 4. Inventory, Orders & Payment QRs

- `GET /sync/products?include_deleted=1` — Pull product catalog (includes soft-delete tombstones by default).
- `POST /sync/products` — Batch upsert products. Pass header `X-Sync-Mode: replace` to replace entire catalog.
- `GET /orders` — Pull all orders ordered by `timestamp DESC`.
- `GET /payment_qrs?include_data=0|1` — List configured providers (and optionally base64 images).
- `POST /payment_qr` — Upload single QR: `{"provider": "wechat"|"alipay", "data": "<base64>"}`.
- `POST /payment_qrs` — Upload multiple QRs: `{"items": {"wechat": "<b64>", "alipay": "<b64>"}}`.
- `DELETE /payment_qr/<provider>` — Remove QR for a specific provider.

---

## 5. Backup & Restore

- `GET /backup` — Stream transactional SQLite `kiosk.db` export (includes `products`, `orders`, `app_meta`).
- `POST /restore` — Upload raw SQLite DB bytes (`Content-Type: application/x-sqlite3`); restores `products` and `app_meta` while preserving local orders and current admin PIN.

---

## 6. Notifications & Auto-Verification Probe

- `GET /notifications/alipay`, `GET /notifications/alipay/latest`, `GET /notifications/alipay/payment/latest`
- `GET /notifications/wechat`, `GET /notifications/wechat/latest`, `GET /notifications/wechat/payment/latest`

---

## 7. OTA & Supervisor

- `GET /ota/status` — Supervisor, Kiosk, and semi-auto system ROM OTA snapshot.
- `POST /ota/check` — Trigger immediate OTA check.
- `POST /ota/config` — Push manifest URL, mirror prefix, and auto-update/watchdog flags.
- `POST /ota/push?target=kiosk|supervisor|system&immediate=true|false` — Stream local APK/ZIP package (`X-Sha256`, `X-Rom-Version`, `X-Release-Notes`).
- `POST /ota/system/confirm` — Confirm staged system ROM reboot/install (returns `409` if a payment is pending).
- `POST /ota/system/cancel` — Cancel staged system ROM package.

---

## 8. Admin Security & Remote Maintenance

### `POST /admin/pin`
Rotate the terminal admin PIN remotely (authenticated with the **current** Bearer PIN). Immediately updates active server auth without restarting the HTTP server.
```json
{ "newPin": "654321" }
```
Constraints: `4–6` numeric digits (`^[0-9]{4,6}$`).

### `POST /admin/command`
Execute standardized remote maintenance commands:
```json
{ "command": "pause_watchdog", "params": { "minutes": 15 } }
```

| Command | Params | Behavior |
|---|---|---|
| `wake_supervisor` | — | Wakes `SecGoSupervisor` and refreshes status |
| `pause_watchdog` | `minutes` (`1..120`), `reason` | Pauses mutual watchdog |
| `resume_watchdog` | — | Resumes mutual watchdog |
| `open_launcher` | — | Pauses watchdog 15 min and opens configured home app / launcher |
| `list_apps` | — | Returns launchable Android apps (`apps: [{packageName, label}]`) |
| `open_notification_settings` | — | Opens Android Notification Listener settings on Kiosk |
| `refresh_network` | — | Re-resolves active IP and returns `{ip, port}` |
| `clear_pending_payment` | — | Clears stuck pending payment order marker |
