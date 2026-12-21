import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";

const webDir = path.resolve(import.meta.dirname, "../../Manager/build/web");
const webSrcDir = path.resolve(import.meta.dirname, "../../Manager/web");

// 1. Strip sensitive or unused build artifacts
for (const rel of [
  "assets/.env",
  "assets/NOTICES",
  "canvaskit",
  ".last_build_id",
  "flutter_service_worker.js",
  "_redirects",
]) {
  fs.rmSync(path.join(webDir, rel), { recursive: true, force: true });
}

function removeByExt(dir) {
  if (!fs.existsSync(dir)) return;
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      removeByExt(full);
    } else if (entry.name.endsWith(".map") || entry.name.endsWith(".symbols")) {
      fs.rmSync(full, { force: true });
    }
  }
}
removeByExt(webDir);

// Keep .assetsignore and _headers synchronized
for (const f of [".assetsignore", "_headers"]) {
  const src = path.join(webSrcDir, f);
  if (fs.existsSync(src)) {
    fs.copyFileSync(src, path.join(webDir, f));
  }
}

// 2. Append short content-hash query strings to main.dart.wasm / .mjs / .js
//    and flutter_bootstrap.js so browsers ALWAYS pick up new deployments immediately
function shortHash(filePath) {
  const buf = fs.readFileSync(filePath);
  return crypto.createHash("sha256").update(buf).digest("hex").slice(0, 10);
}

const bootstrapPath = path.join(webDir, "flutter_bootstrap.js");
if (fs.existsSync(bootstrapPath)) {
  let boot = fs.readFileSync(bootstrapPath, "utf8");
  for (const name of ["main.dart.wasm", "main.dart.mjs", "main.dart.js"]) {
    const fp = path.join(webDir, name);
    if (!fs.existsSync(fp)) continue;
    const h = shortHash(fp);
    boot = boot.replaceAll(`"${name}"`, `"${name}?v=${h}"`);
  }
  fs.writeFileSync(bootstrapPath, boot, "utf8");

  const bootHash = shortHash(bootstrapPath);
  const indexPath = path.join(webDir, "index.html");
  if (fs.existsSync(indexPath)) {
    let html = fs.readFileSync(indexPath, "utf8");
    html = html.replace(
      /src="flutter_bootstrap\.js(\?v=[a-f0-9]+)?"/,
      `src="flutter_bootstrap.js?v=${bootHash}"`,
    );
    fs.writeFileSync(indexPath, html, "utf8");
  }
  console.log(`Cache-busted Flutter Web bundle (bootstrap v=${bootHash})`);
}
