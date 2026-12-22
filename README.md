# MiRemoteHelper — 小米蓝牙语音遥控器 macOS AI 语音控制器

把一支几十块钱的**小米蓝牙语音遥控器（BLE HID, `VID 0x2717 / PID 0x32b8`）**改造成 macOS 上的**全能 AI 语音指令与桌面遥控器**：

- **零第三方依赖**：纯 Swift 原生单文件编译（仅调用 macOS `Cocoa / IOKit / ApplicationServices / Network / CoreAudio`），极低内存与 CPU 占用。
- **设备级精准映射**：底层通过 `hidutil` 仅针对小米遥控器（`VID 0x2717 / PID 0x32b8`）生效，**完全不影响 Mac 自带键盘与外接键盘**。
- **内置实时网页控制台**：打开 `http://127.0.0.1:18799/`（或点击菜单栏 `🎮 → 打开网页控制台…`）即可 1:1 可视化实时抓键、改键位、拖动鼠标手感滑块、查看权限与麦克风状态。

---

## 核心特性

1. **豆包输入法语音深度适配**：
   - 默认把**语音键**映射为**单击 `右 Option` 开始/结束录音**（也可在网页一键切回**长按 `Fn` 说话、松手结束**）；
   - **自动回焦输入框**：前台为 AI Agent（T3 / Codex / Antigravity 等）时，按下物理语音键自动记住并拉回真实 `AXTextArea` 输入框焦点，防止划屏/滚动后失焦吞字；
   - **剪贴板兜底自动粘贴**：结束说话后静默监测 3.5 秒，若豆包输入法因偶发失焦退回“仅复制剪贴板不直插”，自动聚焦并补发 `⌘V` 上屏。
2. **单手鼠标 + 翻页 + 切对话 + 切 Agent**：
   - **方向圆盘 + OK 键**：60Hz 平滑鼠标移动（起步精准、长按加速，网页提供 3 个实时滑块与预设）+ 鼠标左键点击；
   - **音量 `+ / −` 复用短按/长按**：**短按（< 0.28s）**切换左边栏上/下对话（自动适配 T3 `⌘⇧[/]` 与 Codex `⌘⌥[/]`），**长按（≥ 0.28s）**60Hz 平滑上下翻动正文；
   - **TV 键**：在常用 AI Agent 之间循环切换（带屏幕底部 HUD 提示）；
   - **菜单键**：一键采纳输入框灰色自动建议并发送（`Tab + Enter`）；
   - **返回键**：突破 macOS 键盘驱动 `0xE7` 上限，直接从 `IOHIDManager` 捕获 `0x7000000F1`，一键清空输入框（`⌘A + 退格`）；
   - **主页键（房子）**：原生隐藏/恢复全部窗口，一键切换干净桌面。
3. **远程桌面虚拟麦克风自动锁定（可选）**：
   - 配合 UU远程（`UU远程虚拟音频设备`）跨房间使用时，检测到虚拟麦在线即自动锁定为系统默认输入，防止被本机麦/iPhone 连续互通麦抢占；断开后自动恢复原麦克风。
4. **固定本地签名证书（免重复授权）**：
   - 附带 `scripts/create-local-cert.sh`，创建一次本地固定代码签名证书后，后续改代码重编升级均无需重复勾选 macOS「辅助功能」与「输入监控」权限。

---

## 默认 13 键位一览

| 遥控器按键 | 实测 HID 码 | 默认功能 |
| :--- | :--- | :--- |
| **语音键（右上）** | `0x70000003E` | 豆包语音输入（单击 `右 Option` 开/关，网页可切长按 `Fn`） |
| **电源键（左上）** | `0x700000066` | 回车发送（`Enter`） |
| **方向 上 / 下 / 左 / 右** | `0x700000052/51/50/4F` | 鼠标平滑移动（默认 `2.2 / 12 / 27`，网页滑块实时调） |
| **中间确认键（OK）** | `0x700000028` | 鼠标左键点击 |
| **音量 `+ / −`** | `0x700000080/81` | **短按**：切换左边栏上/下对话；**长按**：平滑上下翻动正文 |
| **TV 键（右下）** | `0x700000035` | 循环切换 AI Agent（可在 `config.json` 自定义列表） |
| **菜单键（`≡`）** | `0x700000065` | **短按**：一键采纳自动提示并发送（`Tab + Enter`）；**长按**：静默截屏并自动粘贴到当前/最近 Agent（截图同时保留在剪贴板） |
| **返回键（`<`）** | `0x7000000F1` | **短按**：单独粘贴（`⌘V`，切换其他 Agent 后直接贴图/贴字）；**长按**：全部清空（文字 + 图片附件一起移除） |
| **主页键（房子）** | `0x70000004A` | 显示桌面 / 再按恢复窗口 |

---

## 快速开始

### 1. 配对小米蓝牙语音遥控器
1. 同时按住小米遥控器的 **主页键 + 菜单键** 几秒直到指示灯闪烁进入配对模式；
2. 在 macOS `系统设置 → 蓝牙` 中连接「小米蓝牙语音遥控器」。

### 2. （推荐）创建本地固定签名证书，避免重编后反复授权
```bash
chmod +x scripts/create-local-cert.sh build.sh
./scripts/create-local-cert.sh
```

### 3. 编译并安装到 `/Applications/MiRemoteHelper.app`
```bash
./build.sh
open /Applications/MiRemoteHelper.app --args --open-ui
```

### 4. 授予系统权限（仅首次需要）
在自动打开的网页控制台 **http://127.0.0.1:18799/** 右上角点击黄色状态灯，分别在以下两项中勾选 `/Applications/MiRemoteHelper.app`：
- `系统设置 → 隐私与安全性 → 输入监控`（用于读取原始 HID 按键与 `0x7000000F1` 返回键）
- `系统设置 → 隐私与安全性 → 辅助功能`（用于鼠标控制、自动回焦、滚动与快捷组合键）

### 5. 配置开机自启（LaunchAgent）
```bash
cp launchd/me.ddyy.mi-remote-helper.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/me.ddyy.mi-remote-helper.plist
```

---

## 自定义配置

- 配置文件查找优先级：
  1. 环境变量 `MI_REMOTE_DIR` 下的 `config.json`
  2. `~/Projects/mi-remote/config.json`（存在时）
  3. `~/Library/Application Support/MiRemoteHelper/config.json`（默认自动生成）
- **自定义切换的 Agent / 应用列表**：编辑 `config.json` 中的 `agents` 数组，填入任意 macOS App 的名称与 `bundleId`（可用 `osascript -e 'id of app "Cursor"'` 获取）。
- **关闭 UU远程虚拟麦自动锁定**：将 `config.json` 中的 `"lockUURemoteMic"` 设为 `false`。
- **其他批次小米遥控器**：在网页控制台切到「1. 按键标定模式」，点左侧遥控器图上的按键再按实体键，即可自动抓码保存。

---

## 常用维护命令

```bash
# 查看后台自启服务状态
launchctl print gui/$(id -u)/me.ddyy.mi-remote-helper | grep -E "state =|pid ="

# 重启服务
launchctl kickstart -k gui/$(id -u)/me.ddyy.mi-remote-helper

# 停用开机自启
launchctl bootout gui/$(id -u)/me.ddyy.mi-remote-helper
```

## License

[MIT](./LICENSE)
