import { bindings, defineConfig, exports } from "cf/config";

export default defineConfig({
  worker: {
    name: "secgo",
    compatibilityDate: "2026-12-17",
    entrypoint: "src/worker.ts",
    domains: ["secgo.akarin.moe"],
    assets: {
      htmlHandling: "none",
      notFoundHandling: "single-page-application",
      runWorkerFirst: ["/api/*", "/health"],
    },
    observability: {
      enabled: true,
      logs: {
        enabled: true,
        invocationLogs: true,
      },
      traces: {
        enabled: true,
      },
    },
    env: {
      STORE_HUB: bindings.durableObject({
        worker: "secgo",
        exportName: "StoreHub",
      }),
      GOOGLE_CLIENT_IDS: bindings.text(
        "210125550439-vk8915j2gkintlhj75vscth5bdv55l9a.apps.googleusercontent.com,210125550439-cq0jeo1lqi37vc58t1kois969t06it1e.apps.googleusercontent.com",
      ),
      GOOGLE_OWNER_SUB: bindings.text("105020345408214680811"),
      GOOGLE_ALLOWED_EMAILS: bindings.text(
        "me@akarin.moe,92415@qq.com,akarinserver@gmail.com",
      ),
      MICROSOFT_CLIENT_ID: bindings.text("8feed48a-822a-4308-981c-7909d032de83"),
      MICROSOFT_TENANT_ID: bindings.text("common"),
      MICROSOFT_ALLOWED_EMAILS: bindings.text(
        "me@akarin.moe,92415@qq.com,akarinserver@gmail.com",
      ),
      DEVICE_ENROLL_KEY: bindings.text("secgo-enroll-v1-akarin-default-2026"),
      ALLOWED_ORIGINS: bindings.text("https://secgo.akarin.moe"),
    },
    exports: {
      StoreHub: exports.durableObject({
        storage: "sqlite",
      }),
    },
  },
});
