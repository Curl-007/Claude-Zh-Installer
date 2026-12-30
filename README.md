# Claude Desktop 中文界面安装器（MSIX v20 体系 · 现场适配）

为 **Microsoft Store / 侧载的 MSIX 版 Claude Desktop** 添加简体中文界面。
不使用预打包的 asar：每台电脑运行时**现场检测版本结构**，用本机 asar 的词条 ID 生成匹配的中文词典，因此不会因版本差异把应用改坏。

## 适用条件

| 条件 | 要求 |
|---|---|
| Claude 安装形态 | MSIX 版（安装在 `C:\Program Files\WindowsApps\Claude_*`） |
| Claude 版本体系 | v20 系列（前端 i18n 为 FormatJS 哈希 ID 体系，`i18n/` 内**没有** `en-US.json`；有 `index.html` + `frame-shell.html` 两份 catalog 门控） |
| Node.js | **>= 22.7**（22.7–23.5 自动加 `--experimental-strip-types`，23.6+ 直接运行） |

**Claude Desktop 版本记录**（本安装器已实测通过的包版本；新版本升级后结构可能变化，需重新验证）：

| Claude Desktop 版本 | Electron | 适配状态 |
|---|---|---|
| `20.3155.2.0`（MSIX） | 45.8.2 | ✅ 已验证：安装 → 中文界面 → 回滚 → 重装 全流程通过（2026-12-29） |
| `20.10192.0.0`（MSIX，PackageFullName `Claude_20.10192.0.0_x64__pzs8sxrjxfjjc`） | 45.8.2 | ✅ 已验证：自动升级覆盖后重装、重复构建幂等、词典命中、自动更新禁用与登录守卫（2026-12-30） |

不适用的情形：
- 旧版结构（`i18n/en-US.json` 存在）→ 用 [claude-zh-guard](https://github.com/kael-odin/claude-zh-guard) 原版
- 传统安装版（`%LOCALAPPDATA%\Programs\Claude`）→ 用 [claude-cowork-cn](https://github.com/sheldum03/claude-cowork-cn) 的 `install.py`

## 使用方法

1. 把整个文件夹拷贝到目标电脑（任意位置，路径不要含特殊字符）。
2. **双击 `install.ps1`**（或右键 → 以管理员身份运行；脚本也会自动请求 UAC）。
3. 首次会自动下载/无需联网；约 2–4 分钟（含约 590 MB 备份）。
4. 完成后 Claude 自动启动。首次启动需要先完成一次 locale 初始化，安装器会在约 12 秒后**自动重启一次**，届时界面为中文。
   - 若任何时候又看到英文：关掉 Claude 再打开一次即可（`spa:locale` 已在首次启动时写为 `zh-CN`，重启后生效）；也可以打开 **设置 → 语言** 选一次「中文」。

只预览不修改：

```powershell
powershell -ExecutionPolicy Bypass -File install.ps1 -DryRun
```

安装后不自动启动：加 `-NoLaunch`。

安装器默认写入 `disableAutoUpdates=true`，避免 Claude 的 MSIX 自动升级再次覆盖中文
`asar`。需要保留自动更新时显式传入 `-EnableAutoUpdates`；升级后重新运行
`install.ps1` 即可。

### 登录自动修复守卫

可选注册一个登录触发的 SYSTEM 计划任务。它检查当前 Claude MSIX 版本和中文资源标记：
版本变化或 `asar` 被官方包覆盖时，自动调用受保护的安装器副本重新汉化。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File install-guard.ps1 `
  -TaskName "ClaudeZhInstallerGuard"
```

立即试跑并检查最近结果：

```powershell
Start-ScheduledTask -TaskName "ClaudeZhInstallerGuard"
Get-ScheduledTaskInfo -TaskName "ClaudeZhInstallerGuard"
Get-Content C:\ProgramData\ClaudeZhInstaller\logs\guard-*.log -Tail 20
```

卸载计划任务（保留 ProgramData 下的受保护载荷副本）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File install-guard.ps1 -Uninstall
```

## 工作原理（为什么不会改坏）

v20 的语言选择链路与 v19 完全不同，安装器据此做了三件事：

1. **现场生成两份 asar**：`adapter.ts` 解析本机 `ion-dist.asar` 与 `app.asar`，读取本机词条 ID 全集，按 `main` / `frame-shell` / `dynamic` 三类合并词典并求交集：
   - `ion-dist.asar` → 新增 `i18n/zh-CN.json`、`i18n/frame-shell/zh-CN.json`、`i18n/dynamic/zh-CN.json`，并把 `"zh-CN"` 加入包内语言白名单；
   - 上游 `javaht/claude-desktop-zh-cn` 1.4.39（MIT）词库加入 `dict/upstream/`，并注入 `dynamic-zh-CN.js` 运行时补词层，处理动态下发的固定文案与模型标签；
   - `app.asar` → 新增 `resources/i18n/zh-CN.json`（以官方 `zh-Hans.json` 为底，用上游词库补齐缺失键，用于主进程的原生界面/加载错误页）。
   随后流式重建 asar（逐文件重算 integrity 块 + 自校验 + 原子落盘）。
2. **首屏语言门控**：v20 的界面语言由 `index.html` 里的
   `<meta name="i18n-catalogs" data-i18n-catalogs="de-DE:<hash>.<hash>,…">` 白名单决定，
   哈希是 `sha256(i18n/<locale>.json)[0:12] + "." + sha256(i18n/dynamic/<locale>.json)[0:12]`；
   `frame-shell.html` 另有一份 `data-shipped` + `data-catalogs`（8 位哈希）。
   不在白名单里的 locale 会被归一化成 `en-US`，所以安装器会**按产物真实字节算出哈希**再追加 `zh-CN:` 条目。
   同时注入一段首屏引导脚本：只有当白名单里确实有 `zh-CN:` 时，才把 `localStorage["spa:locale"]`
   从「缺省 / en-US」改成 `zh-CN` —— 因为 v20 的 SPA 会先用 `spa:locale` 短路，白名单本身不会覆盖它。
   未打补丁的版本里这段脚本是惰性的（不满足条件就什么都不做）。
3. **SYSTEM 写入**：通过一次性计划任务以 `NT AUTHORITY\SYSTEM` 身份替换包内两份 asar 并改写 `claude.exe` 内嵌的两条完整性哈希（`resources\ion-dist.asar` / `resources\app.asar`，值为各自 asar 头部 JSON 的 `sha256`）。
   - **重要**：绝不要用 `takeown`/`icacls` 修改包文件的 ACL——那会触发 MSIX 包保护，导致 native 模块加载失败、Claude 崩溃（本安装器已规避）。
4. **不再使用 `--lang=`**：`--lang` 是 Chromium 层参数，对 v20 界面语言无效。安装器会清掉快捷方式里的 `--lang`，并把失效的旧目标修正回真实 `claude.exe`；应用通过 `explorer.exe shell:AppsFolder\<PFN>!Claude` 启动。
5. `config.json` 的 `locale` 由安装器以**当前用户身份**写成 `zh-CN`（写入前备份、写完校验键数不变）。注意应用会在启动/退出时自己改写该文件，安装器的写入属**尽力而为**；它只影响主进程的小窗口与原生文案，**不影响主界面**——主界面走上面的首屏链路。
6. **首次启动与重启**：第一次启动时 catalog 缓存还没建立、首屏 locale store 尚未落盘，界面可能先显示英文；安装器在首次启动约 12 秒后自动重启一次，第二次启动即为中文。之后每次启动都直接是中文。
7. **重复运行与幂等**：已经打过旧补丁的 asar 也可以作为输入；适配器会替换旧的 `zh-CN:<hash>` 条目、修复旧版 `frame-shell` meta 的残余片段，并复用已注入的运行时层。连续两次构建的产物哈希一致。
8. **自动更新防护**：安装器默认写入 `disableAutoUpdates=true`，应用日志会确认 `Auto-updates disabled by enterprise policy`；登录守卫则在版本变化或资源标记缺失时自动重装。

## 回滚

安装时备份会自动保存到：

```
C:\ProgramData\ClaudeZhInstaller\backup-<时间戳>\
```

内容：`ion-dist-orig.asar`、`app-orig.asar`、`claude-orig.exe`、`config-orig.json`。

恢复英文原版：

```powershell
powershell -ExecutionPolicy Bypass -File rollback.ps1 -BackupDir "C:\ProgramData\ClaudeZhInstaller\backup-<时间戳>"
```

## 注意与限制

- **自动更新仍可能绕过应用内策略**（例如 Store 强制更新）：更新替换 asar 后中文失效。默认已写入 `disableAutoUpdates=true`；登录守卫也会在下次登录时检查版本并自动修复。也可以随时手工重跑 `install.ps1`。
- **翻译覆盖**：当前 `20.10192.0.0` 实测主 catalog `43,514/44,173`（98.51%）、frame-shell `3,203/3,223`（99.38%）、dynamic `42/42`（100%）；另对前端 JS 中未走 message ID 的硬编码文案执行结构化替换，修改 449 个 JS、替换 2,562 处，全部通过逐文件语法检查。极少数缺失 ID、动态下发文本、日志/技术错误文案和 `Artifacts` 等产品术语仍可能显示英文。
- **备份占用约 590 MB**：每次安装都会在 `C:\ProgramData\ClaudeZhInstaller\backup-*` 留一份约 566 MB 的备份，多次安装会累积；确认稳定后可删除旧的。备份文件属 `SYSTEM`，在普通 PowerShell/资源管理器里删除会「拒绝访问」，请用**以管理员身份运行**的 PowerShell 删除。
- **首屏引导脚本会写 `localStorage["spa:locale"]="zh-CN"`**：回滚 asar 后该键仍可能残留，但原版白名单里没有 `zh-CN`，会回退 `en-US`，不会造成异常（已实测回滚后界面为英文、无崩溃）；想清掉可在 Claude 里重新选一次语言。
- **若安装后 Claude 崩溃**（仅在使用 ACL 提权方式的旧流程出现过）：
  ```powershell
  Add-AppxPackage -Register "C:\Program Files\WindowsApps\Claude_<版本>_x64__pzs8sxrjxfjjc\AppxManifest.xml" -DisableDevelopmentMode
  icacls "C:\Program Files\WindowsApps\Claude_<版本>_x64__pzs8sxrjxfjjc\app\resources\ion-dist.asar" /reset
  icacls "C:\Program Files\WindowsApps\Claude_<版本>_x64__pzs8sxrjxfjjc\app\claude.exe" /reset
  ```
- 本工具仅修改本机安装目录内的资源文件、快捷方式与本机 `config.json`，不发送任何数据（除 Node 本地执行外无网络访问）。

## 版本与更新记录

- **v20 适配（2026-12-29）**：Claude Desktop 升级到 `20.3155.2.0`（Electron 45.8.2），前端改为 `index.html` + `frame-shell.html` 双 catalog 门控 + `spa:locale` 优先。
  - 修复根因：白名单里虽有 `zh-CN`，但 `localStorage["spa:locale"]` 已存 `en-US` 会短路，界面仍英文；现由首屏引导脚本在白名单含 `zh-CN:` 时改写。
  - 修复 `schtasks /TR` 261 字符上限导致的写入任务创建失败（改为短路径 runner）。
  - 修复首次启动时序：首次启动 catalog 未就绪，安装器 12 秒后自动重启一次。
  - 本机实测：两份 asar 头部哈希与产物一致、exe 内双 marker 同步、leveldb `spa:locale=zh-CN`、回滚回基线且无崩溃。
- **词典补齐与自动更新防护（2026-12-30）**：Claude 自动升级到 `20.10192.0.0` 后
  `asar` 被整包覆盖，界面恢复英文；本次从根因处理：
  - 合入 `javaht/claude-desktop-zh-cn` 1.4.39 上游词库，主/frame/dynamic catalog 覆盖率提升至
    98.51% / 99.38% / 100%，并注入动态补词层；
  - 新增前端硬编码文案替换层；修正多匹配跳过时误删前缀的问题，最终产物修改 449 个 JS、
    替换 2,562 处，451 个变更 JS 全部通过语法检查，原包输入与旧补丁输入重复构建哈希一致；
  - 修复旧补丁输入下 hash 不刷新、`frame-shell` meta 偏移残留以及重复运行会继续膨胀的问题；
  - 安装器默认禁用自动更新，应用日志已验证 `Auto-updates disabled by enterprise policy`；
  - 注册 `ClaudeZhInstallerGuard` SYSTEM 登录任务，载荷 22 个文件 SHA-256 校验通过，当前包
    检查为 `patched=True` 且无动作；
  - 重复构建三轮的 `ion-dist.asar` / `app.asar` 哈希完全一致，部署产物与构建件逐字节一致。

## 文件结构

```
claude-zh-installer/
├── install.ps1           # 一键安装入口（自动提权）
├── rollback.ps1          # 回滚入口
├── guard.ps1             # 登录守卫：检测版本变化/标记缺失并自动修复
├── install-guard.ps1     # 受保护载荷快照 + SYSTEM 计划任务注册/卸载
├── adapter.ts            # 现场生成中文 asar（ion-dist + app）
├── update-exe-hash.ts    # 更新 exe 内嵌完整性哈希（双条目）
├── system-writer.ps1     # SYSTEM 身份写入（由计划任务调用）
├── system-restore.ps1    # SYSTEM 身份恢复
├── lib/
│   ├── asar.ts           # asar 解析/流式重建（来自 claude-zh-guard, MIT）
│   └── exeinteg.ts       # exe 内嵌哈希定位与改写（来自 claude-zh-guard, MIT）
├── dict/
│   ├── frontend-zh-CN.json        # 本地主词典
│   ├── frontend-extra-zh-CN.json  # 本地补充词条
│   └── upstream/                  # javaht/claude-desktop-zh-cn 1.4.39 快照（MIT）
└── README.md
```

## 许可与致谢

- [claude-zh-guard](https://github.com/kael-odin/claude-zh-guard)（MIT）：asar 重建引擎、exe 哈希工具、词典同步
- [javaht/claude-desktop-zh-cn](https://github.com/javaht/claude-desktop-zh-cn)：中文词典来源
- 本项目为非官方汉化工具，与 Anthropic 无关；使用需遵守 Claude Desktop 使用条款，风险自担。
