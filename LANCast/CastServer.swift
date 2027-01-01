import Foundation
import Network
import Combine

/// 局域网投屏接收端。
///
/// 与 Android 版 `com.dsh.cast` 使用同一套 DSHC/1 协议：
/// - UDP 5001（同时兼容 UDP 5000 探测）：收到以 `DSHC/1` 开头的发现包后，回 `DSHC/1 5000`
/// - TCP 5000：客户端先发一行 `DSHC/1 ...\n`，服务端回 `OK 1\n`
/// - 之后是帧：[UInt32 大端长度][UInt8 类型][长度-1 字节负载]
///   - 0 = 文本配置 `w=720;h=1280;fps=30`
///   - 1 = 编码参数 [UInt16 spsLen][sps][UInt16 ppsLen][pps]
///   - 2 = 视频帧 [UInt8 flags(bit0=关键帧)][Annex-B H.264]
final class CastServer: ObservableObject {
    static let videoPort: UInt16 = 5000
    static let discoveryPort: UInt16 = 5001

    @Published private(set) var isRunning = false
    @Published private(set) var statusText = "未开始"
    @Published private(set) var localAddress = CastServer.localIPv4() ?? "未知"
    @Published private(set) var connectedPeer: String?
    @Published private(set) var logLines: [String] = []

    let player = H264Player()

    private let queue = DispatchQueue(label: "com.dsh.cast.network")
    private let logLock = NSLock()
    private var videoListener: NWListener?
    private var discoveryListener: NWListener?
    private var discoveryAliasListener: NWListener?
    private var session: ClientSession?

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    // MARK: - 控制

    func toggle() {
        isRunning ? stop() : start()
    }

    func start() {
        guard !isRunning else { return }
        do {
            let tcpParams = NWParameters.tcp
            tcpParams.allowLocalEndpointReuse = true
            let tcp = try NWListener(using: tcpParams, on: NWEndpoint.Port(rawValue: Self.videoPort)!)

            let udpParams = NWParameters.udp
            udpParams.allowLocalEndpointReuse = true
            let udp = try NWListener(using: udpParams, on: NWEndpoint.Port(rawValue: Self.discoveryPort)!)

            tcp.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            tcp.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .ready:
                    self.setStatus("已监听 TCP \(Self.videoPort) / UDP \(Self.discoveryPort)")
                    self.log("服务已启动，本机地址 \(self.localAddress)")
                case .failed(let error):
                    self.fail("监听失败: \(error.localizedDescription)")
                default:
                    break
                }
            }
            udp.newConnectionHandler = { [weak self] connection in
                self?.answerDiscovery(connection)
            }
            udp.stateUpdateHandler = { [weak self] state in
                if case .failed(let error) = state {
                    self?.fail("发现服务异常: \(error.localizedDescription)")
                }
            }

            // 兼容：有些发送端直接向 UDP 5000 探测，这里同样应答（5000 端口 TCP/UDP 不冲突）。
            let udpAliasParams = NWParameters.udp
            udpAliasParams.allowLocalEndpointReuse = true
            let udpAlias = try? NWListener(using: udpAliasParams, on: NWEndpoint.Port(rawValue: Self.videoPort)!)
            udpAlias?.newConnectionHandler = { [weak self] connection in
                self?.answerDiscovery(connection)
            }

            videoListener = tcp
            discoveryListener = udp
            discoveryAliasListener = udpAlias
            tcp.start(queue: queue)
            udp.start(queue: queue)
            udpAlias?.start(queue: queue)

            isRunning = true
            if let ip = Self.localIPv4() { localAddress = ip }
            setStatus("等待设备连接…")
        } catch {
            fail("启动失败: \(error.localizedDescription)")
        }
    }

    func stop() {
        session?.close()
        session = nil
        videoListener?.cancel()
        discoveryListener?.cancel()
        discoveryAliasListener?.cancel()
        videoListener = nil
        discoveryListener = nil
        discoveryAliasListener = nil
        player.reset()
        isRunning = false
        connectedPeer = nil
        setStatus("已停止")
        log("服务已停止")
    }

    /// 重新读取本机局域网 IP（从后台回到前台、网络切换后调用）。
    func refreshLocalAddress() {
        guard let ip = Self.localIPv4() else { return }
        DispatchQueue.main.async { [weak self] in self?.localAddress = ip }
    }

    // MARK: - UDP 发现

    private func answerDiscovery(_ connection: NWConnection) {
        connection.stateUpdateHandler = { state in
            if case .failed = state { connection.cancel() }
        }
        connection.start(queue: queue)
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self = self else {
                connection.cancel()
                return
            }
            defer { connection.cancel() }
            guard error == nil, let data = data, !data.isEmpty,
                  let text = String(data: data, encoding: .utf8),
                  text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("DSHC/1") else {
                return
            }
            let reply = Data("DSHC/1 \(Self.videoPort)".utf8)
            connection.send(content: reply, completion: .contentProcessed { _ in
                connection.cancel()
            })
            self.log("收到发现请求")
        }
    }

    // MARK: - TCP 客户端

    private func accept(_ connection: NWConnection) {
        let peer = Self.describe(connection.endpoint)

        session?.close()
        let newSession = ClientSession(
            connection: connection,
            player: player,
            log: { [weak self] line in self?.log(line) },
            onClose: { [weak self] in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if self.connectedPeer == peer {
                        self.connectedPeer = nil
                        if self.isRunning { self.setStatus("等待设备连接…") }
                    }
                }
            }
        )
        session = newSession
        DispatchQueue.main.async {
            self.connectedPeer = peer
            self.setStatus("已接入 \(peer)")
        }
        log("设备接入: \(peer)")
        newSession.start(on: queue)
    }

    // MARK: - 界面状态

    private func setStatus(_ text: String) {
        if Thread.isMainThread {
            statusText = text
        } else {
            DispatchQueue.main.async { [weak self] in self?.statusText = text }
        }
    }

    private func fail(_ text: String) {
        log(text)
        setStatus(text)
        DispatchQueue.main.async { [weak self] in
            self?.isRunning = false
        }
        videoListener?.cancel()
        discoveryListener?.cancel()
        discoveryAliasListener?.cancel()
        videoListener = nil
        discoveryListener = nil
        discoveryAliasListener = nil
    }

    private func log(_ line: String) {
        let stamp = Self.timeFormatter.string(from: Date())
        print("[cast] \(line)")
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.logLines.append("\(stamp) \(line)")
            if self.logLines.count > 120 {
                self.logLines.removeFirst(self.logLines.count - 120)
            }
        }
    }

    // MARK: - 工具

    /// endpoint 描述形如 `192.168.1.5:52344`，去掉端口只留地址。
    private static func describe(_ endpoint: NWEndpoint) -> String {
        let text = "\(endpoint)"
        if let host = text.split(separator: ":").first, !host.isEmpty {
            return String(host)
        }
        return text
    }

    /// 获取本机局域网 IPv4 地址（与安卓端一致：遍历所有已启用网卡，不再写死 `en0`）。
    /// iOS 不保证 Wi-Fi 网卡一定叫 `en0`，之前写死会导致显示的 IP 和实际局域网不一致或取不到。
    /// 规则：只取已启用、非回环的 IPv4，排除 127.x、169.254.x（未拿到 DHCP 的链路本地地址）和
    /// VPN/虚拟网卡；有 en0 优先用 en0，否则用其他物理网卡（如 en1）。
    static func localIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(first) }

        var wifi: String?
        var fallback: String?
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            defer { pointer = current.pointee.ifa_next }
            let interface = current.pointee

            let flags = interface.ifa_flags
            guard (flags & UInt32(IFF_UP)) != 0, (flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            guard let address = interface.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET) else { continue }

            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let length = socklen_t(address.pointee.sa_len)
            guard getnameinfo(address, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else {
                continue
            }
            let ip = String(cString: host)
            guard !ip.isEmpty, ip != "0.0.0.0",
                  !ip.hasPrefix("127."), !ip.hasPrefix("169.254.") else { continue }

            let name = String(cString: interface.ifa_name)
            if name == "en0" {
                if wifi == nil { wifi = ip }
                continue
            }
            let virtualPrefixes = ["utun", "ppp", "ipsec", "awdl", "llw", "anpi", "bridge", "ap", "gif", "stf", "vmenet"]
            if virtualPrefixes.contains(where: { name.hasPrefix($0) }) { continue }
            if fallback == nil { fallback = ip }
        }
        return wifi ?? fallback
    }
}

// MARK: - 单个客户端的帧解析

final class ClientSession {
    private let connection: NWConnection
    private let player: H264Player
    private let log: (String) -> Void
    private let onClose: () -> Void

    private var buffer = Data()
    private var handshaked = false
    private var closed = false
    private var frames = 0
    private var lastStats = Date()
    private var lastBytes = 0

    init(connection: NWConnection,
         player: H264Player,
         log: @escaping (String) -> Void,
         onClose: @escaping () -> Void) {
        self.connection = connection
        self.player = player
        self.log = log
        self.onClose = onClose
    }

    func start(on queue: DispatchQueue) {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                self.receive()
            case .failed(let error):
                self.log("连接异常: \(error.localizedDescription)")
                self.close()
            case .cancelled:
                self.close()
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    func close() {
        guard !closed else { return }
        closed = true
        connection.cancel()
        player.reset()
        onClose()
    }

    private func receive() {
        guard !closed else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self = self, !self.closed else { return }
            if let data = data, !data.isEmpty {
                self.buffer.append(data)
                self.process()
            }
            if let error = error {
                self.log("连接结束: \(error.localizedDescription)")
                self.close()
                return
            }
            if isComplete {
                self.log("对端断开")
                self.close()
                return
            }
            self.receive()
        }
    }

    private func process() {
        if !handshaked {
            guard let newline = buffer.firstIndex(of: 0x0A) else {
                if buffer.count > 64 {
                    log("握手失败: 头部过长")
                    close()
                }
                return
            }
            let lineData = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            let line = String(decoding: lineData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("DSHC/1") else {
                send(Data("ERR protocol\n".utf8))
                log("握手失败: \(line)")
                close()
                return
            }
            handshaked = true
            send(Data("OK 1\n".utf8))
            log("握手成功")
        }

        while handshaked, buffer.count >= 4 {
            let base = buffer.startIndex
            let length = UInt32(buffer[base]) << 24
                | UInt32(buffer[base + 1]) << 16
                | UInt32(buffer[base + 2]) << 8
                | UInt32(buffer[base + 3])
            guard length >= 1, length <= 8 * 1024 * 1024 else {
                log("长度异常 \(length)，断开")
                close()
                return
            }
            let total = 4 + Int(length)
            guard buffer.count >= total else { return }

            let type = buffer[base + 4]
            let payload = buffer.subdata(in: (base + 5)..<(base + total))
            buffer.removeSubrange(base..<(base + total))
            lastBytes = payload.count

            switch type {
            case 0:
                handleConfig(payload)
            case 1:
                handleParameterSets(payload)
            case 2:
                handleFrame(payload)
            default:
                log("未知类型 \(type)，忽略 \(payload.count) 字节")
            }
        }
    }

    private func handleConfig(_ payload: Data) {
        guard let text = String(data: payload, encoding: .utf8) else { return }
        var width = 0, height = 0, fps = 0
        for part in text.split(separator: ";") {
            let pair = part.split(separator: "=")
            guard pair.count == 2, let value = Int(pair[1].trimmingCharacters(in: .whitespaces)) else { continue }
            switch pair[0].trimmingCharacters(in: .whitespaces) {
            case "w": width = value
            case "h": height = value
            case "fps": fps = value
            default: break
            }
        }
        player.updateConfig(width: width, height: height, fps: fps)
        log("配置: \(text)")
    }

    private func handleParameterSets(_ payload: Data) {
        guard payload.count >= 4 else { return }
        let b = [UInt8](payload)
        let spsLength = Int(b[0]) << 8 | Int(b[1])
        guard b.count >= 2 + spsLength + 2 else { return }
        let sps = payload.subdata(in: (payload.startIndex + 2)..<(payload.startIndex + 2 + spsLength))
        let ppsOffset = 2 + spsLength
        let ppsLength = Int(b[ppsOffset]) << 8 | Int(b[ppsOffset + 1])
        guard b.count >= ppsOffset + 2 + ppsLength else { return }
        let pps = payload.subdata(in: (payload.startIndex + ppsOffset + 2)..<(payload.startIndex + ppsOffset + 2 + ppsLength))
        player.setParameterSets(sps: sps, pps: pps)
        log("收到 SPS/PPS: \(sps.count)/\(pps.count) 字节")
    }

    private func handleFrame(_ payload: Data) {
        guard payload.count >= 2 else { return }
        let flags = payload[payload.startIndex]
        let isKeyframe = (flags & 1) != 0
        let frame = payload.subdata(in: (payload.startIndex + 1)..<payload.endIndex)
        player.submit(frame: frame, isKeyframe: isKeyframe)
        frames += 1

        let now = Date()
        if now.timeIntervalSince(lastStats) > 2 {
            let fps = Double(frames) / now.timeIntervalSince(lastStats)
            let fpsText = String(format: "%.1f", fps)
            log("已收 \(frames) 帧，\(fpsText) 帧/秒，最近 \(lastBytes) 字节")
            frames = 0
            lastStats = now
        }
    }

    private func send(_ data: Data) {
        connection.send(content: data, completion: .contentProcessed { _ in })
    }
}
