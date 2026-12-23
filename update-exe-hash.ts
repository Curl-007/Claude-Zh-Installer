// 更新目标机 claude.exe 内嵌的 asar 头部哈希（参数化）
// 用法: node update-exe-hash.ts --pkg <安装目录>                     # 更新全部 asar（app.asar + ion-dist.asar）
//       node update-exe-hash.ts --exe <claude.exe> --asar <单个asar>  # 只更新指定一个（兼容旧用法）
// 成功时输出 "VERIFY OK"，失败退出码非 0。
import fs from "node:fs";
import path from "node:path";
import { readEmbeddedHeaderHash } from "./lib/asar.ts";
import { findExeMarkers, writeExeMarkerHash } from "./lib/exeinteg.ts";

function arg(name: string): string | undefined {
  const i = process.argv.indexOf(`--${name}`);
  return i >= 0 ? process.argv[i + 1] : undefined;
}

const EXE = arg("exe");
const ASAR = arg("asar");
const PKG = arg("pkg");

if (PKG) {
  const exe = path.join(PKG, "app", "claude.exe");
  const resDir = path.join(PKG, "app", "resources");
  const markers = findExeMarkers(exe);
  if (markers.length === 0) {
    console.error("✗ 目标 exe 中未找到任何 asar 完整性条目（版本结构不符），已中止。");
    process.exit(2);
  }
  for (const m of markers) {
    const asarPath = path.join(resDir, m.asar);
    if (!fs.existsSync(asarPath)) {
      console.error(`✗ 找不到 ${asarPath}，无法更新 ${m.asar} 的哈希`);
      process.exit(2);
    }
    const newHash = readEmbeddedHeaderHash(asarPath);
    console.log(`${m.asar}: exe=${m.hash} asar=${newHash}`);
    if (m.hash !== newHash) {
      console.log(`${m.asar}: 更新中...`);
      writeExeMarkerHash(exe, m.asar, newHash);
    }
  }
  for (const m of findExeMarkers(exe)) {
    const newHash = readEmbeddedHeaderHash(path.join(resDir, m.asar));
    if (m.hash !== newHash) {
      console.error(`✗ VERIFY FAILED: ${m.asar} 的 exe 哈希与 asar 头部哈希不一致`);
      process.exit(3);
    }
  }
  console.log("VERIFY OK: exe 内嵌哈希与全部 asar 头部哈希一致");
  process.exit(0);
}

if (!EXE || !ASAR) {
  console.error("用法: node update-exe-hash.ts --pkg <安装目录>");
  console.error("      node update-exe-hash.ts --exe <claude.exe> --asar <ion-dist.asar>");
  process.exit(1);
}

const newHash = readEmbeddedHeaderHash(ASAR);
const before = findExeMarkers(EXE).find((m) => m.asar === path.basename(ASAR));
if (!before) {
  console.error("✗ 目标 exe 中未找到对应 asar 的完整性条目（版本结构不符），已中止。");
  process.exit(2);
}
console.log(`asar 头部哈希: ${newHash}`);
console.log(`exe 当前哈希: ${before.hash} (offset ${before.hashOffset})`);
if (before.hash !== newHash) {
  console.log("更新中...");
  writeExeMarkerHash(EXE, before.asar, newHash);
}
const after = findExeMarkers(EXE).find((m) => m.asar === before.asar);
if (after?.hash !== newHash) {
  console.error("✗ VERIFY FAILED: exe 哈希与 asar 头部哈希不一致");
  process.exit(3);
}
console.log("VERIFY OK: exe 内嵌哈希与 asar 头部哈希一致");