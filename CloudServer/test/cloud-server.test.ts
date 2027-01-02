import assert from "node:assert/strict";
import test from "node:test";
import { MICROSOFT_CONSUMERS_TENANT_ID } from "akarin-cloudflare-kit/auth";
import { exportJWK, generateKeyPair, SignJWT } from "jose";
import { Miniflare, Response as MiniflareResponse } from "miniflare";
import { build } from "vite";

function waitForMessage(ws: { addEventListener: Function }, timeoutMs = 3000): Promise<string> {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error("WebSocket message timed out")), timeoutMs);
    const handler = (ev: { data: unknown }) => {
      clearTimeout(timer);
      resolve(String(ev.data));
    };
    ws.addEventListener("message", handler, { once: true });
  });
}

test("SecGo CloudServer end-to-end: OIDC, multi-store, WS remote reboot, field-merge products, orders, QRs, R2 backups, OTA presign, and cached AliCloud barcode proxy", async (t) => {
  const { publicKey, privateKey } = await generateKeyPair("RS256");
  const jwk = { ...(await exportJWK(publicKey)), kid: "secgo-test", alg: "RS256" };
  let aliCloudHits = 0;

  const built = await build({
    configFile: false,
    logLevel: "silent",
    build: {
      write: false,
      minify: false,
      lib: {
        entry: "src/worker.ts",
        formats: ["es"],
        fileName: () => "worker.mjs",
      },
      rolldownOptions: {
        external: ["cloudflare:workers"],
      },
    },
  });
  const output = Array.isArray(built) ? built[0] : built;
  assert.ok(output && "output" in output);
  const chunk = output.output.find((item) => item.type === "chunk");
  assert.ok(chunk && chunk.type === "chunk");

  const mf = new Miniflare({
    workers: [
      {
        config: {
          name: "secgo-cloud",
          compatibilityDate: "2026-12-11",
          manifest: {
            mainModule: "worker.mjs",
            modulesRoot: process.cwd(),
            modules: {
              "worker.mjs": {
                type: "esm",
                contents: chunk.code,
              },
            },
          },
          env: {
            STORE_HUB: {
              type: "durable-object",
              worker: "secgo-cloud",
              exportName: "StoreHub",
            },
            R2_BUCKET: {
              type: "r2",
              name: "secgo-cloud-assets",
            },
            ALLOWED_ORIGINS: { type: "text", value: "https://manager.secgo.example" },
            WORKER_SIGNING_SECRET: { type: "text", value: "test-worker-hmac-secret-32bytes" },
            DEVICE_ENROLL_KEY: { type: "text", value: "test-enroll-secret-2026" },
            ALI_CLOUD_APP_CODE: { type: "text", value: "secret-alicloud-appcode" },
            ALI_CLOUD_BARCODE_URL: {
              type: "text",
              value: "https://barcode100.market.alicloudapi.com/getBarcode?Code=",
            },
            R2_ACCOUNT_ID: { type: "text", value: "acc999" },
            R2_BUCKET_NAME: { type: "text", value: "secgo-cloud-assets" },
            R2_ACCESS_KEY_ID: { type: "text", value: "R2KEYID" },
            R2_SECRET_ACCESS_KEY: { type: "text", value: "R2SECRETKEY" },
            GOOGLE_SERVER_CLIENT_ID: { type: "text", value: "secgo-web-client" },
            GOOGLE_OWNER_SUB: { type: "text", value: "owner-google-sub" },
            MICROSOFT_CLIENT_ID: { type: "text", value: "secgo-ms-client" },
            MICROSOFT_TENANT_ID: { type: "text", value: "consumers" },
            MICROSOFT_OWNER_OID: { type: "text", value: "owner-ms-oid" },
          },
          exports: {
            StoreHub: { type: "durable-object", storage: "sqlite" },
          },
        },
        dev: {
          rootPath: process.cwd(),
          outboundService: {
            type: "fetcher",
            handler: (req) => {
              if (
                req.url === "https://www.googleapis.com/oauth2/v3/certs" ||
                req.url ===
                  `https://login.microsoftonline.com/${MICROSOFT_CONSUMERS_TENANT_ID}/discovery/v2.0/keys`
              ) {
                return new MiniflareResponse(JSON.stringify({ keys: [jwk] }), {
                  status: 200,
                  headers: { "content-type": "application/json" },
                });
              }
              if (req.url.startsWith("https://barcode100.market.alicloudapi.com/getBarcode?Code=")) {
                assert.equal(req.headers.get("Authorization"), "APPCODE secret-alicloud-appcode");
                aliCloudHits++;
                if (req.url.endsWith("6901234567890")) {
                  return new MiniflareResponse(
                    JSON.stringify({
                      status: "200",
                      Barcode: "6901234567890",
                      ItemName: "可口可乐汽水",
                      BrandName: "可口可乐",
                      ItemSpecification: "330ml",
                      ItemClassName: "碳酸饮料",
                    }),
                    { status: 200, headers: { "content-type": "application/json" } },
                  );
                }
                return new MiniflareResponse(
                  JSON.stringify({
                    showapi_res_body: {
                      goodsName: "农夫山泉饮用天然水",
                      price: "2.00",
                      trademark: "农夫山泉",
                      spec: "550ml",
                      goodsType: "饮料",
                    },
                  }),
                  { status: 200, headers: { "content-type": "application/json" } },
                );
              }
              return new MiniflareResponse("Not found", { status: 404 });
            },
          },
        },
      },
    ],
  });
  t.after(() => mf.dispose());

  // 1. Login via Microsoft personal account ("consumers" alias)
  const msJwt = await new SignJWT({
    sub: "ms-sub",
    oid: "owner-ms-oid",
    tid: MICROSOFT_CONSUMERS_TENANT_ID,
  })
    .setProtectedHeader({ alg: "RS256", kid: "secgo-test" })
    .setIssuer(`https://login.microsoftonline.com/${MICROSOFT_CONSUMERS_TENANT_ID}/v2.0`)
    .setAudience("secgo-ms-client")
    .setIssuedAt()
    .setExpirationTime("5m")
    .sign(privateKey);

  const loginRes = await mf.dispatchFetch("https://cloud.secgo.local/api/session", {
    method: "POST",
    headers: { Origin: "https://manager.secgo.example" },
    body: JSON.stringify({
      provider: "microsoft",
      idToken: msJwt,
      device: "web-admin-1",
      label: "Manager Web",
    }),
  });
  assert.equal(loginRes.status, 200);
  assert.equal(
    loginRes.headers.get("access-control-allow-origin"),
    "https://manager.secgo.example",
  );
  const { token: adminToken } = (await loginRes.json()) as { token: string };

  // 2. Pair two terminals in store "default"
  const pair1 = await mf.dispatchFetch("https://cloud.secgo.local/api/stores/default/devices/pair", {
    method: "POST",
    headers: { Authorization: `Bearer ${adminToken}` },
    body: JSON.stringify({ deviceId: "hst-d1-01", label: "Front Kiosk 1" }),
  });
  assert.equal(pair1.status, 200);
  const { deviceToken: dev1Token } = (await pair1.json()) as { deviceToken: string };

  const pair2 = await mf.dispatchFetch("https://cloud.secgo.local/api/stores/default/devices/pair", {
    method: "POST",
    headers: { Authorization: `Bearer ${adminToken}` },
    body: JSON.stringify({ deviceId: "hst-d1-02", label: "Front Kiosk 2" }),
  });
  assert.equal(pair2.status, 200);
  const { deviceToken: dev2Token } = (await pair2.json()) as { deviceToken: string };

  // 3. Connect Device WS & Admin WS -> sub-second remote reboot command + ack
  const devWsRes = await mf.dispatchFetch("https://cloud.secgo.local/api/stores/default/ws", {
    headers: { Upgrade: "websocket", Authorization: `Bearer ${dev1Token}` },
  });
  assert.equal(devWsRes.status, 101);
  const devWs = devWsRes.webSocket!;
  devWs.accept();

  const adminWsRes = await mf.dispatchFetch("https://cloud.secgo.local/api/stores/default/ws", {
    headers: { Upgrade: "websocket", Authorization: `Bearer ${adminToken}` },
  });
  assert.equal(adminWsRes.status, 101);
  const adminWs = adminWsRes.webSocket!;
  adminWs.accept();

  // Zero-wake ping/pong
  const pongP = waitForMessage(devWs);
  devWs.send("ping");
  assert.equal(await pongP, "pong");

  // Enqueue reboot command from Admin -> arrives immediately at Device WS
  const cmdAtDeviceP = waitForMessage(devWs);
  const cmdRes = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/devices/hst-d1-01/commands",
    {
      method: "POST",
      headers: { Authorization: `Bearer ${adminToken}` },
      body: JSON.stringify({ type: "reboot", payload: { reason: "remote_maintenance" } }),
    },
  );
  assert.equal(cmdRes.status, 200);
  const cmdJson = (await cmdRes.json()) as {
    pushedRealtime: boolean;
    command: { id: string; safeOnly: boolean };
  };
  assert.equal(cmdJson.pushedRealtime, true);
  assert.equal(cmdJson.command.safeOnly, true);

  const pushedMsg = JSON.parse(await cmdAtDeviceP) as { type: string; command: { id: string } };
  assert.equal(pushedMsg.type, "command");
  assert.equal(pushedMsg.command.id, cmdJson.command.id);

  // Device acks command -> Admin WS receives live command_update
  const ackAtAdminP = waitForMessage(adminWs);
  const ackRes = await mf.dispatchFetch(
    `https://cloud.secgo.local/api/stores/default/device/commands/${cmdJson.command.id}/ack`,
    {
      method: "POST",
      headers: { Authorization: `Bearer ${dev1Token}` },
      body: JSON.stringify({ status: "succeeded", result: { rebooting: true } }),
    },
  );
  assert.equal(ackRes.status, 200);
  const ackMsg = JSON.parse(await ackAtAdminP) as {
    type: string;
    command: { status: string };
  };
  assert.equal(ackMsg.type, "command_update");
  assert.equal(ackMsg.command.status, "succeeded");

  // Device heartbeat over HTTP updates telemetry and shows online in device list
  const hbRes = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/device/heartbeat",
    {
      method: "POST",
      headers: { Authorization: `Bearer ${dev1Token}` },
      body: JSON.stringify({
        agent: "supervisor",
        kioskVersionCode: 10,
        romVersion: "hst-d1-a10-20261220",
        dataFreeBytes: 950_000_000,
        cartEmpty: true,
        hasPendingPayment: false,
      }),
    },
  );
  assert.equal(hbRes.status, 200);

  const devListRes = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/devices",
    { headers: { Authorization: `Bearer ${adminToken}` } },
  );
  const devList = (await devListRes.json()) as {
    devices: Array<{ deviceId: string; online: boolean; wsConnected: boolean }>;
  };
  const d1 = devList.devices.find((d) => d.deviceId === "hst-d1-01");
  assert.equal(d1?.online, true);
  assert.equal(d1?.wsConnected, true);

  devWs.close(1000, "done");
  adminWs.close(1000, "done");

  // 4. Field-level product sync: Kiosk sale (newer stock_updated_at) + Admin price edit (newer meta_updated_at)
  await mf.dispatchFetch("https://cloud.secgo.local/api/stores/default/products/sync", {
    method: "POST",
    headers: { Authorization: `Bearer ${dev1Token}` },
    body: JSON.stringify({
      products: [
        {
          barcode: "690001",
          name: "可口可乐",
          price: 3.0,
          last_updated: 2000,
          meta_updated_at: 1000,
          stock_updated_at: 2000,
          stock: 9,
        },
      ],
    }),
  });

  const mergeRes = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/products/sync",
    {
      method: "POST",
      headers: { Authorization: `Bearer ${adminToken}` },
      body: JSON.stringify({
        products: [
          {
            barcode: "690001",
            name: "可口可乐 500ml",
            price: 3.5,
            last_updated: 1800,
            meta_updated_at: 1800,
            stock_updated_at: 1000,
            stock: 10,
          },
        ],
      }),
    },
  );
  const mergedJson = (await mergeRes.json()) as {
    products: Array<{ barcode: string; price: number; stock: number; name: string }>;
  };
  const coke = mergedJson.products.find((p) => p.barcode === "690001");
  assert.equal(coke?.price, 3.5);
  assert.equal(coke?.name, "可口可乐 500ml");
  assert.equal(coke?.stock, 9);

  // Verify multi-store isolation: store "store-2" has 0 products
  const store2Prods = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/store-2/products",
    { headers: { Authorization: `Bearer ${adminToken}` } },
  );
  const store2Json = (await store2Prods.json()) as { products: unknown[] };
  assert.equal(store2Json.products.length, 0);

  // 5. Orders push from two devices with identical order ID -> zero overwrite
  await mf.dispatchFetch("https://cloud.secgo.local/api/stores/default/orders/push", {
    method: "POST",
    headers: { Authorization: `Bearer ${dev1Token}` },
    body: JSON.stringify({
      orders: [
        { id: "1001", items: [], total_amount: 10.5, timestamp: 1700000001, status: "paid_alipay" },
      ],
    }),
  });
  await mf.dispatchFetch("https://cloud.secgo.local/api/stores/default/orders/push", {
    method: "POST",
    headers: { Authorization: `Bearer ${dev2Token}` },
    body: JSON.stringify({
      orders: [
        { id: "1001", items: [], total_amount: 20.0, timestamp: 1700000002, status: "paid_wechat" },
      ],
    }),
  });
  const ordersRes = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/orders",
    { headers: { Authorization: `Bearer ${adminToken}` } },
  );
  const ordersJson = (await ordersRes.json()) as {
    orders: unknown[];
    summary: { paidCount: number; totalRevenue: number };
  };
  assert.equal(ordersJson.orders.length, 2);
  assert.equal(ordersJson.summary.paidCount, 2);
  assert.equal(ordersJson.summary.totalRevenue, 30.5);

  // 6. Config optimistic revision (CAS conflict detection)
  const cfg1 = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/devices/hst-d1-01/config",
    {
      method: "PUT",
      headers: { Authorization: `Bearer ${adminToken}` },
      body: JSON.stringify({ baseRev: 0, config: { storeName: "百惠便利店", bagPrice: 0.5 } }),
    },
  );
  assert.equal(cfg1.status, 200);
  const cfgConflict = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/devices/hst-d1-01/config",
    {
      method: "PUT",
      headers: { Authorization: `Bearer ${adminToken}` },
      body: JSON.stringify({ baseRev: 0, config: { storeName: "旧缓存覆盖" } }),
    },
  );
  assert.equal(cfgConflict.status, 409);

  // 7. Payment QRs on R2: upload, fetch, delete (no resurrection)
  const qrBytes = new TextEncoder().encode("fake-png-wechat-qr");
  const qrPut = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/devices/hst-d1-01/qrs/wechat",
    {
      method: "PUT",
      headers: { Authorization: `Bearer ${adminToken}`, "Content-Type": "image/png" },
      body: qrBytes,
    },
  );
  assert.equal(qrPut.status, 200);
  const qrGet = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/devices/hst-d1-01/qrs/wechat",
    { headers: { Authorization: `Bearer ${dev1Token}` } },
  );
  assert.equal(qrGet.status, 200);
  assert.equal(await qrGet.text(), "fake-png-wechat-qr");

  const qrDel = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/devices/hst-d1-01/qrs/wechat",
    { method: "DELETE", headers: { Authorization: `Bearer ${adminToken}` } },
  );
  assert.equal(qrDel.status, 200);
  const qrAfterDel = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/devices/hst-d1-01/qrs/wechat",
    { headers: { Authorization: `Bearer ${dev1Token}` } },
  );
  assert.equal(qrAfterDel.status, 404);

  // 8. R2 Backup upload + HMAC signed temporary download URL (no Bearer required)
  const dbPayload = new TextEncoder().encode("SQLite format 3\0mock-db-backup");
  const bkPut = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/devices/hst-d1-01/backups",
    {
      method: "PUT",
      headers: { Authorization: `Bearer ${dev1Token}` },
      body: dbPayload,
    },
  );
  assert.equal(bkPut.status, 200);
  const { id: backupId } = (await bkPut.json()) as { id: string };

  const signedLinkRes = await mf.dispatchFetch(
    `https://cloud.secgo.local/api/stores/default/devices/hst-d1-01/backups/${backupId}?signedUrl=1`,
    { headers: { Authorization: `Bearer ${adminToken}` } },
  );
  assert.equal(signedLinkRes.status, 200);
  const { url: signedUrl } = (await signedLinkRes.json()) as { url: string };
  const dlRes = await mf.dispatchFetch(signedUrl);
  assert.equal(dlRes.status, 200);
  assert.equal(await dlRes.text(), "SQLite format 3\0mock-db-backup");

  // 9. OTA SigV4 Presigned URL for >100 MB packages
  const presignRes = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/ota/presign",
    {
      method: "POST",
      headers: { Authorization: `Bearer ${adminToken}` },
      body: JSON.stringify({ fileName: "rk3399-system-ota.zip", method: "PUT" }),
    },
  );
  assert.equal(presignRes.status, 200);
  const presignJson = (await presignRes.json()) as { url: string };
  assert.match(presignJson.url, /https:\/\/acc999\.r2\.cloudflarestorage\.com\/secgo-cloud-assets\//);

  // 10. AliCloud Barcode Proxy + 30-day DO SQLite cache (only 1 upstream HTTP call for 2 requests!)
  const bc1 = await mf.dispatchFetch("https://cloud.secgo.local/api/barcode/6921168593910", {
    headers: { Authorization: `Bearer ${adminToken}` },
  });
  assert.equal(bc1.status, 200);
  const bc1Json = (await bc1.json()) as { name: string; source: string };
  assert.equal(bc1Json.name, "农夫山泉饮用天然水");
  assert.equal(bc1Json.source, "alicloud");
  assert.equal(aliCloudHits, 1);

  const bc2 = await mf.dispatchFetch("https://cloud.secgo.local/api/barcode/6921168593910", {
    headers: { Authorization: `Bearer ${adminToken}` },
  });
  assert.equal(bc2.status, 200);
  const bc2Json = (await bc2.json()) as { name: string; source: string };
  assert.equal(bc2Json.name, "农夫山泉饮用天然水");
  assert.equal(bc2Json.source, "cache");
  assert.equal(aliCloudHits, 1);

  // Verify barcode100 PascalCase payload (ItemName / BrandName / ItemSpecification / ItemClassName)
  const bc3 = await mf.dispatchFetch("https://cloud.secgo.local/api/barcode/6901234567890", {
    headers: { Authorization: `Bearer ${adminToken}` },
  });
  assert.equal(bc3.status, 200);
  const bc3Json = (await bc3.json()) as {
    name: string;
    brand: string;
    size: string;
    type: string;
    source: string;
  };
  assert.equal(bc3Json.name, "可口可乐汽水");
  assert.equal(bc3Json.brand, "可口可乐");
  assert.equal(bc3Json.size, "330ml");
  assert.equal(bc3Json.type, "碳酸饮料");
  assert.equal(bc3Json.source, "alicloud");
  assert.equal(aliCloudHits, 2);

  // 11. Zero-config Device Auto-Enrollment + device self-sync config/QR + telemetry extra deep-merge
  const badEnroll = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/devices/enroll",
    {
      method: "POST",
      body: JSON.stringify({ enrollKey: "wrong-key", deviceId: "auto-kiosk-99" }),
    },
  );
  assert.equal(badEnroll.status, 403);

  const okEnroll = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/devices/enroll",
    {
      method: "POST",
      body: JSON.stringify({
        enrollKey: "test-enroll-secret-2026",
        deviceId: "auto-kiosk-99",
        label: "Auto Kiosk 99",
      }),
    },
  );
  assert.equal(okEnroll.status, 200);
  const { deviceToken: autoDevToken } = (await okEnroll.json()) as { deviceToken: string };

  // Device pushes LAN-updated config using `/devices/me/config` (no 401 mismatch possible)
  const devCfgPut = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/devices/me/config",
    {
      method: "PUT",
      headers: { Authorization: `Bearer ${autoDevToken}` },
      body: JSON.stringify({ config: { storeName: "百惠二店", themeMode: "dark" } }),
    },
  );
  assert.equal(devCfgPut.status, 200);
  const devCfgRead = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/devices/auto-kiosk-99/config",
    { headers: { Authorization: `Bearer ${adminToken}` } },
  );
  assert.equal(devCfgRead.status, 200);
  const devCfgBody = (await devCfgRead.json()) as { config: { storeName: string; themeMode: string } };
  assert.equal(devCfgBody.config.storeName, "百惠二店");
  assert.equal(devCfgBody.config.themeMode, "dark");

  // Deep-merge telemetry.extra across Kiosk + Supervisor heartbeats
  await mf.dispatchFetch("https://cloud.secgo.local/api/stores/default/device/heartbeat", {
    method: "POST",
    headers: { Authorization: `Bearer ${autoDevToken}` },
    body: JSON.stringify({ agent: "kiosk", extra: { storeName: "百惠二店", lanPort: 8081 } }),
  });
  await mf.dispatchFetch("https://cloud.secgo.local/api/stores/default/device/heartbeat", {
    method: "POST",
    headers: { Authorization: `Bearer ${autoDevToken}` },
    body: JSON.stringify({ agent: "supervisor", extra: { appOtaState: "idle", isDeviceOwner: true } }),
  });
  const mergedDevRes = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/devices",
    { headers: { Authorization: `Bearer ${adminToken}` } },
  );
  const mergedDevList = (await mergedDevRes.json()) as {
    devices: Array<{ deviceId: string; telemetry: { extra?: Record<string, unknown> } }>;
  };
  const auto99 = mergedDevList.devices.find((d) => d.deviceId === "auto-kiosk-99");
  assert.equal(auto99?.telemetry.extra?.storeName, "百惠二店");
  assert.equal(auto99?.telemetry.extra?.appOtaState, "idle");

  // 12. Short-lived single-use WS ticket (succeeds once, rejected on replay)
  const ticketRes = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/ws-ticket",
    { method: "POST", headers: { Authorization: `Bearer ${adminToken}` } },
  );
  assert.equal(ticketRes.status, 200);
  const { ticket } = (await ticketRes.json()) as { ticket: string };
  const ticketWsRes = await mf.dispatchFetch(
    `https://cloud.secgo.local/api/stores/default/ws?ticket=${encodeURIComponent(ticket)}`,
    { headers: { Upgrade: "websocket" } },
  );
  assert.equal(ticketWsRes.status, 101);
  ticketWsRes.webSocket!.accept();
  ticketWsRes.webSocket!.close(1000, "done");

  const replayWsRes = await mf.dispatchFetch(
    `https://cloud.secgo.local/api/stores/default/ws?ticket=${encodeURIComponent(ticket)}`,
    { headers: { Upgrade: "websocket" } },
  );
  assert.equal(replayWsRes.status, 401);

  // 13. Full-range SQL order summary even when limit=1
  const ordersLimited = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/stores/default/orders?limit=1",
    { headers: { Authorization: `Bearer ${adminToken}` } },
  );
  const limitedJson = (await ordersLimited.json()) as {
    orders: unknown[];
    summary: { paidCount: number; totalRevenue: number };
  };
  assert.equal(limitedJson.orders.length, 1);
  assert.equal(limitedJson.summary.paidCount, 2);
  assert.equal(limitedJson.summary.totalRevenue, 30.5);

  // 14. Known stores registry & Owner-only allowlist + session eviction on removal
  const storesRes = await mf.dispatchFetch("https://cloud.secgo.local/api/stores", {
    headers: { Authorization: `Bearer ${adminToken}` },
  });
  assert.equal(storesRes.status, 200);
  const storesBody = (await storesRes.json()) as { stores: Array<{ storeId: string }> };
  assert.ok(storesBody.stores.some((s) => s.storeId === "default"));

  const addAllow = await mf.dispatchFetch("https://cloud.secgo.local/api/admin/allowlist", {
    method: "POST",
    headers: { Authorization: `Bearer ${adminToken}` },
    body: JSON.stringify({ email: "clerk@example.com", provider: "google" }),
  });
  assert.equal(addAllow.status, 200);

  const clerkJwt = await new SignJWT({
    sub: "google-clerk-sub",
    email: "clerk@example.com",
    email_verified: true,
  })
    .setProtectedHeader({ alg: "RS256", kid: "secgo-test" })
    .setIssuer("https://accounts.google.com")
    .setAudience("secgo-web-client")
    .setIssuedAt()
    .setExpirationTime("5m")
    .sign(privateKey);
  const clerkLogin = await mf.dispatchFetch("https://cloud.secgo.local/api/session", {
    method: "POST",
    body: JSON.stringify({ provider: "google", idToken: clerkJwt, device: "clerk-web" }),
  });
  assert.equal(clerkLogin.status, 200);
  const clerkSession = (await clerkLogin.json()) as { token: string; role: string };
  assert.equal(clerkSession.role, "admin");

  // Non-owner admin cannot modify allowlist (403)
  const forbiddenAllow = await mf.dispatchFetch("https://cloud.secgo.local/api/admin/allowlist", {
    method: "POST",
    headers: { Authorization: `Bearer ${clerkSession.token}` },
    body: JSON.stringify({ email: "other@example.com", provider: "all" }),
  });
  assert.equal(forbiddenAllow.status, 403);

  // Owner removes clerk -> clerk's active session is immediately revoked!
  const rmAllow = await mf.dispatchFetch(
    "https://cloud.secgo.local/api/admin/allowlist?provider=google&email=clerk%40example.com",
    { method: "DELETE", headers: { Authorization: `Bearer ${adminToken}` } },
  );
  assert.equal(rmAllow.status, 200);
  const rmJson = (await rmAllow.json()) as { revokedSessions: number };
  assert.equal(rmJson.revokedSessions, 1);

  const clerkAfter = await mf.dispatchFetch("https://cloud.secgo.local/api/stores/default/devices", {
    headers: { Authorization: `Bearer ${clerkSession.token}` },
  });
  assert.equal(clerkAfter.status, 401);

  // 15. Backup deletion
  const delBk = await mf.dispatchFetch(
    `https://cloud.secgo.local/api/stores/default/devices/hst-d1-01/backups/${backupId}`,
    { method: "DELETE", headers: { Authorization: `Bearer ${adminToken}` } },
  );
  assert.equal(delBk.status, 200);
});
