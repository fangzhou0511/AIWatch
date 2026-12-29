# AIWatch

在 macOS 菜单栏查看 Codex、Claude 和 Copilot 会话进度，接收授权提醒。

**[下载 macOS 通用版（DMG）](https://github.com/fangzhou0511/AIWatch/releases/latest/download/AIWatch-macOS-Universal.dmg)** · [版本说明与 SHA-256](https://github.com/fangzhou0511/AIWatch/releases/latest)

支持 Apple 芯片和 Intel Mac，需 macOS 14.0 或更高版本。打开 DMG，将「AIWatch」拖到 Applications，然后从「应用程序」启动。

<details>
<summary>首次打开提示无法验证开发者？</summary>

此版本使用本地临时签名，未经 Apple 公证。请先核对来源和下载文件的 SHA-256。确认可信后，可按 [Apple 官方说明](https://support.apple.com/zh-cn/102445) 在「系统设置 → 隐私与安全性」中选择「仍要打开」。

</details>

<p align="center">
  <img src="docs/images/overview.png" alt="AIWatch · 浅色面板" width="315">
  <img src="docs/images/detail.png" alt="AIWatch · 深色面板" width="315">
</p>

*浅色和深色面板均使用示例会话。*

- **多会话跟踪**　按工具筛选正在运行的任务，查看所属项目和已用时间。
- **授权提醒**　Codex 的请求持续等待 3 秒才提醒，点击前可先核对会话。
- **用量趋势**　按天或按周回看 Token 用量。

## 从源码构建

需要 macOS 和 Xcode 命令行工具（Swift、Clang）。在仓库根目录运行以下命令。构建后打开当前目录的 `AIWatch.app`。

```sh
./build.command
```

## 使用方法

双击「AIWatch.app」启动。点击原生菜单栏图标，或从随手盒的抽屉、固定入口打开面板。不需要额外启动预热程序。

## 打开与关闭

鼠标短暂停留后，AIWatch 会用最近一次扫描的结果准备面板。直接点击也能打开。随手盒里的预热不会自动展开会话列表。原生图标上的悬停预览仍由 AIWatch 的预览设置控制。

活动监视器可能会短暂显示两个 AIWatch 进程。一个负责扫描、菜单栏和提醒，另一个负责预览和主面板。移开鼠标或关闭面板后，临时进程退出。还没显示预览、也没有点击时，预热会在约两秒后失效。首次读取大量日志时，常驻内存可能暂时升高。

## 开发与接入

在此文件夹执行 `./build.command` 编译应用，再打开 `AIWatch.app`。如旧版仍在运行，请先从菜单退出旧版。已有的提醒配置无需重新安装。

收纳工具可用[通用预热与定位接口](https://github.com/fangzhou0511/BatteryLens/blob/main/MenuPanel.md)接入。预热通知中只有入口和时序信息。会话数据经应用内部的本地连接传给临时进程。

## 授权提醒

AI Watch 根据 Codex 会话当前生效的审核方式判断是否需要人工授权。Codex 自动审核或明确不询问用户时，不显示待授权提示。其他授权请求持续 3 秒后才显示。弹窗前会再次确认请求仍在等待。

同一会话每分钟最多弹出一次授权提醒。期间出现的新请求仍可在菜单栏和提醒中心查看。如果到期还没处理，会补提醒一次。已处理的请求不会补弹，其他会话和待回复消息不受影响。AI Watch 不会代为授权，也不更改工具的权限设置。

## 许可

[MIT](LICENSE) © 2026 fangzhou0511
