import { DurableObject } from "cloudflare:workers";
import { jsonResponse, randomToken } from "akarin-cloudflare-kit/http";
import { HibernatingSocketHub } from "akarin-cloudflare-kit/realtime";
import {
  DeviceTokenStore,
  SessionStore,
} from "akarin-cloudflare-kit/session";
import { MigrationRunner, PitrHelper } from "akarin-cloudflare-kit/storage";
import type {
  BarcodeLookupResult,
  CloudOrder,
  CloudProduct,
  DeviceCommandRecord,
  DeviceCommandStatus,
  DeviceCommandType,
  DeviceHeartbeatPayload,
  Env,
  JsonObject,
  RpcAdminSession,
  RpcDeviceAuth,
} from "./types.js";

const BARCODE_CACHE_TTL_MS = 30 * 86_400_000;
const COMMAND_EXPIRE_MS = 24 * 3600_000;
const DEVICE_ONLINE_THRESHOLD_MS = 180_000;

function mergeFieldProduct(existing: CloudProduct, incoming: CloudProduct): CloudProduct {
  const useIncomingMeta = incoming.meta_updated_at >= existing.meta_updated_at;
  const useIncomingStock = incoming.stock_updated_at >= existing.stock_updated_at;

  const metaAt = useIncomingMeta ? incoming.meta_updated_at : existing.meta_updated_at;
  const stockAt = useIncomingStock ? incoming.stock_updated_at : existing.stock_updated_at;
  const lastUpdated = metaAt >= stockAt ? metaAt : stockAt;

  return {
    barcode: existing.barcode,
    name: useIncomingMeta ? incoming.name : existing.name,
    price: useIncomingMeta ? incoming.price : existing.price,
    last_updated: lastUpdated,
    meta_updated_at: metaAt,
    stock_updated_at: stockAt,
    brand: useIncomingMeta ? incoming.brand : existing.brand,
    size: useIncomingMeta ? incoming.size : existing.size,
    type: useIncomingMeta ? incoming.type : existing.type,
    pinyin: incoming.pinyin ?? existing.pinyin,
    initials: incoming.initials ?? existing.initials,
    cost_price: useIncomingMeta ? incoming.cost_price : existing.cost_price,
    stock: useIncomingStock ? incoming.stock : existing.stock,
    deleted: useIncomingMeta ? incoming.deleted : existing.deleted,
  };
}

function normalizeIncomingProduct(raw: Record<string, unknown>): CloudProduct | null {
  const barcode = typeof raw.barcode === "string" ? raw.barcode.trim() : "";
  const name = typeof raw.name === "string" ? raw.name.trim() : "";
  const price = typeof raw.price === "number" ? raw.price : Number(raw.price);
  if (!barcode || !name || !Number.isFinite(price) || price < 0) return null;

  const rawLast =
    typeof raw.last_updated === "number" && Number.isFinite(raw.last_updated)
      ? Math.trunc(raw.last_updated)
      : Date.now();
  const metaAt =
    typeof raw.meta_updated_at === "number" && Number.isFinite(raw.meta_updated_at)
      ? Math.trunc(raw.meta_updated_at)
      : rawLast;
  const stockAt =
    typeof raw.stock_updated_at === "number" && Number.isFinite(raw.stock_updated_at)
      ? Math.trunc(raw.stock_updated_at)
      : rawLast;
  const lastUpdated = Math.max(rawLast, metaAt, stockAt);

  const rawCost = raw.cost_price;
  const costPrice =
    rawCost === null || rawCost === undefined || rawCost === ""
      ? null
      : Number(rawCost);
  if (costPrice !== null && (!Number.isFinite(costPrice) || costPrice < 0)) return null;

  const rawStock = raw.stock;
  const stock =
    rawStock === null || rawStock === undefined || rawStock === ""
      ? null
      : Math.trunc(Number(rawStock));
  if (stock !== null && (!Number.isFinite(stock) || stock < 0)) return null;

  const deleted = raw.deleted === true || raw.deleted === 1 || raw.deleted === "1" ? 1 : 0;

  return {
    barcode,
    name,
    price,
    last_updated: lastUpdated,
    meta_updated_at: metaAt,
    stock_updated_at: stockAt,
    brand: typeof raw.brand === "string" && raw.brand.trim() ? raw.brand.trim() : null,
    size: typeof raw.size === "string" && raw.size.trim() ? raw.size.trim() : null,
    type: typeof raw.type === "string" && raw.type.trim() ? raw.type.trim() : null,
    pinyin: typeof raw.pinyin === "string" && raw.pinyin.trim() ? raw.pinyin.trim() : null,
    initials: typeof raw.initials === "string" && raw.initials.trim() ? raw.initials.trim() : null,
    cost_price: costPrice,
    stock,
    deleted,
  };
}

function parseJsonSafe<T>(raw: string | null, fallback: T): T {
  if (!raw) return fallback;
  try {
    return JSON.parse(raw) as T;
  } catch {
    return fallback;
  }
}

interface RawCommandRow {
  id: string;
  device_id: string;
  type: string;
  payload_json: string;
  safe_only: number;
  status: string;
  created_by: string;
  created_at: number;
  updated_at: number;
  result_json: string | null;
}

function toCommandRecord(row: RawCommandRow): DeviceCommandRecord {
  return {
    id: row.id,
    deviceId: row.device_id,
    type: row.type as DeviceCommandType,
    payload: parseJsonSafe<JsonObject>(row.payload_json, {}),
    safeOnly: row.safe_only === 1,
    status: row.status as DeviceCommandStatus,
    createdBy: row.created_by,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
    result: row.result_json ? parseJsonSafe<JsonObject>(row.result_json, {}) : null,
  };
}

/**
 * Durable Object representing one isolated SecGo store (`storeId`) or the global `__auth__` hub.
 * Combines SQLite storage, R2 metadata indexing, and Hibernation WebSockets for sub-second remote control.
 */
export class StoreHub extends DurableObject<Env> {
  private readonly sql: SqlStorage;
  private readonly sessions: SessionStore;
  private readonly devices: DeviceTokenStore;
  private readonly sockets: HibernatingSocketHub;
  private readonly pitr: PitrHelper;

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    this.sessions = new SessionStore(ctx.storage);
    this.devices = new DeviceTokenStore(ctx.storage);
    this.sockets = new HibernatingSocketHub(ctx);
    this.pitr = new PitrHelper(ctx.storage);

    new MigrationRunner(ctx.storage).run([
      {
        version: 1,
        name: "secgo_store_hub_v1",
        up: (sql) => {
          sql.exec(`
            CREATE TABLE IF NOT EXISTS products (
              barcode TEXT PRIMARY KEY,
              name TEXT NOT NULL,
              price REAL NOT NULL,
              last_updated INTEGER NOT NULL,
              meta_updated_at INTEGER NOT NULL,
              stock_updated_at INTEGER NOT NULL,
              brand TEXT,
              size TEXT,
              type TEXT,
              pinyin TEXT,
              initials TEXT,
              cost_price REAL,
              stock INTEGER,
              deleted INTEGER NOT NULL DEFAULT 0
            )
          `);
          sql.exec(
            `CREATE INDEX IF NOT EXISTS idx_products_active_updated ON products (deleted, last_updated DESC)`,
          );

          sql.exec(`
            CREATE TABLE IF NOT EXISTS orders (
              id TEXT NOT NULL,
              device_id TEXT NOT NULL,
              items TEXT NOT NULL,
              total_amount REAL NOT NULL,
              timestamp INTEGER NOT NULL,
              status TEXT NOT NULL DEFAULT 'pending',
              manual_confirmed_at_ms INTEGER,
              alipay_notify_checked_amount INTEGER NOT NULL DEFAULT 0,
              wechat_notify_checked_amount INTEGER NOT NULL DEFAULT 0,
              PRIMARY KEY (device_id, id)
            )
          `);
          sql.exec(
            `CREATE INDEX IF NOT EXISTS idx_orders_ts ON orders (timestamp DESC)`,
          );
          sql.exec(
            `CREATE INDEX IF NOT EXISTS idx_orders_device_ts ON orders (device_id, timestamp DESC)`,
          );

          sql.exec(`
            CREATE TABLE IF NOT EXISTS device_state (
              device_id TEXT PRIMARY KEY,
              telemetry_json TEXT NOT NULL DEFAULT '{}',
              last_heartbeat_at INTEGER NOT NULL DEFAULT 0,
              config_json TEXT NOT NULL DEFAULT '{}',
              config_rev INTEGER NOT NULL DEFAULT 0,
              qr_rev INTEGER NOT NULL DEFAULT 0,
              updated_at INTEGER NOT NULL DEFAULT 0
            )
          `);

          sql.exec(`
            CREATE TABLE IF NOT EXISTS device_qrs (
              device_id TEXT NOT NULL,
              provider TEXT NOT NULL,
              r2_key TEXT NOT NULL,
              content_type TEXT NOT NULL,
              sha256 TEXT NOT NULL,
              updated_at INTEGER NOT NULL,
              PRIMARY KEY (device_id, provider)
            )
          `);

          sql.exec(`
            CREATE TABLE IF NOT EXISTS device_commands (
              id TEXT PRIMARY KEY,
              device_id TEXT NOT NULL,
              type TEXT NOT NULL,
              payload_json TEXT NOT NULL,
              safe_only INTEGER NOT NULL DEFAULT 1,
              status TEXT NOT NULL,
              created_by TEXT NOT NULL,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL,
              result_json TEXT
            )
          `);
          sql.exec(
            `CREATE INDEX IF NOT EXISTS idx_commands_device_status ON device_commands (device_id, status, created_at ASC)`,
          );

          sql.exec(`
            CREATE TABLE IF NOT EXISTS backups (
              id TEXT PRIMARY KEY,
              device_id TEXT NOT NULL,
              r2_key TEXT NOT NULL,
              size_bytes INTEGER NOT NULL,
              sha256 TEXT NOT NULL,
              created_by TEXT NOT NULL,
              created_at INTEGER NOT NULL
            )
          `);
          sql.exec(
            `CREATE INDEX IF NOT EXISTS idx_backups_device_ts ON backups (device_id, created_at DESC)`,
          );

          sql.exec(`
            CREATE TABLE IF NOT EXISTS barcode_cache (
              barcode TEXT PRIMARY KEY,
              payload_json TEXT NOT NULL,
              cached_at INTEGER NOT NULL
            )
          `);
        },
      },
      {
        version: 2,
        name: "sqlite_blob_storage",
        up: (sql) => {
          sql.exec(`
            CREATE TABLE IF NOT EXISTS qr_blobs (
              device_id TEXT NOT NULL,
              provider TEXT NOT NULL,
              data BLOB NOT NULL,
              PRIMARY KEY (device_id, provider)
            )
          `);
          sql.exec(`
            CREATE TABLE IF NOT EXISTS backup_blobs (
              backup_id TEXT NOT NULL,
              chunk_index INTEGER NOT NULL,
              data BLOB NOT NULL,
              PRIMARY KEY (backup_id, chunk_index)
            )
          `);
        },
      },
      {
        version: 3,
        name: "admin_allowlist",
        up: (sql) => {
          sql.exec(`
            CREATE TABLE IF NOT EXISTS admin_allowlist (
              provider TEXT NOT NULL,
              email TEXT NOT NULL,
              added_by TEXT NOT NULL,
              added_at INTEGER NOT NULL,
              PRIMARY KEY (provider, email)
            )
          `);
        },
      },
      {
        version: 4,
        name: "ws_tickets_stores_pitr_history",
        up: (sql) => {
          sql.exec(`
            CREATE TABLE IF NOT EXISTS ws_tickets (
              hash TEXT PRIMARY KEY,
              store_id TEXT NOT NULL,
              token_hash TEXT NOT NULL,
              subject_id TEXT NOT NULL,
              role TEXT NOT NULL,
              session_expires INTEGER,
              expires_at INTEGER NOT NULL
            )
          `);
          sql.exec(`
            CREATE TABLE IF NOT EXISTS known_stores (
              store_id TEXT PRIMARY KEY,
              label TEXT NOT NULL DEFAULT '',
              created_at INTEGER NOT NULL,
              last_active_at INTEGER NOT NULL
            )
          `);
          sql.exec(`
            CREATE TABLE IF NOT EXISTS pitr_bookmarks (
              id TEXT PRIMARY KEY,
              store_id TEXT NOT NULL,
              bookmark TEXT NOT NULL,
              label TEXT NOT NULL DEFAULT '',
              created_by TEXT NOT NULL,
              created_at INTEGER NOT NULL
            )
          `);
          sql.exec(
            `CREATE INDEX IF NOT EXISTS idx_pitr_store_ts ON pitr_bookmarks (store_id, created_at DESC)`,
          );
          sql.exec(`
            CREATE TABLE IF NOT EXISTS backup_download_tokens (
              hash TEXT PRIMARY KEY,
              store_id TEXT NOT NULL,
              backup_id TEXT NOT NULL,
              expires_at INTEGER NOT NULL
            )
          `);
        },
      },
    ]);
  }

  // ==================== Admin Sessions (stored on __auth__ hub) ====================

  createAdminSession(input: {
    hash: string;
    subject: string;
    device: string;
    label: string;
    provider: string;
    role: string;
  }): RpcAdminSession {
    const { record, replacedHashes } = this.sessions.create({
      ...input,
      active: true,
      replaceDeviceProvider: true,
    });
    if (replacedHashes.size > 0) {
      this.sockets.closeByTokenHashes(replacedHashes, 1008, "Session replaced");
    }
    return {
      subject: record.subject,
      device: record.device,
      label: record.label,
      provider: record.provider,
      role: record.role,
      expires: record.expires,
    };
  }

  verifyAdminSession(hash: string): RpcAdminSession | null {
    const rec = this.sessions.refreshIfNeeded(hash);
    if (!rec) return null;
    return {
      subject: rec.subject,
      device: rec.device,
      label: rec.label,
      provider: rec.provider,
      role: rec.role,
      expires: rec.expires,
    };
  }

  listAdminSessions(): Array<{
    subject: string;
    device: string;
    label: string;
    provider: string;
    role: string;
    createdAt: number;
    expires: number;
  }> {
    return this.sessions.listActive().map((s) => ({
      subject: s.subject,
      device: s.device,
      label: s.label,
      provider: s.provider,
      role: s.role,
      createdAt: s.createdAt,
      expires: s.expires,
    }));
  }

  revokeAdminDevice(device: string): { revokedCount: number; revokedHashes: string[] } {
    const revoked = this.sessions.revokeByDevice(device);
    this.sockets.closeByTokenHashes(revoked, 1008, "Session revoked");
    return { revokedCount: revoked.size, revokedHashes: [...revoked] };
  }

  revokeAdminSessionsBySubject(subject: string): { revokedCount: number; revokedHashes: string[] } {
    const needle = subject.trim().toLowerCase();
    if (!needle) return { revokedCount: 0, revokedHashes: [] };
    const active = this.sessions.listActive();
    const hashes = new Set<string>();
    for (const s of active) {
      if (s.subject.trim().toLowerCase() === needle) {
        if (this.sessions.revokeByHash(s.hash)) {
          hashes.add(s.hash);
        }
      }
    }
    if (hashes.size > 0) {
      this.sockets.closeByTokenHashes(hashes, 1008, "Access revoked");
    }
    return { revokedCount: hashes.size, revokedHashes: [...hashes] };
  }

  revokeOtherAdminSessions(keepTokenHash: string): { revokedCount: number; revokedHashes: string[] } {
    const revoked = this.sessions.revokeAllExcept(keepTokenHash);
    this.sockets.closeByTokenHashes(revoked, 1008, "Session revoked");
    return { revokedCount: revoked.size, revokedHashes: [...revoked] };
  }

  evictSocketsByTokenHashes(hashes: string[], reason = "Session revoked"): number {
    if (hashes.length === 0) return 0;
    return this.sockets.closeByTokenHashes(new Set(hashes), 1008, reason);
  }

  // ==================== Short-Lived Single-Use WS Tickets (on __auth__ hub) ====================

  createWsTicket(input: {
    hash: string;
    storeId: string;
    tokenHash: string;
    subjectId: string;
    role: string;
    sessionExpires: number | null;
    ttlMs?: number;
  }): { expiresAt: number } {
    const now = Date.now();
    const expiresAt = now + (input.ttlMs ?? 30_000);
    this.sql.exec("DELETE FROM ws_tickets WHERE expires_at <= ?", now);
    this.sql.exec(
      `INSERT OR REPLACE INTO ws_tickets (hash, store_id, token_hash, subject_id, role, session_expires, expires_at)
       VALUES (?, ?, ?, ?, ?, ?, ?)`,
      input.hash,
      input.storeId,
      input.tokenHash,
      input.subjectId,
      input.role,
      input.sessionExpires,
      expiresAt,
    );
    return { expiresAt };
  }

  consumeWsTicket(
    hash: string,
    storeId: string,
  ): { tokenHash: string; subjectId: string; role: string; sessionExpires: number | null } | null {
    const now = Date.now();
    const row = this.sql
      .exec(
        "SELECT store_id, token_hash, subject_id, role, session_expires, expires_at FROM ws_tickets WHERE hash = ?",
        hash,
      )
      .toArray()[0] as
      | {
          store_id: string;
          token_hash: string;
          subject_id: string;
          role: string;
          session_expires: number | null;
          expires_at: number;
        }
      | undefined;
    if (!row) return null;
    this.sql.exec("DELETE FROM ws_tickets WHERE hash = ?", hash);
    if (row.expires_at <= now || row.store_id !== storeId) return null;
    // Verify backing admin session is still active
    if (!this.sessions.getActive(row.token_hash, now)) return null;
    return {
      tokenHash: row.token_hash,
      subjectId: row.subject_id,
      role: row.role,
      sessionExpires: row.session_expires,
    };
  }

  // ==================== Known Stores Registry (on __auth__ hub) ====================

  touchKnownStore(storeId: string, label?: string): void {
    const id = storeId.trim();
    if (!id || id === "__auth__") return;
    const now = Date.now();
    const existing = this.sql
      .exec("SELECT label FROM known_stores WHERE store_id = ?", id)
      .toArray()[0] as { label: string } | undefined;
    if (existing) {
      const nextLabel = label && label.trim() ? label.trim().slice(0, 64) : existing.label;
      this.sql.exec(
        "UPDATE known_stores SET label = ?, last_active_at = ? WHERE store_id = ?",
        nextLabel,
        now,
        id,
      );
    } else {
      this.sql.exec(
        "INSERT INTO known_stores (store_id, label, created_at, last_active_at) VALUES (?, ?, ?, ?)",
        id,
        (label ?? "").trim().slice(0, 64),
        now,
        now,
      );
    }
  }

  listKnownStores(): Array<{ storeId: string; label: string; createdAt: number; lastActiveAt: number }> {
    const now = Date.now();
    this.sql.exec(
      "INSERT OR IGNORE INTO known_stores (store_id, label, created_at, last_active_at) VALUES ('default', '默认门店', ?, ?)",
      now,
      now,
    );
    const rows = this.sql
      .exec(
        "SELECT store_id, label, created_at, last_active_at FROM known_stores ORDER BY CASE WHEN store_id = 'default' THEN 0 ELSE 1 END, last_active_at DESC",
      )
      .toArray() as Array<{
      store_id: string;
      label: string;
      created_at: number;
      last_active_at: number;
    }>;
    return rows.map((r) => ({
      storeId: r.store_id,
      label: r.label,
      createdAt: r.created_at,
      lastActiveAt: r.last_active_at,
    }));
  }

  // ==================== PITR Bookmark History (on __auth__ hub) ====================

  recordPitrBookmark(input: {
    storeId: string;
    bookmark: string;
    label: string;
    createdBy: string;
  }): { id: string; storeId: string; bookmark: string; label: string; createdBy: string; createdAt: number } {
    const now = Date.now();
    const id = `bm_${now}_${randomToken(6)}`;
    this.sql.exec(
      `INSERT INTO pitr_bookmarks (id, store_id, bookmark, label, created_by, created_at)
       VALUES (?, ?, ?, ?, ?, ?)`,
      id,
      input.storeId,
      input.bookmark,
      input.label.trim().slice(0, 100),
      input.createdBy,
      now,
    );
    // Keep latest 50 bookmarks per store
    this.sql.exec(
      `DELETE FROM pitr_bookmarks WHERE store_id = ? AND id NOT IN (
        SELECT id FROM pitr_bookmarks WHERE store_id = ? ORDER BY created_at DESC LIMIT 50
      )`,
      input.storeId,
      input.storeId,
    );
    return {
      id,
      storeId: input.storeId,
      bookmark: input.bookmark,
      label: input.label.trim().slice(0, 100),
      createdBy: input.createdBy,
      createdAt: now,
    };
  }

  listPitrBookmarks(
    storeId: string,
    limit = 30,
  ): Array<{ id: string; storeId: string; bookmark: string; label: string; createdBy: string; createdAt: number }> {
    const clamped = Math.max(1, Math.min(50, Math.floor(limit)));
    const rows = this.sql
      .exec(
        "SELECT id, store_id, bookmark, label, created_by, created_at FROM pitr_bookmarks WHERE store_id = ? ORDER BY created_at DESC LIMIT ?",
        storeId,
        clamped,
      )
      .toArray() as Array<{
      id: string;
      store_id: string;
      bookmark: string;
      label: string;
      created_by: string;
      created_at: number;
    }>;
    return rows.map((r) => ({
      id: r.id,
      storeId: r.store_id,
      bookmark: r.bookmark,
      label: r.label,
      createdBy: r.created_by,
      createdAt: r.created_at,
    }));
  }

  // ==================== Fallback Temporary Backup Download Tokens (on __auth__ hub) ====================

  createBackupDownloadToken(input: {
    hash: string;
    storeId: string;
    backupId: string;
    ttlMs?: number;
  }): { expiresAt: number } {
    const now = Date.now();
    const expiresAt = now + (input.ttlMs ?? 600_000);
    this.sql.exec("DELETE FROM backup_download_tokens WHERE expires_at <= ?", now);
    this.sql.exec(
      `INSERT OR REPLACE INTO backup_download_tokens (hash, store_id, backup_id, expires_at)
       VALUES (?, ?, ?, ?)`,
      input.hash,
      input.storeId,
      input.backupId,
      expiresAt,
    );
    return { expiresAt };
  }

  verifyBackupDownloadToken(hash: string, storeId: string, backupId: string): boolean {
    const now = Date.now();
    const row = this.sql
      .exec(
        "SELECT store_id, backup_id, expires_at FROM backup_download_tokens WHERE hash = ?",
        hash,
      )
      .toArray()[0] as { store_id: string; backup_id: string; expires_at: number } | undefined;
    if (!row) return false;
    if (row.expires_at <= now) {
      this.sql.exec("DELETE FROM backup_download_tokens WHERE hash = ?", hash);
      return false;
    }
    return row.store_id === storeId && row.backup_id === backupId;
  }

  // ==================== Dynamic Admin Email Allowlist (on __auth__ hub) ====================

  listAdminAllowlist(): Array<{
    provider: string;
    email: string;
    addedBy: string;
    addedAt: number;
  }> {
    const rows = this.sql
      .exec(
        "SELECT provider, email, added_by, added_at FROM admin_allowlist ORDER BY added_at DESC, email ASC",
      )
      .toArray() as Array<{
      provider: string;
      email: string;
      added_by: string;
      added_at: number;
    }>;
    return rows.map((r) => ({
      provider: r.provider,
      email: r.email,
      addedBy: r.added_by,
      addedAt: r.added_at,
    }));
  }

  addAdminAllowlist(input: { provider: string; email: string; addedBy: string }): {
    provider: string;
    email: string;
    addedBy: string;
    addedAt: number;
  } {
    const provider = input.provider.trim().toLowerCase();
    const email = input.email.trim().toLowerCase();
    const now = Date.now();
    this.sql.exec(
      `INSERT OR REPLACE INTO admin_allowlist (provider, email, added_by, added_at)
       VALUES (?, ?, ?, ?)`,
      provider,
      email,
      input.addedBy,
      now,
    );
    return { provider, email, addedBy: input.addedBy, addedAt: now };
  }

  removeAdminAllowlist(provider: string, email: string): boolean {
    const p = provider.trim().toLowerCase();
    const e = email.trim().toLowerCase();
    const existing = this.sql
      .exec("SELECT 1 FROM admin_allowlist WHERE provider = ? AND email = ?", p, e)
      .toArray();
    if (existing.length === 0) return false;
    this.sql.exec("DELETE FROM admin_allowlist WHERE provider = ? AND email = ?", p, e);
    return true;
  }

  // ==================== Barcode Cache (stored on __auth__ hub) ====================

  getCachedBarcode(barcode: string): BarcodeLookupResult | null {
    const row = this.sql
      .exec("SELECT payload_json, cached_at FROM barcode_cache WHERE barcode = ?", barcode)
      .toArray()[0] as { payload_json: string; cached_at: number } | undefined;
    if (!row) return null;
    if (Date.now() - row.cached_at > BARCODE_CACHE_TTL_MS) {
      this.sql.exec("DELETE FROM barcode_cache WHERE barcode = ?", barcode);
      return null;
    }
    const parsed = parseJsonSafe<BarcodeLookupResult | null>(row.payload_json, null);
    return parsed ? { ...parsed, source: "cache" } : null;
  }

  putCachedBarcode(result: BarcodeLookupResult): void {
    this.sql.exec(
      "INSERT OR REPLACE INTO barcode_cache (barcode, payload_json, cached_at) VALUES (?, ?, ?)",
      result.barcode,
      JSON.stringify(result),
      Date.now(),
    );
  }

  // ==================== Device Pairing & Tokens ====================

  pairDevice(input: {
    hash: string;
    deviceId: string;
    storeId: string;
    label: string;
    scopes: string[];
  }): { deviceId: string; storeId: string; label: string; scopes: string[] } {
    const now = Date.now();
    const { record, replacedHashes } = this.devices.issue(input, now);
    if (replacedHashes.size > 0) {
      this.sockets.closeByTokenHashes(replacedHashes, 1008, "Device token rotated");
    }
    this.sql.exec(
      `INSERT OR IGNORE INTO device_state (device_id, telemetry_json, last_heartbeat_at, config_json, config_rev, qr_rev, updated_at)
       VALUES (?, '{}', 0, '{}', 0, 0, ?)`,
      input.deviceId,
      now,
    );
    return {
      deviceId: record.deviceId,
      storeId: record.storeId,
      label: record.label,
      scopes: record.scopes,
    };
  }

  verifyDeviceToken(hash: string, requiredScope?: string): RpcDeviceAuth | null {
    const rec = this.devices.verify(hash, {
      requiredScope,
      touchLastSeen: true,
      touchThrottleMs: 60_000,
    });
    if (!rec) return null;
    return {
      deviceId: rec.deviceId,
      storeId: rec.storeId,
      label: rec.label,
      scopes: rec.scopes,
    };
  }

  revokeDeviceToken(deviceId: string): { revokedCount: number; closedSockets: number } {
    const revoked = this.devices.revokeDevice(deviceId);
    const closedSockets = this.sockets.closeByTokenHashes(revoked, 1008, "Device revoked");
    return { revokedCount: revoked.size, closedSockets };
  }

  listDevices(storeId: string): JsonObject[] {
    const now = Date.now();
    const activeTokens = this.devices.listActive(storeId);
    const liveSockets = this.sockets.listConnected({ role: "device", now });
    const wsDeviceIds = new Set(liveSockets.map((s) => s.subjectId));

    const states = new Map<
      string,
      {
        telemetry: JsonObject;
        lastHeartbeatAt: number;
        configRev: number;
        qrRev: number;
      }
    >();
    const stateRows = this.sql
      .exec(
        "SELECT device_id, telemetry_json, last_heartbeat_at, config_rev, qr_rev FROM device_state",
      )
      .toArray() as Array<{
      device_id: string;
      telemetry_json: string;
      last_heartbeat_at: number;
      config_rev: number;
      qr_rev: number;
    }>;
    for (const r of stateRows) {
      states.set(r.device_id, {
        telemetry: parseJsonSafe<JsonObject>(r.telemetry_json, {}),
        lastHeartbeatAt: r.last_heartbeat_at,
        configRev: r.config_rev,
        qrRev: r.qr_rev,
      });
    }

    return activeTokens.map((tok) => {
      const st = states.get(tok.deviceId);
      const lastHb = st?.lastHeartbeatAt ?? 0;
      const wsConnected = wsDeviceIds.has(tok.deviceId);
      const online = wsConnected || (lastHb > 0 && now - lastHb <= DEVICE_ONLINE_THRESHOLD_MS);
      return {
        deviceId: tok.deviceId,
        storeId: tok.storeId,
        label: tok.label,
        scopes: tok.scopes,
        createdAt: tok.createdAt,
        lastSeenAt: tok.lastSeenAt,
        lastHeartbeatAt: lastHb,
        wsConnected,
        online,
        configRev: st?.configRev ?? 0,
        qrRev: st?.qrRev ?? 0,
        telemetry: st?.telemetry ?? {},
      };
    });
  }

  // ==================== Heartbeat & Remote Commands ====================

  recordHeartbeat(
    deviceId: string,
    payload: DeviceHeartbeatPayload,
  ): {
    serverTimeMs: number;
    configRev: number;
    qrRev: number;
    pendingCommands: DeviceCommandRecord[];
  } {
    const now = Date.now();
    const existing = this.sql
      .exec("SELECT telemetry_json, config_rev, qr_rev FROM device_state WHERE device_id = ?", deviceId)
      .toArray()[0] as
      | { telemetry_json: string; config_rev: number; qr_rev: number }
      | undefined;

    const existingTelemetry = parseJsonSafe<Record<string, unknown>>(
      existing?.telemetry_json ?? null,
      {},
    );
    const existingExtra =
      typeof existingTelemetry.extra === "object" &&
      existingTelemetry.extra !== null &&
      !Array.isArray(existingTelemetry.extra)
        ? (existingTelemetry.extra as Record<string, unknown>)
        : {};
    const incomingExtra =
      typeof payload.extra === "object" &&
      payload.extra !== null &&
      !Array.isArray(payload.extra)
        ? (payload.extra as Record<string, unknown>)
        : {};

    const mergedTelemetry = {
      ...existingTelemetry,
      ...payload,
      extra: {
        ...existingExtra,
        ...incomingExtra,
      },
      lastAgent: payload.agent ?? "unknown",
      receivedAtMs: now,
    };

    if (existing) {
      this.sql.exec(
        "UPDATE device_state SET telemetry_json = ?, last_heartbeat_at = ?, updated_at = ? WHERE device_id = ?",
        JSON.stringify(mergedTelemetry),
        now,
        now,
        deviceId,
      );
    } else {
      this.sql.exec(
        `INSERT INTO device_state (device_id, telemetry_json, last_heartbeat_at, config_json, config_rev, qr_rev, updated_at)
         VALUES (?, ?, ?, '{}', 0, 0, ?)`,
        deviceId,
        JSON.stringify(mergedTelemetry),
        now,
        now,
      );
    }

    // Expire stale pending commands
    this.sql.exec(
      "UPDATE device_commands SET status = 'expired', updated_at = ? WHERE device_id = ? AND status = 'pending' AND created_at < ?",
      now,
      deviceId,
      now - COMMAND_EXPIRE_MS,
    );

    const pendingRows = this.sql
      .exec(
        `SELECT id, device_id, type, payload_json, safe_only, status, created_by, created_at, updated_at, result_json
         FROM device_commands WHERE device_id = ? AND status = 'pending' ORDER BY created_at ASC LIMIT 20`,
        deviceId,
      )
      .toArray() as unknown as RawCommandRow[];

    // Notify open admin dashboards in real time
    this.sockets.broadcast(
      {
        type: "device_heartbeat",
        deviceId,
        timestampMs: now,
        telemetry: mergedTelemetry,
      },
      { tag: "admin", now },
    );

    return {
      serverTimeMs: now,
      configRev: existing?.config_rev ?? 0,
      qrRev: existing?.qr_rev ?? 0,
      pendingCommands: pendingRows.map(toCommandRecord),
    };
  }

  enqueueCommand(input: {
    deviceId: string;
    type: DeviceCommandType;
    payload: JsonObject;
    safeOnly: boolean;
    createdBy: string;
  }): { command: DeviceCommandRecord; pushedRealtime: boolean } {
    const now = Date.now();
    const id = `cmd_${randomToken(12)}`;
    this.sql.exec(
      `INSERT INTO device_commands (id, device_id, type, payload_json, safe_only, status, created_by, created_at, updated_at, result_json)
       VALUES (?, ?, ?, ?, ?, 'pending', ?, ?, ?, NULL)`,
      id,
      input.deviceId,
      input.type,
      JSON.stringify(input.payload),
      input.safeOnly ? 1 : 0,
      input.createdBy,
      now,
      now,
    );
    const command: DeviceCommandRecord = {
      id,
      deviceId: input.deviceId,
      type: input.type,
      payload: input.payload,
      safeOnly: input.safeOnly,
      status: "pending",
      createdBy: input.createdBy,
      createdAt: now,
      updatedAt: now,
      result: null,
    };

    const delivered = this.sockets.sendToSubject(
      input.deviceId,
      { type: "command", command },
      { role: "device", now },
    );

    return { command, pushedRealtime: delivered > 0 };
  }

  ackCommand(input: {
    deviceId: string;
    commandId: string;
    status: "running" | "deferred" | "succeeded" | "failed";
    result?: JsonObject | null;
  }): DeviceCommandRecord | null {
    const now = Date.now();
    const existing = this.sql
      .exec(
        `SELECT id, device_id, type, payload_json, safe_only, status, created_by, created_at, updated_at, result_json
         FROM device_commands WHERE id = ? AND device_id = ?`,
        input.commandId,
        input.deviceId,
      )
      .toArray()[0] as unknown as RawCommandRow | undefined;
    if (!existing) return null;

    const resultJson = input.result ? JSON.stringify(input.result) : existing.result_json;
    this.sql.exec(
      "UPDATE device_commands SET status = ?, updated_at = ?, result_json = ? WHERE id = ?",
      input.status,
      now,
      resultJson,
      input.commandId,
    );

    const updated = toCommandRecord({
      ...existing,
      status: input.status,
      updated_at: now,
      result_json: resultJson,
    });

    this.sockets.broadcast(
      { type: "command_update", command: updated },
      { tag: "admin", now },
    );
    return updated;
  }

  listCommands(deviceId: string, limit = 50): DeviceCommandRecord[] {
    const clamped = Math.max(1, Math.min(200, Math.floor(limit)));
    const rows = this.sql
      .exec(
        `SELECT id, device_id, type, payload_json, safe_only, status, created_by, created_at, updated_at, result_json
         FROM device_commands WHERE device_id = ? ORDER BY created_at DESC LIMIT ?`,
        deviceId,
        clamped,
      )
      .toArray() as unknown as RawCommandRow[];
    return rows.map(toCommandRecord);
  }

  // ==================== Products (Field-level Timestamp Merge) ====================

  listProducts(includeDeleted = true): CloudProduct[] {
    const rows = (
      includeDeleted
        ? this.sql.exec("SELECT * FROM products ORDER BY last_updated DESC")
        : this.sql.exec("SELECT * FROM products WHERE deleted = 0 ORDER BY last_updated DESC")
    ).toArray() as unknown as CloudProduct[];
    return rows;
  }

  syncProducts(
    rawItems: JsonObject[],
    options: { excludeTokenHash?: string } = {},
  ): { mergedCount: number; rejectedCount: number; products: CloudProduct[] } {
    let mergedCount = 0;
    let rejectedCount = 0;

    this.ctx.storage.transactionSync(() => {
      for (const raw of rawItems) {
        const incoming = normalizeIncomingProduct(raw);
        if (!incoming) {
          rejectedCount++;
          continue;
        }
        const existing = this.sql
          .exec("SELECT * FROM products WHERE barcode = ?", incoming.barcode)
          .toArray()[0] as unknown as CloudProduct | undefined;

        const finalRow = existing ? mergeFieldProduct(existing, incoming) : incoming;
        this.sql.exec(
          `INSERT OR REPLACE INTO products (
            barcode, name, price, last_updated, meta_updated_at, stock_updated_at,
            brand, size, type, pinyin, initials, cost_price, stock, deleted
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
          finalRow.barcode,
          finalRow.name,
          finalRow.price,
          finalRow.last_updated,
          finalRow.meta_updated_at,
          finalRow.stock_updated_at,
          finalRow.brand,
          finalRow.size,
          finalRow.type,
          finalRow.pinyin,
          finalRow.initials,
          finalRow.cost_price,
          finalRow.stock,
          finalRow.deleted,
        );
        mergedCount++;
      }
    });

    if (mergedCount > 0) {
      this.sockets.broadcast(
        { type: "products_updated", mergedCount, timestampMs: Date.now() },
        { excludeTokenHash: options.excludeTokenHash },
      );
    }

    return {
      mergedCount,
      rejectedCount,
      products: this.listProducts(true),
    };
  }

  softDeleteProduct(barcode: string): boolean {
    const existing = this.sql
      .exec("SELECT barcode, stock_updated_at FROM products WHERE barcode = ?", barcode)
      .toArray()[0] as { barcode: string; stock_updated_at: number } | undefined;
    if (!existing) return false;
    const now = Date.now();
    const lastUpdated = Math.max(now, existing.stock_updated_at);
    this.sql.exec(
      "UPDATE products SET deleted = 1, meta_updated_at = ?, last_updated = ? WHERE barcode = ?",
      now,
      lastUpdated,
      barcode,
    );
    this.sockets.broadcast({ type: "products_updated", deletedBarcode: barcode, timestampMs: now });
    return true;
  }

  // ==================== Orders (Composite PK (device_id, id)) ====================

  pushOrders(deviceId: string, rawOrders: JsonObject[]): { accepted: number } {
    let accepted = 0;
    this.ctx.storage.transactionSync(() => {
      for (const raw of rawOrders) {
        const id = typeof raw.id === "string" ? raw.id.trim() : "";
        const total = typeof raw.total_amount === "number" ? raw.total_amount : Number(raw.total_amount);
        const ts = typeof raw.timestamp === "number" ? Math.trunc(raw.timestamp) : Number(raw.timestamp);
        if (!id || !Number.isFinite(total) || !Number.isFinite(ts)) continue;
        const items =
          typeof raw.items === "string" ? raw.items : JSON.stringify(raw.items ?? []);
        const status = typeof raw.status === "string" ? raw.status : "pending";
        const manualAt =
          typeof raw.manual_confirmed_at_ms === "number"
            ? Math.trunc(raw.manual_confirmed_at_ms)
            : null;
        const alipay =
          raw.alipay_notify_checked_amount === 1 || raw.alipay_notify_checked_amount === true
            ? 1
            : 0;
        const wechat =
          raw.wechat_notify_checked_amount === 1 || raw.wechat_notify_checked_amount === true
            ? 1
            : 0;

        this.sql.exec(
          `INSERT OR REPLACE INTO orders (
            id, device_id, items, total_amount, timestamp, status,
            manual_confirmed_at_ms, alipay_notify_checked_amount, wechat_notify_checked_amount
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
          id,
          deviceId,
          items,
          total,
          ts,
          status,
          manualAt,
          alipay,
          wechat,
        );
        accepted++;
      }
    });

    if (accepted > 0) {
      this.sockets.broadcast(
        { type: "orders_updated", deviceId, count: accepted, timestampMs: Date.now() },
        { tag: "admin" },
      );
    }
    return { accepted };
  }

  queryOrders(options: {
    deviceId?: string;
    sinceMs?: number;
    untilMs?: number;
    status?: string;
    limit?: number;
  } = {}): {
    orders: CloudOrder[];
    summary: {
      paidCount: number;
      totalRevenue: number;
      alipayRevenue: number;
      wechatRevenue: number;
      manualRevenue: number;
    };
  } {
    const limit = Math.max(1, Math.min(1000, Math.floor(options.limit ?? 200)));
    const sinceMs = options.sinceMs ?? 0;
    const untilMs = options.untilMs;
    const statusFilter = options.status?.trim().toLowerCase();

    const whereClauses: string[] = ["timestamp >= ?"];
    const baseArgs: unknown[] = [sinceMs];
    if (options.deviceId) {
      whereClauses.push("device_id = ?");
      baseArgs.push(options.deviceId);
    }
    if (untilMs !== undefined && Number.isFinite(untilMs) && untilMs > 0) {
      whereClauses.push("timestamp <= ?");
      baseArgs.push(Math.trunc(untilMs));
    }

    const summaryWhereSql = whereClauses.join(" AND ");
    const listClauses = [...whereClauses];
    const listArgs = [...baseArgs];
    if (statusFilter && statusFilter !== "all") {
      if (statusFilter === "paid") {
        listClauses.push("status IN ('paid_alipay', 'paid_wechat', 'paid_manual')");
      } else {
        listClauses.push("status = ?");
        listArgs.push(statusFilter);
      }
    }

    const rows = this.sql
      .exec(
        `SELECT * FROM orders WHERE ${listClauses.join(" AND ")} ORDER BY timestamp DESC LIMIT ?`,
        ...listArgs,
        limit,
      )
      .toArray() as unknown as CloudOrder[];

    // Full-range SQL aggregation (accurate even beyond the display LIMIT)
    const aggRow = this.sql
      .exec(
        `SELECT
           COALESCE(SUM(CASE WHEN status IN ('paid_alipay', 'paid_wechat', 'paid_manual') THEN 1 ELSE 0 END), 0) AS paid_count,
           COALESCE(SUM(CASE WHEN status IN ('paid_alipay', 'paid_wechat', 'paid_manual') THEN total_amount ELSE 0 END), 0) AS total_rev,
           COALESCE(SUM(CASE WHEN status = 'paid_alipay' THEN total_amount ELSE 0 END), 0) AS alipay_rev,
           COALESCE(SUM(CASE WHEN status = 'paid_wechat' THEN total_amount ELSE 0 END), 0) AS wechat_rev,
           COALESCE(SUM(CASE WHEN status = 'paid_manual' THEN total_amount ELSE 0 END), 0) AS manual_rev
         FROM orders WHERE ${summaryWhereSql}`,
        ...baseArgs,
      )
      .toArray()[0] as
      | {
          paid_count: number;
          total_rev: number;
          alipay_rev: number;
          wechat_rev: number;
          manual_rev: number;
        }
      | undefined;

    return {
      orders: rows,
      summary: {
        paidCount: Number(aggRow?.paid_count ?? 0),
        totalRevenue: Number((aggRow?.total_rev ?? 0).toFixed(2)),
        alipayRevenue: Number((aggRow?.alipay_rev ?? 0).toFixed(2)),
        wechatRevenue: Number((aggRow?.wechat_rev ?? 0).toFixed(2)),
        manualRevenue: Number((aggRow?.manual_rev ?? 0).toFixed(2)),
      },
    };
  }

  // ==================== Store & Device Config (Optimistic Revision) ====================

  getDeviceConfig(deviceId: string): { config: JsonObject; rev: number } {
    const row = this.sql
      .exec("SELECT config_json, config_rev FROM device_state WHERE device_id = ?", deviceId)
      .toArray()[0] as { config_json: string; config_rev: number } | undefined;
    return {
      config: parseJsonSafe<JsonObject>(row?.config_json ?? null, {}),
      rev: row?.config_rev ?? 0,
    };
  }

  updateDeviceConfig(input: {
    deviceId: string;
    config: JsonObject;
    baseRev?: number;
    force?: boolean;
  }): { status: 200 | 409; rev: number; config: JsonObject } {
    const now = Date.now();
    const existing = this.sql
      .exec("SELECT config_json, config_rev FROM device_state WHERE device_id = ?", input.deviceId)
      .toArray()[0] as { config_json: string; config_rev: number } | undefined;
    const currentRev = existing?.config_rev ?? 0;

    if (!input.force && input.baseRev !== undefined && input.baseRev !== currentRev) {
      return {
        status: 409,
        rev: currentRev,
        config: parseJsonSafe<JsonObject>(existing?.config_json ?? null, {}),
      };
    }

    const nextRev = currentRev + 1;
    const merged: JsonObject = {
      ...parseJsonSafe<JsonObject>(existing?.config_json ?? null, {}),
      ...input.config,
    };
    if (existing) {
      this.sql.exec(
        "UPDATE device_state SET config_json = ?, config_rev = ?, updated_at = ? WHERE device_id = ?",
        JSON.stringify(merged),
        nextRev,
        now,
        input.deviceId,
      );
    } else {
      this.sql.exec(
        `INSERT INTO device_state (device_id, telemetry_json, last_heartbeat_at, config_json, config_rev, qr_rev, updated_at)
         VALUES (?, '{}', 0, ?, ?, 0, ?)`,
        input.deviceId,
        JSON.stringify(merged),
        nextRev,
        now,
      );
    }

    this.sockets.sendToSubject(
      input.deviceId,
      { type: "config_updated", deviceId: input.deviceId, rev: nextRev, config: merged },
      { role: "device", now },
    );
    this.sockets.broadcast(
      { type: "config_updated", deviceId: input.deviceId, rev: nextRev, config: merged },
      { tag: "admin", now },
    );

    return { status: 200, rev: nextRev, config: merged };
  }

  // ==================== Payment QRs Metadata (Images stored in R2) ====================

  listDeviceQrs(deviceId: string): {
    rev: number;
    items: Array<{ provider: string; r2Key: string; contentType: string; sha256: string; updatedAt: number }>;
  } {
    const st = this.sql
      .exec("SELECT qr_rev FROM device_state WHERE device_id = ?", deviceId)
      .toArray()[0] as { qr_rev: number } | undefined;
    const rows = this.sql
      .exec(
        "SELECT provider, r2_key, content_type, sha256, updated_at FROM device_qrs WHERE device_id = ? ORDER BY provider ASC",
        deviceId,
      )
      .toArray() as Array<{
      provider: string;
      r2_key: string;
      content_type: string;
      sha256: string;
      updated_at: number;
    }>;
    return {
      rev: st?.qr_rev ?? 0,
      items: rows.map((r) => ({
        provider: r.provider,
        r2Key: r.r2_key,
        contentType: r.content_type,
        sha256: r.sha256,
        updatedAt: r.updated_at,
      })),
    };
  }

  getDeviceQrMeta(deviceId: string, provider: string): { r2Key: string; contentType: string; sha256: string } | null {
    const row = this.sql
      .exec(
        "SELECT r2_key, content_type, sha256 FROM device_qrs WHERE device_id = ? AND provider = ?",
        deviceId,
        provider,
      )
      .toArray()[0] as { r2_key: string; content_type: string; sha256: string } | undefined;
    return row
      ? { r2Key: row.r2_key, contentType: row.content_type, sha256: row.sha256 }
      : null;
  }

  upsertDeviceQrMeta(input: {
    deviceId: string;
    provider: string;
    r2Key: string;
    contentType: string;
    sha256: string;
  }): { rev: number } {
    const now = Date.now();
    let nextRev = 1;
    this.ctx.storage.transactionSync(() => {
      this.sql.exec(
        `INSERT OR REPLACE INTO device_qrs (device_id, provider, r2_key, content_type, sha256, updated_at)
         VALUES (?, ?, ?, ?, ?, ?)`,
        input.deviceId,
        input.provider,
        input.r2Key,
        input.contentType,
        input.sha256,
        now,
      );
      const st = this.sql
        .exec("SELECT qr_rev FROM device_state WHERE device_id = ?", input.deviceId)
        .toArray()[0] as { qr_rev: number } | undefined;
      nextRev = (st?.qr_rev ?? 0) + 1;
      if (st) {
        this.sql.exec(
          "UPDATE device_state SET qr_rev = ?, updated_at = ? WHERE device_id = ?",
          nextRev,
          now,
          input.deviceId,
        );
      } else {
        this.sql.exec(
          `INSERT INTO device_state (device_id, telemetry_json, last_heartbeat_at, config_json, config_rev, qr_rev, updated_at)
           VALUES (?, '{}', 0, '{}', 0, ?, ?)`,
          input.deviceId,
          nextRev,
          now,
        );
      }
    });

    this.sockets.sendToSubject(
      input.deviceId,
      { type: "qr_updated", deviceId: input.deviceId, rev: nextRev, provider: input.provider, action: "upsert" },
      { role: "device", now },
    );
    this.sockets.broadcast(
      { type: "qr_updated", deviceId: input.deviceId, rev: nextRev, provider: input.provider, action: "upsert" },
      { tag: "admin", now },
    );
    return { rev: nextRev };
  }

  deleteDeviceQrMeta(deviceId: string, provider: string): { deletedR2Key: string | null; rev: number } {
    const now = Date.now();
    const existing = this.getDeviceQrMeta(deviceId, provider);
    if (!existing) {
      const st = this.sql
        .exec("SELECT qr_rev FROM device_state WHERE device_id = ?", deviceId)
        .toArray()[0] as { qr_rev: number } | undefined;
      return { deletedR2Key: null, rev: st?.qr_rev ?? 0 };
    }
    let nextRev = 1;
    this.ctx.storage.transactionSync(() => {
      this.sql.exec(
        "DELETE FROM device_qrs WHERE device_id = ? AND provider = ?",
        deviceId,
        provider,
      );
      this.sql.exec(
        "DELETE FROM qr_blobs WHERE device_id = ? AND provider = ?",
        deviceId,
        provider,
      );
      const st = this.sql
        .exec("SELECT qr_rev FROM device_state WHERE device_id = ?", deviceId)
        .toArray()[0] as { qr_rev: number } | undefined;
      nextRev = (st?.qr_rev ?? 0) + 1;
      this.sql.exec(
        "UPDATE device_state SET qr_rev = ?, updated_at = ? WHERE device_id = ?",
        nextRev,
        now,
        deviceId,
      );
    });

    this.sockets.sendToSubject(
      deviceId,
      { type: "qr_updated", deviceId, rev: nextRev, provider, action: "delete" },
      { role: "device", now },
    );
    this.sockets.broadcast(
      { type: "qr_updated", deviceId, rev: nextRev, provider, action: "delete" },
      { tag: "admin", now },
    );
    return { deletedR2Key: existing.r2Key, rev: nextRev };
  }

  // ==================== Backups Metadata (Files stored in R2) ====================

  recordBackup(input: {
    id: string;
    deviceId: string;
    r2Key: string;
    sizeBytes: number;
    sha256: string;
    createdBy: string;
  }): { id: string; createdAt: number } {
    const now = Date.now();
    this.sql.exec(
      `INSERT INTO backups (id, device_id, r2_key, size_bytes, sha256, created_by, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?)`,
      input.id,
      input.deviceId,
      input.r2Key,
      input.sizeBytes,
      input.sha256,
      input.createdBy,
      now,
    );
    return { id: input.id, createdAt: now };
  }

  listBackups(deviceId?: string, limit = 30): Array<{
    id: string;
    deviceId: string;
    r2Key: string;
    sizeBytes: number;
    sha256: string;
    createdBy: string;
    createdAt: number;
  }> {
    const clamped = Math.max(1, Math.min(100, Math.floor(limit)));
    const rows = (
      deviceId
        ? this.sql.exec(
            "SELECT * FROM backups WHERE device_id = ? ORDER BY created_at DESC LIMIT ?",
            deviceId,
            clamped,
          )
        : this.sql.exec("SELECT * FROM backups ORDER BY created_at DESC LIMIT ?", clamped)
    ).toArray() as Array<{
      id: string;
      device_id: string;
      r2_key: string;
      size_bytes: number;
      sha256: string;
      created_by: string;
      created_at: number;
    }>;
    return rows.map((r) => ({
      id: r.id,
      deviceId: r.device_id,
      r2Key: r.r2_key,
      sizeBytes: r.size_bytes,
      sha256: r.sha256,
      createdBy: r.created_by,
      createdAt: r.created_at,
    }));
  }

  getBackupMeta(backupId: string): {
    id: string;
    deviceId: string;
    r2Key: string;
    sizeBytes: number;
    sha256: string;
  } | null {
    const row = this.sql
      .exec("SELECT id, device_id, r2_key, size_bytes, sha256 FROM backups WHERE id = ?", backupId)
      .toArray()[0] as
      | { id: string; device_id: string; r2_key: string; size_bytes: number; sha256: string }
      | undefined;
    return row
      ? {
          id: row.id,
          deviceId: row.device_id,
          r2Key: row.r2_key,
          sizeBytes: row.size_bytes,
          sha256: row.sha256,
        }
      : null;
  }

  deleteBackup(backupId: string): { deleted: boolean; deletedR2Key: string | null } {
    const meta = this.getBackupMeta(backupId);
    if (!meta) return { deleted: false, deletedR2Key: null };
    this.ctx.storage.transactionSync(() => {
      this.sql.exec("DELETE FROM backup_blobs WHERE backup_id = ?", backupId);
      this.sql.exec("DELETE FROM backups WHERE id = ?", backupId);
    });
    return { deleted: true, deletedR2Key: meta.r2Key };
  }

  pruneBackupsForDevice(deviceId: string, keepLatest = 10): { deletedCount: number; deletedR2Keys: string[] } {
    const keep = Math.max(1, Math.min(100, Math.floor(keepLatest)));
    const stale = this.sql
      .exec(
        `SELECT id, r2_key FROM backups
         WHERE device_id = ?
         ORDER BY created_at DESC
         LIMIT -1 OFFSET ?`,
        deviceId,
        keep,
      )
      .toArray() as Array<{ id: string; r2_key: string }>;
    if (stale.length === 0) return { deletedCount: 0, deletedR2Keys: [] };
    this.ctx.storage.transactionSync(() => {
      for (const row of stale) {
        this.sql.exec("DELETE FROM backup_blobs WHERE backup_id = ?", row.id);
        this.sql.exec("DELETE FROM backups WHERE id = ?", row.id);
      }
    });
    return {
      deletedCount: stale.length,
      deletedR2Keys: stale.map((r) => r.r2_key),
    };
  }

  // ==================== SQLite BLOB Storage Fallback (When R2 Is Not Enabled) ====================

  putQrBlob(deviceId: string, provider: string, bytes: Uint8Array): void {
    this.sql.exec(
      "INSERT OR REPLACE INTO qr_blobs (device_id, provider, data) VALUES (?, ?, ?)",
      deviceId,
      provider,
      bytes,
    );
  }

  getQrBlob(deviceId: string, provider: string): Uint8Array | null {
    const row = this.sql
      .exec("SELECT data FROM qr_blobs WHERE device_id = ? AND provider = ?", deviceId, provider)
      .toArray()[0] as { data: ArrayBuffer | Uint8Array } | undefined;
    if (!row?.data) return null;
    return row.data instanceof Uint8Array ? row.data : new Uint8Array(row.data);
  }

  putBackupChunk(backupId: string, chunkIndex: number, bytes: Uint8Array): void {
    this.sql.exec(
      "INSERT OR REPLACE INTO backup_blobs (backup_id, chunk_index, data) VALUES (?, ?, ?)",
      backupId,
      chunkIndex,
      bytes,
    );
  }

  getBackupChunkCount(backupId: string): number {
    const row = this.sql
      .exec("SELECT COUNT(*) AS cnt FROM backup_blobs WHERE backup_id = ?", backupId)
      .toArray()[0] as { cnt: number } | undefined;
    return row?.cnt ?? 0;
  }

  getBackupChunk(backupId: string, chunkIndex: number): Uint8Array | null {
    const row = this.sql
      .exec(
        "SELECT data FROM backup_blobs WHERE backup_id = ? AND chunk_index = ?",
        backupId,
        chunkIndex,
      )
      .toArray()[0] as { data: ArrayBuffer | Uint8Array } | undefined;
    if (!row?.data) return null;
    return row.data instanceof Uint8Array ? row.data : new Uint8Array(row.data);
  }

  // ==================== PITR (30-Day Store State Recovery) ====================

  async getPitrBookmark(timestampMs?: number) {
    return await this.pitr.getBookmark({ timestampMs });
  }

  async restorePitr(options: { bookmark?: string; timestampMs?: number }) {
    return await this.pitr.restore({
      ...options,
      onBeforeRestore: () => {
        this.sockets.closeByTokenHashes(null, 1008, "Store PITR restore");
      },
    });
  }

  abortForRestore(): void {
    this.ctx.abort("PITR restore");
  }

  // ==================== Hibernation WebSocket Entry ====================

  override async fetch(request: Request): Promise<Response> {
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return jsonResponse({ error: "Expected WebSocket upgrade" }, 426);
    }

    const actor = request.headers.get("x-internal-actor");
    const tokenHash = request.headers.get("x-internal-token-hash") ?? "";
    const subjectId = request.headers.get("x-internal-subject-id") ?? "";
    const role = request.headers.get("x-internal-role") ?? "";
    const expiresRaw = request.headers.get("x-internal-expires");
    const expiresAt = expiresRaw ? Number(expiresRaw) : null;

    if (!actor || !tokenHash || !subjectId) {
      return jsonResponse({ error: "Unauthorized" }, 401);
    }

    const tags = actor === "admin" ? ["admin"] : ["device", `dev:${subjectId}`];
    return this.sockets.accept({
      tokenHash,
      subjectId,
      role: role || actor,
      tags,
      expiresAt: expiresAt !== null && Number.isFinite(expiresAt) ? expiresAt : null,
    });
  }

  override webSocketMessage(socket: WebSocket, message: string | ArrayBuffer): void {
    // Allow devices to send lightweight JSON heartbeats or command acks directly over WebSocket!
    if (typeof message !== "string") return;
    const meta = this.sockets.getAttachment(socket);
    if (!meta || meta.role !== "device") return;
    const parsed = parseJsonSafe<Record<string, unknown> | null>(message, null);
    if (!parsed || typeof parsed.type !== "string") return;

    if (parsed.type === "heartbeat") {
      const hb = this.recordHeartbeat(
        meta.subjectId,
        (parsed.payload as DeviceHeartbeatPayload) ?? {},
      );
      socket.send(JSON.stringify({ type: "heartbeat_ack", ...hb }));
    } else if (parsed.type === "command_ack" && typeof parsed.commandId === "string") {
      const st = parsed.status;
      if (st === "running" || st === "deferred" || st === "succeeded" || st === "failed") {
        this.ackCommand({
          deviceId: meta.subjectId,
          commandId: parsed.commandId,
          status: st,
          result:
            typeof parsed.result === "object" && parsed.result !== null
              ? (parsed.result as JsonObject)
              : null,
        });
      }
    }
  }

  override webSocketClose(socket: WebSocket, code: number): void {
    this.sockets.handleClose(socket, code);
  }
}
