# DSH Workbench 安装说明（发给同事）

一个 macOS 原生应用，专门用来运行 DeepSeek Harness 的 Web 界面：

- 启动时自动执行 `npx @deepseek-ai/dsh web`
- 窗口内打开 http://127.0.0.1:3080/
- 退出应用时自动停止该服务

## 系统要求

- macOS 13 或更高版本
- Apple Silicon（M1/M2/M3/M4/M5）或 Intel Mac 均可（应用为 Universal 二进制）
- 需要能访问网络（首次运行会通过 npx 下载 @deepseek-ai/dsh）

## 安装

方式一（zip）：解压 `DSH Workbench.zip`，把 `DSH Workbench.app` 拖入「应用程序」文件夹。

方式二（dmg）：双击 `DSH Workbench.dmg`，把 `DSH Workbench.app` 拖到旁边的「Applications」图标上。

## ⚠️ 首次打开可能被拦截（重要）

本应用由内部构建、未通过 Apple 公证，macOS 的 Gatekeeper 首次可能提示
**「无法验证开发者」** 或 **「已损坏，无法打开」**。按以下任一方法处理：

**方法一（右键打开）：**
在「应用程序」里**右键**（或按住 Control 点击）`DSH Workbench.app` → 选择「打开」
→ 在弹窗中点击「打开」。（只需一次，之后可以正常双击打开）

**方法二（终端清除隔离属性，推荐给 IT 批量处理）：**
```bash
xattr -dr com.apple.quarantine "/Applications/DSH Workbench.app"
```

## 首次运行

1. 打开 App 后会自动检查 Node.js 环境（需要 ≥ 18；未安装或版本过低时，窗口内会显示引导页，可一键安装最新 LTS 或手动指定 conda 等环境的路径）
2. 首次启动需要下载 @deepseek-ai/dsh，等待窗口内的启动动画（最长约 3 分钟）
3. 出现 DeepSeek Harness 界面即表示成功

## 常见问题

| 问题 | 处理 |
|---|---|
| 提示"无法验证开发者" | 按上面方法一或方法二操作 |
| 提示"已损坏，无法打开" | 执行 `xattr -dr com.apple.quarantine "/Applications/DSH Workbench.app"` |
| 一直显示启动动画 | 检查网络；查看日志 `~/Library/Logs/DSHWorkbench.log` |
| 端口 3080 已被占用 | 如果本机已手动启动过 dsh web，App 会直接复用该服务，退出时不会停止它（属正常设计） |
| 日志在哪 | `~/Library/Logs/DSHWorkbench.log`（记录服务启停、环境检查、报错信息） |
