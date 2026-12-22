import Cocoa
import IOKit
import IOKit.hid
import ApplicationServices
import Network
import CoreAudio

// MARK: - Config Models

struct AgentTarget: Codable {
    var name: String
    var bundleId: String
}

struct ButtonBinding: Codable {
    var id: String
    var label: String
    var hidSrc: String // e.g. "0x700000052" or ""
    var action: String // doubao_fn, doubao_ropt, mouse_up/down/left/right, left_click, enter, escape, agent_next, agent_prev, doubao_polish, undo, clear_input, keep, disable
}

struct RemoteConfig: Codable {
    var vendorId: Int
    var productId: Int
    var bindings: [ButtonBinding]
    var agents: [AgentTarget]
    var mouseBaseSpeed: Double
    var mouseMaxSpeed: Double
    var mouseAccelPerSec: Double
    var lockUURemoteMic: Bool?
}

func defaultConfig() -> RemoteConfig {
    return RemoteConfig(
        vendorId: 0x2717,
        productId: 0x32b8,
        bindings: [
            ButtonBinding(id: "power",    label: "电源键",     hidSrc: "", action: "agent_next"),
            ButtonBinding(id: "voice",    label: "语音键",     hidSrc: "", action: "doubao_fn"),
            ButtonBinding(id: "up",       label: "方向 上",    hidSrc: "", action: "mouse_up"),
            ButtonBinding(id: "down",     label: "方向 下",    hidSrc: "", action: "mouse_down"),
            ButtonBinding(id: "left",     label: "方向 左",    hidSrc: "", action: "mouse_left"),
            ButtonBinding(id: "right",    label: "方向 右",    hidSrc: "", action: "mouse_right"),
            ButtonBinding(id: "ok",       label: "中间确认键", hidSrc: "", action: "left_click"),
            ButtonBinding(id: "back",     label: "返回键",     hidSrc: "", action: "escape"),
            ButtonBinding(id: "home",     label: "主页键",     hidSrc: "", action: "enter"),
            ButtonBinding(id: "menu",     label: "菜单键",     hidSrc: "", action: "doubao_polish"),
            ButtonBinding(id: "vol_up",   label: "音量 +",     hidSrc: "", action: "keep"),
            ButtonBinding(id: "vol_down", label: "音量 −",     hidSrc: "", action: "keep"),
            ButtonBinding(id: "tv",       label: "TV 键",      hidSrc: "", action: "agent_prev")
        ],
        agents: [
            AgentTarget(name: "T3 (Token4Me)", bundleId: "com.tk4me.workbench"),
            AgentTarget(name: "Codex",         bundleId: "com.openai.codex"),
            AgentTarget(name: "Antigravity",   bundleId: "com.google.antigravity")
        ],
        mouseBaseSpeed: 7.0,
        mouseMaxSpeed: 26.0,
        mouseAccelPerSec: 32.0,
        lockUURemoteMic: true
    )
}

// Available high F-key slots (USB HID 0x07 -> macOS virtual keyCode)
let fkeySlots: [(hidDst: UInt64, keyCode: Int64)] = [
    (0x700000068, 105), // F13
    (0x700000069, 107), // F14
    (0x70000006A, 113), // F15
    (0x70000006B, 106), // F16
    (0x70000006C, 64),  // F17
    (0x70000006D, 79),  // F18
    (0x70000006E, 80),  // F19
    (0x70000006F, 90),  // F20
    (0x700000081, 122), // fallback unused slots if >8 tap actions
]

func resolveBaseDir() -> String {
    if let env = ProcessInfo.processInfo.environment["MI_REMOTE_DIR"], !env.isEmpty {
        return env
    }
    let home = NSHomeDirectory()
    let devDir = "\(home)/Projects/mi-remote"
    if FileManager.default.fileExists(atPath: "\(devDir)/config.json") {
        return devDir
    }
    let appSupport = "\(home)/Library/Application Support/MiRemoteHelper"
    try? FileManager.default.createDirectory(atPath: appSupport, withIntermediateDirectories: true)
    return appSupport
}

let baseDir = resolveBaseDir()
let configPath = "\(baseDir)/config.json"
let webIndexPath: String = {
    let local = "\(baseDir)/web/index.html"
    if FileManager.default.fileExists(atPath: local) { return local }
    if let res = Bundle.main.resourcePath {
        let bundled = "\(res)/web/index.html"
        if FileManager.default.fileExists(atPath: bundled) { return bundled }
    }
    return local
}()
let serverPort: UInt16 = 18799

func parseHex(_ s: String) -> UInt64? {
    let clean = s.trimmingCharacters(in: .whitespacesAndNewlines)
    if clean.isEmpty { return nil }
    if clean.hasPrefix("0x") || clean.hasPrefix("0X") {
        return UInt64(clean.dropFirst(2), radix: 16)
    }
    return UInt64(clean)
}

// MARK: - Floating HUD Toast

class ToastHUD {
    static let shared = ToastHUD()
    private var panel: NSPanel?
    private var label: NSTextField?
    private var hideTimer: Timer?

    func show(_ text: String, duration: TimeInterval = 1.4) {
        DispatchQueue.main.async {
            if self.panel == nil {
                let p = NSPanel(
                    contentRect: NSRect(x: 0, y: 0, width: 280, height: 54),
                    styleMask: [.nonactivatingPanel, .borderless],
                    backing: .buffered,
                    defer: false
                )
                p.level = .floating
                p.isOpaque = false
                p.backgroundColor = .clear
                p.ignoresMouseEvents = true
                p.collectionBehavior = [.canJoinAllSpaces, .transient]

                let v = NSVisualEffectView(frame: p.contentView!.bounds)
                v.autoresizingMask = [.width, .height]
                v.material = .hudWindow
                v.state = .active
                v.wantsLayer = true
                v.layer?.cornerRadius = 14
                v.layer?.masksToBounds = true
                p.contentView?.addSubview(v)

                let tf = NSTextField(labelWithString: "")
                tf.font = NSFont.systemFont(ofSize: 18, weight: .semibold)
                tf.textColor = .white
                tf.alignment = .center
                tf.frame = NSRect(x: 16, y: 14, width: 248, height: 26)
                tf.autoresizingMask = [.width, .minYMargin, .maxYMargin]
                v.addSubview(tf)

                self.panel = p
                self.label = tf
            }

            self.label?.stringValue = text
            if let screen = NSScreen.main, let p = self.panel {
                let f = screen.visibleFrame
                let w: CGFloat = max(240, min(420, CGFloat(text.count) * 16 + 64))
                p.setFrame(NSRect(x: f.midX - w/2, y: f.minY + 90, width: w, height: 54), display: true)
                p.orderFrontRegardless()
            }

            self.hideTimer?.invalidate()
            self.hideTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { _ in
                self.panel?.orderOut(nil)
            }
        }
    }
}

// MARK: - Local HTTP + SSE Server

class LocalWebServer {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "mi-remote.web")
    private var sseClients: [ObjectIdentifier: NWConnection] = [:]
    weak var controller: MiRemoteApp?

    func start() {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: serverPort)!)
        do {
            let l = try NWListener(using: params)
            l.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            l.start(queue: queue)
            self.listener = l
        } catch {
            NSLog("LocalWebServer start error: \(error)")
        }
    }

    func broadcastSSE(_ event: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: event),
              let json = String(data: data, encoding: .utf8) else { return }
        let msg = "data: \(json)\n\n".data(using: .utf8)!
        queue.async {
            for (id, conn) in self.sseClients {
                conn.send(content: msg, completion: .contentProcessed { err in
                    if err != nil {
                        self.sseClients.removeValue(forKey: id)
                        conn.cancel()
                    }
                })
            }
        }
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        receiveHTTP(conn, buffer: Data())
    }

    private func receiveHTTP(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if error != nil { conn.cancel(); return }
            var buf = buffer
            if let data = data { buf.append(data) }

            if let headerRange = buf.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = buf.subdata(in: 0..<headerRange.lowerBound)
                let bodyData = buf.subdata(in: headerRange.upperBound..<buf.count)
                let headerStr = String(data: headerData, encoding: .utf8) ?? ""
                let lines = headerStr.components(separatedBy: "\r\n")
                let firstLine = lines.first?.components(separatedBy: " ") ?? []
                let method = firstLine.count > 0 ? firstLine[0] : "GET"
                let path = firstLine.count > 1 ? firstLine[1] : "/"

                var contentLength = 0
                for line in lines.dropFirst() {
                    let lower = line.lowercased()
                    if lower.hasPrefix("content-length:") {
                        contentLength = Int(lower.replacingOccurrences(of: "content-length:", with: "").trimmingCharacters(in: .whitespaces)) ?? 0
                    }
                }

                if bodyData.count < contentLength && !isComplete {
                    self.receiveHTTP(conn, buffer: buf)
                    return
                }
                self.route(conn: conn, method: method, path: path, body: bodyData)
            } else if !isComplete {
                self.receiveHTTP(conn, buffer: buf)
            } else {
                conn.cancel()
            }
        }
    }

    private func sendResponse(_ conn: NWConnection, status: String = "200 OK", contentType: String = "application/json; charset=utf-8", body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        var resp = Data(header.utf8)
        resp.append(body)
        conn.send(content: resp, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    private func route(conn: NWConnection, method: String, path: String, body: Data) {
        if method == "GET" && (path == "/" || path.hasPrefix("/?")) {
            if let html = FileManager.default.contents(atPath: webIndexPath) {
                sendResponse(conn, contentType: "text/html; charset=utf-8", body: html)
            } else {
                sendResponse(conn, status: "404 Not Found", contentType: "text/plain", body: Data("index.html missing".utf8))
            }
            return
        }

        if method == "GET" && path == "/events" {
            let header = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: keep-alive\r\n\r\n"
            let id = ObjectIdentifier(conn)
            self.sseClients[id] = conn
            conn.stateUpdateHandler = { [weak self] state in
                if case .cancelled = state { self?.sseClients.removeValue(forKey: id) }
                if case .failed = state { self?.sseClients.removeValue(forKey: id) }
            }
            conn.send(content: Data(header.utf8), completion: .contentProcessed { _ in
                if let ctrl = self.controller {
                    DispatchQueue.main.async {
                        self.broadcastSSE(["type": "state", "state": ctrl.stateDict()])
                    }
                }
            })
            return
        }

        guard let ctrl = self.controller else {
            sendResponse(conn, status: "500 Internal Server Error", body: Data("{}".utf8))
            return
        }

        if method == "GET" && path == "/api/state" {
            DispatchQueue.main.async {
                let data = (try? JSONSerialization.data(withJSONObject: ctrl.stateDict())) ?? Data("{}".utf8)
                self.sendResponse(conn, body: data)
            }
            return
        }

        if method == "GET" && path == "/api/debug-focus" {
            DispatchQueue.main.async {
                let data = (try? JSONSerialization.data(withJSONObject: ctrl.debugFocusDict())) ?? Data("{}".utf8)
                self.sendResponse(conn, body: data)
            }
            return
        }

        if method == "GET" && path == "/api/debug-composer" {
            DispatchQueue.main.async {
                let data = (try? JSONSerialization.data(withJSONObject: ctrl.debugComposerNodes())) ?? Data("{}".utf8)
                self.sendResponse(conn, body: data)
            }
            return
        }

        if method == "POST" && path == "/api/test-clear" {
            DispatchQueue.main.async {
                ctrl.sendClearInput()
                self.sendResponse(conn, body: Data("{\"ok\":true}".utf8))
            }
            return
        }

        if method == "POST" && path == "/api/test-paste" {
            DispatchQueue.main.async {
                ctrl.pasteIntoCurrentInput()
                self.sendResponse(conn, body: Data("{\"ok\":true}".utf8))
            }
            return
        }

        if method == "POST" && path == "/api/mode" {
            if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let mode = obj["mode"] as? String {
                DispatchQueue.main.async {
                    ctrl.setMode(mode)
                    let data = (try? JSONSerialization.data(withJSONObject: ctrl.stateDict())) ?? Data("{}".utf8)
                    self.sendResponse(conn, body: data)
                }
                return
            }
        }

        if method == "POST" && path == "/api/config" {
            if let decoded = try? JSONDecoder().decode(RemoteConfig.self, from: body) {
                DispatchQueue.main.async {
                    ctrl.updateConfig(decoded)
                    let data = (try? JSONSerialization.data(withJSONObject: ctrl.stateDict())) ?? Data("{}".utf8)
                    self.sendResponse(conn, body: data)
                }
                return
            } else {
                sendResponse(conn, status: "400 Bad Request", body: Data("{\"error\":\"invalid config\"}".utf8))
                return
            }
        }

        if method == "POST" && path == "/api/open-privacy" {
            if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let pane = obj["pane"] as? String {
                DispatchQueue.main.async {
                    let urlStr = (pane == "accessibility")
                        ? "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
                        : "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
                    if let url = URL(string: urlStr) {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            sendResponse(conn, body: Data("{\"ok\":true}".utf8))
            return
        }

        if method == "POST" && path == "/api/test-agent" {
            if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let delta = obj["delta"] as? Int {
                DispatchQueue.main.async { ctrl.switchAgent(delta: delta) }
            }
            sendResponse(conn, body: Data("{\"ok\":true}".utf8))
            return
        }

        sendResponse(conn, status: "404 Not Found", body: Data("{\"error\":\"not found\"}".utf8))
    }
}

// MARK: - Main Controller

class MiRemoteApp: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var statusMenuItem: NSMenuItem!
    var modeMenuItem: NSMenuItem!
    var config: RemoteConfig = defaultConfig()
    var mode: String = "calibrate" // "calibrate" or "active"

    let webServer = LocalWebServer()
    var hidManager: IOHIDManager?
    var connectedDevices: Set<IOHIDDevice> = []
    var reportBuffers: [IOHIDDevice: UnsafeMutablePointer<UInt8>] = [:]

    var eventTap: CFMachPort?
    var activeKeyCodeToAction: [Int64: String] = [:]
    var heldDirs: Set<String> = []
    var dirHoldStart: Date?
    var mouseTimer: Timer?
    var lastAgentIndex: Int = -1
    var permPollTimer: Timer?
    var lastFnDown: Bool = false
    var lastROptDown: Bool = false
    var rOptUsedAsCombo: Bool = false
    var pasteWatchTimer: Timer?
    var pasteWatchBaselineCC: Int = 0
    var pasteWatchDeadline: Date?
    var cachedTextAreaByBundle: [String: AXUIElement] = [:]
    var cachedTextAreaCenterByBundle: [String: CGPoint] = [:]
    var desktopHiddenApps: [pid_t] = []
    var desktopPrevFrontApp: pid_t?
    var prevNonUUMicId: AudioDeviceID?
    var uuMicCurrentlyLocked: Bool = false
    var volHeldAction: String?
    var volHoldTimer: Timer?
    var volScrollTimer: Timer?
    var volScrollStart: Date?
    var volDidScroll: Bool = false
    var holdTimersByAction: [String: Timer] = [:]
    var holdFiredByAction: [String: Bool] = [:]
    var lastActiveAgentBundleId: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        loadConfig()
        // If at least one binding already has a captured hidSrc and not explicitly --calibrate, start active
        let hasCaptured = config.bindings.contains { !$0.hidSrc.isEmpty }
        if hasCaptured && !CommandLine.arguments.contains("--calibrate") {
            mode = "active"
        } else {
            mode = "calibrate"
        }

        setupStatusBar()
        webServer.controller = self
        webServer.start()

        setupHIDManager()
        setupEventTap()
        setupMouseTimer()
        applyModeSideEffects()
        setupWakeObserver()

        // Track last active Agent so screenshot-and-paste knows which Agent to return to
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self = self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bid = app.bundleIdentifier,
                  self.config.agents.contains(where: { $0.bundleId == bid }) else { return }
            self.lastActiveAgentBundleId = bid
        }
        if let frontBid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           config.agents.contains(where: { $0.bundleId == frontBid }) {
            lastActiveAgentBundleId = frontBid
        }

        // Poll permission changes and enforce UURemote mic lock every 2s
        permPollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if self.eventTap == nil && AXIsProcessTrusted() {
                self.setupEventTap()
            }
            if self.hidManager == nil && IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted {
                self.setupHIDManager()
            }
            self.enforceUURemoteMicIfNeeded()
            self.webServer.broadcastSSE(["type": "state", "state": self.stateDict()])
        }
        enforceUURemoteMicIfNeeded()

        if CommandLine.arguments.contains("--open-ui") {
            openWebUI()
        }
    }

    func loadConfig() {
        if let data = FileManager.default.contents(atPath: configPath),
           let decoded = try? JSONDecoder().decode(RemoteConfig.self, from: data) {
            config = decoded
        } else {
            config = defaultConfig()
            saveConfigToDisk()
        }
    }

    func saveConfigToDisk() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(config) {
            try? data.write(to: URL(fileURLWithPath: configPath))
        }
    }

    func updateConfig(_ newCfg: RemoteConfig) {
        config = newCfg
        saveConfigToDisk()
        applyModeSideEffects()
        webServer.broadcastSSE(["type": "state", "state": stateDict()])
    }

    func setMode(_ newMode: String) {
        mode = (newMode == "active") ? "active" : "calibrate"
        modeMenuItem?.title = (mode == "active") ? "当前模式：工作模式 ✓" : "当前模式：按键标定模式"
        applyModeSideEffects()
        webServer.broadcastSSE(["type": "state", "state": stateDict()])
    }

    func stateDict() -> [String: Any] {
        let cfgObj = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(config))) ?? [:]
        return [
            "connected": !connectedDevices.isEmpty,
            "inputMonitoring": IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted,
            "accessibility": AXIsProcessTrusted(),
            "mode": mode,
            "currentMic": currentDefaultInputDeviceName(),
            "uuMicLocked": uuMicCurrentlyLocked,
            "config": cfgObj
        ]
    }

    func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "🎮"
        let menu = NSMenu()
        statusMenuItem = NSMenuItem(title: "小米遥控器：等待连接…", action: nil, keyEquivalent: "")
        menu.addItem(statusMenuItem)
        modeMenuItem = NSMenuItem(title: mode == "active" ? "当前模式：工作模式 ✓" : "当前模式：按键标定模式", action: nil, keyEquivalent: "")
        menu.addItem(modeMenuItem)
        menu.addItem(.separator())

        let uiItem = NSMenuItem(title: "打开网页控制台…", action: #selector(openWebUI), keyEquivalent: "o")
        uiItem.target = self
        menu.addItem(uiItem)

        let quitItem = NSMenuItem(title: "退出 MiRemoteHelper", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        statusItem.menu = menu
    }

    @objc func openWebUI() {
        if let url = URL(string: "http://127.0.0.1:\(serverPort)/") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func quitApp() {
        clearHidutilMapping()
        NSApp.terminate(nil)
    }

    func setupWakeObserver() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                self?.applyModeSideEffects()
            }
        }
    }

    // MARK: - hidutil Per-Device Mapping

    func applyModeSideEffects() {
        heldDirs.removeAll()
        dirHoldStart = nil
        if mode == "calibrate" {
            activeKeyCodeToAction = [:]
            // Keep Power key (0x700000066) blocked from sleeping the Mac even in calibrate mode
            runHidutil(pairs: [["HIDKeyboardModifierMappingSrc": 0x700000066, "HIDKeyboardModifierMappingDst": 0x70000006C]])
            return
        }

        var pairs: [[String: UInt64]] = []
        var tapMap: [Int64: String] = [:]
        var slotIdx = 0

        for b in config.bindings {
            guard let src = parseHex(b.hidSrc) else { continue }
            switch b.action {
            case "doubao_fn":
                pairs.append(["HIDKeyboardModifierMappingSrc": src, "HIDKeyboardModifierMappingDst": 0xFF00000003])
            case "doubao_ropt":
                pairs.append(["HIDKeyboardModifierMappingSrc": src, "HIDKeyboardModifierMappingDst": 0x7000000E6])
            case "enter":
                pairs.append(["HIDKeyboardModifierMappingSrc": src, "HIDKeyboardModifierMappingDst": 0x700000028])
            case "escape":
                pairs.append(["HIDKeyboardModifierMappingSrc": src, "HIDKeyboardModifierMappingDst": 0x700000029])
            case "tab":
                pairs.append(["HIDKeyboardModifierMappingSrc": src, "HIDKeyboardModifierMappingDst": 0x70000002B])
            case "vol_up":
                pairs.append(["HIDKeyboardModifierMappingSrc": src, "HIDKeyboardModifierMappingDst": 0xC000000E9])
            case "vol_down":
                pairs.append(["HIDKeyboardModifierMappingSrc": src, "HIDKeyboardModifierMappingDst": 0xC000000EA])
            case "disable":
                pairs.append(["HIDKeyboardModifierMappingSrc": src, "HIDKeyboardModifierMappingDst": 0x700000000])
            case "keep":
                break
            case "mouse_up", "mouse_down", "mouse_left", "mouse_right", "left_click":
                // Hold-sensitive mouse actions use F13..F17 via CGEventTap
                if slotIdx < fkeySlots.count {
                    let slot = fkeySlots[slotIdx]
                    slotIdx += 1
                    pairs.append(["HIDKeyboardModifierMappingSrc": src, "HIDKeyboardModifierMappingDst": slot.hidDst])
                    tapMap[slot.keyCode] = b.action
                }
            default:
                // All one-shot actions (show_desktop, thread_prev/next, tab_enter, agent_next/prev, clear_input, etc.)
                // are executed directly in onInputValue; swallow raw key via hidutil (for usages <= 0xE7).
                if src <= 0x7000000E7 {
                    pairs.append(["HIDKeyboardModifierMappingSrc": src, "HIDKeyboardModifierMappingDst": 0x700000000])
                }
            }
        }

        activeKeyCodeToAction = tapMap
        runHidutil(pairs: pairs)
    }

    func clearHidutilMapping() {
        runHidutil(pairs: [])
    }

    func runHidutil(pairs: [[String: UInt64]]) {
        let matchDict: [String: Any] = ["VendorID": config.vendorId, "ProductID": config.productId]
        let propDict: [String: Any] = ["UserKeyMapping": pairs]
        guard let matchData = try? JSONSerialization.data(withJSONObject: matchDict),
              let propData = try? JSONSerialization.data(withJSONObject: propDict),
              let matchStr = String(data: matchData, encoding: .utf8),
              let propStr = String(data: propData, encoding: .utf8) else { return }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        proc.arguments = ["property", "--matching", matchStr, "--set", propStr]
        try? proc.run()
    }

    // MARK: - IOHIDManager

    func setupHIDManager() {
        if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted {
            IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        }
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [String: Any] = [
            kIOHIDVendorIDKey as String: config.vendorId,
            kIOHIDProductIDKey as String: config.productId
        ]
        IOHIDManagerSetDeviceMatching(mgr, match as CFDictionary)
        let ctx = Unmanaged.passUnretained(self).toOpaque()

        IOHIDManagerRegisterDeviceMatchingCallback(mgr, { context, _, _, device in
            guard let context = context else { return }
            Unmanaged<MiRemoteApp>.fromOpaque(context).takeUnretainedValue().onDeviceConnected(device)
        }, ctx)

        IOHIDManagerRegisterDeviceRemovalCallback(mgr, { context, _, _, device in
            guard let context = context else { return }
            Unmanaged<MiRemoteApp>.fromOpaque(context).takeUnretainedValue().onDeviceRemoved(device)
        }, ctx)

        IOHIDManagerRegisterInputValueCallback(mgr, { context, _, _, value in
            guard let context = context else { return }
            Unmanaged<MiRemoteApp>.fromOpaque(context).takeUnretainedValue().onInputValue(value)
        }, ctx)

        IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let ret = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        if ret == kIOReturnSuccess {
            hidManager = mgr
        }
    }

    func onDeviceConnected(_ device: IOHIDDevice) {
        connectedDevices.insert(device)
        DispatchQueue.main.async {
            self.statusMenuItem.title = "小米遥控器：已连接 ✓"
            self.webServer.broadcastSSE(["type": "state", "state": self.stateDict()])
            if self.mode == "active" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.applyModeSideEffects() }
            }
        }
    }

    func onDeviceRemoved(_ device: IOHIDDevice) {
        connectedDevices.remove(device)
        if let buf = reportBuffers.removeValue(forKey: device) { buf.deallocate() }
        DispatchQueue.main.async {
            self.statusMenuItem.title = self.connectedDevices.isEmpty ? "小米遥控器：未连接" : "小米遥控器：已连接 ✓"
            self.webServer.broadcastSSE(["type": "state", "state": self.stateDict()])
        }
    }

    func onInputValue(_ value: IOHIDValue) {
        let elem = IOHIDValueGetElement(value)
        let page = IOHIDElementGetUsagePage(elem)
        let usage = IOHIDElementGetUsage(elem)
        let intVal = IOHIDValueGetIntegerValue(value)
        if page == 0 || usage == 0 || usage == 0xffffffff || page == 0xFF00 { return }
        let hidCode = (UInt64(page) << 32) | UInt64(usage)
        let hidStr = String(format: "0x%llX", hidCode)
        let matched = config.bindings.first { $0.hidSrc.caseInsensitiveCompare(hidStr) == .orderedSame }
        webServer.broadcastSSE([
            "type": "key",
            "state": intVal != 0 ? "down" : "up",
            "page": String(format: "0x%X", page),
            "usage": String(format: "0x%X", usage),
            "hid": hidStr,
            "buttonId": matched?.id ?? "",
            "buttonLabel": matched?.label ?? "",
            "action": matched?.action ?? ""
        ])

        // Directly trigger auto-focus / clipboard fallback watcher when physical Xiaomi Voice button is pressed/released
        if mode == "active", let action = matched?.action,
           (action == "doubao_ropt" || action == "doubao_fn") {
            if intVal != 0 {
                DispatchQueue.main.async {
                    self.cancelPasteWatcher()
                    self.ensureAgentInputFocused()
                }
            } else {
                DispatchQueue.main.async {
                    self.startClipboardFallbackWatcher()
                }
            }
        }

        // Short-press vs long-press for thread_prev / thread_next (Vol+/Vol-):
        // Short tap (<0.28s) = switch sidebar thread; Hold (>=0.28s) = smooth scroll chat body up/down
        if mode == "active", let action = matched?.action,
           (action == "thread_prev" || action == "thread_next") {
            let isDown = (intVal != 0)
            DispatchQueue.main.async {
                self.handleThreadOrScrollButton(action: action, isDown: isDown)
            }
            return
        }

        // Short-press vs long-press for Menu (tab_enter -> long: screenshot & paste) and Back (clear_input -> long: paste)
        if mode == "active", let action = matched?.action,
           (action == "tab_enter" || action == "clear_input") {
            let isDown = (intVal != 0)
            DispatchQueue.main.async {
                self.handleDualPressAction(action: action, isDown: isDown)
            }
            return
        }

        // Directly execute all one-shot actions from raw IOHIDManager (zero F-key slot limit, zero macOS swallow)
        if mode == "active", intVal != 0, let action = matched?.action {
            switch action {
            case "undo", "doubao_polish",
                 "agent_next", "agent_prev", "show_desktop":
                DispatchQueue.main.async {
                    self.executeDirectAction(action)
                }
            default:
                break
            }
        }
    }

    func executeDirectAction(_ action: String) {
        switch action {
        case "clear_input":   sendClearInput()
        case "undo":          sendCmdKey(keyCode: 6)
        case "escape":        sendPlainKey(keyCode: 53)
        case "enter":         sendPlainKey(keyCode: 36)
        case "tab":           sendPlainKey(keyCode: 48)
        case "tab_enter":     sendTabEnter()
        case "doubao_polish": sendOptionTilde()
        case "agent_next":    switchAgent(delta: 1)
        case "agent_prev":    switchAgent(delta: -1)
        case "show_desktop":  triggerShowDesktop()
        case "thread_prev":   switchThread(next: false)
        case "thread_next":   switchThread(next: true)
        default: break
        }
    }

    // MARK: - CGEventTap

    func setupEventTap() {
        let mask = (1 << CGEventType.keyDown.rawValue)
                 | (1 << CGEventType.keyUp.rawValue)
                 | (1 << CGEventType.flagsChanged.rawValue)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
                return Unmanaged<MiRemoteApp>.fromOpaque(refcon).takeUnretainedValue().handleCGEvent(type: type, event: event)
            },
            userInfo: ctx
        ) else { return }
        eventTap = tap
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func handleCGEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard mode == "active" else { return Unmanaged.passUnretained(event) }

        if type == .flagsChanged {
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let fnNow = event.flags.contains(.maskSecondaryFn)
            if fnNow && !lastFnDown {
                DispatchQueue.main.async {
                    self.cancelPasteWatcher()
                    self.ensureAgentInputFocused()
                }
            } else if !fnNow && lastFnDown {
                DispatchQueue.main.async {
                    self.startClipboardFallbackWatcher()
                }
            }

            // Also support DoubaoIme tap-to-toggle Right Option (keyCode 61)
            if keyCode == 61 {
                let optNow = event.flags.contains(.maskAlternate)
                let cleanMods = !event.flags.contains(.maskCommand)
                             && !event.flags.contains(.maskControl)
                             && !event.flags.contains(.maskShift)
                if optNow && !lastROptDown && cleanMods {
                    rOptUsedAsCombo = false
                    DispatchQueue.main.async {
                        self.cancelPasteWatcher()
                        self.ensureAgentInputFocused()
                    }
                } else if !optNow && lastROptDown {
                    let wasCombo = rOptUsedAsCombo
                    rOptUsedAsCombo = false
                    if !wasCombo {
                        DispatchQueue.main.async {
                            self.startClipboardFallbackWatcher()
                        }
                    }
                }
                lastROptDown = optNow
            }

            // Cancel watcher if user presses Cmd (e.g. manual Cmd+C / Cmd+V)
            if event.flags.contains(.maskCommand) {
                DispatchQueue.main.async { self.cancelPasteWatcher() }
            }
            lastFnDown = fnNow
            return Unmanaged.passUnretained(event)
        }

        if lastROptDown && type == .keyDown {
            rOptUsedAsCombo = true
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard let action = activeKeyCodeToAction[keyCode] else {
            return Unmanaged.passUnretained(event)
        }

        let isDown = (type == .keyDown)
        let isAutoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        switch action {
        case "mouse_up", "mouse_down", "mouse_left", "mouse_right":
            if isDown {
                if heldDirs.isEmpty { dirHoldStart = Date() }
                heldDirs.insert(action)
            } else {
                heldDirs.remove(action)
                if heldDirs.isEmpty { dirHoldStart = nil }
            }
            return nil
        case "agent_next":
            if isDown && !isAutoRepeat { switchAgent(delta: 1) }
            return nil
        case "agent_prev":
            if isDown && !isAutoRepeat { switchAgent(delta: -1) }
            return nil
        case "doubao_polish":
            if isDown && !isAutoRepeat { sendOptionTilde() }
            return nil
        case "left_click":
            if isDown && !isAutoRepeat { sendMouseClick(down: true) }
            else if !isDown { sendMouseClick(down: false) }
            return nil
        case "undo":
            if isDown && !isAutoRepeat { sendCmdKey(keyCode: 6) }
            return nil
        case "clear_input":
            if isDown && !isAutoRepeat { sendClearInput() }
            return nil
        case "tab_enter":
            if isDown && !isAutoRepeat { sendTabEnter() }
            return nil
        case "show_desktop":
            if isDown && !isAutoRepeat { triggerShowDesktop() }
            return nil
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    // MARK: - Mouse Control

    func setupMouseTimer() {
        mouseTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.tickMouse()
        }
    }

    func tickMouse() {
        guard !heldDirs.isEmpty else { return }
        let elapsed = Date().timeIntervalSince(dirHoldStart ?? Date())
        let speed = min(config.mouseMaxSpeed, config.mouseBaseSpeed + elapsed * config.mouseAccelPerSec)
        var dx: CGFloat = 0, dy: CGFloat = 0
        if heldDirs.contains("mouse_left")  { dx -= CGFloat(speed) }
        if heldDirs.contains("mouse_right") { dx += CGFloat(speed) }
        if heldDirs.contains("mouse_up")    { dy -= CGFloat(speed) }
        if heldDirs.contains("mouse_down")  { dy += CGFloat(speed) }
        if dx == 0 && dy == 0 { return }

        guard let cur = CGEvent(source: nil)?.location else { return }
        var nx = cur.x + dx, ny = cur.y + dy
        let screens = NSScreen.screens
        if !screens.isEmpty {
            let primaryH = screens[0].frame.height
            var rect = CGRect.null
            for s in screens {
                let f = s.frame
                rect = rect.union(CGRect(x: f.origin.x, y: primaryH - f.origin.y - f.height, width: f.width, height: f.height))
            }
            nx = max(rect.minX, min(rect.maxX - 1, nx))
            ny = max(rect.minY, min(rect.maxY - 1, ny))
        }
        if let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: nx, y: ny), mouseButton: .left) {
            move.post(tap: .cghidEventTap)
        }
    }

    func sendMouseClick(down: Bool) {
        guard let cur = CGEvent(source: nil)?.location else { return }
        let type: CGEventType = down ? .leftMouseDown : .leftMouseUp
        if let ev = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: cur, mouseButton: .left) {
            ev.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Agent Switching & Key Synthesis

    func switchAgent(delta: Int) {
        let targets = config.agents
        guard !targets.isEmpty else { return }
        let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        var idx = targets.firstIndex(where: { $0.bundleId == frontBundle }) ?? lastAgentIndex
        idx = (idx < 0) ? (delta > 0 ? 0 : targets.count - 1) : (idx + delta + targets.count) % targets.count
        lastAgentIndex = idx

        let target = targets[idx]
        if let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == target.bundleId }) {
            running.unhide()
            running.activate(options: [.activateAllWindows])
            ToastHUD.shared.show("切换到 \(target.name)")
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: target.bundleId) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            ToastHUD.shared.show("启动 \(target.name)")
        } else {
            ToastHUD.shared.show("未找到 \(target.name)")
        }
        webServer.broadcastSSE(["type": "action", "text": "切换 Agent → \(target.name)"])
    }

    func sendOptionTilde() {
        let src = CGEventSource(stateID: .hidSystemState)
        if let down = CGEvent(keyboardEventSource: src, virtualKey: 50, keyDown: true),
           let up = CGEvent(keyboardEventSource: src, virtualKey: 50, keyDown: false) {
            down.flags = .maskAlternate
            up.flags = .maskAlternate
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
        ToastHUD.shared.show("✨ 豆包智能整理")
        webServer.broadcastSSE(["type": "action", "text": "触发 豆包智能整理 (Option+~)"])
    }

    func sendCmdKey(keyCode: CGKeyCode) {
        let src = CGEventSource(stateID: .hidSystemState)
        if let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true),
           let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) {
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    func sendPlainKey(keyCode: CGKeyCode) {
        let src = CGEventSource(stateID: .hidSystemState)
        if let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true),
           let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) {
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    func sendClearInput() {
        sendCmdKey(keyCode: 0) // Cmd+A (select all text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { self.sendPlainKey(keyCode: 51) } // Delete text
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { self.sendPlainKey(keyCode: 51) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            let removed = self.removeComposerAttachmentsViaAX()
            if removed > 0 {
                ToastHUD.shared.show("🗑 已清空文字与 \(removed) 个附件")
                self.webServer.broadcastSSE(["type": "action", "text": "触发 清空输入框 + 移除 \(removed) 个附件 (AX)"])
            } else {
                ToastHUD.shared.show("🗑 已清空输入框")
                self.webServer.broadcastSSE(["type": "action", "text": "触发 清空输入框 (⌘A+退格)"])
            }
        }
    }

    func removeComposerAttachmentsViaAX() -> Int {
        guard let front = NSWorkspace.shared.frontmostApplication,
              let bid = front.bundleIdentifier,
              config.agents.contains(where: { $0.bundleId == bid }) else {
            return 0
        }
        let axApp = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        // Start from focused element (or cachedTextArea) and walk UP 8 parent levels to include the attachment row above AXTextArea!
        var rootEl: AXUIElement? = nil
        var focusedObj: AnyObject?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focusedObj) == .success,
           let el = focusedObj {
            var cur = el as! AXUIElement
            for _ in 0..<8 {
                var parentObj: AnyObject?
                if AXUIElementCopyAttributeValue(cur, kAXParentAttribute as CFString, &parentObj) == .success,
                   let p = parentObj {
                    let pEl = p as! AXUIElement
                    var roleObj: AnyObject?
                    let pRole = (AXUIElementCopyAttributeValue(pEl, kAXRoleAttribute as CFString, &roleObj) == .success) ? (roleObj as? String ?? "") : ""
                    if pRole == kAXWindowRole as String || pRole == "AXWebArea" {
                        break
                    }
                    cur = pEl
                } else {
                    break
                }
            }
            rootEl = cur
        }

        var winObj: AnyObject?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &winObj) == .success,
              let winRaw = winObj else { return 0 }
        let axWin = winRaw as! AXUIElement

        var wPosVal: AnyObject?
        var wSizeVal: AnyObject?
        guard AXUIElementCopyAttributeValue(axWin, kAXPositionAttribute as CFString, &wPosVal) == .success,
              AXUIElementCopyAttributeValue(axWin, kAXSizeAttribute as CFString, &wSizeVal) == .success else { return 0 }
        var wPos = CGPoint.zero
        var wSize = CGSize.zero
        guard AXValueGetValue(wPosVal as! AXValue, .cgPoint, &wPos),
              AXValueGetValue(wSizeVal as! AXValue, .cgSize, &wSize) else { return 0 }

        let minY = wPos.y + wSize.height - 460
        let minX = wPos.x + wSize.width * 0.18
        let searchRoot = rootEl ?? axWin

        var targets: [AXUIElement] = []
        var visited = 0

        func dfs(_ el: AXUIElement, _ depth: Int, _ hasImageSibling: Bool) {
            if depth > 14 || visited > 1200 { return }
            visited += 1

            var roleObj: AnyObject?
            let role = (AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleObj) == .success) ? (roleObj as? String ?? "") : ""

            if role == kAXButtonRole as String {
                var posVal: AnyObject?
                var sizeVal: AnyObject?
                var pt = CGPoint.zero
                var sz = CGSize.zero
                let hasPos = AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posVal) == .success
                          && AXValueGetValue(posVal as! AXValue, .cgPoint, &pt)
                let hasSz = AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeVal) == .success
                          && AXValueGetValue(sizeVal as! AXValue, .cgSize, &sz)

                if hasPos && pt.y >= minY && pt.x >= minX {
                    var labels: [String] = []
                    for attr in [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute] {
                        var v: AnyObject?
                        if AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success,
                           let s = v as? String, !s.isEmpty {
                            labels.append(s)
                        }
                    }
                    let joined = labels.joined(separator: " ").lowercased()
                    let isRemove = joined.contains("remove") || joined.contains("delete")
                                || joined.contains("close") || joined.contains("clear")
                                || joined.contains("移除") || joined.contains("删除") || joined.contains("关闭")
                    let isDangerous = joined.contains("thread") || joined.contains("conversation")
                                   || joined.contains("window") || joined.contains("tab")
                                   || joined.contains("对话") || joined.contains("会话") || joined.contains("窗口")
                    let isThumbCloseBtn = hasImageSibling && hasSz && sz.width > 0 && sz.width <= 32 && sz.height > 0 && sz.height <= 32
                    if (isRemove && !isDangerous) || isThumbCloseBtn {
                        targets.append(el)
                    }
                }
            }

            var childrenObj: AnyObject?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenObj) == .success,
               let children = childrenObj as? [AXUIElement] {
                var childHasImage = false
                for c in children {
                    var cr: AnyObject?
                    if AXUIElementCopyAttributeValue(c, kAXRoleAttribute as CFString, &cr) == .success,
                       let s = cr as? String, s == kAXImageRole as String {
                        childHasImage = true
                        break
                    }
                }
                // Traverse in reverse order so bottom composer nodes are visited first
                for c in children.reversed() {
                    dfs(c, depth + 1, childHasImage)
                }
            }
        }

        dfs(searchRoot, 0, false)
        var count = 0
        for btn in targets {
            if AXUIElementPerformAction(btn, kAXPressAction as CFString) == .success {
                count += 1
            } else {
                // Fallback: click the button's center and restore cursor
                var posVal: AnyObject?
                var sizeVal: AnyObject?
                var pt = CGPoint.zero
                var sz = CGSize.zero
                if AXUIElementCopyAttributeValue(btn, kAXPositionAttribute as CFString, &posVal) == .success,
                   AXUIElementCopyAttributeValue(btn, kAXSizeAttribute as CFString, &sizeVal) == .success,
                   AXValueGetValue(posVal as! AXValue, .cgPoint, &pt),
                   AXValueGetValue(sizeVal as! AXValue, .cgSize, &sz),
                   sz.width > 0, sz.height > 0 {
                    clickAndRestoreCursor(at: CGPoint(x: pt.x + sz.width * 0.5, y: pt.y + sz.height * 0.5))
                    count += 1
                }
            }
        }
        return count
    }

    func triggerShowDesktop() {
        let regularApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != "com.apple.finder"
        }
        let currentlyVisible = regularApps.filter { !$0.isHidden }

        if currentlyVisible.isEmpty && !desktopHiddenApps.isEmpty {
            // Restore previously hidden apps
            for pid in desktopHiddenApps {
                if let app = NSRunningApplication(processIdentifier: pid) {
                    app.unhide()
                }
            }
            if let prevPid = desktopPrevFrontApp,
               let prevApp = NSRunningApplication(processIdentifier: prevPid) {
                prevApp.activate(options: [.activateAllWindows])
            }
            desktopHiddenApps = []
            desktopPrevFrontApp = nil
            ToastHUD.shared.show("↩️ 恢复窗口")
            webServer.broadcastSSE(["type": "action", "text": "触发 恢复窗口"])
        } else {
            // Hide all regular apps and focus Finder desktop
            desktopPrevFrontApp = NSWorkspace.shared.frontmostApplication?.processIdentifier
            desktopHiddenApps = currentlyVisible.map { $0.processIdentifier }
            for app in currentlyVisible {
                app.hide()
            }
            if let finder = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.finder" }) {
                finder.activate(options: [])
            }
            ToastHUD.shared.show("🖥 返回桌面")
            webServer.broadcastSSE(["type": "action", "text": "触发 返回桌面 (隐藏 \(currentlyVisible.count) 个窗口)"])
        }
    }

    func switchThread(next: Bool) {
        // Token4Me (T3) & Antigravity/browsers: Cmd+Shift+[ (33) / Cmd+Shift+] (30)
        // Codex (com.openai.codex): Cmd+Option+[ (33) / Cmd+Option+] (30)
        let frontBid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        let keyCode: CGKeyCode = next ? 30 : 33
        let flags: CGEventFlags = (frontBid == "com.openai.codex")
            ? [.maskCommand, .maskAlternate]
            : [.maskCommand, .maskShift]
        let src = CGEventSource(stateID: .hidSystemState)
        if let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true),
           let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) {
            down.flags = flags
            up.flags = flags
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
        let label = next ? "⬇️ 下一个对话" : "⬆️ 上一个对话"
        ToastHUD.shared.show(label)
        webServer.broadcastSSE(["type": "action", "text": "切换左边栏：\(label) (\(frontBid))"])
    }

    // MARK: - Short-press Thread Switch / Long-press Body Scroll (Vol+ / Vol-)

    func handleThreadOrScrollButton(action: String, isDown: Bool) {
        if isDown {
            // Ignore duplicate down if already holding same button
            if volHeldAction == action { return }
            stopVolScroll()
            volHeldAction = action
            volDidScroll = false
            volHoldTimer = Timer.scheduledTimer(withTimeInterval: 0.28, repeats: false) { [weak self] _ in
                self?.beginBodyScroll(action: action)
            }
        } else {
            guard volHeldAction == action else { return }
            let didScroll = volDidScroll
            stopVolScroll()
            if !didScroll {
                switchThread(next: action == "thread_next")
            }
        }
    }

    func beginBodyScroll(action: String) {
        guard volHeldAction == action else { return }
        volDidScroll = true
        volScrollStart = Date()
        ensureCursorInMainBody()
        let scrollUp = (action == "thread_prev")
        webServer.broadcastSSE(["type": "action", "text": scrollUp ? "📜 长按向上翻动正文" : "📜 长按向下翻动正文"])
        volScrollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self = self, self.volHeldAction == action else { return }
            let elapsed = Date().timeIntervalSince(self.volScrollStart ?? Date())
            let mag = Int32(min(38.0, 12.0 + elapsed * 24.0))
            let delta: Int32 = scrollUp ? mag : -mag
            if let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0) {
                ev.post(tap: .cghidEventTap)
            }
        }
    }

    func stopVolScroll() {
        volHoldTimer?.invalidate()
        volHoldTimer = nil
        volScrollTimer?.invalidate()
        volScrollTimer = nil
        volScrollStart = nil
        volHeldAction = nil
        volDidScroll = false
    }

    // MARK: - Dual Short/Long Press (Menu: Tab+Enter / Screenshot+Paste; Back: Clear / Paste)

    func handleDualPressAction(action: String, isDown: Bool) {
        if isDown {
            if holdTimersByAction[action] != nil || holdFiredByAction[action] == true { return }
            holdFiredByAction[action] = false
            holdTimersByAction[action] = Timer.scheduledTimer(withTimeInterval: 0.32, repeats: false) { [weak self] _ in
                guard let self = self else { return }
                self.holdTimersByAction[action] = nil
                self.holdFiredByAction[action] = true
                if action == "tab_enter" {
                    self.captureScreenAndPaste()
                } else if action == "clear_input" {
                    self.sendClearInput()
                }
            }
        } else {
            let firedLong = holdFiredByAction[action] ?? false
            holdTimersByAction[action]?.invalidate()
            holdTimersByAction[action] = nil
            holdFiredByAction[action] = false
            if !firedLong {
                if action == "tab_enter" {
                    sendTabEnter()
                } else if action == "clear_input" {
                    pasteIntoCurrentInput()
                }
            }
        }
    }

    func pasteIntoCurrentInput() {
        ensureAgentInputFocused()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            self.sendCmdKey(keyCode: 9) // Cmd+V
            ToastHUD.shared.show("📋 已粘贴到对话框")
            self.webServer.broadcastSSE(["type": "action", "text": "短按返回键：单独粘贴 (⌘V)"])
        }
    }

    func captureScreenAndPaste() {
        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            proc.arguments = ["-c", "-x"]
            do {
                try proc.run()
                proc.waitUntilExit()
            } catch {
                DispatchQueue.main.async { ToastHUD.shared.show("❌ 截屏失败") }
                return
            }

            DispatchQueue.main.async {
                guard proc.terminationStatus == 0 else {
                    ToastHUD.shared.show("⚠️ 截屏需要「录屏」权限")
                    self.webServer.broadcastSSE(["type": "action", "text": "截屏失败 (exit=\(proc.terminationStatus))，请检查系统设置→录屏与系统录音"])
                    return
                }

                let frontBid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
                let isAlreadyAgent = self.config.agents.contains(where: { $0.bundleId == frontBid })

                if isAlreadyAgent {
                    self.ensureAgentInputFocused()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                        self.sendCmdKey(keyCode: 9) // Cmd+V
                        ToastHUD.shared.show("📸 已截屏并粘贴")
                        self.webServer.broadcastSSE(["type": "action", "text": "长按菜单键：截屏并直接粘贴到当前 Agent"])
                    }
                } else {
                    let targetBid = self.lastActiveAgentBundleId ?? self.config.agents.first?.bundleId
                    let targetName = self.config.agents.first(where: { $0.bundleId == targetBid })?.name ?? "Agent"
                    if let bid = targetBid,
                       let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bid }) {
                        running.unhide()
                        running.activate(options: [.activateAllWindows])
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            self.ensureAgentInputFocused()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                                self.sendCmdKey(keyCode: 9) // Cmd+V
                                ToastHUD.shared.show("📸 已截屏并贴到 \(targetName)")
                                self.webServer.broadcastSSE(["type": "action", "text": "长按菜单键：截屏并自动贴到 \(targetName)"])
                            }
                        }
                    } else {
                        ToastHUD.shared.show("📸 已截屏到剪贴板（切 Agent 后长按 < 粘贴）")
                        self.webServer.broadcastSSE(["type": "action", "text": "长按菜单键：已截屏到剪贴板"])
                    }
                }
            }
        }
    }

    func ensureCursorInMainBody() {
        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        let axApp = AXUIElementCreateApplication(front.processIdentifier)
        var winObj: AnyObject?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &winObj) == .success,
              let winRaw = winObj else { return }
        let axWin = winRaw as! AXUIElement
        var posVal: AnyObject?
        var sizeVal: AnyObject?
        guard AXUIElementCopyAttributeValue(axWin, kAXPositionAttribute as CFString, &posVal) == .success,
              AXUIElementCopyAttributeValue(axWin, kAXSizeAttribute as CFString, &sizeVal) == .success else { return }
        var pos = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &pos),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &sz),
              sz.width > 300, sz.height > 260 else { return }

        // Main chat body zone: right of sidebar (~28%..88% width) and above input bar (~12%..76% height)
        let bodyRect = CGRect(
            x: pos.x + sz.width * 0.28,
            y: pos.y + sz.height * 0.12,
            width: sz.width * 0.60,
            height: sz.height * 0.64
        )
        let cur = CGEvent(source: nil)?.location ?? .zero
        if !bodyRect.contains(cur) {
            let target = CGPoint(x: pos.x + sz.width * 0.55, y: pos.y + sz.height * 0.45)
            if let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: target, mouseButton: .left) {
                move.post(tap: .cghidEventTap)
            }
        }
    }

    // MARK: - Auto-focus Agent Chat Input on Fn Press

    func ensureAgentInputFocused() {
        guard let front = NSWorkspace.shared.frontmostApplication,
              let bid = front.bundleIdentifier,
              config.agents.contains(where: { $0.bundleId == bid }) else {
            return
        }

        let axApp = AXUIElementCreateApplication(front.processIdentifier)
        // Ask Electron/Chromium apps to expose accessibility tree
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        // 1. If already focused on an editable text input, cache it for future refocus and do nothing
        var focusedObj: AnyObject?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focusedObj) == .success,
           let el = focusedObj {
            let axEl = el as! AXUIElement
            var roleObj: AnyObject?
            let role = (AXUIElementCopyAttributeValue(axEl, kAXRoleAttribute as CFString, &roleObj) == .success) ? (roleObj as? String ?? "") : ""
            var valSettable: DarwinBoolean = false
            AXUIElementIsAttributeSettable(axEl, kAXValueAttribute as CFString, &valSettable)
            if role == kAXTextAreaRole as String || role == kAXTextFieldRole as String || valSettable.boolValue {
                cacheTextArea(bid: bid, el: axEl)
                return
            }
        }

        // 2. Try cached AXTextArea for this Agent first (instant & 100% exact)
        if let cached = cachedTextAreaByBundle[bid] {
            if AXUIElementSetAttributeValue(cached, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success {
                webServer.broadcastSSE(["type": "action", "text": "自动回焦输入框 (缓存AX) → \(front.localizedName ?? bid)"])
                return
            }
            if let center = cachedTextAreaCenterByBundle[bid] {
                clickAndRestoreCursor(at: center)
                webServer.broadcastSSE(["type": "action", "text": "自动回焦输入框 (缓存坐标) → \(front.localizedName ?? bid)"])
                return
            }
        }

        // 3. Try to find the bottom-most AXTextArea in the focused window and focus it directly
        var winObj: AnyObject?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &winObj) == .success,
              let winRaw = winObj else {
            return
        }
        let axWin = winRaw as! AXUIElement

        if let bestTextArea = findBottomTextArea(root: axWin, maxDepth: 25) {
            cacheTextArea(bid: bid, el: bestTextArea)
            if AXUIElementSetAttributeValue(bestTextArea, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success {
                webServer.broadcastSSE(["type": "action", "text": "自动回焦输入框 (AX) → \(front.localizedName ?? bid)"])
                return
            }
            if let center = cachedTextAreaCenterByBundle[bid] {
                clickAndRestoreCursor(at: center)
                webServer.broadcastSSE(["type": "action", "text": "自动回焦输入框 (AX坐标) → \(front.localizedName ?? bid)"])
                return
            }
        }

        // 4. Last-resort fallback: click bottom-center input area (~92px above bottom) and restore cursor
        var posVal: AnyObject?
        var sizeVal: AnyObject?
        if AXUIElementCopyAttributeValue(axWin, kAXPositionAttribute as CFString, &posVal) == .success,
           AXUIElementCopyAttributeValue(axWin, kAXSizeAttribute as CFString, &sizeVal) == .success {
            var pos = CGPoint.zero
            var sz = CGSize.zero
            if AXValueGetValue(posVal as! AXValue, .cgPoint, &pos),
               AXValueGetValue(sizeVal as! AXValue, .cgSize, &sz),
               sz.width > 240, sz.height > 240 {
                let targetPt = CGPoint(x: pos.x + sz.width * 0.55, y: pos.y + sz.height - 92)
                clickAndRestoreCursor(at: targetPt)
                webServer.broadcastSSE(["type": "action", "text": "自动回焦输入框 (底栏坐标) → \(front.localizedName ?? bid)"])
            }
        }
    }

    func cacheTextArea(bid: String, el: AXUIElement) {
        cachedTextAreaByBundle[bid] = el
        var posVal: AnyObject?
        var sizeVal: AnyObject?
        if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posVal) == .success,
           AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeVal) == .success {
            var pos = CGPoint.zero
            var sz = CGSize.zero
            if AXValueGetValue(posVal as! AXValue, .cgPoint, &pos),
               AXValueGetValue(sizeVal as! AXValue, .cgSize, &sz),
               sz.width > 40, sz.height > 16 {
                cachedTextAreaCenterByBundle[bid] = CGPoint(x: pos.x + sz.width * 0.5, y: pos.y + sz.height * 0.5)
            }
        }
    }

    func clickAndRestoreCursor(at targetPt: CGPoint) {
        let savedPt = CGEvent(source: nil)?.location
        if let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: targetPt, mouseButton: .left),
           let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: targetPt, mouseButton: .left) {
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
        if let saved = savedPt,
           let restore = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: saved, mouseButton: .left) {
            restore.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Auto-paste when DoubaoIme falls back to clipboard after Fn release

    func cancelPasteWatcher() {
        pasteWatchTimer?.invalidate()
        pasteWatchTimer = nil
        pasteWatchDeadline = nil
    }

    func startClipboardFallbackWatcher() {
        guard let front = NSWorkspace.shared.frontmostApplication,
              let bid = front.bundleIdentifier,
              config.agents.contains(where: { $0.bundleId == bid }) else {
            return
        }
        cancelPasteWatcher()
        pasteWatchBaselineCC = NSPasteboard.general.changeCount
        pasteWatchDeadline = Date().addingTimeInterval(3.5)

        pasteWatchTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if let deadline = self.pasteWatchDeadline, Date() > deadline {
                self.cancelPasteWatcher()
                return
            }
            let cc = NSPasteboard.general.changeCount
            if cc != self.pasteWatchBaselineCC {
                self.cancelPasteWatcher()
                guard let str = NSPasteboard.general.string(forType: .string),
                      !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return
                }
                self.ensureAgentInputFocused()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                    self.sendCmdKey(keyCode: 9) // Cmd+V
                    ToastHUD.shared.show("📋 已自动粘贴语音文字")
                    self.webServer.broadcastSSE(["type": "action", "text": "检测到豆包回退剪贴板，已自动 ⌘V 粘贴"])
                }
            }
        }
    }

    func findBottomTextArea(root: AXUIElement, maxDepth: Int) -> AXUIElement? {
        var best: AXUIElement?
        var bestY: CGFloat = -1
        var visited = 0

        func dfs(_ el: AXUIElement, _ depth: Int) {
            if depth > maxDepth || visited > 2500 { return }
            visited += 1
            var roleObj: AnyObject?
            if AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleObj) == .success,
               let role = roleObj as? String,
               role == kAXTextAreaRole as String {
                var posVal: AnyObject?
                var pt = CGPoint.zero
                if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posVal) == .success,
                   AXValueGetValue(posVal as! AXValue, .cgPoint, &pt) {
                    if pt.y >= bestY {
                        bestY = pt.y
                        best = el
                    }
                } else if best == nil {
                    best = el
                }
            }
            var childrenObj: AnyObject?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenObj) == .success,
               let children = childrenObj as? [AXUIElement] {
                for c in children {
                    dfs(c, depth + 1)
                }
            }
        }

        dfs(root, 0)
        return best
    }

    func debugFocusDict() -> [String: Any] {
        var out: [String: Any] = [:]
        guard let front = NSWorkspace.shared.frontmostApplication else { return ["error": "no front"] }
        out["front"] = front.bundleIdentifier ?? ""
        let axApp = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        var focusedObj: AnyObject?
        let r1 = AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focusedObj)
        out["focusedErr"] = r1.rawValue
        if r1 == .success, let el = focusedObj {
            let axEl = el as! AXUIElement
            var roleObj: AnyObject?
            AXUIElementCopyAttributeValue(axEl, kAXRoleAttribute as CFString, &roleObj)
            out["focusedRole"] = roleObj as? String ?? "nil"
            var valSettable: DarwinBoolean = false
            AXUIElementIsAttributeSettable(axEl, kAXValueAttribute as CFString, &valSettable)
            out["focusedValSettable"] = valSettable.boolValue
        }

        var winObj: AnyObject?
        let r2 = AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &winObj)
        out["winErr"] = r2.rawValue
        if r2 == .success, let winRaw = winObj {
            let axWin = winRaw as! AXUIElement
            var posVal: AnyObject?
            var sizeVal: AnyObject?
            if AXUIElementCopyAttributeValue(axWin, kAXPositionAttribute as CFString, &posVal) == .success,
               AXUIElementCopyAttributeValue(axWin, kAXSizeAttribute as CFString, &sizeVal) == .success {
                var pos = CGPoint.zero
                var sz = CGSize.zero
                AXValueGetValue(posVal as! AXValue, .cgPoint, &pos)
                AXValueGetValue(sizeVal as! AXValue, .cgSize, &sz)
                out["winFrame"] = ["x": pos.x, "y": pos.y, "w": sz.width, "h": sz.height]
            }
        if let best = findBottomTextArea(root: axWin, maxDepth: 12) {
            var bp: AnyObject?
            var pt = CGPoint.zero
            AXUIElementCopyAttributeValue(best, kAXPositionAttribute as CFString, &bp)
            if let bp = bp { AXValueGetValue(bp as! AXValue, .cgPoint, &pt) }
            out["bestTextArea"] = ["x": pt.x, "y": pt.y]
        } else {
            out["bestTextArea"] = "nil"
        }
        }
        return out
    }

    func debugComposerNodes() -> [String: Any] {
        guard let front = NSWorkspace.shared.frontmostApplication else { return ["error": "no front"] }
        let axApp = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        var rootEl: AXUIElement? = nil
        var parentChain: [String] = []
        var focusedObj: AnyObject?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focusedObj) == .success,
           let el = focusedObj {
            var cur = el as! AXUIElement
            for i in 0..<8 {
                var rObj: AnyObject?
                let r = (AXUIElementCopyAttributeValue(cur, kAXRoleAttribute as CFString, &rObj) == .success) ? (rObj as? String ?? "") : ""
                parentChain.append("\(i):\(r)")
                var pObj: AnyObject?
                if AXUIElementCopyAttributeValue(cur, kAXParentAttribute as CFString, &pObj) == .success,
                   let p = pObj {
                    let pEl = p as! AXUIElement
                    var prObj: AnyObject?
                    let pr = (AXUIElementCopyAttributeValue(pEl, kAXRoleAttribute as CFString, &prObj) == .success) ? (prObj as? String ?? "") : ""
                    if pr == kAXWindowRole as String || pr == "AXWebArea" { break }
                    cur = pEl
                } else { break }
            }
            rootEl = cur
        }

        var nodes: [[String: Any]] = []
        var visited = 0
        func walk(_ el: AXUIElement, _ depth: Int) {
            if depth > 14 || visited > 600 { return }
            visited += 1
            var rObj: AnyObject?
            let role = (AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &rObj) == .success) ? (rObj as? String ?? "") : ""
            if role == kAXButtonRole as String || role == kAXImageRole as String || role == kAXTextAreaRole as String {
                var dObj: AnyObject?; var tObj: AnyObject?; var hObj: AnyObject?
                let desc = (AXUIElementCopyAttributeValue(el, kAXDescriptionAttribute as CFString, &dObj) == .success) ? (dObj as? String ?? "") : ""
                let title = (AXUIElementCopyAttributeValue(el, kAXTitleAttribute as CFString, &tObj) == .success) ? (tObj as? String ?? "") : ""
                let help = (AXUIElementCopyAttributeValue(el, kAXHelpAttribute as CFString, &hObj) == .success) ? (hObj as? String ?? "") : ""
                var pObj: AnyObject?; var sObj: AnyObject?
                var pt = CGPoint.zero; var sz = CGSize.zero
                if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pObj) == .success { AXValueGetValue(pObj as! AXValue, .cgPoint, &pt) }
                if AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sObj) == .success { AXValueGetValue(sObj as! AXValue, .cgSize, &sz) }
                nodes.append(["d": depth, "role": role, "desc": desc, "title": title, "help": help, "x": Int(pt.x), "y": Int(pt.y), "w": Int(sz.width), "h": Int(sz.height)])
            }
            var cObj: AnyObject?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &cObj) == .success,
               let cs = cObj as? [AXUIElement] {
                for c in cs.reversed() { walk(c, depth + 1) }
            }
        }
        if let root = rootEl { walk(root, 0) }
        return ["front": front.bundleIdentifier ?? "", "parentChain": parentChain, "visited": visited, "nodes": nodes]
    }

    // MARK: - CoreAudio UURemote Virtual Microphone Lock

    func getAudioDeviceName(_ deviceId: AudioDeviceID) -> String {
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceId, &addr, 0, nil, &size, &name)
        if status == noErr, let cf = name?.takeUnretainedValue() {
            return cf as String
        }
        return ""
    }

    func deviceHasInputChannels(_ deviceId: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceId, &addr, 0, nil, &size) == noErr, size > 0 else {
            return false
        }
        let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawPtr.deallocate() }
        guard AudioObjectGetPropertyData(deviceId, &addr, 0, nil, &size, rawPtr) == noErr else {
            return false
        }
        let bufList = UnsafeMutableAudioBufferListPointer(rawPtr.assumingMemoryBound(to: AudioBufferList.self))
        var channels: UInt32 = 0
        for b in bufList { channels += b.mNumberChannels }
        return channels > 0
    }

    func getDefaultInputDeviceId() -> AudioDeviceID {
        var defIn: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &defIn)
        return defIn
    }

    func setDefaultInputDevice(_ deviceId: AudioDeviceID) -> Bool {
        var id = deviceId
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, size, &id) == noErr
    }

    func currentDefaultInputDeviceName() -> String {
        let id = getDefaultInputDeviceId()
        return id == 0 ? "未知" : getAudioDeviceName(id)
    }

    func allInputDevices() -> [(id: AudioDeviceID, name: String)] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else {
            return []
        }
        var result: [(AudioDeviceID, String)] = []
        for id in ids where deviceHasInputChannels(id) {
            result.append((id, getAudioDeviceName(id)))
        }
        return result
    }

    func enforceUURemoteMicIfNeeded() {
        let enabled = config.lockUURemoteMic ?? true
        guard enabled else {
            uuMicCurrentlyLocked = false
            return
        }
        let inputs = allInputDevices()
        let curId = getDefaultInputDeviceId()
        let uuMic = inputs.first { dev in
            let n = dev.name.lowercased()
            return n.contains("uu远程") || n.contains("uuremote")
        }

        if let uu = uuMic {
            if curId != uu.id {
                let curName = getAudioDeviceName(curId).lowercased()
                if curId != 0 && !curName.contains("uu远程") && !curName.contains("uuremote") {
                    prevNonUUMicId = curId
                }
                if setDefaultInputDevice(uu.id) {
                    uuMicCurrentlyLocked = true
                    ToastHUD.shared.show("🎙 已锁定 \(uu.name)")
                    webServer.broadcastSSE(["type": "action", "text": "已自动锁定系统麦克风 → \(uu.name)"])
                }
            } else {
                uuMicCurrentlyLocked = true
            }
        } else {
            if uuMicCurrentlyLocked {
                uuMicCurrentlyLocked = false
                // Restore previous mic or MacBook built-in mic when UU disconnects
                if let prev = prevNonUUMicId, inputs.contains(where: { $0.id == prev }) {
                    _ = setDefaultInputDevice(prev)
                    webServer.broadcastSSE(["type": "action", "text": "UU远程已断开，恢复麦克风 → \(getAudioDeviceName(prev))"])
                } else if let builtin = inputs.first(where: { $0.name.contains("MacBook") || $0.name.contains("Built-in") }) {
                    _ = setDefaultInputDevice(builtin.id)
                    webServer.broadcastSSE(["type": "action", "text": "UU远程已断开，恢复本机麦克风 → \(builtin.name)"])
                }
            }
        }
    }

    func sendTabEnter() {
        sendPlainKey(keyCode: 48) // Tab
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            self.sendPlainKey(keyCode: 36) // Return
        }
        ToastHUD.shared.show("✓ 采纳提示并发送")
        webServer.broadcastSSE(["type": "action", "text": "触发 采纳自动提示并发送 (Tab+Enter)"])
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = MiRemoteApp()
app.delegate = delegate
app.run()
