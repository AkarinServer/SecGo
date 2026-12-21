import { bindings, defineConfig, exports } from "cf/config";

export default defineConfig({
  worker: {
    name: "secgo-cloud",
    compatibilityDate: "2026-12-11",
    entrypoint: "src/worker.ts",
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
        worker: "secgo-cloud",
        exportName: "StoreHub",
      }),
      R2_BUCKET: bindings.r2({
        name: "secgo-cloud-assets",
      }),
    },
    exports: {
      StoreHub: exports.durableObject({
        storage: "sqlite",
      }),
    },
  },
});
