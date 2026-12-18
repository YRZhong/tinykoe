# TinyKoe 设计

TinyKoe 是 [koe](https://github.com/missuo/koe) 的极简重写：按快捷键说话，松开后把识别结果粘贴到当前应用。

- 纯 Swift + AppKit，0% SwiftUI；唯一的第三方依赖是 Sparkle（自动更新）
- 无配置文件：设置存 `UserDefaults`，API Key 存 Keychain，用量存 `usage.json`
- UI 语言：英文
- Bundle ID：`sb.moe.tinykoe`，macOS 14+，Apple Silicon
- 构建：XcodeGen + Makefile；更新源为 GitHub Releases 上的 `appcast.xml`

## 1. 识别引擎

| 引擎 | 鉴权 | 协议 | 上下文 / 热词 |
|---|---|---|---|
| **Doubao IME**（默认，免费） | 首次自动设备注册，device_id 存 UserDefaults；WS 用 IME 内置 app key | protobuf over WebSocket，音频 Opus 20 ms/帧 | 不支持 |
| **Doubao ASR**（同时支持 Pay-as-you-go 和 Agent Plan） | `X-Api-Key` | 火山二进制协议，gzip，PCM 200 ms/包 | 支持 |

### 1.1 Doubao ASR

用户只填一个 API Key，计费方式由 key 自动判断，不需要选择：

| Key 形式 | 计费方式 | Endpoint |
|---|---|---|
| `ark-` 开头 | Agent Plan | `wss://openspeech.bytedance.com/api/v3/plan/sauc/bigmodel_async` |
| 其他 | Pay-as-you-go | `wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async` |

- Resource ID 固定为 `volc.seedasr.sauc.duration`（豆包流式语音识别 2.0）。
- Endpoint 写死，不提供自定义 URL，避免误用 `ark.cn-beijing.volces.com`（会产生额外费用）。
- 不兼容旧版控制台（`X-Api-App-Key` / `X-Api-Access-Key`）。
- 固定开启 `enable_itn`、`enable_punc`、`enable_ddc`、`enable_nonstream`（二遍识别）。
- Key 存在 Keychain 的单一账户 `doubao-asr`。早期版本按计划分开存的 key 会在首次读取时自动迁移。
- 握手失败时读取 HTTP 状态码给出可读错误：401 → key 无效，403 → 没有开通流式识别 2.0，429 → 限流或额度用完。
- 设置里的 **Test** 按钮会建立连接、发送 200 ms 静音，并等待服务端的最终结果，所以 key、endpoint 和资源三者都通了才显示成功。

### 1.2 上下文与热词（仅 Doubao ASR）

热词和上下文放在同一个 `request.corpus.context` JSON 字符串里，两者同时生效（已实测）：

```json
{
  "hotwords": [{"word": "王婧"}, {"word": "Sparkle"}],
  "context_type": "dialog_ctx",
  "context_data": [
    {"text": "<光标前文字>"},
    {"text": "<选中文字>"},
    {"text": "<光标后文字>"},
    {"text": "<窗口可见文字>"},
    {"text": "<App — 窗口标题>"},
    {"image_url": "data:image/jpeg;base64,..."}
  ]
}
```

- **热词**：Provider 页的文本框，一行一个。直传热词在双向流式接口上限约 100 token。文本框下方实时显示词数和估算的 token 数（中文按 1 字 1 token，英文按 4 字符 1 token）。超出上限时变成橙色，并提示末尾几个词不会发送；发送时从前往后取，到上限为止。
- **窗口上下文**（开关 `Send window context`，默认开）：按下快捷键时用 Accessibility API 抓取，和录音、建连并行。
  - 读取焦点元素的 `AXValue` + `AXSelectedTextRange`，切出光标前约 300 字、选中文字、光标后约 100 字。
  - 拿不到输入框内容时（终端、部分 Electron 应用），有限深度遍历窗口（≤ 6 层、≤ 120 个节点），收集可见静态文字。
  - Electron 应用通过 `.app` 里是否有 `Electron Framework.framework` 判断，不再按 bundle id 猜。这类应用要先设置 `AXManualAccessibility` 才会构建辅助功能树，而且是异步构建的，所以在它们被切到前台时就提前设置，等用户开始说话时已经能读到内容。
  - 焦点在密码框（subrole `AXSecureTextField`）时什么都不读；遍历窗口时跳过密码框。
  - `context_data` 从新到旧排列，总量控制在 800 token 内。
  - **时间预算**：文字最多等 150 ms，截图最多等 600 ms，两者互不拖累。超时直接放弃、不等慢任务结束。每次 AX 调用的超时设为 80 ms，前台应用卡住也不会拖住录音。
- **协议解析**：服务端数据一律当不可信输入。protobuf 和火山二进制帧的长度字段都先检查范围，异常数据报协议错误，不会让进程崩溃。
- **截图上下文**（开关 `Include screenshot`，默认关）：ScreenCaptureKit 截前台应用最上层的窗口（按窗口服务器的层级顺序选，不依赖 SCShareableContent 的返回顺序），长边不超过 1280 px，JPEG ≤ 360 KB（先降质量，不够再真正缩小像素），以 data URL 放进 `image_url`。打开开关时如果没有屏幕录制权限，立即弹出系统授权。
  - **实测**：data URL 和裸 base64 服务端都接受、不报错，但在测试中没有观察到对识别结果的影响；文字上下文的效果则非常明显（专有名词全部纠正）。

## 2. 触发方式

用户在设置里三选一：

| 模式 | 操作 |
|---|---|
| **Hold** | 按住说话，松开结束（按住不足 200 ms 视为误触，见 2.1） |
| **Tap** | 短按一下开始，再短按一下结束 |
| **Double-tap** | 300 ms 内连按两下开始，再按一下结束 |

- 快捷键可以是单个修饰键（Fn、左/右 ⌥ ⌘ ⌃ ⇧），也可以是组合键（如 ⌥Space）。
  - 左右修饰键严格区分：判断按下/松开时读设备相关的左右标志位，而不是通用的 ⌥ 标志。例如触发键是右 ⌥，按住左 ⌥ 时松开右 ⌥，也能正确识别为松开。
  - 组合键必须包含 ⌃、⌥ 或 ⌘。不允许只带 ⇧（如 ⇧A），否则会在系统级拦截掉每一个大写 A。
- **单修饰键**：只监听不拦截的 CGEventTap 是唯一事件来源。没有辅助功能权限时根本不创建 tap，改用 NSEvent 监听兜底，并每 1.5 秒检查一次权限，授权后自动切换到 tap。之所以不靠"tap 建不起来"来判断，是因为 macOS 26 上没有权限也可能建出一个 tap，但它收不到任何按键。两路不同时运行，避免事件乱序把一次按键算成两次。
- **组合键**：Carbon `RegisterEventHotKey`，系统级拦截，不会穿透到前台应用，也不需要辅助功能权限。
- **录制快捷键**：按下修饰键时只记为候选；接着按了普通键就录成组合键，单独松开才录成单修饰键。录制期间暂停全局快捷键监听，窗口失去焦点时自动结束录制。
- 菜单栏的 `Start Dictation` / `Stop Dictation` 也可以开始和结束听写。

### 2.1 取消与误触

- **Esc 取消**：三种模式下都有效。会话进行中按 Esc，立即停止录音、断开连接、关闭 HUD，不粘贴，也不计入用量。HUD 上的取消按钮效果相同。
  - 实现：会话期间临时注册 Esc 的 Carbon 热键，会话结束就注销。Esc 只在会话期间被拦截。
- **Hold 误触**：按住不到 200 ms 就松开，当作误触，静默丢弃。
- **修饰键用于组合**：快捷键是单个修饰键（比如右 ⌥）时，按住期间又按了别的键（比如 ⌥A），当作普通组合键，静默丢弃本次录音。
- 误触和组合**只丢弃仍在录音的会话**。已经松开、正在等识别结果的会话不受影响，不会因为误碰快捷键丢掉一段话。

## 3. 输出：Paste & restore

1. 备份剪贴板全部内容。
2. 写入识别结果，带 `org.nspasteboard.TransientType` 标记，让剪贴板管理器忽略。
3. 用私有事件源在 session 层发送 ⌘V，避免和用户按住的修饰键叠加。
4. 可选 `Press Return after paste`：150 ms 后按回车（给 Electron / 网页应用异步插入文字留时间）。按之前再确认前台应用没变。
5. 1.5 s 后，如果剪贴板期间没被改过，恢复原内容。

**只复制、不粘贴**的情况（HUD 显示 `Copied`，文字留在剪贴板）：

- 前台 App 和开始录音时不同；
- 没有辅助功能权限；
- 系统开着 Secure Event Input（焦点在密码框，或终端开了 Secure Keyboard Entry）。这时模拟按键会被系统丢掉，粘贴必然失败。

## 4. 一次会话

```
按下 ─┬─ Recorder.start()            音频先进缓冲区
      ├─ ContextCapture（并行，有时间预算）
      └─ Provider.connect(context)   连上后先按顺序补发缓冲音频，再实时发送
说话中    HUD 显示音量条 + 实时文字
松开 ──── Recorder.stop() → 已采集的尾音送完后 finishInput() → 等最终结果（最多 6 s）
      └─ Paster → UsageStore.record(chars, seconds) → HUD ✓
Esc  ──── 任何阶段：全部取消
误触 ──── 仅录音阶段：静默丢弃
```

- **线程模型**：会话状态只在主线程读写。录音的格式转换在音频线程完成，转换好的数据块按采集顺序交回主线程；Provider 事件也切回主线程处理。
- **出错时保留结果**：识别途中出错或服务端提前断开时，如果已经识别出文字，照常粘贴或复制，HUD 显示橙色的 `Pasted partial result` / `Copied partial result`；一个字都没有时才报错。
- **超时**：松开后 6 s 没有最终结果，用最后一次中间结果；连中间结果都没有则报 `No response from server`。
- 可选：录音时静音系统输出（`Mute audio while recording`），开始 / 完成 / 出错时播放提示音（`Sound effects`）。

## 5. UI

- **菜单栏**：SF Symbol `waveform`。录音时变红，识别中半透明。菜单项：
  - `Start Dictation` / `Stop Dictation`
  - 当前快捷键与触发方式、今日字数与连续天数（只读）
  - `Engine` 子菜单：Doubao IME (Free) / Doubao ASR
  - `Usage & Activity…`、`Settings…`、`Check for Updates…`、`About TinyKoe`、`Quit TinyKoe`
- **HUD**：屏幕底部居中，不抢焦点的 `NSPanel`。
  - 录音时：中间是音量波形，实时文字向上展开（超长时顶部渐隐，只显示末尾），带取消和完成按钮。
  - 状态胶囊：Finishing… / ✓ Pasted / Copied / 部分结果（橙色）/ 错误（红色）。松开时如果还没有任何识别文字，显示 `Finishing…` 占位。
- **设置窗口**：四个标签页，修改即生效。API Key 在停止输入 0.6 s 后或失去焦点时写入 Keychain，不是每个字都写。
  - 打开窗口和切换标签页时不自动聚焦任何输入框；点击空白处取消聚焦。
  - App 带一个隐藏的主菜单（Edit / Window），让输入框里的 ⌘C ⌘V ⌘A ⌘Z 和 ⌘W 生效。
  - **General**：Shortcut、Trigger Mode；Sound effects、Mute audio while recording、Press Return after paste、Launch at login；权限状态（Microphone / Accessibility / Screen Recording）
  - **Provider**：Engine；API Key（带显示/隐藏和 Test）；Send window context、Include screenshot、Hotwords
  - **Usage**：概览数字 + 热力图
  - **About**：版本、检查更新、GitHub

## 6. 用量热力图

- 只按天汇总，不存任何识别出来的文字：`{"2026-12-18": {"sessions": 32, "chars": 1240, "seconds": 410}}`
- 存在 `~/Library/Application Support/tinykoe/usage.json`，可在 Usage 页清空。
- 位于设置窗口的 Usage 页：53 周 × 7 天的格子，按**字数**分 5 档（非零天的四分位）。
- 概览：Today、Total、Speaking time、Streak；鼠标悬停格子显示当天明细。

## 7. 代码结构

```
TinyKoe/
├─ App/        main.swift, AppDelegate.swift
├─ Session/    SessionController.swift
├─ Audio/      Recorder.swift, SystemMuter.swift, SoundEffects.swift
├─ ASR/        ASRProvider.swift, Gzip.swift
│  ├─ DoubaoIME/  DoubaoIMEProvider.swift, Protobuf.swift, DeviceRegistry.swift, OpusEncoder.swift
│  └─ Doubao/     DoubaoProvider.swift, BinaryFrame.swift
├─ Context/    ContextCapture.swift, WindowScreenshot.swift
├─ Input/      Shortcut.swift, HotkeyMonitor.swift
├─ Output/     Paster.swift
├─ Usage/      UsageStore.swift
├─ UI/         StatusItemController.swift, HeatmapView.swift, HUDPanel.swift,
│              SettingsWindowController.swift, ShortcutField.swift
└─ Support/    Settings.swift, Keychain.swift, Permissions.swift, Log.swift, Updater.swift
```

## 8. 技术选型

| 需求 | 方案 |
|---|---|
| WebSocket | `URLSessionWebSocketTask` |
| Opus | `AVAudioConverter` → `kAudioFormatOpus`（系统自带） |
| gzip | 系统 zlib（`import zlib`） |
| protobuf | 手写编解码 |
| 录音 | `AVAudioEngine` 输入 tap → 16 kHz Int16 单声道 |
| 开机启动 | `SMAppService.mainApp` |
| 截图 | ScreenCaptureKit `SCScreenshotManager` |
| 自动更新 | Sparkle 2（EdDSA 签名，每天检查一次） |
