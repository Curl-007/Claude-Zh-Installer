// v19 现场适配器：为任意一台装有 MSIX 版 Claude (ion-dist.asar, FormatJS 哈希 ID 体系) 的电脑生成中文 asar
// 用法: node adapter.ts --asar <源asar> --out <输出asar> --dict <词典目录>
// 结构不符（旧版 en-US.json 体系 / 非 Claude asar）时安全退出，退出码 2。
import fs from "node:fs";
import path from "node:path";
import { parseAsar, getFileNode, readFileNode, surgicalRebuild, listFiles, type Upsert } from "./lib/asar.ts";

function arg(name: string): string | undefined {
  const i = process.argv.indexOf(`--${name}`);
  return i >= 0 ? process.argv[i + 1] : undefined;
}

const SRC = arg("asar");
const OUT = arg("out");
const APP_SRC = arg("app-asar");
const APP_OUT = arg("app-out");
const DICT_DIR = arg("dict");
if (!DICT_DIR || (!(SRC && OUT) && !(APP_SRC && APP_OUT))) {
  console.error("用法: node adapter.ts --asar <源asar> --out <输出asar> --dict <词典目录>");
  console.error("      node adapter.ts --app-asar <源app.asar> --app-out <输出app.asar> --dict <词典目录>");
  process.exit(1);
}

const LANG = "zh-CN";
const WHITELIST_RE = /\["en-US","de-DE","fr-FR","ko-KR","ja-JP"(?:,"[\w-]+")*\]/g;

function loadDict(): Record<string, string> {
  const main = JSON.parse(fs.readFileSync(path.join(DICT_DIR, "frontend-zh-CN.json"), "utf8")) as Record<string, string>;
  const extraPath = path.join(DICT_DIR, "frontend-extra-zh-CN.json");
  if (fs.existsSync(extraPath)) Object.assign(main, JSON.parse(fs.readFileSync(extraPath, "utf8")));
  return main;
}

function injectWhitelist(buf: Buffer): { out: Buffer; hits: number } {
  const text = buf.toString("utf8");
  let hits = 0;
  const out = text.replace(WHITELIST_RE, (m) => {
    if (m.includes(`"${LANG}"`)) return m;
    hits++;
    return `${m.slice(0, -1)},"${LANG}"]`;
  });
  return { out: hits ? Buffer.from(out, "utf8") : buf, hits };
}

function main() {
  const src = parseAsar(SRC);
  const allFiles = listFiles(src.tree);

  // ---- 结构检测：只接受 v19 体系（有 i18n/、无 en-US.json、有 ja-JP.json）----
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

  // ---- 用目标机自身的 id 全集 ∩ 词典，生成中文文件 ----
  const zh = loadDict();
  const idSet = (buf: Buffer) => new Set(Object.keys(JSON.parse(buf.toString("utf8")) as Record<string, unknown>));
  const targets: Array<{ vpath: string; ids: Set<string> }> = [
    { vpath: `i18n/${LANG}.json`, ids: idSet(readFileNode(src, i18nNode)) },
  ];
  if (fsNode) targets.push({ vpath: `i18n/frame-shell/${LANG}.json`, ids: idSet(readFileNode(src, fsNode)) });
  if (dynNode) targets.push({ vpath: `i18n/dynamic/${LANG}.json`, ids: idSet(readFileNode(src, dynNode)) });

  const upserts: Upsert[] = [];
  const dictReport: Record<string, string> = {};
  for (const t of targets) {
    const out: Record<string, string> = {};
    for (const id of t.ids) if (zh[id]) out[id] = zh[id];
    upserts.push({ vpath: t.vpath, data: Buffer.from(JSON.stringify(out), "utf8") });
    dictReport[t.vpath] = `${Object.keys(out).length}/${t.ids.size}`;
  }

  // ---- 白名单注入（扫描包内全部文本文件）----
  const whitelist: Array<{ file: string; hits: number }> = [];
  for (const f of allFiles) {
    const node = getFileNode(src, f);
    if (!node || node.unpacked || node.offset === undefined || node.size > 30 * 1024 * 1024) continue;
    const buf = readFileNode(src, node);
    if (!buf.includes('"en-US","de-DE","fr-FR","ko-KR","ja-JP"')) continue;
    const { out, hits } = injectWhitelist(buf);
    if (hits > 0) {
      upserts.push({ vpath: f, data: out });
      whitelist.push({ file: f, hits });
    }
  }

  // ---- 流式重建（integrity 重算 + 自校验 + 原子落盘）----
  const result = surgicalRebuild(SRC, OUT, upserts);
  const verify = parseAsar(OUT);
  const report = {
    sourceFiles: allFiles.length,
    newFileCount: listFiles(verify.tree).length,
    dict: dictReport,
    whitelist,
    newHeaderHash: result.headerHash,
    newFileSize: result.fileSize,
  };
  fs.writeFileSync(`${OUT}.report.json`, JSON.stringify(report, null, 2));
  console.log(JSON.stringify(report, null, 2));
}

// ---- 主进程 app.asar：桌面外壳语言目录（菜单/托盘/对话框）----
// 渲染进程通过 IPC 请求切语言，主进程只有在 resources/i18n 里找到对应 catalog 才接受，
// 因此必须在 app.asar 里补 zh-CN.json，并把 zh-CN 注册进支持语言映射。
function mainApp() {
  const src = parseAsar(APP_SRC!);
  const enNode = getFileNode(src, "resources/i18n/en-US.json");
  if (!enNode) {
    console.error("✗ app.asar 内没有 resources/i18n/en-US.json，不是已知的 Claude 主进程结构，已中止（未做任何修改）。");
    process.exit(2);
  }
  const en = JSON.parse(readFileNode(src, enNode).toString("utf8")) as Record<string, string>;
  const zh = loadDict();
  const out: Record<string, string> = {};
  for (const id of Object.keys(en)) if (zh[id]) out[id] = zh[id];

  const upserts: Upsert[] = [
    { vpath: `resources/i18n/${LANG}.json`, data: Buffer.from(JSON.stringify(out), "utf8") },
  ];

  const NEEDLE = 'en:"en-US",de:"de-DE",fr:"fr-FR",ko:"ko-KR",ja:"ja-JP"';
  const mapFiles: string[] = [];
  for (const f of listFiles(src.tree)) {
    const node = getFileNode(src, f);
    if (!node || node.unpacked || node.size > 40 * 1024 * 1024) continue;
    if (!/\.(js|html)$/.test(f)) continue;
    const t = readFileNode(src, node).toString("utf8");
    if (!t.includes(NEEDLE)) continue;
    mapFiles.push(f);
    if (!t.includes(`zh:"${LANG}"`)) {
      upserts.push({ vpath: f, data: Buffer.from(t.replace(NEEDLE, `zh:"${LANG}",${NEEDLE}`), "utf8") });
    }
  }
  if (mapFiles.length === 0) {
    console.error("✗ app.asar 中未找到主进程支持语言映射（版本结构不符），已中止（未做任何修改）。");
    process.exit(2);
  }

  const result = surgicalRebuild(APP_SRC!, APP_OUT!, upserts);
  const verify = parseAsar(APP_OUT!);
  const report = {
    sourceFiles: listFiles(src.tree).length,
    newFileCount: listFiles(verify.tree).length,
    dict: { [`resources/i18n/${LANG}.json`]: `${Object.keys(out).length}/${Object.keys(en).length}` },
    supportedMap: mapFiles,
    newHeaderHash: result.headerHash,
    newFileSize: result.fileSize,
  };
  fs.writeFileSync(`${APP_OUT}.report.json`, JSON.stringify(report, null, 2));
  console.log(JSON.stringify(report, null, 2));
}

if (APP_SRC && APP_OUT) mainApp();
else main();