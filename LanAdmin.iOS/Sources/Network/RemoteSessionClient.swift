import Foundation
import Network
import CryptoKit
import UIKit

final class RemoteSessionClient: ObservableObject {
    @Published var isConnected = false
    @Published var isConnecting = false
    @Published var statusMessage = "未连接"
    @Published var hostDeviceName = "Windows PC"
    @Published var monitors: [MonitorDescriptor] = []
    @Published var statsText = "连接中..."

    var onScreenFrame: ((ScreenFrameData) -> Void)?
    var onClipboardReceived: ((String) -> Void)?
    var onDisconnected: ((String) -> Void)?

    private let ioQueue = DispatchQueue(label: "com.lanadmin.ios.session", qos: .userInteractive)
    private let localDeviceName: String
    private let localDeviceId: String
    private var connection: NWConnection?
    private var sessionKey: SymmetricKey?
    private var recvBuffer = Data()
    private var heartbeatTimer: DispatchSourceTimer?
    private var authed = false
    private var password = ""
    private var requestedRole = "control"
    private var frameCount = 0
    private var lastFpsTime = CFAbsoluteTimeGetCurrent()

    init() {
        self.localDeviceName = UIDevice.current.name
        let vendorPrefix = String(UIDevice.current.identifierForVendor?.uuidString.prefix(8) ?? "device")
        self.localDeviceId = "ios-\(vendorPrefix)"
    }

    static func parseHostAndPort(_ rawInput: String, defaultPort: Int) -> (String, Int) {
        let s = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("["), let closeIdx = s.firstIndex(of: "]") {
            let innerStart = s.index(after: s.startIndex)
            let host = String(s[innerStart..<closeIdx])
            let afterClose = s.index(after: closeIdx)
            if afterClose < s.endIndex, s[afterClose] == ":" {
                let portStr = String(s[s.index(after: afterClose)...])
                if let p = Int(portStr), p >= 1 && p <= 65535 {
                    return (host, p)
                }
            }
            return (host, defaultPort)
        }
        let colons = s.filter { $0 == ":" }.count
        if colons == 1, let idx = s.firstIndex(of: ":") {
            let portStr = String(s[s.index(after: idx)...])
            if let p = Int(portStr), p >= 1 && p <= 65535 {
                return (String(s[..<idx]), p)
            }
        }
        return (s, defaultPort)
    }

    func connect(rawHost: String, defaultPort: Int, password: String, viewOnly: Bool = false) {
        disconnect(notify: false)
        let (cleanHost, portNum) = Self.parseHostAndPort(rawHost, defaultPort: defaultPort)
        guard !cleanHost.isEmpty, let nwPort = NWEndpoint.Port(rawValue: UInt16(portNum)) else {
            DispatchQueue.main.async {
                self.statusMessage = "地址或端口无效"
            }
            return
        }

        self.password = password
        self.requestedRole = viewOnly ? "view" : "control"
        self.authed = false
        self.sessionKey = nil
        self.recvBuffer.removeAll(keepingCapacity: true)

        DispatchQueue.main.async {
            self.isConnecting = true
            self.statusMessage = "正在连接 \(cleanHost):\(portNum)..."
        }

        let tcpOpts = NWProtocolTCP.Options()
        tcpOpts.noDelay = true
        tcpOpts.connectionTimeout = 8
        let params = NWParameters(tls: nil, tcp: tcpOpts)
        let conn = NWConnection(host: NWEndpoint.Host(cleanHost), port: nwPort, using: params)
        self.connection = conn

        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                self.receiveLoop()
            case .failed(let err):
                self.handleDrop("连接失败: \(err.localizedDescription)")
            case .cancelled:
                break
            default:
                break
            }
        }
        conn.start(queue: ioQueue)
    }

    func disconnect(notify: Bool = true) {
        ioQueue.async { [weak self] in
            guard let self = self else { return }
            self.heartbeatTimer?.cancel()
            self.heartbeatTimer = nil
            self.connection?.cancel()
            self.connection = nil
            self.sessionKey = nil
            self.authed = false
            self.recvBuffer.removeAll(keepingCapacity: false)
            DispatchQueue.main.async {
                self.isConnected = false
                self.isConnecting = false
                if notify {
                    self.onDisconnected?("已断开连接")
                }
            }
        }
    }

    private func handleDrop(_ reason: String) {
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
        connection?.cancel()
        connection = nil
        sessionKey = nil
        authed = false
        DispatchQueue.main.async {
            self.isConnected = false
            self.isConnecting = false
            self.statusMessage = reason
            self.onDisconnected?(reason)
        }
    }

    private func receiveLoop() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let error = error {
                self.handleDrop(error.localizedDescription)
                return
            }
            if let data = data, !data.isEmpty {
                self.recvBuffer.append(data)
                self.processBufferedFrames()
            }
            if isComplete {
                self.handleDrop("远端关闭了连接")
                return
            }
            if self.connection != nil {
                self.receiveLoop()
            }
        }
    }

    private func processBufferedFrames() {
        while recvBuffer.count >= FrameCodec.headerSize {
            let s = recvBuffer.startIndex
            guard recvBuffer[s] == FrameCodec.magic[0],
                  recvBuffer[s + 1] == FrameCodec.magic[1],
                  recvBuffer[s + 2] == FrameCodec.magic[2],
                  recvBuffer[s + 3] == FrameCodec.magic[3] else {
                handleDrop("协议头校验失败")
                return
            }
            let payloadLen = Int(FrameCodec.readUInt32BE(recvBuffer, offset: 6))
            guard payloadLen >= 0 && payloadLen <= FrameCodec.maxPayloadSize else {
                handleDrop("无效帧长度")
                return
            }
            let totalFrameLen = FrameCodec.headerSize + payloadLen
            guard recvBuffer.count >= totalFrameLen else { return }

            let header = recvBuffer.subdata(in: s..<(s + FrameCodec.headerSize))
            var payload = recvBuffer.subdata(in: (s + FrameCodec.headerSize)..<(s + totalFrameLen))
            recvBuffer.removeSubrange(s..<(s + totalFrameLen))

            let typeByte = header[header.startIndex + 5]
            if let key = sessionKey {
                do {
                    payload = try CryptoHelper.decryptAesGcm(key: key, encryptedPayload: payload, aad: header)
                } catch {
                    handleDrop("AES-GCM 解密失败")
                    return
                }
            }

            if let msgType = MessageType(rawValue: typeByte) {
                handleFrame(type: msgType, payload: payload)
            }
        }
    }

    private func handleFrame(type: MessageType, payload: Data) {
        switch type {
        case .authChallenge:
            guard let obj = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
                  let challengeB64 = obj["challengeBase64"] as? String,
                  let challenge = Data(base64Encoded: challengeB64) else {
                handleDrop("无效认证挑战")
                return
            }
            let hmacHex = CryptoHelper.computeAuthProofHex(password: password, challenge: challenge)
            let pendingKey = CryptoHelper.deriveSessionKey(password: password, challenge: challenge)
            let resp: [String: Any] = [
                "hmacHex": hmacHex,
                "deviceId": localDeviceId,
                "deviceName": localDeviceName,
                "platform": "ios",
                "requestedRole": requestedRole,
                "supportsImeState": false
            ]
            sendJson(.authResponse, dict: resp)
            self.pendingDerivedKey = pendingKey

        case .authResult:
            guard let obj = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
                handleDrop("认证结果解析失败")
                return
            }
            let success = obj["success"] as? Bool ?? false
            if !success {
                handleDrop(obj["message"] as? String ?? "访问密码错误")
                return
            }
            if obj["encrypted"] as? Bool ?? true {
                sessionKey = pendingDerivedKey
            }
            authed = true
            let hostName = obj["hostDeviceName"] as? String ?? "Windows PC"
            var parsedMonitors: [MonitorDescriptor] = []
            if let monList = obj["monitors"] as? [[String: Any]] {
                for (i, m) in monList.enumerated() {
                    parsedMonitors.append(MonitorDescriptor(
                        index: m["index"] as? Int ?? i,
                        name: m["name"] as? String ?? "屏\(i + 1)",
                        x: m["x"] as? Int ?? 0,
                        y: m["y"] as? Int ?? 0,
                        width: m["width"] as? Int ?? 1920,
                        height: m["height"] as? Int ?? 1080,
                        isPrimary: m["isPrimary"] as? Bool ?? (i == 0)
                    ))
                }
            }
            startHeartbeat()
            DispatchQueue.main.async {
                self.hostDeviceName = hostName
                self.monitors = parsedMonitors
                self.isConnecting = false
                self.isConnected = true
                self.statusMessage = "已连接 \(hostName)"
            }

        case .screenFrame:
            if let sf = FrameCodec.decodeScreenFrame(payload) {
                onScreenFrame?(sf)
                frameCount += 1
                let now = CFAbsoluteTimeGetCurrent()
                let elapsed = now - lastFpsTime
                if elapsed >= 1.0 {
                    let fps = Double(frameCount) / elapsed
                    frameCount = 0
                    lastFpsTime = now
                    let tag: String
                    switch sf.format {
                    case 4: tag = "4:4:4增量"
                    case 3: tag = "4:4:4无损"
                    default: tag = "JPEG"
                    }
                    let txt = String(format: "%.1f FPS · %dx%d · %@ %d KB", fps, sf.width, sf.height, tag, sf.imageData.count / 1024)
                    DispatchQueue.main.async { self.statsText = txt }
                }
            }

        case .clipboardSync:
            if let obj = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
               let text = obj["text"] as? String, !text.isEmpty {
                DispatchQueue.main.async {
                    UIPasteboard.general.string = text
                    self.onClipboardReceived?(text)
                }
            }

        default:
            break
        }
    }

    private var pendingDerivedKey: SymmetricKey?

    private func startHeartbeat() {
        heartbeatTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: ioQueue)
        timer.schedule(deadline: .now() + 15, repeating: 15)
        timer.setEventHandler { [weak self] in
            self?.sendFrame(.heartbeat, payload: Data(count: 8))
        }
        timer.resume()
        heartbeatTimer = timer
    }

    private func sendFrame(_ type: MessageType, payload: Data) {
        ioQueue.async { [weak self] in
            guard let self = self, let conn = self.connection else { return }
            guard let wire = try? FrameCodec.serializeFrame(type: type, payload: payload, sessionKey: self.sessionKey) else { return }
            conn.send(content: wire, completion: .contentProcessed { _ in })
        }
    }

    private func sendJson(_ type: MessageType, dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return }
        sendFrame(type, payload: data)
    }

    func startScreen(fps: Int = 60, quality: Int = 98, scale: Double = 1.0, viewOnly: Bool = false, monitorIndex: Int = -1) {
        sendJson(.screenStart, dict: [
            "fps": fps,
            "quality": quality,
            "scale": scale,
            "viewOnly": viewOnly,
            "monitorIndex": monitorIndex
        ])
    }

    func sendNativeTouch(action: String, xNorm: Double, yNorm: Double, pointerId: Int = 0) {
        sendJson(.inputTouch, dict: [
            "action": action,
            "x1": min(max(xNorm, 0.0), 1.0),
            "y1": min(max(yNorm, 0.0), 1.0),
            "x2": 0.0,
            "y2": 0.0,
            "durationMs": pointerId
        ])
    }

    func sendMouse(action: Int, button: Int, xNorm: Double, yNorm: Double, wheelDelta: Int = 0) {
        sendJson(.inputMouse, dict: [
            "action": action,
            "button": button,
            "xNorm": min(max(xNorm, 0.0), 1.0),
            "yNorm": min(max(yNorm, 0.0), 1.0),
            "wheelDelta": wheelDelta
        ])
    }

    func sendKey(virtualKey: Int, isDown: Bool, unicodeText: String? = nil) {
        var d: [String: Any] = [
            "virtualKey": virtualKey,
            "isDown": isDown,
            "ctrl": false,
            "alt": false,
            "shift": false,
            "win": false
        ]
        if let txt = unicodeText { d["unicodeText"] = txt }
        sendJson(.inputKey, dict: d)
    }

    func sendPowerCommand(_ cmd: String) {
        sendJson(.powerCommand, dict: ["command": cmd])
    }

    func sendClipboard(_ text: String) {
        sendJson(.clipboardSync, dict: ["text": text])
    }
}
