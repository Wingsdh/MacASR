# MacASR

macOS 菜单栏语音输入工具：全局快捷键触发，火山引擎「豆包流式语音识别 2.0」实时转写。光标在输入框里就边说边上屏，不在就自动进剪贴板；结束后可用方舟大模型对全文纠错并自动替换。

## 功能

- **⌥Space**（可自定义）开始/结束听写，录音中按 **⎋** 取消
- 焦点在文本框 → 确定句实时打进输入框；否则 → 终稿进剪贴板
- 桌面底部悬浮面板：波形动效 + 实时识别文字 + 状态提示
- **纠错集**：固定错词本地即时替换（长词优先），同时作为热词传给识别引擎、作为词表喂给大模型
- **大模型终稿纠错**（方舟豆包，可关）：结束后整段校对，与已上屏文字不同时自动退格替换（替换前会校验焦点和内容没被动过，不对劲就改走剪贴板）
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
```

### 首次启动授权

| 权限 | 用途 | 不给会怎样 |
|---|---|---|
| 麦克风 | 录音 | 无法识别 |
| 辅助功能 | 焦点检测 + 文字注入 + Esc 取消 | 降级为剪贴板模式 |

> ⚠️ ad-hoc 签名每次重新编译后辅助功能授权会失效，需去 系统设置 → 隐私与安全性 → 辅助功能 重新勾选（先移除旧条目再加）。授权异常时可 `sudo tccutil reset Accessibility com.macasr.app` 后重新授权。发布版请用开发者证书签名（`make app CODESIGN_ID="Developer ID Application: …"`）。

## 凭证配置

菜单栏图标 → 设置… → 凭证：

- **火山语音 API Key**：新版控制台「API Key 管理」创建（单头 `X-Api-Key` 鉴权）；旧版控制台用 App ID + Access Token
- **Resource ID**：2.0 模型小时版 `volc.seedasr.sauc.duration`（默认）/ 并发版 `volc.seedasr.sauc.concurrent`；1.0 换成 `volc.bigasr.sauc.*`
- **方舟 Ark API Key + 模型**：方舟控制台创建，模型默认 `doubao-seed-1-6-flash-250828`（低延迟纠错款）；不填则跳过大模型纠错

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

## 架构

```
Sources/
├── MacASRCore/            # 无 UI 依赖，可单测
│   ├── VolcProtocol.swift     # v3 二进制帧封包/解包
│   ├── VolcASRClient.swift    # WebSocket 客户端（bigmodel_async）
│   ├── Gzip.swift             # gzip 封装（Compression + 手写 CRC32）
│   ├── AudioCapture.swift     # AVAudioEngine → 16k/16bit/mono，200ms 分包
│   ├── CorrectionEngine.swift # 纠错集：单遍扫描长词优先
│   └── ArkClient.swift        # 方舟 chat completions（thinking disabled）
├── MacASR/                # 菜单栏 App
│   ├── AppState.swift         # 状态机：录音→终稿→LLM 纠错→上屏/替换
│   ├── Hotkey/                # Carbon RegisterEventHotKey（免 TCC 权限）
│   ├── Text/                  # AX 焦点检测（含 Chromium AX 树开关）、CGEvent 注入
│   └── UI/                    # 悬浮面板、设置窗口、快捷键录制
└── asrprobe/              # 命令行端到端探针
```

协议/参数依据：火山官方文档 docs.volcengine.com/docs/6561/1354869。
