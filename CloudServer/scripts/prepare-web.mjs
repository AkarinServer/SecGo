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

// 2. Content-hash font files and FontManifest.json so browsers immediately fetch
//    updated tree-shaken icon subsets — even if an older deploy cached
//    /assets/FontManifest.json or /assets/fonts/MaterialIcons-Regular.otf with
//    `immutable`. Keep un-hashed fallback copies so in-flight tabs never hit
//    SPA HTML fallback on the old URLs.
function shortHash(filePath) {
  const buf = fs.readFileSync(filePath);
  return crypto.createHash("sha256").update(buf).digest("hex").slice(0, 10);
}

function shortHashText(text) {
  return crypto.createHash("sha256").update(text, "utf8").digest("hex").slice(0, 10);
}

const assetsDir = path.join(webDir, "assets");
const fontManifestPath = path.join(assetsDir, "FontManifest.json");
let hashedFontManifestName = null;

if (fs.existsSync(fontManifestPath)) {
  const manifest = JSON.parse(fs.readFileSync(fontManifestPath, "utf8"));
  const hashedFontMap = new Map();
  let updatedCount = 0;

  if (Array.isArray(manifest)) {
    for (const family of manifest) {
      if (!family || !Array.isArray(family.fonts)) continue;
      for (const font of family.fonts) {
        if (!font || typeof font.asset !== "string") continue;
        const origRel = font.asset;

        if (hashedFontMap.has(origRel)) {
          font.asset = hashedFontMap.get(origRel);
          continue;
        }

        const parsed = path.posix.parse(origRel);
        const baseName = parsed.name.replace(/\.[a-f0-9]{10}$/, "");
        const baseRel = path.posix.join(parsed.dir, `${baseName}${parsed.ext}`);

        const origAbs = path.resolve(assetsDir, origRel);
        const baseAbs = path.resolve(assetsDir, baseRel);
        const srcAbs =
          origAbs.startsWith(assetsDir + path.sep) && fs.existsSync(origAbs)
            ? origAbs
            : baseAbs.startsWith(assetsDir + path.sep) && fs.existsSync(baseAbs)
              ? baseAbs
              : null;
        if (!srcAbs) continue;

        const h = shortHash(srcAbs);
        const hashedRel = path.posix.join(parsed.dir, `${baseName}.${h}${parsed.ext}`);
        const hashedAbs = path.resolve(assetsDir, hashedRel);

        if (srcAbs !== hashedAbs) {
          fs.copyFileSync(srcAbs, hashedAbs);
        }
        if (baseAbs.startsWith(assetsDir + path.sep) && srcAbs !== baseAbs) {
          fs.copyFileSync(srcAbs, baseAbs);
        }

        // Remove stale differently-hashed copies of the same font family file
        const fontDir = path.dirname(hashedAbs);
        const staleRe = new RegExp(
          `^${baseName.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}\\.[a-f0-9]{10}${parsed.ext.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}$`,
        );
        for (const entry of fs.readdirSync(fontDir)) {
          if (staleRe.test(entry) && entry !== path.basename(hashedAbs)) {
            fs.rmSync(path.join(fontDir, entry), { force: true });
          }
        }

        hashedFontMap.set(origRel, hashedRel);
        font.asset = hashedRel;
        updatedCount++;
      }
    }
  }

  const manifestJson = JSON.stringify(manifest);
  fs.writeFileSync(fontManifestPath, manifestJson, "utf8");

  const fmHash = shortHashText(manifestJson);
  hashedFontManifestName = `FontManifest.${fmHash}.json`;
  for (const entry of fs.readdirSync(assetsDir)) {
    if (/^FontManifest\.[a-f0-9]{10}\.json$/.test(entry) && entry !== hashedFontManifestName) {
      fs.rmSync(path.join(assetsDir, entry), { force: true });
    }
  }
  fs.writeFileSync(path.join(assetsDir, hashedFontManifestName), manifestJson, "utf8");

  console.log(
    `Cache-busted ${updatedCount} Flutter font asset(s) via ${hashedFontManifestName}: ${[...hashedFontMap.values()].join(", ")}`,
  );
}

// 3. Inject hashed fontManifest into _flutter.buildConfig and append short
//    content-hash query strings to main.dart.wasm / .mjs / .js and
//    flutter_bootstrap.js so browsers ALWAYS pick up new deployments immediately
const bootstrapPath = path.join(webDir, "flutter_bootstrap.js");
if (fs.existsSync(bootstrapPath)) {
  let boot = fs.readFileSync(bootstrapPath, "utf8");
  for (const name of ["main.dart.wasm", "main.dart.mjs", "main.dart.js"]) {
    const fp = path.join(webDir, name);
    if (!fs.existsSync(fp)) continue;
    const h = shortHash(fp);
    const escaped = name.replaceAll(".", "\\.");
    boot = boot.replace(new RegExp(`"${escaped}(\\?v=[a-f0-9]+)?"`, "g"), `"${name}?v=${h}"`);
  }
  if (hashedFontManifestName) {
    boot = boot.replace(/"fontManifest":"[^"]*",?/g, "");
    boot = boot.replace(
      "_flutter.buildConfig = {",
      `_flutter.buildConfig = {"fontManifest":"${hashedFontManifestName}",`,
    );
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
