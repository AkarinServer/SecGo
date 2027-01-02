import { createOidcConfigFromEnv, verifyOidcToken } from "akarin-cloudflare-kit/auth";
import {
  authenticateBearer,
  BodyTooLargeError,
  createLogger,
  handleCorsPreflight,
  InvalidBodyError,
  jsonResponse,
  OPAQUE_TOKEN_PATTERN,
  randomToken,
  readBytes,
  readJson,
  sha256Base64Url,
  sha256Hex,
  timingSafeEqualString,
  unauthorizedResponse,
  withCors,
  type CorsOptions,
} from "akarin-cloudflare-kit/http";
import {
  createR2PresignedUrl,
  R2ObjectHelper,
  signWorkerUrl,
  verifyWorkerUrl,
} from "akarin-cloudflare-kit/storage";
import { isValidBarcode, lookupAliCloudBarcode } from "./barcode.js";
import type {
  DeviceCommandType,
  DeviceHeartbeatPayload,
  Env,
  JsonObject,
  RpcAdminSession,
  RpcDeviceAuth,
} from "./types.js";

export { StoreHub } from "./store-hub.js";

const AUTH_HUB_NAME = "__auth__";
const SAFE_ID_PATTERN = /^[A-Za-z0-9._-]{1,64}$/;
const MAX_QR_BYTES = 5 * 1024 * 1024; // 5 MiB
const MAX_BACKUP_BYTES = 95 * 1024 * 1024; // 95 MiB (stay under Workers 100 MiB cap)
const MAX_SQLITE_BACKUP_BYTES = 25 * 1024 * 1024; // 25 MiB when stored in DO SQLite chunks
const SQLITE_BACKUP_CHUNK_BYTES = 512 * 1024; // 512 KiB per SQLite BLOB row
const MAX_BACKUPS_PER_DEVICE = 10;
const VALID_COMMAND_TYPES = new Set<DeviceCommandType>([
  "reboot",
  "ota_check",
  "ota_push",
  "ota_system_confirm",
  "ota_system_cancel",
  "backup_now",
  "restore_backup",
  "relaunch_kiosk",
  "pause_watchdog",
  "resume_watchdog",
  "update_ota_config",
  "update_pin",
  "sync_products",
  "sync_config",
  "sync_qrs",
  "fetch_diagnostics",
]);

const logger = createLogger("secgo-cloud");

function buildCorsOptions(env: Env): CorsOptions {
  const origins = (env.ALLOWED_ORIGINS ?? "")
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean);
  return {
    allowedOrigins: origins.length > 0 ? origins : ["*"],
    allowedHeaders: ["Authorization", "Content-Type", "X-Sha256"],
  };
}

function getAuthHub(env: Env) {
  return env.STORE_HUB.get(env.STORE_HUB.idFromName(AUTH_HUB_NAME));
}

function getStoreHub(env: Env, storeId: string) {
  return env.STORE_HUB.get(env.STORE_HUB.idFromName(`store:${storeId}`));
}

async function evictAdminSocketsAcrossStores(
  env: Env,
  authHub: ReturnType<typeof getAuthHub>,
  hashes: string[],
  reason: string,
): Promise<void> {
  if (hashes.length === 0) return;
  const stores = await authHub.listKnownStores();
  await Promise.all(
    stores.map((s) =>
      getStoreHub(env, s.storeId)
        .evictSocketsByTokenHashes(hashes, reason)
        .catch(() => 0),
    ),
  );
}

async function authAdmin(request: Request, env: Env) {
  const authHub = getAuthHub(env);
  return await authenticateBearer<RpcAdminSession>(request, async (h) => {
    const res = await authHub.verifyAdminSession(h);
    return res ? ({ ...res } as RpcAdminSession) : null;
  });
}

async function authDevice(request: Request, env: Env, storeId: string, scope?: string) {
  const hub = getStoreHub(env, storeId);
  return await authenticateBearer<RpcDeviceAuth>(request, async (h) => {
    const res = await hub.verifyDeviceToken(h, scope);
    return res ? ({ ...res } as RpcDeviceAuth) : null;
  });
}

function isSafeId(id: string): boolean {
  return SAFE_ID_PATTERN.test(id) && id !== "__auth__";
}

function sanitizeR2KeySegment(raw: string): string {
  return raw.replace(/[^A-Za-z0-9._-]/g, "_");
}

async function buildBackupDownloadResponse(
  env: Env,
  hub: ReturnType<typeof getStoreHub>,
  meta: { id: string; deviceId: string; r2Key: string; sizeBytes: number; sha256: string },
): Promise<Response> {
  const filename = `${meta.deviceId}_${meta.id}.db`;
  if (env.R2_BUCKET && !meta.r2Key.startsWith("sqlite:")) {
    const resp = await R2ObjectHelper.getResponse(env.R2_BUCKET, meta.r2Key, {
      downloadFilename: filename,
    });
    return resp ?? jsonResponse({ error: "Backup object missing in R2" }, 404);
  }
  const chunkCount = await hub.getBackupChunkCount(meta.id);
  if (chunkCount <= 0) {
    return jsonResponse({ error: "Backup data missing in SQLite" }, 404);
  }
  const stream = new ReadableStream<Uint8Array>({
    async start(controller) {
      try {
        for (let i = 0; i < chunkCount; i++) {
          const chunk = await hub.getBackupChunk(meta.id, i);
          if (chunk) controller.enqueue(new Uint8Array(chunk));
        }
        controller.close();
      } catch (err) {
        controller.error(err);
      }
    },
  });
  return new Response(stream, {
    status: 200,
    headers: {
      "Content-Type": "application/x-sqlite3",
      "Content-Disposition": `attachment; filename="${filename}"`,
      "Content-Length": String(meta.sizeBytes),
      "X-Sha256": meta.sha256,
      "Cache-Control": "no-store",
    },
  });
}

async function handleRequest(request: Request, env: Env): Promise<Response> {
  const url = new URL(request.url);
  const { pathname } = url;

  if (pathname === "/health" && request.method === "GET") {
    return jsonResponse({ ok: true, service: "secgo-cloud", timestampMs: Date.now() });
  }

  const authHub = getAuthHub(env);

  // ==================== 1. Admin OIDC Session Login ====================
  if (pathname === "/api/session" && request.method === "POST") {
    const body = await readJson(request, 16_384);
    const provider = typeof body.provider === "string" ? body.provider.trim().toLowerCase() : "";
    const oidcConfig = createOidcConfigFromEnv(env);
    const dynamicEntries = await authHub.listAdminAllowlist();

    const bootstrapGoogleEmails = new Set(
      (oidcConfig.google?.allowedEmails ?? []).map((e) => e.trim().toLowerCase()),
    );
    const bootstrapMsEmails = new Set(
      (oidcConfig.microsoft?.allowedEmails ?? []).map((e) => e.trim().toLowerCase()),
    );
    const googleOwnerSub = oidcConfig.google?.ownerSub?.trim();
    const msOwnerOid = oidcConfig.microsoft?.ownerOid?.trim();

    if (oidcConfig.microsoft) {
      if (
        !oidcConfig.microsoft.tenantId ||
        env.MICROSOFT_TENANT_ID?.trim().toLowerCase() === "common"
      ) {
        oidcConfig.microsoft.tenantId = undefined;
        oidcConfig.microsoft.allowMultiTenant = true;
      }
    }

    const verified = await verifyOidcToken(provider, body.idToken, {
      ...oidcConfig,
      authorize: (claims) => {
        const email = claims.email?.trim().toLowerCase() ?? "";
        const emailOk = Boolean(email) && claims.emailVerified !== false;

        if (provider === "google") {
          if (googleOwnerSub && claims.sub === googleOwnerSub) {
            return { allowed: true, role: "owner" };
          }
          if (oidcConfig.google?.allowedSubs?.includes(claims.sub)) {
            return { allowed: true, role: "owner" };
          }
          if (emailOk && bootstrapGoogleEmails.has(email)) {
            return { allowed: true, role: "owner" };
          }
          if (
            emailOk &&
            dynamicEntries.some(
              (e) => (e.provider === "all" || e.provider === "google") && e.email === email,
            )
          ) {
            return { allowed: true, role: "admin" };
          }
          return false;
        }

        if (provider === "microsoft") {
          if (msOwnerOid && claims.oid === msOwnerOid) {
            return { allowed: true, role: "owner" };
          }
          if (
            oidcConfig.microsoft?.allowedIdentities?.some(
              (id) => id.oid === claims.oid && (!id.tid || id.tid === claims.tid),
            )
          ) {
            return { allowed: true, role: "owner" };
          }
          if (emailOk && bootstrapMsEmails.has(email)) {
            return { allowed: true, role: "owner" };
          }
          if (
            emailOk &&
            dynamicEntries.some(
              (e) => (e.provider === "all" || e.provider === "microsoft") && e.email === email,
            )
          ) {
            return { allowed: true, role: "admin" };
          }
          return false;
        }

        return false;
      },
      onUpstreamError: (p, code) => logger.warn("oidc_upstream_error", { provider: p, code }),
    });
    if (!verified.ok) {
      logger.warn("oidc_login_rejected", {
        provider,
        reason: verified.reason,
        detail: verified.detail,
      });
      return jsonResponse({ error: verified.detail || verified.reason }, verified.status);
    }

    const device = typeof body.device === "string" && body.device.trim()
      ? body.device.trim().slice(0, 64)
      : `web_${randomToken(8)}`;
    const label = typeof body.label === "string" && body.label.trim()
      ? body.label.trim().slice(0, 64)
      : "Manager";

    const token = randomToken();
    const hash = await sha256Base64Url(token);
    const subjectIdentity = verified.claims.email?.trim().toLowerCase() || verified.claims.principal;
    const session = await authHub.createAdminSession({
      hash,
      subject: subjectIdentity,
      device,
      label,
      provider,
      role: verified.role,
    });
    return jsonResponse({
      token,
      subject: session.subject,
      role: session.role,
      device: session.device,
      expires: session.expires,
    });
  }

  // ==================== 2. Signed Temporary File Downloads/Uploads (No Bearer needed) ====================
  const signedBackupMatch = /^\/api\/signed\/stores\/([^/]+)\/backups\/([^/]+)$/.exec(pathname);
  if (signedBackupMatch && request.method === "GET") {
    const storeId = decodeURIComponent(signedBackupMatch[1]!);
    const backupId = decodeURIComponent(signedBackupMatch[2]!);
    if (!isSafeId(storeId) || !isSafeId(backupId)) {
      return jsonResponse({ error: "Invalid identifier" }, 400);
    }

    const dlToken = url.searchParams.get("dlToken")?.trim() ?? "";
    if (dlToken && OPAQUE_TOKEN_PATTERN.test(dlToken)) {
      const tokenHash = await sha256Base64Url(dlToken);
      const valid = await authHub.verifyBackupDownloadToken(tokenHash, storeId, backupId);
      if (!valid) {
        return jsonResponse({ error: "Download token invalid or expired" }, 403);
      }
    } else {
      const secret = env.WORKER_SIGNING_SECRET?.trim();
      if (!secret) return jsonResponse({ error: "Signed URLs not configured" }, 503);
      const verified = await verifyWorkerUrl(request, secret, {
        expectedScope: `backup:${storeId}:${backupId}`,
      });
      if (!verified.ok) {
        return jsonResponse({ error: `Signed URL invalid: ${verified.reason}` }, 403);
      }
    }

    const hub = getStoreHub(env, storeId);
    const meta = await hub.getBackupMeta(backupId);
    if (!meta) return jsonResponse({ error: "Backup not found" }, 404);
    return buildBackupDownloadResponse(env, hub, meta);
  }

  // ==================== 3. Admin Session & Store Management ====================
  if (pathname === "/api/sessions" && request.method === "GET") {
    const auth = await authAdmin(request, env);
    if (!auth.ok) return auth.response;
    const sessions = await authHub.listAdminSessions();
    return jsonResponse({
      current: auth.principal.device,
      currentRole: auth.principal.role,
      currentSubject: auth.principal.subject,
      sessions,
    });
  }

  if (pathname === "/api/sessions/revoke" && request.method === "POST") {
    const auth = await authAdmin(request, env);
    if (!auth.ok) return auth.response;
    const body = await readJson(request, 4096);
    const device = typeof body.device === "string" ? body.device.trim() : "";
    if (!device || device === auth.principal.device) {
      return jsonResponse({ error: "Invalid target device" }, 400);
    }
    const res = await authHub.revokeAdminDevice(device);
    await evictAdminSocketsAcrossStores(env, authHub, res.revokedHashes, "Session revoked");
    return jsonResponse({ ok: true, revokedCount: res.revokedCount });
  }

  if (pathname === "/api/sessions/revoke-others" && request.method === "POST") {
    const auth = await authAdmin(request, env);
    if (!auth.ok) return auth.response;
    const res = await authHub.revokeOtherAdminSessions(auth.tokenHash);
    await evictAdminSocketsAcrossStores(env, authHub, res.revokedHashes, "Session revoked");
    return jsonResponse({ ok: true, revokedCount: res.revokedCount });
  }

  if (pathname === "/api/stores") {
    const auth = await authAdmin(request, env);
    if (!auth.ok) return auth.response;
    if (request.method === "GET") {
      return jsonResponse({ stores: await authHub.listKnownStores() });
    }
    if (request.method === "POST") {
      const body = await readJson(request, 4096);
      const storeId = typeof body.storeId === "string" ? body.storeId.trim() : "";
      if (!isSafeId(storeId)) {
        return jsonResponse({ error: "Invalid storeId (alphanumeric, ., _, - up to 64 chars)" }, 400);
      }
      const label = typeof body.label === "string" ? body.label.trim() : "";
      await authHub.touchKnownStore(storeId, label);
      return jsonResponse({ ok: true, stores: await authHub.listKnownStores() });
    }
  }

  // ==================== 3.5 Admin Allowlist Management (Owner-only mutations) ====================
  if (pathname === "/api/admin/allowlist") {
    const auth = await authAdmin(request, env);
    if (!auth.ok) return auth.response;

    if (request.method === "GET") {
      const cfg = createOidcConfigFromEnv(env);
      const dynamic = await authHub.listAdminAllowlist();
      return jsonResponse({
        canManage: auth.principal.role === "owner",
        bootstrap: {
          google: cfg.google?.allowedEmails ?? [],
          microsoft: cfg.microsoft?.allowedEmails ?? [],
        },
        dynamic,
      });
    }

    if (auth.principal.role !== "owner") {
      return jsonResponse({ error: "Only store owner can modify admin allowlist" }, 403);
    }

    if (request.method === "POST") {
      const body = await readJson(request, 4096);
      const email = typeof body.email === "string" ? body.email.trim().toLowerCase() : "";
      const provider =
        typeof body.provider === "string" ? body.provider.trim().toLowerCase() : "all";
      if (!email || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
        return jsonResponse({ error: "Invalid email address" }, 400);
      }
      if (provider !== "all" && provider !== "google" && provider !== "microsoft") {
        return jsonResponse({ error: "Provider must be all, google, or microsoft" }, 400);
      }
      const entry = await authHub.addAdminAllowlist({
        provider,
        email,
        addedBy: auth.principal.subject,
      });
      return jsonResponse({ ok: true, entry });
    }

    if (request.method === "DELETE") {
      const provider = (url.searchParams.get("provider") ?? "all").trim().toLowerCase();
      const email = (url.searchParams.get("email") ?? "").trim().toLowerCase();
      if (!email) {
        return jsonResponse({ error: "Missing email query parameter" }, 400);
      }
      const deleted = await authHub.removeAdminAllowlist(provider, email);
      // Immediately revoke active sessions belonging to the removed email (unless still in bootstrap)
      let revokedSessions = 0;
      const cfg = createOidcConfigFromEnv(env);
      const stillBootstrap =
        (cfg.google?.allowedEmails ?? []).some((e) => e.toLowerCase() === email) ||
        (cfg.microsoft?.allowedEmails ?? []).some((e) => e.toLowerCase() === email);
      const remainingDynamic = (await authHub.listAdminAllowlist()).some((e) => e.email === email);
      if (deleted && !stillBootstrap && !remainingDynamic) {
        const rev = await authHub.revokeAdminSessionsBySubject(email);
        revokedSessions = rev.revokedCount;
        await evictAdminSocketsAcrossStores(env, authHub, rev.revokedHashes, "Allowlist access removed");
      }
      return jsonResponse({ ok: true, deleted, revokedSessions });
    }
  }

  // ==================== 4. AliCloud Barcode Proxy (Cached in DO SQLite) ====================
  const barcodeMatch = /^\/api\/barcode\/([^/]+)$/.exec(pathname);
  if (barcodeMatch && request.method === "GET") {
    const barcode = decodeURIComponent(barcodeMatch[1]!).trim();
    if (!isValidBarcode(barcode)) {
      return jsonResponse({ error: "Invalid barcode" }, 400);
    }
    // Allow either authenticated admin OR authenticated device (pass ?storeId=... for device)
    const storeIdForDev = url.searchParams.get("storeId")?.trim() || "default";
    const adminAuth = await authAdmin(request, env);
    if (!adminAuth.ok) {
      if (!isSafeId(storeIdForDev)) return adminAuth.response;
      const devAuth = await authDevice(request, env, storeIdForDev);
      if (!devAuth.ok) return devAuth.response;
    }

    const cached = await authHub.getCachedBarcode(barcode);
    if (cached) {
      return jsonResponse(cached);
    }
    const lookedUp = await lookupAliCloudBarcode(barcode, env);
    if (!lookedUp.ok) {
      return jsonResponse({ error: lookedUp.error }, lookedUp.status);
    }
    await authHub.putCachedBarcode(lookedUp.data);
    return jsonResponse(lookedUp.data);
  }

  // ==================== 5. Store-scoped Routes (`/api/stores/:storeId/...`) ====================
  const storePrefix = /^\/api\/stores\/([^/]+)(\/.*)$/.exec(pathname);
  if (!storePrefix) {
    return jsonResponse({ error: "Not found" }, 404);
  }
  const storeId = decodeURIComponent(storePrefix[1]!);
  const subPath = storePrefix[2]!;
  if (!isSafeId(storeId)) {
    return jsonResponse({ error: "Invalid storeId" }, 400);
  }
  const hub = getStoreHub(env, storeId);

  // --- 5.0 Zero-Config Device Auto-Enrollment (Pre-shared store key -> deviceToken) ---
  if (subPath === "/devices/enroll" && request.method === "POST") {
    const expectedKey = env.DEVICE_ENROLL_KEY?.trim() ?? "";
    if (!expectedKey) {
      return jsonResponse({ error: "Device auto-enrollment not configured" }, 503);
    }
    const body = await readJson(request, 8192);
    const providedKey = typeof body.enrollKey === "string" ? body.enrollKey.trim() : "";
    if (!providedKey || !timingSafeEqualString(providedKey, expectedKey)) {
      return jsonResponse({ error: "Invalid enrollment key" }, 403);
    }
    const deviceId = typeof body.deviceId === "string" ? body.deviceId.trim() : "";
    if (!isSafeId(deviceId)) {
      return jsonResponse({ error: "Invalid deviceId" }, 400);
    }
    const label =
      typeof body.label === "string" && body.label.trim()
        ? body.label.trim().slice(0, 64)
        : `SecGo Kiosk (${deviceId.slice(0, 8)})`;

    const deviceToken = randomToken();
    const hash = await sha256Base64Url(deviceToken);
    const paired = await hub.pairDevice({
      hash,
      deviceId,
      storeId,
      label,
      scopes: ["control", "sync"],
    });
    await authHub.touchKnownStore(storeId);
    return jsonResponse({ ok: true, deviceToken, ...paired });
  }

  // --- 5.0.5 Short-Lived Single-Use Admin WebSocket Ticket (keeps Bearer out of URLs/logs) ---
  if (subPath === "/ws-ticket" && request.method === "POST") {
    const adminAuth = await authAdmin(request, env);
    if (!adminAuth.ok) return adminAuth.response;
    const ticket = randomToken();
    const ticketHash = await sha256Base64Url(ticket);
    const { expiresAt } = await authHub.createWsTicket({
      hash: ticketHash,
      storeId,
      tokenHash: adminAuth.tokenHash,
      subjectId: adminAuth.principal.device,
      role: "admin",
      sessionExpires: adminAuth.principal.expires,
      ttlMs: 30_000,
    });
    await authHub.touchKnownStore(storeId);
    return jsonResponse({ ok: true, ticket, expiresAt });
  }

  // --- 5.1 Realtime WebSocket (Admin or Device) ---
  if (subPath === "/ws") {
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return jsonResponse({ error: "Expected WebSocket upgrade" }, 426);
    }
    // Strip any client-supplied internal headers before authenticating
    const cleanHeaders = new Headers();
    request.headers.forEach((v, k) => {
      if (!k.toLowerCase().startsWith("x-internal-")) {
        cleanHeaders.set(k, v);
      }
    });

    // 1. Prefer short-lived single-use ?ticket= for browser WebSockets (never leaks Bearer token)
    const qTicket = url.searchParams.get("ticket")?.trim() ?? "";
    if (qTicket && OPAQUE_TOKEN_PATTERN.test(qTicket)) {
      const ticketHash = await sha256Base64Url(qTicket);
      const consumed = await authHub.consumeWsTicket(ticketHash, storeId);
      if (consumed) {
        cleanHeaders.set("x-internal-actor", "admin");
        cleanHeaders.set("x-internal-token-hash", consumed.tokenHash);
        cleanHeaders.set("x-internal-subject-id", consumed.subjectId);
        cleanHeaders.set("x-internal-role", consumed.role);
        if (consumed.sessionExpires !== null) {
          cleanHeaders.set("x-internal-expires", String(consumed.sessionExpires));
        }
        return hub.fetch(new Request(request.url, { headers: cleanHeaders }));
      }
      return unauthorizedResponse();
    }

    // 2. Standard Authorization: Bearer header (Native apps, Kiosk, tests)
    const adminAuth = await authAdmin(request, env);
    if (adminAuth.ok) {
      cleanHeaders.set("x-internal-actor", "admin");
      cleanHeaders.set("x-internal-token-hash", adminAuth.tokenHash);
      cleanHeaders.set("x-internal-subject-id", adminAuth.principal.device);
      cleanHeaders.set("x-internal-role", "admin");
      cleanHeaders.set("x-internal-expires", String(adminAuth.principal.expires));
      return hub.fetch(new Request(request.url, { headers: cleanHeaders }));
    }

    const devAuth = await authDevice(request, env, storeId, "control");
    if (devAuth.ok) {
      cleanHeaders.set("x-internal-actor", "device");
      cleanHeaders.set("x-internal-token-hash", devAuth.tokenHash);
      cleanHeaders.set("x-internal-subject-id", devAuth.principal.deviceId);
      cleanHeaders.set("x-internal-role", "device");
      return hub.fetch(new Request(request.url, { headers: cleanHeaders }));
    }

    return unauthorizedResponse();
  }

  // --- 5.2 Device-authenticated Endpoints ---
  if (subPath === "/device/heartbeat" && request.method === "POST") {
    const devAuth = await authDevice(request, env, storeId, "control");
    if (!devAuth.ok) return devAuth.response;
    const payload = await readJson<DeviceHeartbeatPayload & JsonObject>(request, 32_768);
    const res = await hub.recordHeartbeat(devAuth.principal.deviceId, payload);
    return jsonResponse(res);
  }

  const ackMatch = /^\/device\/commands\/([^/]+)\/ack$/.exec(subPath);
  if (ackMatch && request.method === "POST") {
    const devAuth = await authDevice(request, env, storeId, "control");
    if (!devAuth.ok) return devAuth.response;
    const body = await readJson(request, 32_768);
    const status = body.status;
    if (
      status !== "running" &&
      status !== "deferred" &&
      status !== "succeeded" &&
      status !== "failed"
    ) {
      return jsonResponse({ error: "Invalid command ack status" }, 400);
    }
    const updated = await hub.ackCommand({
      deviceId: devAuth.principal.deviceId,
      commandId: decodeURIComponent(ackMatch[1]!),
      status,
      result:
        typeof body.result === "object" && body.result !== null
          ? (body.result as JsonObject)
          : null,
    });
    if (!updated) return jsonResponse({ error: "Command not found" }, 404);
    return jsonResponse({ ok: true, command: updated });
  }

  if (subPath === "/orders/push" && request.method === "POST") {
    const devAuth = await authDevice(request, env, storeId, "sync");
    if (!devAuth.ok) return devAuth.response;
    const body = await readJson(request, 2 * 1024 * 1024);
    const orders = Array.isArray(body.orders) ? (body.orders as JsonObject[]) : null;
    if (!orders) return jsonResponse({ error: "Expected orders array" }, 400);
    const res = await hub.pushOrders(devAuth.principal.deviceId, orders);
    return jsonResponse({ ok: true, ...res });
  }

  // --- 5.3 Shared Admin OR Device Endpoints (Products, Device Config/QRs/Backups) ---
  if (subPath === "/products" && request.method === "GET") {
    const adminAuth = await authAdmin(request, env);
    if (!adminAuth.ok) {
      const devAuth = await authDevice(request, env, storeId, "sync");
      if (!devAuth.ok) return devAuth.response;
    }
    const includeDeleted = url.searchParams.get("include_deleted") !== "0";
    const products = await hub.listProducts(includeDeleted);
    return jsonResponse({ products });
  }

  if (subPath === "/products/sync" && request.method === "POST") {
    let tokenHash: string;
    const adminAuth = await authAdmin(request, env);
    if (adminAuth.ok) {
      tokenHash = adminAuth.tokenHash;
    } else {
      const devAuth = await authDevice(request, env, storeId, "sync");
      if (!devAuth.ok) return devAuth.response;
      tokenHash = devAuth.tokenHash;
    }
    const body = await readJson(request, 4 * 1024 * 1024);
    const items = Array.isArray(body.products) ? (body.products as JsonObject[]) : null;
    if (!items) return jsonResponse({ error: "Expected products array" }, 400);
    const res = await hub.syncProducts(items, { excludeTokenHash: tokenHash });
    return jsonResponse({ ok: true, ...res });
  }

  const qrItemMatch = /^\/devices\/([^/]+)\/qrs\/([^/]+)$/.exec(subPath);
  if (qrItemMatch && request.method === "GET") {
    let deviceId = decodeURIComponent(qrItemMatch[1]!);
    const provider = decodeURIComponent(qrItemMatch[2]!).trim().toLowerCase();
    const adminAuth = await authAdmin(request, env);
    if (!adminAuth.ok) {
      const devAuth = await authDevice(request, env, storeId, "sync");
      if (!devAuth.ok) return unauthorizedResponse();
      deviceId = devAuth.principal.deviceId;
    }
    const meta = await hub.getDeviceQrMeta(deviceId, provider);
    if (!meta) return jsonResponse({ error: "QR not found" }, 404);
    if (env.R2_BUCKET && !meta.r2Key.startsWith("sqlite:")) {
      const resp = await R2ObjectHelper.getResponse(env.R2_BUCKET, meta.r2Key);
      return resp ?? jsonResponse({ error: "QR binary missing in R2" }, 404);
    }
    const blob = await hub.getQrBlob(deviceId, provider);
    if (!blob) return jsonResponse({ error: "QR binary missing" }, 404);
    return new Response(new Uint8Array(blob), {
      status: 200,
      headers: {
        "Content-Type": meta.contentType || "image/png",
        "Cache-Control": "no-store",
        "X-Sha256": meta.sha256,
      },
    });
  }

  if (qrItemMatch && request.method === "PUT") {
    let deviceId = decodeURIComponent(qrItemMatch[1]!);
    const provider = decodeURIComponent(qrItemMatch[2]!).trim().toLowerCase();
    const adminAuth = await authAdmin(request, env);
    if (!adminAuth.ok) {
      const devAuth = await authDevice(request, env, storeId, "sync");
      if (!devAuth.ok) return unauthorizedResponse();
      deviceId = devAuth.principal.deviceId;
    }
    if (!isSafeId(deviceId) || !isSafeId(provider)) {
      return jsonResponse({ error: "Invalid deviceId or provider" }, 400);
    }
    const bytes = await readBytes(request, MAX_QR_BYTES);
    if (bytes.byteLength === 0) return jsonResponse({ error: "Empty QR image" }, 400);
    const sha256 = await sha256Hex(bytes);
    const contentType = request.headers.get("Content-Type") || "image/png";
    let r2Key: string;

    if (env.R2_BUCKET) {
      r2Key = `stores/${sanitizeR2KeySegment(storeId)}/qrs/${sanitizeR2KeySegment(deviceId)}/${sanitizeR2KeySegment(provider)}`;
      await R2ObjectHelper.put(env.R2_BUCKET, r2Key, bytes, {
        contentType,
        sha256Hex: sha256,
        customMetadata: { storeId, deviceId, provider },
      });
    } else {
      r2Key = `sqlite:qr:${deviceId}:${provider}`;
      await hub.putQrBlob(deviceId, provider, bytes);
    }
    const res = await hub.upsertDeviceQrMeta({ deviceId, provider, r2Key, contentType, sha256 });
    return jsonResponse({ ok: true, provider, sha256, ...res });
  }

  if (qrItemMatch && request.method === "DELETE") {
    let deviceId = decodeURIComponent(qrItemMatch[1]!);
    const provider = decodeURIComponent(qrItemMatch[2]!).trim().toLowerCase();
    const adminAuth = await authAdmin(request, env);
    if (!adminAuth.ok) {
      const devAuth = await authDevice(request, env, storeId, "sync");
      if (!devAuth.ok) return unauthorizedResponse();
      deviceId = devAuth.principal.deviceId;
    }
    const res = await hub.deleteDeviceQrMeta(deviceId, provider);
    if (env.R2_BUCKET && res.deletedR2Key && !res.deletedR2Key.startsWith("sqlite:")) {
      await R2ObjectHelper.delete(env.R2_BUCKET, res.deletedR2Key);
    }
    return jsonResponse({ ok: true, deleted: res.deletedR2Key !== null, rev: res.rev });
  }

  const qrListMatch = /^\/devices\/([^/]+)\/qrs$/.exec(subPath);
  if (qrListMatch && request.method === "GET") {
    let deviceId = decodeURIComponent(qrListMatch[1]!);
    const adminAuth = await authAdmin(request, env);
    if (!adminAuth.ok) {
      const devAuth = await authDevice(request, env, storeId, "sync");
      if (!devAuth.ok) return unauthorizedResponse();
      deviceId = devAuth.principal.deviceId;
    }
    const list = await hub.listDeviceQrs(deviceId);
    return jsonResponse(list);
  }

  const cfgMatch = /^\/devices\/([^/]+)\/config$/.exec(subPath);
  if (cfgMatch && request.method === "GET") {
    let deviceId = decodeURIComponent(cfgMatch[1]!);
    const adminAuth = await authAdmin(request, env);
    if (!adminAuth.ok) {
      const devAuth = await authDevice(request, env, storeId, "sync");
      if (!devAuth.ok) return unauthorizedResponse();
      deviceId = devAuth.principal.deviceId;
    }
    return jsonResponse(await hub.getDeviceConfig(deviceId));
  }

  if (cfgMatch && request.method === "PUT") {
    let deviceId = decodeURIComponent(cfgMatch[1]!);
    let forceDefault = false;
    const adminAuth = await authAdmin(request, env);
    if (!adminAuth.ok) {
      const devAuth = await authDevice(request, env, storeId, "sync");
      if (!devAuth.ok) return unauthorizedResponse();
      deviceId = devAuth.principal.deviceId;
      forceDefault = true;
    }
    const body = await readJson(request, 32_768);
    const config =
      typeof body.config === "object" && body.config !== null && !Array.isArray(body.config)
        ? (body.config as JsonObject)
        : null;
    if (!config) return jsonResponse({ error: "Expected config object" }, 400);
    const baseRev = typeof body.baseRev === "number" ? Math.trunc(body.baseRev) : undefined;
    const force = body.force === true || forceDefault;
    const res = await hub.updateDeviceConfig({ deviceId, config, baseRev, force });
    return jsonResponse({ ok: res.status === 200, rev: res.rev, config: res.config }, res.status);
  }

  const backupUploadMatch = /^\/devices\/([^/]+)\/backups$/.exec(subPath);
  if (backupUploadMatch && request.method === "PUT") {
    let deviceId = decodeURIComponent(backupUploadMatch[1]!);
    let actorLabel: string;
    const adminAuth = await authAdmin(request, env);
    if (adminAuth.ok) {
      if (!isSafeId(deviceId)) return jsonResponse({ error: "Invalid deviceId" }, 400);
      actorLabel = adminAuth.principal.subject;
    } else {
      const devAuth = await authDevice(request, env, storeId, "sync");
      if (!devAuth.ok) return unauthorizedResponse();
      deviceId = devAuth.principal.deviceId;
      actorLabel = `device:${deviceId}`;
    }

    const maxBytes = env.R2_BUCKET ? MAX_BACKUP_BYTES : MAX_SQLITE_BACKUP_BYTES;
    const bytes = await readBytes(request, maxBytes);
    if (bytes.byteLength === 0) return jsonResponse({ error: "Empty backup payload" }, 400);
    const sha256 = await sha256Hex(bytes);
    const backupId = `bk_${Date.now()}_${randomToken(6)}`;
    let r2Key: string;

    if (env.R2_BUCKET) {
      r2Key = `stores/${sanitizeR2KeySegment(storeId)}/backups/${sanitizeR2KeySegment(deviceId)}/${backupId}.db`;
      await R2ObjectHelper.put(env.R2_BUCKET, r2Key, bytes, {
        contentType: "application/x-sqlite3",
        sha256Hex: sha256,
        customMetadata: { storeId, deviceId, backupId },
      });
    } else {
      r2Key = `sqlite:${backupId}`;
      let chunkIndex = 0;
      for (let offset = 0; offset < bytes.byteLength; offset += SQLITE_BACKUP_CHUNK_BYTES) {
        const end = Math.min(offset + SQLITE_BACKUP_CHUNK_BYTES, bytes.byteLength);
        await hub.putBackupChunk(backupId, chunkIndex++, bytes.subarray(offset, end));
      }
    }
    const saved = await hub.recordBackup({
      id: backupId,
      deviceId,
      r2Key,
      sizeBytes: bytes.byteLength,
      sha256,
      createdBy: actorLabel,
    });
    // Enforce per-device backup retention cap to protect DO SQLite storage
    const pruned = await hub.pruneBackupsForDevice(deviceId, MAX_BACKUPS_PER_DEVICE);
    if (env.R2_BUCKET && pruned.deletedR2Keys.length > 0) {
      await Promise.all(
        pruned.deletedR2Keys
          .filter((k) => !k.startsWith("sqlite:"))
          .map((k) => R2ObjectHelper.delete(env.R2_BUCKET!, k).catch(() => {})),
      );
    }
    return jsonResponse({
      ok: true,
      ...saved,
      sizeBytes: bytes.byteLength,
      sha256,
      prunedCount: pruned.deletedCount,
    });
  }

  // --- 5.4 Admin-only Endpoints ---
  const adminAuth = await authAdmin(request, env);
  if (!adminAuth.ok) return adminAuth.response;

  if (subPath === "/devices/pair" && request.method === "POST") {
    const body = await readJson(request, 8192);
    const deviceId = typeof body.deviceId === "string" ? body.deviceId.trim() : "";
    if (!isSafeId(deviceId)) return jsonResponse({ error: "Invalid deviceId" }, 400);
    const label =
      typeof body.label === "string" && body.label.trim() ? body.label.trim().slice(0, 64) : deviceId;
    const scopes = Array.isArray(body.scopes)
      ? (body.scopes.filter((s): s is string => typeof s === "string") as string[])
      : ["control", "sync"];

    const deviceToken = randomToken();
    const hash = await sha256Base64Url(deviceToken);
    const paired = await hub.pairDevice({ hash, deviceId, storeId, label, scopes });
    await authHub.touchKnownStore(storeId);
    return jsonResponse({ ok: true, deviceToken, ...paired });
  }

  if (subPath === "/devices" && request.method === "GET") {
    return jsonResponse({ storeId, devices: await hub.listDevices(storeId) });
  }

  const revokeDevMatch = /^\/devices\/([^/]+)\/revoke$/.exec(subPath);
  if (revokeDevMatch && request.method === "POST") {
    const deviceId = decodeURIComponent(revokeDevMatch[1]!);
    return jsonResponse({ ok: true, ...(await hub.revokeDeviceToken(deviceId)) });
  }

  const cmdListOrCreateMatch = /^\/devices\/([^/]+)\/commands$/.exec(subPath);
  if (cmdListOrCreateMatch) {
    const deviceId = decodeURIComponent(cmdListOrCreateMatch[1]!);
    if (request.method === "GET") {
      const limit = Number(url.searchParams.get("limit") ?? 50);
      return jsonResponse({ commands: await hub.listCommands(deviceId, limit) });
    }
    if (request.method === "POST") {
      const body = await readJson(request, 32_768);
      const type = typeof body.type === "string" ? (body.type.trim() as DeviceCommandType) : null;
      if (!type || !VALID_COMMAND_TYPES.has(type)) {
        return jsonResponse({ error: "Unsupported command type" }, 400);
      }
      const payload =
        typeof body.payload === "object" && body.payload !== null && !Array.isArray(body.payload)
          ? (body.payload as JsonObject)
          : {};
      const safeOnly = body.forceImmediate === true ? false : true;
      const res = await hub.enqueueCommand({
        deviceId,
        type,
        payload,
        safeOnly,
        createdBy: adminAuth.principal.subject,
      });
      return jsonResponse({ ok: true, ...res });
    }
  }

  const delProdMatch = /^\/products\/([^/]+)$/.exec(subPath);
  if (delProdMatch && request.method === "DELETE") {
    const barcode = decodeURIComponent(delProdMatch[1]!);
    const ok = await hub.softDeleteProduct(barcode);
    return ok ? jsonResponse({ ok: true }) : jsonResponse({ error: "Product not found" }, 404);
  }

  if (subPath === "/orders" && request.method === "GET") {
    const deviceId = url.searchParams.get("deviceId")?.trim() || undefined;
    const sinceMs = url.searchParams.has("sinceMs") ? Number(url.searchParams.get("sinceMs")) : 0;
    const untilMs = url.searchParams.has("untilMs") ? Number(url.searchParams.get("untilMs")) : undefined;
    const status = url.searchParams.get("status")?.trim() || undefined;
    const limit = url.searchParams.has("limit") ? Number(url.searchParams.get("limit")) : 200;
    return jsonResponse(
      await hub.queryOrders({
        deviceId,
        sinceMs: Number.isFinite(sinceMs) ? sinceMs : 0,
        untilMs: untilMs !== undefined && Number.isFinite(untilMs) ? untilMs : undefined,
        status,
        limit: Number.isFinite(limit) ? limit : 200,
      }),
    );
  }

  if (backupUploadMatch && request.method === "GET") {
    const deviceId = decodeURIComponent(backupUploadMatch[1]!);
    return jsonResponse({ backups: await hub.listBackups(deviceId === "all" ? undefined : deviceId) });
  }

  const backupItemMatch = /^\/devices\/([^/]+)\/backups\/([^/]+)$/.exec(subPath);
  if (backupItemMatch && request.method === "GET") {
    const backupId = decodeURIComponent(backupItemMatch[2]!);
    const meta = await hub.getBackupMeta(backupId);
    if (!meta) return jsonResponse({ error: "Backup not found" }, 404);
    if (url.searchParams.get("signedUrl") === "1") {
      const secret = env.WORKER_SIGNING_SECRET?.trim();
      const baseDownloadUrl = `${url.origin}/api/signed/stores/${encodeURIComponent(storeId)}/backups/${encodeURIComponent(backupId)}`;
      if (secret) {
        const signed = await signWorkerUrl({
          url: baseDownloadUrl,
          method: "GET",
          secret,
          expiresInSeconds: 600,
          scope: `backup:${storeId}:${backupId}`,
        });
        return jsonResponse({ url: signed, sha256: meta.sha256, sizeBytes: meta.sizeBytes });
      }
      // Fallback when WORKER_SIGNING_SECRET is omitted: 10-minute DO-backed download token
      const dlToken = randomToken();
      const dlHash = await sha256Base64Url(dlToken);
      await authHub.createBackupDownloadToken({
        hash: dlHash,
        storeId,
        backupId,
        ttlMs: 600_000,
      });
      return jsonResponse({
        url: `${baseDownloadUrl}?dlToken=${encodeURIComponent(dlToken)}`,
        sha256: meta.sha256,
        sizeBytes: meta.sizeBytes,
      });
    }
    return buildBackupDownloadResponse(env, hub, meta);
  }

  if (backupItemMatch && request.method === "DELETE") {
    const backupId = decodeURIComponent(backupItemMatch[2]!);
    const res = await hub.deleteBackup(backupId);
    if (!res.deleted) return jsonResponse({ error: "Backup not found" }, 404);
    if (env.R2_BUCKET && res.deletedR2Key && !res.deletedR2Key.startsWith("sqlite:")) {
      await R2ObjectHelper.delete(env.R2_BUCKET, res.deletedR2Key).catch(() => {});
    }
    return jsonResponse({ ok: true, deleted: true });
  }

  if (subPath === "/ota/presign" && request.method === "POST") {
    const body = await readJson(request, 8192);
    const fileName = typeof body.fileName === "string" ? sanitizeR2KeySegment(body.fileName) : "";
    const method = body.method === "GET" ? "GET" : "PUT";
    if (!fileName) return jsonResponse({ error: "Missing fileName" }, 400);
    if (
      !env.R2_ACCOUNT_ID ||
      !env.R2_BUCKET_NAME ||
      !env.R2_ACCESS_KEY_ID ||
      !env.R2_SECRET_ACCESS_KEY
    ) {
      return jsonResponse({ error: "R2 S3 presign credentials not configured" }, 503);
    }
    const key = `stores/${sanitizeR2KeySegment(storeId)}/ota/${fileName}`;
    const presignedUrl = await createR2PresignedUrl({
      accountId: env.R2_ACCOUNT_ID,
      bucketName: env.R2_BUCKET_NAME,
      key,
      method,
      accessKeyId: env.R2_ACCESS_KEY_ID,
      secretAccessKey: env.R2_SECRET_ACCESS_KEY,
      expiresInSeconds: 900,
    });
    return jsonResponse({ ok: true, key, method, url: presignedUrl });
  }

  if (subPath === "/pitr/bookmarks" && request.method === "GET") {
    return jsonResponse({ bookmarks: await authHub.listPitrBookmarks(storeId) });
  }

  if (subPath === "/pitr/bookmark" && request.method === "POST") {
    const body = await readJson(request, 4096).catch(() => ({} as Record<string, unknown>));
    const ts = typeof body.timestampMs === "number" ? body.timestampMs : undefined;
    const label = typeof body.label === "string" ? body.label : "";
    const res = await hub.getPitrBookmark(ts);
    if (!res.ok) return jsonResponse({ error: res.error }, res.status);
    const saved = await authHub.recordPitrBookmark({
      storeId,
      bookmark: res.bookmark,
      label: label || (ts ? `时间点快照 (${new Date(ts).toISOString()})` : "手动书签"),
      createdBy: adminAuth.principal.subject,
    });
    return jsonResponse({ ...res, record: saved });
  }

  if (subPath === "/pitr/restore" && request.method === "POST") {
    const body = await readJson(request, 4096);
    const res = await hub.restorePitr({
      bookmark: typeof body.bookmark === "string" ? body.bookmark : undefined,
      timestampMs: typeof body.timestampMs === "number" ? body.timestampMs : undefined,
    });
    if (!res.ok) return jsonResponse({ error: res.error }, res.status);
    if (res.undoBookmark) {
      await authHub.recordPitrBookmark({
        storeId,
        bookmark: res.undoBookmark,
        label: "回滚前自动保护快照 (Undo)",
        createdBy: adminAuth.principal.subject,
      });
    }
    if (res.shouldAbort) {
      await hub.abortForRestore().catch(() => {});
    }
    return jsonResponse({
      ok: true,
      targetBookmark: res.targetBookmark,
      undoBookmark: res.undoBookmark,
    });
  }

  return jsonResponse({ error: "Not found" }, 404);
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const cors = buildCorsOptions(env);
    const preflight = handleCorsPreflight(request, cors);
    if (preflight) return preflight;

    try {
      const response = await handleRequest(request, env);
      // Do not wrap 101 WebSocket upgrades
      if (response.status === 101) return response;
      return withCors(request, response, cors);
    } catch (error: unknown) {
      if (error instanceof BodyTooLargeError) {
        return withCors(request, jsonResponse({ error: error.message }, 413), cors);
      }
      if (error instanceof InvalidBodyError) {
        return withCors(request, jsonResponse({ error: error.message }, 400), cors);
      }
      logger.error("unhandled_error", {
        message: error instanceof Error ? error.message : String(error),
      });
      return withCors(request, jsonResponse({ error: "Internal Server Error" }, 500), cors);
    }
  },
};
