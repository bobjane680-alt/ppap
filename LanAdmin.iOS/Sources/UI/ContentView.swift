import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var client = RemoteSessionClient()
    @AppStorage("last_host") private var hostInput: String = "192.168.2.109"
    @AppStorage("last_port") private var portInput: String = "4899"
    @AppStorage("last_pwd") private var passwordInput: String = "123456"

    var body: some View {
        if client.isConnected {
            RemoteControlScreen(client: client)
                .statusBar(hidden: true)
        } else {
            connectScreen
        }
    }

    private var connectScreen: some View {
        NavigationView {
            ZStack {
                Color(red: 0.04, green: 0.06, blue: 0.11).ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        HStack(spacing: 14) {
                            Image(systemName: "paperplane.fill")
                                .font(.system(size: 26, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 52, height: 52)
                                .background(
                                    LinearGradient(
                                        colors: [Color.blue, Color.cyan],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .cornerRadius(14)

                            VStack(alignment: .leading, spacing: 3) {
                                Text("LanAdmin iOS")
                                    .font(.title2.bold())
                                    .foregroundColor(.white)
                                Text("IPv4 / 公网 IPv6 · AES-256-GCM 端到端加密")
                                    .font(.caption)
                                    .foregroundColor(.gray)
                            }
                            Spacer()
                        }
                        .padding(.top, 8)

                        VStack(alignment: .leading, spacing: 12) {
                            Text("直连电脑 (局域网 IPv4 / 公网 IPv6 / 域名)")
                                .font(.headline)
                                .foregroundColor(.white)

                            VStack(alignment: .leading, spacing: 6) {
                                Text("目标地址 (支持 192.168.x.x 或 [2408:...]:4899)")
                                    .font(.caption)
                                    .foregroundColor(.gray)
                                TextField("IPv4 / IPv6 / 域名", text: $hostInput)
                                    .textInputAutocapitalization(.never)
                                    .disableAutocorrection(true)
                                    .padding(12)
                                    .background(Color(red: 0.09, green: 0.13, blue: 0.21))
                                    .cornerRadius(10)
                                    .foregroundColor(.white)
                            }

                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("端口")
                                        .font(.caption)
                                        .foregroundColor(.gray)
                                    TextField("4899", text: $portInput)
                                        .keyboardType(.numberPad)
                                        .padding(12)
                                        .background(Color(red: 0.09, green: 0.13, blue: 0.21))
                                        .cornerRadius(10)
                                        .foregroundColor(.white)
                                }
                                .frame(width: 100)

                                VStack(alignment: .leading, spacing: 6) {
                                    Text("访问密码")
                                        .font(.caption)
                                        .foregroundColor(.gray)
                                    SecureField("123456", text: $passwordInput)
                                        .padding(12)
                                        .background(Color(red: 0.09, green: 0.13, blue: 0.21))
                                        .cornerRadius(10)
                                        .foregroundColor(.white)
                                }
                            }

                            Button {
                                let port = Int(portInput) ?? 4899
                                client.connect(rawHost: hostInput, defaultPort: port, password: passwordInput, viewOnly: false)
                            } label: {
                                HStack {
                                    if client.isConnecting {
                                        ProgressView().tint(.white)
                                    }
                                    Text(client.isConnecting ? "正在建立加密会话..." : "完全控制")
                                        .font(.headline)
                                }
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .background(Color.blue)
                                .foregroundColor(.white)
                                .cornerRadius(12)
                            }
                            .disabled(client.isConnecting)

                            Text(client.statusMessage)
                                .font(.footnote)
                                .foregroundColor(.cyan)
                                .frame(maxWidth: .infinity, alignment: .center)
                        }
                        .padding(16)
                        .background(Color(red: 0.07, green: 0.10, blue: 0.17))
                        .cornerRadius(16)
                    }
                    .padding(16)
                }
            }
            .navigationBarHidden(true)
        }
        .navigationViewStyle(.stack)
    }
}

struct RemoteControlScreen: View {
    @ObservedObject var client: RemoteSessionClient

    @State private var selectedMonitor: Int = -1
    @State private var touchMode: Int = 0 // 0=原生触控, 1=鼠标指针
    @State private var fpsIndex: Int = 1  // 60 Hz
    @State private var qualityIndex: Int = 1 // 智能444
    @State private var showPanel = false
    @State private var showTextSheet = false
    @State private var textToSend = ""
    @State private var resetZoomToken = 0

    // Draggable vertical edge pill position offset
    @State private var pillOffset = CGSize.zero
    @State private var pillLastOffset = CGSize.zero

    private let fpsOptions = [30, 60, 90, 120]
    private let qualityValues = [78, 98]
    private let qualityNames = ["流畅", "智能444"]

    var body: some View {
        ZStack {
            RemoteDesktopRepresentable(
                client: client,
                touchMode: touchMode,
                resetZoomToken: resetZoomToken
            )
            .ignoresSafeArea()

            // Slim vertical translucent draggable edge pill (≡ + ⌨)
            HStack {
                Spacer()
                VStack(spacing: 6) {
                    Button {
                        showPanel.toggle()
                    } label: {
                        Image(systemName: "line.3.horizontal")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white.opacity(0.85))
                            .frame(width: 30, height: 30)
                    }

                    Rectangle()
                        .fill(Color.white.opacity(0.2))
                        .frame(width: 16, height: 0.8)

                    Button {
                        client.sendPowerCommand("touch_keyboard")
                    } label: {
                        Image(systemName: "keyboard")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(.white.opacity(0.85))
                            .frame(width: 30, height: 30)
                    }
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 2)
                .background(Color(red: 0.06, green: 0.09, blue: 0.16).opacity(0.38))
                .overlay(
                    RoundedRectangle(cornerRadius: 18)
                        .stroke(Color.white.opacity(0.22), lineWidth: 0.8)
                )
                .cornerRadius(18)
                .padding(.trailing, 8)
                .offset(pillOffset)
                .gesture(
                    DragGesture()
                        .onChanged { v in
                            pillOffset = CGSize(
                                width: pillLastOffset.width + v.translation.width,
                                height: pillLastOffset.height + v.translation.height
                            )
                        }
                        .onEnded { _ in pillLastOffset = pillOffset }
                )
            }

            if showPanel {
                Color.black.opacity(0.48)
                    .ignoresSafeArea()
                    .onTapGesture { showPanel = false }

                fluentPanel
                    .padding(16)
            }
        }
        .onAppear {
            selectedMonitor = client.monitors.count > 1 ? 0 : -1
            restartStream()
        }
        .sheet(isPresented: $showTextSheet) {
            VStack(spacing: 14) {
                Text("用 iOS 输入法发送到电脑").font(.headline)
                TextField("输入中文或英文", text: $textToSend)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button("取消") { showTextSheet = false }
                        .frame(maxWidth: .infinity)
                    Button("发送") {
                        if !textToSend.isEmpty {
                            client.sendKey(virtualKey: 0, isDown: true, unicodeText: textToSend)
                            textToSend = ""
                        }
                        showTextSheet = false
                    }
                    .frame(maxWidth: .infinity)
                    .buttonStyle(.borderedProminent)
                }
                Spacer()
            }
            .padding(20)
        }
    }

    private var fluentPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(client.hostDeviceName)
                        .font(.headline)
                        .foregroundColor(.white)
                    Text(client.statsText)
                        .font(.caption2)
                        .foregroundColor(.gray)
                }
                Spacer()
                Button("断开") {
                    client.disconnect(notify: true)
                }
                .font(.caption.bold())
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.red)
                .foregroundColor(.white)
                .cornerRadius(8)

                Button {
                    showPanel = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.bold())
                        .padding(8)
                        .background(Color.white.opacity(0.12))
                        .foregroundColor(.white)
                        .cornerRadius(8)
                }
            }

            // Monitor Switcher
            if !client.monitors.isEmpty {
                HStack(spacing: 4) {
                    ForEach(client.monitors) { m in
                        monitorButton(idx: m.index, title: "屏\(m.index + 1) (\(m.width)×\(m.height))")
                    }
                    if client.monitors.count > 1 {
                        monitorButton(idx: -1, title: "全部")
                    }
                }
                .padding(3)
                .background(Color.black.opacity(0.4))
                .cornerRadius(10)
            }

            // Tile Grid
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                tileButton(touchMode == 0 ? "原生触控" : "鼠标指针", active: true) {
                    touchMode = (touchMode + 1) % 2
                }
                tileButton("重置缩放") {
                    resetZoomToken += 1
                    showPanel = false
                }
                tileButton("\(fpsOptions[fpsIndex]) Hz") {
                    fpsIndex = (fpsIndex + 1) % fpsOptions.count
                    restartStream()
                }
                tileButton(qualityNames[qualityIndex]) {
                    qualityIndex = (qualityIndex + 1) % qualityValues.count
                    restartStream()
                }
                tileButton("电脑键盘") {
                    client.sendPowerCommand("touch_keyboard")
                    showPanel = false
                }
                tileButton("手机打字") {
                    showPanel = false
                    showTextSheet = true
                }
                tileButton("发剪贴板") {
                    if let s = UIPasteboard.general.string, !s.isEmpty {
                        client.sendClipboard(s)
                    }
                    showPanel = false
                }
                tileButton("恢复桌面") {
                    client.sendPowerCommand("recover_console")
                    showPanel = false
                }
            }

            HStack(spacing: 6) {
                quickKey("ESC", vk: 0x1B)
                quickKey("Win", vk: 0x5B)
                Button("锁屏") {
                    client.sendPowerCommand("lock")
                    showPanel = false
                }
                .font(.caption.bold())
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(Color.white.opacity(0.1))
                .foregroundColor(.yellow)
                .cornerRadius(8)
            }
        }
        .padding(16)
        .frame(maxWidth: 440)
        .background(Color(red: 0.07, green: 0.10, blue: 0.17).opacity(0.96))
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
        .cornerRadius(18)
    }

    private func monitorButton(idx: Int, title: String) -> some View {
        Button {
            selectedMonitor = idx
            resetZoomToken += 1
            restartStream()
            showPanel = false
        } label: {
            Text(title)
                .font(.caption2.bold())
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(selectedMonitor == idx ? Color.blue : Color.clear)
                .foregroundColor(selectedMonitor == idx ? .white : .gray)
                .cornerRadius(8)
        }
    }

    private func tileButton(_ title: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.bold())
                .frame(maxWidth: .infinity)
                .frame(height: 42)
                .background(active ? Color.blue : Color.white.opacity(0.1))
                .foregroundColor(.white)
                .cornerRadius(10)
        }
    }

    private func quickKey(_ title: String, vk: Int) -> some View {
        Button(title) {
            client.sendKey(virtualKey: vk, isDown: true)
            client.sendKey(virtualKey: vk, isDown: false)
        }
        .font(.caption)
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .background(Color.white.opacity(0.1))
        .foregroundColor(.white)
        .cornerRadius(8)
    }

    private func restartStream() {
        client.startScreen(
            fps: fpsOptions[fpsIndex],
            quality: qualityValues[qualityIndex],
            scale: 1.0,
            viewOnly: false,
            monitorIndex: selectedMonitor
        )
    }
}
