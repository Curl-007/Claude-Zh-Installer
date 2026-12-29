// 更新目标机 claude.exe 内嵌的 asar 头部哈希（v20：双条目 ion-dist.asar + app.asar）
// 用法: node update-exe-hash.ts --exe <claude.exe> --asar <已写入的 ion-dist.asar> [--app-asar <已写入的 app.asar>]
// 成功时输出 "VERIFY OK"，失败退出码非 0。

import { readEmbeddedHeaderHash } from "./lib/asar.ts";
import { findExeMarkers, writeExeMarkerHash } from "./lib/exeinteg.ts";

function arg(name: string): string | undefined {
  const i = process.argv.indexOf(`--${name}`);
  return i >= 0 ? process.argv[i + 1] : undefined;
}

const EXE = arg("exe");
const ASAR = arg("asar");
const APP_ASAR = arg("app-asar");
if (!EXE || !ASAR) {
  console.error("用法: node update-exe-hash.ts --exe <claude.exe> --asar <ion-dist.asar> [--app-asar <app.asar>]");
  process.exit(1);
}

// marker 名是包内的目标文件名（resources\\ion-dist.asar / resources\\app.asar），
// 与磁盘上待写入的 asar 文件名无关（产物可能叫 ion-dist-zh-CN.asar）。
const targets: Array<{ file: string; marker: string }> = [
  { file: ASAR, marker: "ion-dist.asar" },
];
if (APP_ASAR) targets.push({ file: APP_ASAR, marker: "app.asar" });

for (const t of targets) {
  const newHash = readEmbeddedHeaderHash(t.file);
  const before = findExeMarkers(EXE).find((m) => m.asar === t.marker);
  if (!before) {
    console.error(`✗ 目标 exe 中未找到 ${t.marker} 的完整性条目（版本结构不符），已中止。`);
    process.exit(2);
  }
  console.log(`${t.marker}: asar 头部哈希 ${newHash}`);
  console.log(`  exe 当前哈希     ${before.hash} (offset ${before.hashOffset})`);
  if (before.hash !== newHash) {
    console.log("  更新中...");
    writeExeMarkerHash(EXE, t.marker, newHash);
  }
  const after = findExeMarkers(EXE).find((m) => m.asar === t.marker);
  if (after?.hash !== newHash) {
    console.error(`✗ VERIFY FAILED: ${t.marker} 在 exe 内的哈希与 asar 头部哈希不一致`);
    process.exit(3);
  }
}
console.log("VERIFY OK: exe 内嵌哈希与 asar 头部哈希一致");
