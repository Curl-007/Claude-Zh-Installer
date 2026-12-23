# Claude Desktop 中文界面安装器（MSIX v19 体系 · 现场适配）

为 **Microsoft Store / 侧载的 MSIX 版 Claude Desktop** 添加简体中文界面。
不使用预打包的 asar：每台电脑运行时**现场检测版本结构**，用本机 asar 的词条 ID 生成匹配的中文词典，因此不会因版本差异把应用改坏。

## 适用条件

| 条件 | 要求 |
|---|---|
| Claude 安装形态 | MSIX 版（安装在 `C:\Program Files\WindowsApps\Claude_*`） |
| Claude 版本体系 | v19 系列（前端 i18n 为 FormatJS 哈希 ID 体系，`i18n/` 内**没有** `en-US.json`） |
| Node.js | **>= 22.7**（22.7–23.5 自动加 `--experimental-strip-types`，23.6+ 直接运行） |

不适用的情形：
- 旧版结构（`i18n/en-US.json` 存在）→ 用 [claude-zh-guard](https://github.com/kael-odin/claude-zh-guard) 原版
- 传统安装版（`%LOCALAPPDATA%\Programs\Claude`）→ 用 [claude-cowork-cn](https://github.com/sheldum03/claude-cowork-cn) 的 `install.py`

## 使用方法

1. 把整个文件夹拷贝到目标电脑（任意位置，路径不要含特殊字符）。
2. **双击 `install.ps1`**（或右键 → 以管理员身份运行；脚本也会自动请求 UAC）。
3. 首次会自动下载/无需联网；约 1–3 分钟（含约 570 MB 备份）。
4. 完成后 Claude 自动启动，界面应为中文。
   - 若仍为英文：完全退出 Claude，从开始菜单（快捷方式已带 `--lang=zh-CN`）重新打开。

只预览不修改：

```powershell
powershell -ExecutionPolicy Bypass -File install.ps1 -DryRun
```

安装后不自动启动：加 `-NoLaunch`。

## 工作原理（为什么不会改坏）

1. **现场生成（两个 asar）**：
   - `ion-dist.asar`（渲染进程/界面）：解析本机词条 ID 全集，与内置词典（简体中文，约 5.9 万条）求交集，生成 `i18n/zh-CN.json`、`frame-shell/zh-CN.json`、`dynamic/zh-CN.json`，并把 `"zh-CN"` 加入包内语言白名单。
   - `app.asar`（主进程/桌面外壳）：在 `resources/i18n/` 里生成 `zh-CN.json`（词条 ID 取自该版本自带的 `en-US.json`），并把 `zh-CN` 注册进主进程支持语言映射。
   - **为什么两个都要改**：渲染进程通过 IPC（`electronIntl.requestLocaleChange`）请求切语言，主进程只有在 `app.asar/resources/i18n/` 里找到对应 catalog 才会接受；只改 `ion-dist.asar` 时请求被拒，界面会一直是英文。
   - 随后流式重建 asar（逐文件重算 integrity 块 + 自校验 + 原子落盘）。
2. **SYSTEM 写入**：通过一次性计划任务以 `NT AUTHORITY\SYSTEM` 身份替换包内两个 asar，并改写 `claude.exe` 内嵌的**两条** asar 头部哈希（`app.asar` 与 `ion-dist.asar`，均为 `sha256(asar 头部 JSON)`）。
   - **重要**：绝不要用 `takeown`/`icacls` 修改包文件的 ACL——那会触发 MSIX 包保护，导致 native 模块加载失败、Claude 崩溃（本安装器已规避）。
3. **启动参数**：给开始菜单快捷方式追加 `--lang=zh-CN`（Claude 的界面语言由启动 locale 决定，不读系统语言）。

## 回滚

安装时备份会自动保存到：

```
C:\ProgramData\ClaudeZhInstaller\backup-<时间戳>\
```

恢复英文原版：

```powershell
powershell -ExecutionPolicy Bypass -File rollback.ps1 -BackupDir "C:\ProgramData\ClaudeZhInstaller\backup-<时间戳>"
```

## 注意与限制

- **Claude 自动更新会覆盖补丁**：更新替换 `ion-dist.asar` 后中文失效（界面回英文）。重新运行 `install.ps1` 即可重新适配。若希望更新后不中断，可在 Claude 设置中关闭自动更新。
- **词典覆盖率约 73%**：未命中的长文案回退官方英文，属正常现象。
- **主进程词条覆盖较低**：`app.asar` 自带的 `en-US.json` 有 2529 条，词典可命中约 194 条，因此原生菜单/托盘/对话框仍以英文为主；界面主体（渲染进程）为中文。
- **备份占用约 570 MB**：可在确认稳定后删除 `C:\ProgramData\ClaudeZhInstaller\backup-*`（连同 `work-*` 临时目录；二者由提权进程创建，删除需管理员权限）。
- **若安装后 Claude 崩溃**（仅在使用 ACL 提权方式的旧流程出现过）：
  ```powershell
  Add-AppxPackage -Register "C:\Program Files\WindowsApps\Claude_<版本>_x64__pzs8sxrjxfjjc\AppxManifest.xml" -DisableDevelopmentMode
  icacls "C:\Program Files\WindowsApps\Claude_<版本>_x64__pzs8sxrjxfjjc\app\resources\ion-dist.asar" /reset
  icacls "C:\Program Files\WindowsApps\Claude_<版本>_x64__pzs8sxrjxfjjc\app\claude.exe" /reset
  ```
- 本工具仅修改本机安装目录内的资源文件与快捷方式，不发送任何数据（除 Node 本地执行外无网络访问）。

## 文件结构

```
claude-zh-installer/
├── install.ps1           # 一键安装入口（自动提权）
├── rollback.ps1          # 回滚入口
├── adapter.ts            # 现场生成中文 asar
├── update-exe-hash.ts    # 更新 exe 内嵌的全部 asar 完整性哈希（app.asar + ion-dist.asar）
├── system-writer.ps1     # SYSTEM 身份写入（由计划任务调用）
├── system-restore.ps1    # SYSTEM 身份恢复
├── lib/
│   ├── asar.ts           # asar 解析/流式重建（来自 claude-zh-guard, MIT）
│   └── exeinteg.ts       # exe 内嵌哈希定位与改写（来自 claude-zh-guard, MIT）
├── dict/
│   ├── frontend-zh-CN.json        # 简体中文主词典（来自 javaht/claude-desktop-zh-cn 体系, MIT）
│   └── frontend-extra-zh-CN.json  # 人工补充词条
└── README.md
```

## 许可与致谢

- [claude-zh-guard](https://github.com/kael-odin/claude-zh-guard)（MIT）：asar 重建引擎、exe 哈希工具、词典同步
- [javaht/claude-desktop-zh-cn](https://github.com/javaht/claude-desktop-zh-cn)：中文词典来源
- 本项目为非官方汉化工具，与 Anthropic 无关；使用需遵守 Claude Desktop 使用条款，风险自担。