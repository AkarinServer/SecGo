import type { BarcodeLookupResult, Env } from "./types.js";

const DEFAULT_ALICLOUD_URL = "https://barcode100.market.alicloudapi.com/getBarcode?Code=";
const BARCODE_PATTERN = /^[A-Za-z0-9._-]{3,64}$/;

function pickString(obj: Record<string, unknown>, keys: readonly string[]): string | null {
  for (const key of keys) {
    const val = obj[key];
    if (typeof val === "string" && val.trim().length > 0) {
      return val.trim();
    }
  }
  return null;
}

function pickNumber(obj: Record<string, unknown>, keys: readonly string[]): number | null {
  for (const key of keys) {
    const val = obj[key];
    if (typeof val === "number" && Number.isFinite(val) && val >= 0) return val;
    if (typeof val === "string") {
      const cleaned = val.replace(/[¥￥,元\s]/g, "");
      const parsed = Number(cleaned);
      if (Number.isFinite(parsed) && parsed >= 0) return parsed;
    }
  }
  return null;
}

export function isValidBarcode(code: string): boolean {
  return BARCODE_PATTERN.test(code);
}

/**
 * Proxies barcode metadata lookup to AliCloud Barcode API using server-side `ALI_CLOUD_APP_CODE`
 * so the API AppCode is never bundled into Flutter Web or mobile client builds.
 */
export async function lookupAliCloudBarcode(
  barcode: string,
  env: Env,
): Promise<
  | { ok: true; data: BarcodeLookupResult }
  | { ok: false; status: 400 | 404 | 502 | 503; error: string }
> {
  const clean = barcode.trim();
  if (!isValidBarcode(clean)) {
    return { ok: false, status: 400, error: "Invalid barcode format" };
  }
  const appCode = env.ALI_CLOUD_APP_CODE?.trim();
  if (!appCode) {
    return { ok: false, status: 503, error: "Barcode lookup service not configured" };
  }
  const baseUrl = env.ALI_CLOUD_BARCODE_URL?.trim() || DEFAULT_ALICLOUD_URL;
  const fullUrl = `${baseUrl}${encodeURIComponent(clean)}`;

  let resp: Response;
  try {
    resp = await fetch(fullUrl, {
      method: "GET",
      headers: {
        Authorization: `APPCODE ${appCode}`,
        Accept: "application/json",
      },
      signal: AbortSignal.timeout(8_000),
    });
  } catch (e) {
    return {
      ok: false,
      status: 502,
      error: `Upstream barcode API failed: ${e instanceof Error ? e.message : String(e)}`,
    };
  }

  if (!resp.ok) {
    return { ok: false, status: 502, error: `Upstream barcode API returned HTTP ${resp.status}` };
  }

  let raw: unknown;
  try {
    raw = await resp.json();
  } catch {
    return { ok: false, status: 502, error: "Upstream barcode API returned invalid JSON" };
  }

  if (typeof raw !== "object" || raw === null) {
    return { ok: false, status: 404, error: "Product not found" };
  }
  const root = raw as Record<string, unknown>;
  const body =
    (typeof root.showapi_res_body === "object" && root.showapi_res_body !== null
      ? (root.showapi_res_body as Record<string, unknown>)
      : null) ??
    (typeof root.result === "object" && root.result !== null
      ? (root.result as Record<string, unknown>)
      : null) ??
    (typeof root.data === "object" && root.data !== null
      ? (root.data as Record<string, unknown>)
      : null) ??
    root;

  const name = pickString(body, [
    "ItemName",
    "goodsName",
    "name",
    "productName",
    "title",
    "description",
  ]);
  if (!name) {
    return { ok: false, status: 404, error: "Product not found in external catalog" };
  }

  return {
    ok: true,
    data: {
      barcode: clean,
      name,
      price: pickNumber(body, ["price", "standardPrice", "retailPrice", "Price", "SuggestedPrice"]),
      brand: pickString(body, ["BrandName", "trademark", "brand", "manuName"]),
      size: pickString(body, ["ItemSpecification", "spec", "size", "specification"]),
      type: pickString(body, ["ItemClassName", "goodsType", "type", "category"]),
      source: "alicloud",
    },
  };
}
