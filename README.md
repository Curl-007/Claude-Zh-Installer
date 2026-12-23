# Claude Desktop 中文界面安装器（MSIX v19 体系 · 现场适配）

为 **Microsoft Store / 侧载的 MSIX 版 Claude Desktop** 添加简体中文界面。

不使用预打包的 asar：每台电脑运行时**现场检测版本结构**，用本机 asar 的词条 ID 生成匹配的中文资源，因此不会因版本差异把应用改坏；结构不符时直接中止，不改任何文件。

## 适用条件

| 条件 | 要求 |
|---|---|
| Claude 安装形态 | MSIX 版（安装在 `C:\Program Files\WindowsApps\Claude_*`） |
| Claude 版本体系 | v19 系列（前端 i18n 为 FormatJS 哈希 ID 体系，`i18n/` 内没有 `en-US.json`；主进程 `app.asar` 内有 `resources/i18n/en-US.json`） |
| Node.js | **>= 22.7**（22.7–23.5 自动加 `--experimental-strip-types`，23.6+ 直接运行） |
| 系统 | Windows 10/11 x64，安装时需管理员权限 |
| 磁盘 | 至少 ~900 MB 空闲（备份约 570 MB + 临时文件数百 MB） |

不适用的情形：

- 旧版结构（`i18n/en-US.json` 存在）→ 用 [claude-zh-guard](https://github.com/kael-odin/claude-zh-guard) 原版
- 传统安装版（`%LOCALAPPDATA%\Programs\Claude`）→ 用 [claude-cowork-cn](https://github.com/sheldum03/claude-cowork-cn) 的 `install.py`
- macOS / Linux → 本项目仅针对 Windows MSIX 包

## 快速开始

1. 把整个文件夹拷到目标电脑（任意位置，路径不要含特殊字符）；或 `git clone` 本仓库。
2. 在文件资源管理器中右键 `install.ps1` → **使用 PowerShell 运行**（脚本会自动请求 UAC 提权）。
   也可以在 PowerShell 里执行：

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
   ```

3. 在 UAC 弹窗点“是”，等待 1–3 分钟（含约 570 MB 备份）。安装过程会先结束正在运行的 Claude。
4. 完成后 Claude 自动启动，界面应为中文。

### 可选参数

| 参数 | 作用 |
|---|---|
| `-DryRun` | 只检测环境并打印将执行的操作，**不修改任何文件**（只读，不需要管理员） |
| `-NoLaunch` | 安装完成后不自动启动 Claude |
| `-Lang` | 目标语言代码，默认 `zh-CN` |

```powershell
# 只预览
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -DryRun

# 安装但不启动
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -NoLaunch
```

## 安装器做了什么

1. **定位与体检**：通过 Appx 包信息/`WindowsApps\Claude_*` 找到安装目录，确认 `ion-dist.asar`、`app.asar`、`claude.exe` 存在；检查 Node 版本与磁盘空间。
2. **备份**：把原始 `ion-dist.asar`、`app.asar`、`claude.exe` 复制到
   `C:\ProgramData\ClaudeZhInstaller\backup-<时间戳>\`（约 570 MB）。
3. **现场生成两个中文 asar**（`adapter.ts`）：
   - `ion-dist.asar`（渲染进程 / 界面）：读取本机 `i18n/ja-JP.json` 等词条 ID 全集，与内置词典（约 5.9 万条）求交集，生成
     `i18n/zh-CN.json`、`i18n/frame-shell/zh-CN.json`、`i18n/dynamic/zh-CN.json`，并把 `"zh-CN"` 加入包内语言白名单。
   - `app.asar`（主进程 / 桌面外壳）：在 `resources/i18n/` 生成 `zh-CN.json`，并把 `zh-CN` 注册进主进程支持语言映射。
   - **为什么两个都改**：渲染进程通过 IPC（`electronIntl.requestLocaleChange`）请求切语言，主进程只有在
     `app.asar/resources/i18n/` 找到对应 catalog 才会接受；只改 `ion-dist.asar` 时请求被拒，界面会一直是英文。
   - 两个 asar 都以流式重建方式写出（逐文件重算 integrity 块、自校验、原子落盘）。
4. **SYSTEM 写入**：通过一次性计划任务以 `NT AUTHORITY\SYSTEM` 身份替换包内两个 asar，并改写 `claude.exe`
   内嵌的**两条** asar 头部哈希（`app.asar` 与 `ion-dist.asar`，均为 `sha256(asar 头部 JSON)`），写完立即校验一致。
   - 全程**不使用** `takeown`/`icacls` 改包文件 ACL——那会触发 MSIX 包保护，导致 native 模块加载失败、Claude 崩溃。
5. **启动参数**：给开始菜单/桌面快捷方式追加 `--lang=zh-CN`（找不到官方快捷方式时新建桌面快捷方式）。
6. **启动 Claude**。

安装过程无网络访问（除 Claude 自身联网外），只在本地调用 Node 生成资源。

## 验证安装结果

- **看界面**：Claude 主界面应为中文（侧栏“任务 / 计划任务 / 查看已归档”、输入框“描述任务或提出问题”等）。
- **看日志**：`%LOCALAPPDATA%\Claude-3p\logs\main.log` 中不应出现
  `No catalog for locale 'zh-CN', using 'en-US'`；出现说明主进程 catalog 未注入成功。
- **看产物**：备份目录应存在；`C:\ProgramData\ClaudeZhInstaller\system-writer-<时间戳>.log` 末行应为
  `system writer done ok`，且包含 `VERIFY OK`。
- **复核哈希**（可选，会自检并在不一致时修正）：

  ```powershell
  node .\update-exe-hash.ts --pkg "C:\Program Files\WindowsApps\Claude_<版本>_x64__pzs8sxrjxfjjc"
  ```

## 回滚（恢复英文原版）

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\rollback.ps1 -BackupDir "C:\ProgramData\ClaudeZhInstaller\backup-<时间戳>"
```

回滚同样以 SYSTEM 身份还原两个 asar 与 `claude.exe`（哈希随之恢复），并清除快捷方式的 `--lang` 参数后启动 Claude。

完全卸载：回滚后删除 `C:\ProgramData\ClaudeZhInstaller\` 即可（内含备份与临时目录，由提权进程创建，删除需管理员权限）。

## 常见问题

**安装完成后界面仍是英文？**
先完全退出 Claude（含托盘图标）再启动。仍为英文时检查 `main.log` 是否报 `No catalog for locale 'zh-CN'`；
若是，说明 `app.asar` 的 catalog 没写进去，重新运行 `install.ps1`。

**安装窗口一闪而过 / 没有任何输出？**
失败信息会写入 `C:\ProgramData\ClaudeZhInstaller\install-<时间戳>.log` 与 `work-<时间戳>\adapter*.log`，先看这两个文件。
本版本已修复两个曾导致中途退出的问题：PowerShell 5.1 下原生 stderr 重定向触发 `NativeCommandError`，
以及 `schtasks /TR` 的 261 字符命令行上限（改用 `Register-ScheduledTask`）。

**Claude 更新后界面变回英文？**
更新会替换两个 asar，属于预期现象；重新运行 `install.ps1` 即可重新适配。不希望中断可在 Claude 设置中关闭自动更新。

**安装后 Claude 崩溃？**
仅在使用 ACL 提权方式的旧流程出现过。可重新注册包并重置权限：

```powershell
Add-AppxPackage -Register "C:\Program Files\WindowsApps\Claude_<版本>_x64__pzs8sxrjxfjjc\AppxManifest.xml" -DisableDevelopmentMode
icacls "C:\Program Files\WindowsApps\Claude_<版本>_x64__pzs8sxrjxfjjc\app\resources\ion-dist.asar" /reset
icacls "C:\Program Files\WindowsApps\Claude_<版本>_x64__pzs8sxrjxfjjc\app\claude.exe" /reset
```

**提示“未找到可修改的官方快捷方式”？**
MSIX 的开始菜单快捷方式不在常规路径，安装器会改为在桌面创建 `Claude (中文).lnk`（带 `--lang=zh-CN`），属正常回退。

**安装后被启动的 Claude 是管理员权限？**
安装器以提权身份收尾启动 Claude，当前实例即为管理员权限。完全退出后从桌面/开始菜单快捷方式启动，即恢复普通权限。

## 限制与已知问题

- **词典覆盖率约 73%**：未命中的长文案回退官方英文，属正常现象。
- **主进程词条覆盖较低**：`app.asar` 自带 `en-US.json` 共 2529 条，词典命中约 194 条，因此原生菜单/托盘/对话框仍以英文为主；界面主体（渲染进程）为中文。
- 部分术语在词典中保留英文（如 `Artifacts`）；`Start from scratch` 等少数新增词条尚无译文。
- 仅支持 v19 系列 MSIX 结构；结构不符时会安全退出（退出码 2），不修改任何文件。
- 每次安装产生约 570 MB 备份和数百 MB 临时文件（`work-<时间戳>`），确认稳定后可清理。

## 安全说明

本工具需要以 SYSTEM 身份改写应用包内文件并修改 `claude.exe` 中的完整性哈希，这是 MSIX 包保护下的必要手段，也意味着**它拥有很高的本机权限**：

- 只修改上述两个 asar、`claude.exe` 内两条哈希与快捷方式参数，不改 ACL，不写系统目录以外位置；
- 修改前完整备份，可用 `rollback.ps1` 还原；
- 无网络访问，不收集/上传任何数据；
- 脚本与生成逻辑全部开源，可自行审阅后再运行。

**静态审计记录（Mimosa deep，2026-12-23）**：

- scanId：`scan-2026-12-23T13-37-54.902Z-4b0d224d45cf`，seal：`sha256:47d1ae4b…eac4f9bc`
- 结果：**0 findings**，但覆盖为 `partial`、runStatus 为 `inconclusive`（仅解析 4 个文件，调用图不完整）
- 因此该记录**不能作为“项目安全”的证明**；PowerShell 脚本行为请以源码为准。

## 文件结构

```
claude-zh-installer/
├── install.ps1           # 一键安装入口（自动提权；-DryRun/-NoLaunch/-Lang）
├── rollback.ps1          # 回滚入口
├── adapter.ts            # 现场生成中文资源（渲染进程 + 主进程两种模式）
├── update-exe-hash.ts    # 更新/校验 exe 内嵌的全部 asar 完整性哈希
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
- 仓库暂未附带独立 LICENSE 文件；如需再分发，请先确认许可范围。