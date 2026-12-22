# 小米蓝牙语音遥控器 · Mac AI 语音遥控器（MiRemoteHelper）

- **设备**：小米蓝牙语音遥控器（`VID 0x2717 / PID 0x32b8`）
- **安装路径**：`/Applications/MiRemoteHelper.app`（使用本机固定证书 `MiRemoteHelper Local Sign` 签名，后续重编升级无需重复授权 TCC）
- **开机自启**：`~/Library/LaunchAgents/me.ddyy.mi-remote-helper.plist`（`RunAtLoad + KeepAlive`）
- **自动回焦与兜底粘贴**：前台为 T3 / Codex / Antigravity 时，无论使用「单击右 Option」还是「长按 Fn」，都会自动检查并拉回底部输入框焦点；若豆包输入法回退到仅复制剪贴板，3.5 秒内自动补发 `⌘V` 上屏
- **配置文件**：`/Users/baggio/Projects/mi-remote/config.json`
- **网页控制台**：`http://127.0.0.1:18799/`（也可点顶部菜单栏 `🎮 → 打开网页控制台…`）

## 已固化键位（13 键全覆盖）

| 遥控器按键 | HID 键码 | 功能 |
| :--- | :--- | :--- |
| 语音键（右上） | `0x70000003E` | 豆包语音输入（单击 `右 Option` 开始/结束，网页可随时切回长按 `Fn`） |
| 电源键（左上） | `0x700000066` | 回车发送（`Enter`） |
| 方向 上 / 下 / 左 / 右 | `0x700000052/51/50/4F` | 鼠标平滑移动（默认 `2.2 / 12 / 27`，网页滑块可实时调） |
| 中间确认键（OK） | `0x700000028` | 鼠标左键点击 |
| TV 键（右下） | `0x700000035` | 循环切换 Agent：`T3 (Token4Me) → Codex → Antigravity` |
| 主页键（房子） | `0x70000004A` | 显示/恢复桌面（原生 `CoreDockSendNotification`） |
| 菜单键（`≡`） | `0x700000065` | 一键采纳自动提示并发送（`Tab + Enter`） |
| 返回键（`<`） | `0x7000000F1` | 一键清空输入框（`⌘A + 退格`） |
| 音量 `+ / −` | `0x700000080/81` | **短按**：切换左边栏上/下对话（T3 `⌘⇧[/]`，Codex `⌘⌥[/]`）；**长按**：平滑上下翻动正文 |

## 常用维护命令

```bash
# 查看运行状态
launchctl print gui/$(id -u)/me.ddyy.mi-remote-helper | grep -E "state =|pid ="

# 重启服务（不重编，不影响权限）
launchctl kickstart -k gui/$(id -u)/me.ddyy.mi-remote-helper

# 停用开机自启
launchctl bootout gui/$(id -u)/me.ddyy.mi-remote-helper
```
