# SecGo CloudServer

Cloudflare Workers + Durable Objects (SQLite) + R2 control plane for SecGo, built on `akarin-cloudflare-kit` (`v0.2.0`).

Provides full functional parity with offline LAN Manager (multi-store ready via `storeId`), sub-second Hibernation WebSocket remote control for Kiosk & Supervisor, R2-backed payment QRs / SQLite backups / OTA packages, and a cached AliCloud barcode lookup proxy.

## Stack
- **Runtime**: Cloudflare Workers + Durable Objects (`SQLite` storage + Hibernation WebSockets) + Cloudflare R2
- **Middleware Kit**: `akarin-cloudflare-kit` (`auth`, `session`, `storage`, `realtime`, `http`)
- **Toolchain**: TypeScript 7 (`ES2025`), Vite 8 (Rolldown), `@cloudflare/vite-plugin`, `cf` CLI, Miniflare 5

## Worker Secrets & Variables

| Variable | Description |
| :--- | :--- |
| `GOOGLE_SERVER_CLIENT_ID` / `GOOGLE_CLIENT_IDS` | Allowed Google OAuth client IDs (Web / iOS / Android / Desktop) |
| `GOOGLE_OWNER_SUB` / `GOOGLE_ALLOWED_SUBS` / `GOOGLE_ALLOWED_EMAILS` | Permitted Google admin accounts |
| `MICROSOFT_CLIENT_ID` | Microsoft Entra ID application ID |
| `MICROSOFT_TENANT_ID` | Tenant GUID, or `"consumers"` for personal Microsoft accounts |
| `MICROSOFT_OWNER_OID` / `MICROSOFT_ALLOWED_OIDS` / `MICROSOFT_ALLOWED_EMAILS` | Permitted Microsoft admin accounts |
| `ALLOWED_ORIGINS` | Comma-separated allowed CORS origins (e.g. Cloudflare Pages Manager Web URL) |
| `WORKER_SIGNING_SECRET` | HMAC secret for S3-key-free temporary backup download URLs |
| `ALI_CLOUD_APP_CODE` | AliCloud Barcode API AppCode (kept strictly server-side) |
| `R2_ACCOUNT_ID`, `R2_BUCKET_NAME`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY` | Optional R2 S3 credentials for >100 MB SigV4 presigned OTA uploads/downloads |

## Development & Verification

```bash
cd CloudServer
npm install
npm run typecheck
npm test
npm run dev
npm run deploy
```
