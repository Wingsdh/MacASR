# MacASR

macOS 菜单栏语音输入工具：全局快捷键触发，火山引擎「豆包流式语音识别 2.0」实时转写。光标在输入框里就边说边上屏，不在就自动进剪贴板；结束后可用方舟大模型对全文纠错并自动替换。

## 功能

- **⌥Space**（可自定义，设置里点一下按钮直接录新组合键）开始/结束听写，录音中按 **⎋** 取消
- 焦点在文本框 → 确定句实时打进输入框；否则 → 终稿进剪贴板
- 桌面底部悬浮面板：波形动效 + 实时识别文字 + 状态提示
- **纠错集**：固定错词本地即时替换（长词优先），同时作为热词传给识别引擎、作为词表喂给大模型
- **大模型终稿纠错**（可关）：结束后整段校对，与已上屏文字不同时自动退格替换（替换前会校验焦点和内容没被动过，不对劲就改走剪贴板）。走 OpenAI 兼容接口，Base URL 和模型名都能改，默认火山方舟豆包
- 密码框自动规避（secure input / AXSecureTextField 双检测）
- 辅助功能未授权时自动降级为纯剪贴板模式

## 安装

### 方式一：下载 Release

1. 从 [Releases](https://github.com/Wingsdh/MacASR/releases) 下载最新的 `MacASR-x.x.x.zip`
2. 解压，把 `MacASR.app` 拖进「应用程序」
3. 去除隔离属性（App 是 ad-hoc 签名，Gatekeeper 会拦下载的包）：
   ```bash
   xattr -cr /Applications/MacASR.app
   ```
4. 打开 App，按提示授权

### 方式二：源码构建

需要 Xcode（或 Command Line Tools）：

```bash
git clone git@github.com:Wingsdh/MacASR.git
cd MacASR
make install    # 构建并安装到 /Applications
```

其他构建命令：

```bash
make app        # 只产出 build/MacASR.app（ad-hoc 签名）
make test       # 单元测试
make uitest     # GUI 自动化自检（真开窗、真投递按键）
make check      # 两样都跑
```

### 首次启动授权

| 权限 | 用途 | 不给会怎样 |
|---|---|---|
| 麦克风 | 录音 | 无法识别 |
| 辅助功能 | 焦点检测 + 文字注入 + Esc 取消 | 降级为剪贴板模式 |

> ⚠️ ad-hoc 签名每次重新编译后辅助功能授权会失效，需去 系统设置 → 隐私与安全性 → 辅助功能 重新勾选（先移除旧条目再加）。授权异常时可 `sudo tccutil reset Accessibility com.macasr.app` 后重新授权。发布版请用开发者证书签名（`make app CODESIGN_ID="Developer ID Application: …"`）。

## 凭证配置

菜单栏图标 → 设置… → 凭证。密钥框右侧有「👁 显示」和「📋 从剪贴板粘贴」两个按钮，⌘V 也能用。

- **火山语音 API Key**：新版控制台「API Key 管理」创建，单头 `X-Api-Key` 鉴权（只支持这一种，旧版 App ID + Access Token 不再适配）
- **Resource ID**：2.0 模型小时版 `volc.seedasr.sauc.duration`（默认）/ 并发版 `volc.seedasr.sauc.concurrent`；1.0 换成 `volc.bigasr.sauc.*`。右边的列表按钮可以直接选
- **大模型纠错**：OpenAI 兼容接口，三项都可配
  - Base URL：默认 `https://ark.cn-beijing.volces.com/api/v3`，填到 `/chat/completions` 之前那一段即可（漏了 `https://` 会自动补）
  - 模型名：默认 `doubao-seed-1-6-flash-250828`
  - `thinking: disabled`：火山 seed 系列必须开（否则默认深度思考，很慢）；换 OpenAI / DeepSeek 等服务商要关掉，它们不认这个字段会报 400
  - API Key 不填就跳过大模型纠错，只上屏原始识别结果

密钥存 Keychain。也可以在启动前用 defaults 预置，首次启动自动迁入 Keychain 并删除明文：

```bash
defaults write com.macasr.app bootstrapASRKey '<火山语音 API Key>'
defaults write com.macasr.app bootstrapArkKey '<方舟 API Key>'
```

## 命令行探针

不装 App 验证火山链路：

```bash
say -v Tingting -o /tmp/probe.aiff "今天天气不错，我们来测试一下语音识别。"
afconvert -f WAVE -d LEI16@16000 -c 1 /tmp/probe.aiff /tmp/probe.wav
swift run asrprobe --key <API_KEY> --file /tmp/probe.wav
```

## 测试

```bash
make test     # 24 个单元测试：协议帧、gzip、纠错集、请求构造、鉴权头
make uitest   # GUI 自动化自检
```

`make uitest` 会把同一份二进制打成一个不带 `LSUIElement` 的 `.app` 壳，用 `open -W` 拉起来跑 `--selftest`：真的开窗、真的往事件链路投递按键，覆盖单测碰不到的路径——⌘V/⌘A/⌘X 能不能进文本框（AppKit 和 SwiftUI 两种）、快捷键录制能不能收到 ⌥⇧K / ⌃⌘D / F13 / ⎋、凭证页 5 个输入框能不能 Tab 到并打字回写、全局热键能不能注册。

**锁屏时跑会跳过 ⌘V 相关用例**：key window 拿不到，键盘事件没法投递。日志里会写明跳过原因，解锁后重跑即可。

## 架构

```
Sources/
├── MacASRCore/            # 无 UI 依赖，可单测
│   ├── VolcProtocol.swift     # v3 二进制帧封包/解包
│   ├── VolcASRClient.swift    # WebSocket 客户端（bigmodel_async）
│   ├── Gzip.swift             # gzip 封装（Compression + 手写 CRC32）
│   ├── AudioCapture.swift     # AVAudioEngine → 16k/16bit/mono，200ms 分包
│   ├── CorrectionEngine.swift # 纠错集：单遍扫描长词优先
│   └── ArkClient.swift        # OpenAI 兼容 chat completions
├── MacASR/                # 菜单栏 App
│   ├── AppState.swift         # 状态机：录音→终稿→LLM 纠错→上屏/替换
│   ├── SelfTest.swift         # GUI 自动化自检（--selftest）
│   ├── Hotkey/                # Carbon RegisterEventHotKey（免 TCC 权限）
│   ├── Text/                  # AX 焦点检测（含 Chromium AX 树开关）、CGEvent 注入
│   └── UI/                    # 主菜单、悬浮面板、设置窗口、快捷键录制
└── asrprobe/              # 命令行端到端探针
```

> 菜单栏 App 一定要建 `NSApp.mainMenu`：LSUIElement 不显示菜单栏，但 ⌘C/⌘V/⌘A 全靠主菜单「编辑」项的 key equivalent 分发给第一响应者，不建就是所有 ⌘ 快捷键静默失效。

协议/参数依据：火山官方文档 docs.volcengine.com/docs/6561/1354869。
