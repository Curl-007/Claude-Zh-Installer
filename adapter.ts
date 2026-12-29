// v20 现场适配器：为任意一台装有 MSIX 版 Claude 的电脑生成中文 asar
// 用法: node adapter.ts --asar <源 ion-dist.asar> --out <输出> --dict <词典目录>
//        [--app <源 app.asar> --out-app <输出 app.asar>]
// 结构不符（旧版 en-US.json 体系 / 非 Claude asar）时安全退出，退出码 2。
//
// v20 相对 v19 的三处变化（均由对本机 20.3155.2 实测得出）：
//   1. 首屏 locale 由 index.html 的 <meta name="i18n-catalogs"> 白名单门控：
//      形如 `de-DE:<sha256(i18n/de-DE.json)[0:12]>.<sha256(i18n/dynamic/de-DE.json)[0:12]>`。
//      不在 meta 里的 locale 会被归一化成 en-US —— 所以必须追加 zh-CN 条目。
//   2. frame-shell.html 由 <meta name="frame-shell-i18n" data-shipped / data-catalogs>
//      双重门控：data-shipped 是 locale 名单，data-catalogs 是 `<sha256(...)[0:8]>`。
//   3. 主进程（app.asar）自带 resources/i18n/ 目录，若要主进程 UI（加载错误页、
//      原生菜单）也用中文，需在 app.asar 内新增 resources/i18n/zh-CN.json。
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { parseAsar, getFileNode, readFileNode, surgicalRebuild, listFiles, type Upsert } from "./lib/asar.ts";

function arg(name: string): string | undefined {
  const i = process.argv.indexOf(`--${name}`);
  return i >= 0 ? process.argv[i + 1] : undefined;
}

const SRC = arg("asar");
const OUT = arg("out");
const DICT_DIR = arg("dict");
const APP_SRC = arg("app");
const APP_OUT = arg("out-app");
if (!SRC || !OUT || !DICT_DIR) {
  console.error("用法: node adapter.ts --asar <源 ion-dist.asar> --out <输出> --dict <词典目录> [--app <源 app.asar> --out-app <输出>]");
  process.exit(1);
}
if (!!APP_SRC !== !!APP_OUT) {
  console.error("✗ --app 与 --out-app 必须同时提供。");
  process.exit(1);
}

const LANG = "zh-CN";
// 匹配 ["en-US","de-DE","fr-FR","ko-KR","ja-JP",...] 形式的 locale 白名单（本机共 6 处：
// index.html 首屏内联脚本 ×2、shared-160 的 eP、c6e269b25 的 JB、c6fce776d 的 Ww）。
const WHITELIST_RE = /\["en-US","de-DE","fr-FR","ko-KR","ja-JP"(?:,"[\w-]+")*\]/g;

// index.html：<meta name="i18n-catalogs" data-i18n-catalogs="de-DE:xxxx.yyyy,...">
const INDEX_CAT_RE = /(<meta name="i18n-catalogs"[^>]*data-i18n-catalogs=")([^"]*)(")/;
// index.html 首屏语言脚本的锚点（唯一，位于首个读 localStorage 的 <script> 之前）
const BOOT_ANCHOR = '<script>window.claudeAppBindings||(()=>{"use strict";!function(){var t="en-US"';

// 首屏语言引导：v20 的 SPA 用 `spa:locale` 短路 —— 只要它等于 en-US，
// 包内白名单里加多少 zh-CN 都不会生效（实测本机 leveldb 里正是 en-US）。
// 这段内联脚本在所有 i18n 逻辑之前运行：仅当 catalogs 含 zh-CN: 条目时才把
// `spa:locale` 从 缺省/en-US 改成 zh-CN；未打补丁的版本里它是惰性的。
const BOOTSTRAP_SCRIPT =
  '<script data-claude-zh-bootstrap>(()=>{try{var m=document.querySelector(\'meta[name="i18n-catalogs"]\');' +
  'if(!m)return;var l=(m.getAttribute("data-i18n-catalogs")||"").split(","),ok=false;' +
  'for(var i=0;i<l.length;i++)if(l[i].indexOf("zh-CN:")===0){ok=true;break}if(!ok)return;' +
  'var v=localStorage.getItem("spa:locale");' +
  'if(!v||v.toLowerCase()==="en-US")localStorage.setItem("spa:locale","zh-CN")}catch(e){}})();</script>';

function injectLocaleBootstrap(text: string): { text: string; applied: boolean } {
  if (text.includes('data-claude-zh-bootstrap')) return { text, applied: true };
  const i = text.indexOf(BOOT_ANCHOR);
  if (i < 0) return { text, applied: false };
  return { text: text.slice(0, i) + BOOTSTRAP_SCRIPT + text.slice(i), applied: true };
}
// frame-shell.html：<meta name="frame-shell-i18n" data-shipped="..." data-catalogs="...">
const FS_SHIPPED_RE = /(<meta name="frame-shell-i18n"[^>]*data-shipped=")([^"]*)(")/;
const FS_CAT_RE = /(<meta name="frame-shell-i18n"[^>]*data-catalogs=")([^"]*)(")/;

function sha256prefix(buf: Buffer, n: number): string {
  return crypto.createHash("sha256").update(buf).digest("hex").slice(0, n);
}

function loadDict(): Record<string, string> {
  const main = JSON.parse(fs.readFileSync(path.join(DICT_DIR, "frontend-zh-CN.json"), "utf8")) as Record<string, string>;
  const extraPath = path.join(DICT_DIR, "frontend-extra-zh-CN.json");
  if (fs.existsSync(extraPath)) Object.assign(main, JSON.parse(fs.readFileSync(extraPath, "utf8")));
  return main;
}

function injectWhitelist(text: string): { text: string; hits: number } {
  let hits = 0;
  const out = text.replace(WHITELIST_RE, (m) => {
    if (m.includes(`"${LANG}"`)) return m;
    hits++;
    return `${m.slice(0, -1)},"${LANG}"]`;
  });
  return { text: hits ? out : text, hits };
}

/** 在 index.html 的 i18n-catalogs 里追加 zh-CN:<base12>.<dynamic12>。 */
function injectIndexMeta(text: string, baseBuf: Buffer, dynBuf: Buffer): { text: string; applied: boolean; value?: string } {
  const m = INDEX_CAT_RE.exec(text);
  if (!m) return { text, applied: false };
  const entry = `${LANG}:${sha256prefix(baseBuf, 12)}.${sha256prefix(dynBuf, 12)}`;
  if (m[2]!.split(",").some((x) => x.startsWith(`${LANG}:`))) return { text, applied: true, value: m[2]! };
  const value = m[2]!.length ? `${m[2]!},${entry}` : entry;
  return { text: text.slice(0, m.index) + m[1] + value + m[3] + text.slice(m.index + m[0].length), applied: true, value };
}

/** 在 frame-shell.html 的 data-shipped / data-catalogs 里追加 zh-CN。 */
function injectFrameShellMeta(text: string, fshBuf: Buffer): { text: string; applied: boolean; shipped?: string; catalogs?: string } {
  const sm = FS_SHIPPED_RE.exec(text);
  const cm = FS_CAT_RE.exec(text);
  if (!sm && !cm) return { text, applied: false };
  let out = text;
  let shipped = sm?.[2];
  let catalogs = cm?.[2];
  if (sm && !sm[2]!.split(",").includes(LANG)) {
    shipped = sm[2]!.length ? `${sm[2]!},${LANG}` : LANG;
    out = out.slice(0, sm.index) + sm[1] + shipped + sm[3] + out.slice(sm.index + sm[0].length);
  }
  if (cm && !cm[2]!.split(",").some((x) => x.startsWith(`${LANG}:`))) {
    const entry = `${LANG}:${sha256prefix(fshBuf, 8)}`;
    catalogs = cm[2]!.length ? `${cm[2]!},${entry}` : entry;
    out = out.slice(0, cm.index) + cm[1] + catalogs + cm[3] + out.slice(cm.index + cm[0].length);
  }
  return { text: out, applied: true, shipped, catalogs };
}

function main() {
  const src = parseAsar(SRC);
  const allFiles = listFiles(src.tree);

  // ---- 结构检测：只接受有 i18n/、无 en-US.json、有 ja-JP.json 的版本 ----
  const i18nNode = getFileNode(src, "i18n/ja-JP.json");
  const hasEnUs = !!getFileNode(src, "i18n/en-US.json");
  if (!i18nNode) {
    console.error("✗ 该 asar 内没有 i18n/ja-JP.json，不是已知的 Claude Desktop 前端结构，已中止（未做任何修改）。");
    process.exit(2);
  }
  if (hasEnUs) {
    console.error("✗ 该版本属于旧版 i18n 结构（含 en-US.json），请改用 claude-zh-guard 原版安装器，已中止。");
    process.exit(2);
  }
  const fsNode = getFileNode(src, "i18n/frame-shell/ja-JP.json");
  const dynNode = getFileNode(src, "i18n/dynamic/ja-JP.json");

  // ---- 1) 先用目标机 id 全集 ∩ 词典生成三份 JSON，字节定稿后再算哈希 ----
  const zh = loadDict();
  const idSet = (buf: Buffer) => new Set(Object.keys(JSON.parse(buf.toString("utf8")) as Record<string, unknown>));
  const targets: Array<{ vpath: string; ids: Set<string> }> = [
    { vpath: `i18n/${LANG}.json`, ids: idSet(readFileNode(src, i18nNode)) },
  ];
  if (fsNode) targets.push({ vpath: `i18n/frame-shell/${LANG}.json`, ids: idSet(readFileNode(src, fsNode)) });
  if (dynNode) targets.push({ vpath: `i18n/dynamic/${LANG}.json`, ids: idSet(readFileNode(src, dynNode)) });

  const bufs = new Map<string, Buffer>();
  const dictReport: Record<string, string> = {};
  for (const t of targets) {
    const out: Record<string, string> = {};
    for (const id of t.ids) if (zh[id]) out[id] = zh[id];
    const b = Buffer.from(JSON.stringify(out), "utf8");
    bufs.set(t.vpath, b);
    dictReport[t.vpath] = `${Object.keys(out).length}/${t.ids.size}`;
  }

  // ---- 2) meta 注入：首屏 / frame-shell 的 locale 门控（版本门控，缺失则跳过）----
  const meta: Record<string, unknown> = {};
  for (const vp of ["index.html", "frame-shell.html"]) {
    if (!bufs.has(vp)) {
      const node = getFileNode(src, vp);
      if (!node || node.unpacked) {
        if (vp === "index.html") {
          console.error(`✗ index.html ${node ? "为 unpacked 条目" : "在 asar 内不存在"}，无法注入首屏语言门控，已中止。`);
          process.exit(3);
        }
        continue;
      }
      bufs.set(vp, readFileNode(src, node));
    }
  }

  const indexBuf = bufs.get("index.html")!;
  const idx = injectIndexMeta(indexBuf.toString("utf8"), bufs.get(`i18n/${LANG}.json`)!, bufs.get(`i18n/dynamic/${LANG}.json`) ?? Buffer.from("{}"));
  let indexText = idx.text;
  if (idx.applied) {
    // 首屏 locale 引导必须跟在 meta 注入之后、且脚本内 zh-CN 门控依赖上面写进 meta 的条目
    const boot = injectLocaleBootstrap(indexText);
    if (!boot.applied) {
      console.error("✗ index.html 未找到首屏语言脚手架锚点，无法注入 spa:locale 引导，已中止。");
      process.exit(3);
    }
    indexText = boot.text;
  }
  const indexHits = injectWhitelist(indexText);
  indexText = indexHits.text;
  const bootCount = (indexText.match(/data-claude-zh-bootstrap/g) ?? []).length;
  if (idx.applied && bootCount !== 1) {
    console.error(`✗ index.html 中 locale 引导脚本数量异常（${bootCount}），已中止。`);
    process.exit(4);
  }
  bufs.set("index.html", Buffer.from(indexText, "utf8"));
  meta.index = { applied: idx.applied, catalogs: idx.value, whitelistHits: indexHits.hits, bootstrap: bootCount === 1 };

  let fsText: string | undefined;
  const fshBuf = bufs.get(`i18n/frame-shell/${LANG}.json`);
  if (fshBuf) {
    const before = bufs.get("frame-shell.html")!;
    const r = injectFrameShellMeta(before.toString("utf8"), fshBuf);
    const wl = injectWhitelist(r.text);
    bufs.set("frame-shell.html", Buffer.from(wl.text, "utf8"));
    fsText = wl.text;
    meta.frameShell = { applied: r.applied, shipped: r.shipped, catalogs: r.catalogs, whitelistHits: wl.hits };
  }

  // ---- 3) 白名单注入：扫描包内其余文本文件 ----
  const whitelist: Array<{ file: string; hits: number }> = [];
  for (const f of allFiles) {
    if (bufs.has(f)) continue; // 上面已处理
    const node = getFileNode(src, f);
    if (!node || node.unpacked || node.offset === undefined || node.size > 30 * 1024 * 1024) continue;
    const buf = readFileNode(src, node);
    if (!buf.includes('"en-US","de-DE","fr-FR","ko-KR","ja-JP"')) continue;
    const { text, hits } = injectWhitelist(buf.toString("utf8"));
    if (hits > 0) {
      bufs.set(f, Buffer.from(text, "utf8"));
      whitelist.push({ file: f, hits });
    }
  }

  // ---- 4) 断言：meta 中 zh-CN 恰出现一次，且哈希前缀与实际字节一致 ----
  if (idx.applied) {
    const check = INDEX_CAT_RE.exec(bufs.get("index.html")!.toString("utf8"));
    const parts = (check?.[2] ?? "").split(",").filter((x) => x.startsWith(`${LANG}:`));
    if (parts.length !== 1) {
      console.error(`✗ 首屏 meta 中 zh-CN 条目数量异常（${parts.length}），已中止。`);
      process.exit(4);
    }
    const want = `${sha256prefix(bufs.get(`i18n/${LANG}.json`)!, 12)}.${sha256prefix(bufs.get(`i18n/dynamic/${LANG}.json`)!, 12)}`;
    if (parts[0] !== `${LANG}:${want}`) {
      console.error(`✗ 首屏 meta 哈希与产物不一致：期望 ${want}，实际 ${parts[0]}`);
      process.exit(4);
    }
  }

  // ---- 5) 流式重建（integrity 重算 + 自校验 + 原子落盘）----
  const upserts: Upsert[] = [...bufs.entries()].map(([vpath, data]) => ({ vpath, data }));
  const result = surgicalRebuild(SRC, OUT, upserts);
  const verify = parseAsar(OUT);
  const report: Record<string, unknown> = {
    sourceFiles: allFiles.length,
    newFileCount: listFiles(verify.tree).length,
    dict: dictReport,
    meta,
    whitelist,
    newHeaderHash: result.headerHash,
    newFileSize: result.fileSize,
  };

  // ---- 6) app.asar（主进程 i18n）：直接复制官方 zh-Hans.json 字节为目标 zh-CN.json ----
  if (APP_SRC && APP_OUT) {
    const appSrc = parseAsar(APP_SRC);
    const hans = getFileNode(appSrc, "resources/i18n/zh-Hans.json");
    const enUs = getFileNode(appSrc, "resources/i18n/en-US.json");
    if (!hans) {
      console.error("✗ app.asar 内没有 resources/i18n/zh-Hans.json，无法生成主进程中文 catalog，已中止（ion-dist 未写入）。");
      process.exit(5);
    }
    const hansBuf = readFileNode(appSrc, hans);
    const hansKeys = new Set(Object.keys(JSON.parse(hansBuf.toString("utf8")) as Record<string, unknown>));
    let missing = 0;
    if (enUs) {
      for (const k of Object.keys(JSON.parse(readFileNode(appSrc, enUs).toString("utf8")) as Record<string, unknown>)) {
        if (!hansKeys.has(k)) missing++;
      }
    }
    const appResult = surgicalRebuild(APP_SRC, APP_OUT, [
      { vpath: `resources/i18n/${LANG}.json`, data: hansBuf },
    ]);
    const appVerify = parseAsar(APP_OUT);
    const written = getFileNode(appVerify, `resources/i18n/${LANG}.json`);
    if (!written) {
      console.error("✗ app.asar 重建后缺少 resources/i18n/zh-CN.json，已中止。");
      process.exit(6);
    }
    report.app = {
      vpath: `resources/i18n/${LANG}.json`,
      bytes: written.size,
      keys: hansKeys.size,
      missingVsEnUS: missing,
      newHeaderHash: appResult.headerHash,
      newFileSize: appResult.fileSize,
    };
  }

  fs.writeFileSync(`${OUT}.report.json`, JSON.stringify(report, null, 2));
  console.log(JSON.stringify(report, null, 2));
}

main();