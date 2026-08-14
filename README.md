# DSH Workbench

一个极简的原生 macOS 应用（Swift + WKWebView），专门用于运行 [DeepSeek Harness](https://github.com/deepseek-ai/dsh) 的 Web 界面。

把 `npx @deepseek-ai/dsh web` 的启动、环境检查、服务生命周期管理封装成一个原生 App：双击打开即自动拉起 Harness Web 服务并在窗口内打开界面，退出应用时自动停止服务，全程无需打开终端。

## ✨ 功能特性

- **一键启动**：启动时自动执行 `npx --yes @deepseek-ai/dsh web`（内置 `--yes`，避免首次运行的安装确认提示卡住后台进程），并在应用窗口内打开 http://127.0.0.1:3080/
- **自动环境检查**：启动前检查 Node.js（≥ 18）与 @deepseek-ai/dsh；缺失或版本过低时窗口内显示引导页，可一键安装最新 LTS，或手动指定 conda / nvm 等现有环境
- **PATH 自动补全**：自动扫描 Homebrew、nvm、fnm、volta、asdf、conda 等常见安装位置，保证从 Finder 启动时也能找到 `npx`
- **服务归属保护**：若 3080 端口已被其他进程占用则直接复用、退出时不误杀；由本应用启动的服务，退出时自动停止（SIGINT → SIGTERM → 兜底清理端口）
- **Universal 二进制**：arm64 + x86_64，macOS 13+，ad-hoc 签名，本机免开发者证书直接运行
- **可配置**：端口、启动命令可通过 config.json 或环境变量覆盖；内置自测用调试开关

## 目录

- [功能特性](#功能特性)
- [环境检查（启动引导）](#环境检查启动引导)
- [系统要求](#系统要求)
- [构建](#构建)
- [打包](#打包)
- [使用](#使用)
- [自定义](#自定义)
- [日志](#日志)
- [行为细节](#行为细节)
- [调试选项](#调试选项)
- [故障排查](#故障排查)
- [项目结构](#项目结构)
- [License](#license)

## 环境检查（启动引导）

启动时自动检查运行环境：

- **Node.js**：要求主版本 ≥ 18。未安装或版本过低时，应用窗口会显示环境设置引导页，提供两种处理方式：
  - **自动安装最新 LTS**（推荐）：检测到 Homebrew 则用 `brew install node` 后台安装；否则从 nodejs.org 下载最新 LTS 官方安装包并打开安装向导，装完点「重新检查」即可。
  - **使用现有环境**（conda / nvm 等）：手动输入 node 所在目录（如 `~/anaconda3/envs/nodejs24.14/bin`）或 node 可执行文件路径，点「验证」后会检查该位置能否找到 node、版本是否符合要求；验证通过即保存到配置。
- **@deepseek-ai/dsh**：检查 PATH、npm 全局包、npx 缓存三种来源；未检测到时提示（不影响启动，npx 会自动下载）。

## 系统要求

- macOS 13 或更高版本
- Apple Silicon（M1/M2/M3/M4/M5）或 Intel Mac（应用为 Universal 二进制）
- 构建源码需要 Xcode 命令行工具（`xcode-select --install`）；仅使用预构建 .app 则不需要
- 需要能访问网络（首次运行会通过 npx 下载 @deepseek-ai/dsh）

## 构建

需要 Xcode 命令行工具（`xcode-select --install`）。

    bash build.sh

脚本完成四件事：编译 Swift 源码为 Universal 二进制（arm64 + x86_64）→ 生成应用图标（.icns）→ 组装 `.app` 包（含 Info.plist、资源）→ ad-hoc 签名。

产物：`dist/DSH Workbench.app`（已 ad-hoc 签名，本机可直接运行）

## 打包

构建完成后，运行：

    bash package.sh

生成 `dist/DSH Workbench.zip` 和 `dist/DSH Workbench.dmg`，可直接分发给同事。分发时请同时附上 [INSTALL.md](INSTALL.md)（含首次打开被 Gatekeeper 拦截的处理方法）。

## 使用

    open "dist/DSH Workbench.app"

或把 `DSH Workbench.app` 拖入「应用程序」文件夹后双击/从启动台打开。

## 自定义

配置文件：`~/Library/Application Support/DSHWorkbench/config.json`

```json
{
  "port": 3080,
  "command": ["npx", "--yes", "@deepseek-ai/dsh", "web"]
}
```

环境变量（优先级高于配置文件）：`DSH_WORKBENCH_PORT`、`DSH_WORKBENCH_CMD`（字符串，按空格拆分）。

`extraPath` 字段：手动指定的 node 所在目录（在设置页「使用现有环境」里验证通过后自动写入），会优先加入 PATH 并用于环境检查。

## 日志

`~/Library/Logs/DSHWorkbench.log` —— 记录服务启停、页面加载失败等信息；服务未能就绪时，窗口内也会展示日志尾部。

## 行为细节

- **服务归属保护**：若启动时 3080 端口已被其他进程占用（例如你手动启动过 `dsh web`），应用会直接复用该服务，退出时不会停止它——避免误杀不属于本应用的服务。正常使用场景（应用负责启停）下，退出即停止。
- **PATH 自动补全**：Finder 启动的 App 默认 PATH 很精简。应用会额外扫描 Homebrew、nvm、fnm、volta、asdf、conda/miniconda 等常见安装位置，确保 `npx` 能被找到（你的 npx 位于 conda 环境 `~/anaconda3/envs/nodejs24.14/bin`，已覆盖）。
- 首次运行 `npx` 需要下载依赖，最长等待约 3 分钟；等待期间窗口显示启动动画。
- **退出清理**：退出（⌘Q / 关窗口 / 系统注销）时依次 SIGINT → SIGTERM → 兜底清理端口监听进程；也处理 SIGTERM/SIGINT 信号，保证系统注销或 `kill` 时同样完成清理。
- 菜单栏提供：编辑（剪切/复制/粘贴，Web 输入框可用）、显示（重新加载 ⌘R、后退 ⌘[、前进 ⌘]、重启服务 ⇧⌘R）、窗口。

## 调试选项

config.json 可选 `debug` 字段（正常使用无需配置）：

```json
{
  "port": 3080,
  "command": ["npx", "--yes", "@deepseek-ai/dsh", "web"],
  "debug": {
    "heartbeat": true,
    "autoquit_sec": 5
  }
}
```

- `heartbeat`：每秒在日志输出一行「主队列心跳」，用于确认主事件循环正常。
- `autoquit_sec`：启动 N 秒后自动调用退出流程（自测用）。
- `force_env_check`：即使环境通过也强制显示环境设置页（自测 UI 用）。
- `auto_probe_path`：设置页加载后自动向输入框注入该路径并点「验证」（自测消息链路用）。
- `auto_probe_proceed`：配合 `auto_probe_path`，验证通过后自动点「继续启动」。

> 实现说明：退出确认（`reply(toApplicationShouldTerminate:)`）使用 `CFRunLoopPerformBlock` 注入主 RunLoop 而不是 `DispatchQueue.main.async`——经实测，返回 `.terminateLater` 后主 Dispatch 队列会停止排空，标准写法会导致 App 无法退出。

## 故障排查

- 服务一直未就绪：看窗口内的日志尾部，或 `cat ~/Library/Logs/DSHWorkbench.log`，确认 `npx`/`node` 是否可用。
- 想验证 `npx` 是否能被应用找到：`open "dist/DSH Workbench.app"` 后观察日志中“已启动服务”一行；若显示 `env: npx: No such file or directory`，请在 config.json 里把 `command` 换成 `npx` 的绝对路径。

## 项目结构

```
├── build.sh              # 一键构建：编译 Universal 二进制 + 生成图标 + 组装 .app + ad-hoc 签名
├── package.sh            # 打包：生成 zip 与 dmg
├── src/
│   ├── main.swift        # 应用主逻辑：WKWebView、服务启停、配置加载、调试开关
│   └── EnvChecker.swift  # 环境检查：Node.js 版本、@deepseek-ai/dsh 检测
├── scripts/
│   └── make_icon.swift   # 生成应用图标（1024×1024 PNG → iconset → .icns）
├── resources/
│   └── env-check.html    # 环境设置引导页（窗口内嵌页面）
├── build/                # 构建中间产物（已被 .gitignore 忽略）
├── dist/                 # 发布产物 .app / .zip / .dmg（已被 .gitignore 忽略）
├── INSTALL.md            # 面向最终使用者的安装说明（Gatekeeper 处理等）
├── LICENSE               # MIT 开源许可证
└── README.md
```

## License

本项目采用 [MIT License](LICENSE) 开源，版权所有 © 2026 Farago。

你可以自由地使用、复制、修改、合并、发布、分发、再许可及销售本软件的副本，唯一要求是保留上述版权声明和许可声明。本软件按「原样」提供，不附带任何明示或默示的担保。
