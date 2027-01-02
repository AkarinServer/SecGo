import type { StandardOidcEnv } from "akarin-cloudflare-kit/auth";
import type { StoreHub } from "./store-hub.js";

export type JsonPrimitive = string | number | boolean | null;
type JsonValueL3 = JsonPrimitive | JsonPrimitive[] | { [key: string]: JsonPrimitive };
type JsonValueL2 = JsonPrimitive | JsonValueL3[] | { [key: string]: JsonValueL3 };
type JsonValueL1 = JsonPrimitive | JsonValueL2[] | { [key: string]: JsonValueL2 };
export type JsonValue = JsonPrimitive | JsonValueL1[] | { [key: string]: JsonValueL1 };
export type JsonObject = { [key: string]: JsonValue };

export interface Env extends StandardOidcEnv {
  STORE_HUB: DurableObjectNamespace<StoreHub>;
  /** Optional R2 bucket; when omitted, payment QRs and DB backups are stored in DO SQLite. */
  R2_BUCKET?: R2Bucket;
  /** Comma-separated allowed CORS origins (e.g. Cloudflare Pages Flutter Web URL). */
  ALLOWED_ORIGINS?: string;
  /** Secret used for S3-key-free temporary Worker download/upload URLs. */
  WORKER_SIGNING_SECRET?: string;
  /** Pre-shared store enrollment key so Kiosk / Supervisor auto-enroll on first boot. */
  DEVICE_ENROLL_KEY?: string;
  /** AliCloud Barcode API secret AppCode (kept strictly server-side). */
  ALI_CLOUD_APP_CODE?: string;
  /** AliCloud Barcode API prefix URL. */
  ALI_CLOUD_BARCODE_URL?: string;
  /** Optional R2 S3 API credentials for >100 MB SigV4 presigned OTA uploads/downloads. */
  R2_ACCOUNT_ID?: string;
  R2_BUCKET_NAME?: string;
  R2_ACCESS_KEY_ID?: string;
  R2_SECRET_ACCESS_KEY?: string;
}

export interface CloudProduct {
  barcode: string;
  name: string;
  price: number;
  last_updated: number;
  meta_updated_at: number;
  stock_updated_at: number;
  brand: string | null;
  size: string | null;
  type: string | null;
  pinyin: string | null;
  initials: string | null;
  cost_price: number | null;
  stock: number | null;
  deleted: number;
}

export interface CloudOrder {
  id: string;
  device_id: string;
  items: string;
  total_amount: number;
  timestamp: number;
  status: string;
  manual_confirmed_at_ms: number | null;
  alipay_notify_checked_amount: number;
  wechat_notify_checked_amount: number;
}

export interface DeviceHeartbeatPayload {
  agent?: "supervisor" | "kiosk";
  kioskVersionCode?: number;
  kioskVersionName?: string;
  supervisorVersionCode?: number;
  supervisorVersionName?: string;
  romVersion?: string;
  dataFreeBytes?: number;
  cartEmpty?: boolean;
  hasPendingPayment?: boolean;
  isForeground?: boolean;
  notificationListenerBound?: boolean;
  batteryPercent?: number;
  isCharging?: boolean;
  ip?: string;
  extra?: JsonObject;
}

export type DeviceCommandType =
  | "reboot"
  | "ota_check"
  | "ota_push"
  | "ota_system_confirm"
  | "ota_system_cancel"
  | "backup_now"
  | "restore_backup"
  | "relaunch_kiosk"
  | "pause_watchdog"
  | "resume_watchdog"
  | "update_ota_config"
  | "update_pin"
  | "sync_products"
  | "sync_config"
  | "sync_qrs"
  | "fetch_diagnostics";

export type DeviceCommandStatus =
  | "pending"
  | "running"
  | "deferred"
  | "succeeded"
  | "failed"
  | "expired";

export interface DeviceCommandRecord {
  id: string;
  deviceId: string;
  type: DeviceCommandType;
  payload: JsonObject;
  safeOnly: boolean;
  status: DeviceCommandStatus;
  createdBy: string;
  createdAt: number;
  updatedAt: number;
  result: JsonObject | null;
}

export interface BarcodeLookupResult {
  barcode: string;
  name: string;
  price: number | null;
  brand: string | null;
  size: string | null;
  type: string | null;
  source: "alicloud" | "cache";
}

export interface RpcAdminSession {
  subject: string;
  device: string;
  label: string;
  provider: string;
  role: string;
  expires: number;
}

export interface RpcDeviceAuth {
  deviceId: string;
  storeId: string;
  label: string;
  scopes: string[];
}
