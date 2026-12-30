# 简体中文词典资源（上游 javaht/claude-desktop-zh-cn）

本目录是 Claude Desktop 简体中文词典资源的可再分发副本，供 `adapter.ts` 构建中文 `ion-dist.asar` / `app.asar` 时读取。

## 来源与许可

| 项目 | 值 |
|---|---|
| 上游仓库 | https://github.com/javaht/claude-desktop-zh-cn |
| Commit | `b57e76e692bf255ec2356dfd018f521e9a6c1d1e` |
| Release | `1.4.39`（提交日期 2026-12-26） |
| 许可证 | MIT License，`Copyright (c) 2025 javaht` |
| 许可证文件 | `LICENSE`（上游原件逐字节副本） |

本目录中的 JSON / JS 资源均为该 commit `resources/` 下对应文件的逐字节副本，未改写内容；本目录新增的仅是本说明与 `MANIFEST.json`。每个文件的字节数与 SHA-256 见 `MANIFEST.json`。

## 文件、结构与用途

| 文件 | 结构 | 条目数 | 用途 |
|---|---|---:|---|
| `frontend-zh-CN.json` | 对象，`消息 ID → 简体中文` | 74,646 | 主界面 catalog 词库；写入 `ion-dist.asar` 的 `i18n/zh-CN.json`，并作为 frame-shell 合并链的基础词库 |
| `frame-shell-zh-CN.json` | 对象，`消息 ID → 简体中文` | 3,610 | 框架壳层（菜单、窗口控件等）词库；写入 `i18n/frame-shell/zh-CN.json`，并在 frame 合并链中最后覆盖 |
| `dynamic-zh-CN.json` | 对象，`消息 ID → 简体中文` | 55 | 动态文案词库；写入 `i18n/dynamic/zh-CN.json` |
| `desktop-zh-CN.json` | 对象，`消息 ID → 简体中文` | 1,209 | 桌面主进程壳层词库；用于补全 `app.asar` 的 `resources/i18n/zh-CN.json`（以内置 `zh-Hans.json` 为底，仅补缺失 ID），也参与 frame-shell 合并链 |
| `desktop-extra-zh-CN.json` | 对象，`消息 ID → 简体中文` | 6,090 | 桌面/第三方设置页与 `/setup-desktop-3p` 相关补充词库；参与 frame-shell 合并链并补充主 catalog 缺失项 |
| `frontend-js-zh-CN.json` | 对象，`消息 ID → 简体中文` | 1,943 | JS 中 `defaultMessage` 出现的 JS-only 消息 ID 补词；参与主 / frame / dynamic 合并链 |
| `frontend-hardcoded-zh-CN.json` | 数组，`[source, target]` 二元字符串元组 | 5,154 | 硬编码英文字面量 → 中文的替换规则，供结构化字面量替换层使用；**不是按消息 ID 索引的字典，不能并入 catalog 合并** |
| `statsig-zh-CN.json` | 对象，`消息 ID → 简体中文` | 46 | Statsig 功能开关/实验文案词典；dynamic 合并链的兼容性备用资源 |
| `frontend-runtime-zh.json` | 对象，顶层为 `zh-CN` / `zh-TW` / `zh-HK` | 每语种 4 个字段 | 运行时动态补词层数据源：`gateway`、`contextWindow`、`desktopMessages`（1,319 条）、`dynamicMessages`（1 条）；上游据此生成 `dynamic-zh-CN.js` |
| `dynamic-zh-CN.js` | JavaScript IIFE（`__claudeZhDynamicLayer`） | 1 条动态消息 | 运行时动态补词层；`adapter.ts` 将其追加到 `shared-0` chunk 末尾，用于翻译 AI 生成/运行时文案 |

结构与内容校验结论：

- 7 份「对象字典」（`frontend-zh-CN`、`frame-shell-zh-CN`、`dynamic-zh-CN`、`desktop-zh-CN`、`desktop-extra-zh-CN`、`frontend-js-zh-CN`、`statsig-zh-CN`）的值全部为非空字符串，空值数为 0。
- `frontend-hardcoded-zh-CN.json` 的 5,154 项全部是长度为 2 的纯字符串数组，`source` 无重复。
- `frontend-runtime-zh.json` 三个语种的 `desktopMessages` 均为 1,319 条字符串，`dynamicMessages` 均为 1 条字符串。
- `frontend-js-zh-CN.json` 面向扫描全部 6,350 个 JS 文件、11,891 处 `defaultMessage` 得到的 10,496 个唯一 ID 中「不在主 catalog」的 686 个 ID。
- 当前 `adapter.ts` 只消费按消息 ID 索引的字典与 `dynamic-zh-CN.js`；`frontend-hardcoded-zh-CN.json` 留给后续结构化字面量替换层接入，接入前不会影响脚本合并结果。

## 理论覆盖率（目标 Claude Desktop `20.10192.0.0`，未补丁基线）

基线包路径：`C:\Program Files\WindowsApps\Claude_20.10192.0.0_x64__pzs8sxrjxfjjc\app`，未补丁 `ion-dist.asar` / `app.asar` 取自 `C:\ProgramData\ClaudeZhInstaller\backup-20261230-110720\`，字节与 SHA-256 见 `MANIFEST.json`。

目标目录 ID 基数：主 catalog `i18n/ja-JP.json` 44,173；frame-shell `i18n/frame-shell/ja-JP.json` 3,223；dynamic `i18n/dynamic/ja-JP.json` 42；`app.asar` 的 `resources/i18n/en-US.json` 2,601、`zh-Hans.json` 2,582；五类 ID 并集 46,654。包内没有 `i18n/statsig` 目录。

| 资源 | 目标基准 | 命中 / 总计 | 覆盖率 |
|---|---|---:|---:|
| `frontend-zh-CN.json` | 主 catalog | 43,513 / 44,173 | 98.51% |
| `frame-shell-zh-CN.json` | frame-shell catalog | 3,174 / 3,223 | 98.48% |
| `dynamic-zh-CN.json` | dynamic catalog | 42 / 42 | 100% |
| `desktop-extra-zh-CN.json` | `/setup-desktop-3p` 静态 import 闭包（129 个 JS 文件，2,732 个唯一 ID） | 2,224 / 2,732 | 81.41% |
| `frontend-js-zh-CN.json` | JS 中不在主 catalog 的 686 个 JS-only ID | 661 / 686 | 96.36% |
| `frontend-hardcoded-zh-CN.json` | 未补丁 JS 中的精确字面量匹配（规则级） | 2,174 / 5,154 | 42.18% |
| `statsig-zh-CN.json` | 包内无 statsig catalog | 不适用 | 当前目标不可激活 |

补充重叠数据：

- 现有本地词库 `dict/frontend-zh-CN.json` + `dict/frontend-extra-zh-CN.json` 合并后 59,023 条，覆盖主 catalog 31,226 / 44,173 = 70.69%；叠加本目录 `frontend-zh-CN.json` 后为 43,514 / 44,173 = 98.51%（比上游单文件多 1 条人工补充命中）。
- `desktop-zh-CN.json` 与 `app.asar` 内置词库按 ID 交集统计：`en-US` 801 / 2,601 = 30.80%，`zh-Hans` 788 / 2,582 = 30.52%；该文件是壳层补充层，不覆盖主界面 catalog。
- `desktop-extra-zh-CN.json` 与其他目标族重叠：主 catalog 5,300 条、frame-shell 211 条、dynamic 38 条、`app.asar` `en-US` / `zh-Hans` 各 82 条。
- `frontend-runtime-zh.json` 与 `dynamic-zh-CN.js` 属于运行时补词层，按动态文案机制生效，不计入 catalog ID 覆盖率。

## 合并优先级（`adapter.ts`）

- 主 catalog：本地 `frontend-zh-CN.json` → 本地 `frontend-extra-zh-CN.json` → `upstream/frontend-zh-CN.json` → `upstream/frontend-js-zh-CN.json` →（可选）`upstream/frontend-extra-zh-CN.json`。
- frame-shell：本地两份 → `upstream/frontend-zh-CN.json` → `upstream/desktop-zh-CN.json` → `upstream/desktop-extra-zh-CN.json` → `upstream/frame-shell-zh-CN.json` →（可选）`upstream/frontend-extra-zh-CN.json`。
- dynamic：本地两份 → `upstream/frontend-zh-CN.json` → `upstream/statsig-zh-CN.json` → `upstream/frontend-js-zh-CN.json` → `upstream/dynamic-zh-CN.json`。
- `app.asar` 的 `resources/i18n/zh-CN.json`：以上游/本地词库为底，`desktop-zh-CN.json` 只补 `zh-Hans` 缺失的 ID。

## 更新与校验

刷新来源时固定到 `b57e76e692bf255ec2356dfd018f521e9a6c1d1e`（或明确升级到新 release 并同步更新 `MANIFEST.json` 与覆盖率）：

```powershell
$upstream = "C:\Users\Administrator\AppData\Local\Temp\claude-desktop-zh-cn-upstream"
git -C $upstream fetch origin
git -C $upstream checkout --detach b57e76e692bf255ec2356dfd018f521e9a6c1d1e
```

逐文件校验字节数与 SHA-256：

```powershell
$m = Get-Content .\dict\upstream\MANIFEST.json -Raw | ConvertFrom-Json
foreach ($f in $m.files) {
  $p = Join-Path .\dict\upstream $f.name
  $len = (Get-Item $p).Length
  $sha = (Get-FileHash $p -Algorithm SHA256).Hash.ToLower()
  "{0,-34} {1,8} bytes  {2} {3}" -f $f.name, $len, $sha, (($len -eq $f.bytes) -and ($sha -eq $f.sha256))
}
```

覆盖率需在未补丁的目标 `ion-dist.asar` / `app.asar` 上按消息 ID 重新统计；Claude Desktop 自动更新会替换包内资源并可能改变 ID 集合，升级后应重新测量。

## 许可与致谢

- MIT License，`Copyright (c) 2025 javaht`；完整许可见同目录 `LICENSE`。
- 原项目：https://github.com/javaht/claude-desktop-zh-cn （Release 1.4.39）。

