import Foundation

/// Общий код приложения и службы: разбор ключей, конфигурация движка, обмен через сокет.

let helperVersion = 303
let tunnelDNS = "172.29.0.2"

struct TunnelError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct AccessKey {
    let host: String
    let port: Int
    let label: String
    private let fields: [String: Any]

    var address: String { (host.contains(":") ? "[\(host)]" : host) + ":\(port)" }

    /// Исходящее подключение sing-box. Имя сервера заранее превращает в IP служба.
    func outbound(serverIP: String) -> [String: Any] {
        var o = fields
        o["tag"] = "proxy"
        o["server"] = serverIP
        o["server_port"] = port
        return o
    }

    init(_ input: String) throws {
        let parts = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let link = parts[0]
        label = parts.count > 1 ? (parts[1].removingPercentEncoding ?? parts[1]) : ""
        if link.hasPrefix("ss://") {
            (host, port, fields) = try AccessKey.shadowsocks(link)
        } else if link.hasPrefix("vless://") {
            (host, port, fields) = try AccessKey.vless(link)
        } else {
            throw TunnelError("Нужна ссылка ss:// или vless://")
        }
    }

    private static func base64(_ s: String) -> String? {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.hasSuffix("=") { t.removeLast() }
        t += String(repeating: "=", count: (4 - t.count % 4) % 4)
        return Data(base64Encoded: t).flatMap { String(data: $0, encoding: .utf8) }
    }

    private static func endpoint(_ u: URLComponents) throws -> (String, Int) {
        guard var host = u.host, !host.isEmpty, let port = u.port, (1...65535).contains(port),
              u.path.isEmpty || u.path == "/" else { throw TunnelError("Неверный адрес сервера в ссылке") }
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        return (host, port)
    }

    private static func shadowsocks(_ link: String) throws -> (String, Int, [String: Any]) {
        var text = link
        if !text.contains("@") {
            // Старый формат: в base64 закодирована вся ссылка.
            let body = text.dropFirst(5).split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
            guard let plain = base64(body.hasSuffix("/") ? String(body.dropLast()) : body),
                  let at = plain.lastIndex(of: "@"),
                  let auth = String(plain[..<at]).addingPercentEncoding(withAllowedCharacters: .alphanumerics)
            else { throw TunnelError("Неверный ключ ss://") }
            text = "ss://" + auth + plain[at...]
        }
        guard let u = URLComponents(string: text), let user = u.user else { throw TunnelError("Неверный ключ ss://") }
        for item in u.queryItems ?? [] where item.name != "outline" {
            throw TunnelError("Параметр «\(item.name)» в ключах ss:// пока не поддерживается")
        }
        let auth: String
        if let password = u.password { auth = user + ":" + password }
        else if user.contains(":") { auth = user }
        else if let decoded = base64(user) { auth = decoded }
        else { throw TunnelError("Неверный ключ ss://") }
        guard let colon = auth.firstIndex(of: ":") else { throw TunnelError("Неверный ключ ss://") }
        let method = String(auth[..<colon]), password = String(auth[auth.index(after: colon)...])
        let methods = ["aes-128-gcm", "aes-192-gcm", "aes-256-gcm", "chacha20-ietf-poly1305",
                       "2022-blake3-aes-128-gcm", "2022-blake3-aes-256-gcm", "2022-blake3-chacha20-poly1305"]
        guard methods.contains(method), !password.isEmpty else { throw TunnelError("Неподдерживаемый шифр") }
        let (host, port) = try endpoint(u)
        return (host, port, ["type": "shadowsocks", "method": method, "password": password])
    }

    private static func vless(_ link: String) throws -> (String, Int, [String: Any]) {
        guard let u = URLComponents(string: link), let user = u.user, let uuid = UUID(uuidString: user)
        else { throw TunnelError("Неверный ключ vless://") }
        let (host, port) = try endpoint(u)
        var q: [String: String] = [:]
        for item in u.queryItems ?? [] { q[item.name] = item.value ?? "" }
        guard ["", "tcp", "raw"].contains(q["type"] ?? "") else { throw TunnelError("Для vless:// поддерживается только транспорт TCP") }
        guard ["", "none"].contains(q["encryption"] ?? "") else { throw TunnelError("Этот вид шифрования vless:// не поддерживается") }
        let flow = q["flow"] ?? ""
        guard ["", "xtls-rprx-vision"].contains(flow) else { throw TunnelError("Неподдерживаемый flow в ссылке vless://") }
        let security = q["security"] ?? ""
        // Без TLS трафик VLESS не зашифрован, поэтому такие ссылки не принимаем.
        guard security == "reality" || security == "tls" else { throw TunnelError("Нужна ссылка vless:// с Reality или TLS") }
        let fingerprint = q["fp"] ?? ""
        var tls: [String: Any] = ["enabled": true, "server_name": (q["sni"] ?? "").isEmpty ? host : q["sni"]!,
                                  "utls": ["enabled": true, "fingerprint": fingerprint.isEmpty ? "chrome" : fingerprint]]
        if security == "reality" {
            guard let key = q["pbk"], !key.isEmpty else { throw TunnelError("В ссылке нет ключа Reality (pbk)") }
            tls["reality"] = ["enabled": true, "public_key": key, "short_id": q["sid"] ?? ""]
        }
        var o: [String: Any] = ["type": "vless", "uuid": uuid.uuidString.lowercased(), "tls": tls]
        if !flow.isEmpty { o["flow"] = flow }
        return (host, port, o)
    }
}

/// Полный туннель: весь IPv4 через VPN, DNS через VPN, IPv6 и QUIC отклоняются сразу.
func engineConfig(_ key: AccessKey, serverIP: String) throws -> Data {
    let config: [String: Any] = [
        "log": ["level": "warn", "timestamp": true],
        "dns": ["servers": [["type": "tcp", "tag": "remote", "server": "1.1.1.1", "detour": "proxy"]],
                "final": "remote", "strategy": "ipv4_only"],
        "inbounds": [["type": "tun", "tag": "tun-in", "address": ["172.29.0.1/30", "fdfe:dcba:9876::1/126"],
                      "mtu": 1400, "auto_route": true, "strict_route": true, "stack": "gvisor"] as [String: Any]],
        "outbounds": [key.outbound(serverIP: serverIP)],
        "route": ["auto_detect_interface": true, "final": "proxy", "rules": [
            ["port": 53, "action": "hijack-dns"],
            ["ip_version": 6, "action": "reject", "method": "default", "no_drop": true],
            ["network": "udp", "port": 443, "action": "reject", "method": "default", "no_drop": true]
        ] as [[String: Any]]] as [String: Any]
    ]
    return try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys])
}

// MARK: - Сокет: одна строка JSON в запросе, одна в ответе

func socketPath(uid: uid_t) -> String { "/var/run/itunel3-\(uid).sock" }

func withSocketAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw TunnelError("Слишком длинный путь сокета") }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
}

func setTimeout(_ fd: Int32, seconds: Int) {
    var t = timeval(tv_sec: seconds, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
}

func readMessage(_ fd: Int32) -> [String: Any]? {
    var data = Data(), chunk = [UInt8](repeating: 0, count: 4096)
    while data.count < 65536 {
        let n = read(fd, &chunk, chunk.count)
        if n <= 0 { return nil }
        data.append(contentsOf: chunk[0..<n])
        if let end = data.firstIndex(of: 10) {
            return (try? JSONSerialization.jsonObject(with: data[..<end])) as? [String: Any]
        }
    }
    return nil
}

@discardableResult
func writeMessage(_ fd: Int32, _ message: [String: Any]) -> Bool {
    guard var data = try? JSONSerialization.data(withJSONObject: message) else { return false }
    data.append(10)
    return data.withUnsafeBytes { raw in
        var sent = 0
        while sent < raw.count {
            let n = write(fd, raw.baseAddress! + sent, raw.count - sent)
            if n <= 0 { return false }
            sent += n
        }
        return true
    }
}

/// Запрос приложения к службе.
func askHelper(_ request: [String: Any], timeout: Int = 30) throws -> [String: Any] {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw TunnelError("Не удалось открыть сокет") }
    defer { close(fd) }
    setTimeout(fd, seconds: timeout)
    let connected = try withSocketAddress(socketPath(uid: getuid())) { connect(fd, $0, $1) }
    guard connected == 0 else { throw TunnelError("VPN-служба не установлена") }
    guard writeMessage(fd, request), let reply = readMessage(fd) else { throw TunnelError("Служба не ответила") }
    if let error = reply["error"] as? String { throw TunnelError(error) }
    return reply
}
