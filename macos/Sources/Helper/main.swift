import Foundation

// Служба launchd с правами root. Принимает от одного пользователя только ключ туннеля;
// конфигурацию движка всегда составляет сама.

let root = "/Library/Application Support/iTUNEL"
let enginePath = root + "/sing-box"
let configPath = root + "/run-config.json"
let dnsBackupPath = root + "/dns-before-vpn.json"
let engineLog = "/Library/Logs/iTUNEL-engine.log"

func log(_ text: String) {
    FileHandle.standardError.write("\(ISO8601DateFormatter().string(from: Date())) \(text)\n".data(using: .utf8)!)
}

@discardableResult
func run(_ path: String, _ arguments: [String]) -> (status: Int32, output: String) {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = arguments
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (-1, error.localizedDescription) }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}

func isIP(_ s: String) -> Bool {
    var v4 = in_addr(), v6 = in6_addr()
    return inet_pton(AF_INET, s, &v4) == 1 || inet_pton(AF_INET6, s, &v6) == 1
}

/// IPv4 сервера. Вызывается до смены системного DNS.
func resolve(_ host: String) throws -> String {
    if isIP(host) { return host }
    var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
    hints.ai_family = AF_INET
    hints.ai_socktype = SOCK_STREAM
    guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { throw TunnelError("Не найден сервер \(host)") }
    defer { freeaddrinfo(list) }
    var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    guard getnameinfo(first.pointee.ai_addr, first.pointee.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0
    else { throw TunnelError("Не найден сервер \(host)") }
    return String(cString: name)
}

/// Создаёт файл, доступный только root. При неудаче сообщает причину, которую назвала система.
func writePrivate(_ data: Data, to path: String) throws {
    func fail(_ step: String) -> TunnelError {
        let reason = String(cString: strerror(errno))
        log("\(step) \(path): \(reason)")
        return TunnelError("Не удалось записать конфигурацию (\(step)): \(reason)")
    }
    // Папку могли удалить, пока служба работала.
    if mkdir(root, 0o755) == 0 { chmod(root, 0o755) } else if errno != EEXIST { throw fail("mkdir") }
    if unlink(path) != 0 && errno != ENOENT { throw fail("unlink") }
    let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw fail("open") }
    defer { close(fd) }
    let bytes = [UInt8](data)
    var sent = 0
    while sent < bytes.count {
        let n = bytes[sent...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        guard n > 0 else { throw fail("write") }
        sent += n
    }
}

// MARK: - Системный DNS

enum SystemDNS {
    private static let tool = "/usr/sbin/networksetup"

    private static func services() -> [String] {
        // Первая строка: пояснение. Звёздочкой отмечены выключенные службы.
        run(tool, ["-listallnetworkservices"]).output.split(separator: "\n").dropFirst().map(String.init).filter { !$0.hasPrefix("*") }
    }

    static func flush() {
        run("/usr/bin/dscacheutil", ["-flushcache"])
        run("/usr/bin/killall", ["-HUP", "mDNSResponder"])
    }

    static func apply() throws {
        let names = services()
        guard !names.isEmpty else { throw TunnelError("Не найдена сетевая служба macOS") }
        if !FileManager.default.fileExists(atPath: dnsBackupPath) {
            var saved: [String: [String]] = [:]
            for name in names {
                saved[name] = run(tool, ["-getdnsservers", name]).output.split(separator: "\n").map(String.init)
                    // 127.0.0.1 могла оставить прежняя версия iTUNEL.
                    .filter { isIP($0) && $0 != tunnelDNS && $0 != "127.0.0.1" }
            }
            try JSONSerialization.data(withJSONObject: saved).write(to: URL(fileURLWithPath: dnsBackupPath), options: .atomic)
        }
        for name in names { run(tool, ["-setdnsservers", name, tunnelDNS]) }
        flush()
    }

    static func restore() {
        guard let data = FileManager.default.contents(atPath: dnsBackupPath) else { return }
        guard let saved = (try? JSONSerialization.jsonObject(with: data)) as? [String: [String]] else {
            log("DNS backup is damaged, left as is"); return
        }
        var ok = true
        let present = Set(services())
        for (name, servers) in saved where present.contains(name) {
            let r = run(tool, ["-setdnsservers", name] + (servers.isEmpty ? ["Empty"] : servers))
            if r.status != 0 { ok = false; log("DNS restore failed for \(name): \(r.output)") }
        }
        if ok { try? FileManager.default.removeItem(atPath: dnsBackupPath) }
        flush()
    }
}

// MARK: - Движок. Все методы вызываются в очереди queue

final class Engine {
    let queue = DispatchQueue(label: "itunel.engine")
    private var process: Process?
    private var attempt = 0          // меняется при каждом подключении и отключении
    private var failures = 0
    private var state = "off"        // off, connecting, on
    private var status = "Отключён"
    private var tunnelID = ""

    func report() -> [String: Any] { ["version": helperVersion, "state": state, "status": status, "id": tunnelID] }

    func connect(id: String, link: String) throws {
        let key = try AccessKey(link)
        disconnect()
        let ip = try resolve(key.host)
        let data = try engineConfig(key, serverIP: ip)
        // Файл содержит ключ: создаём его сразу доступным только root.
        try writePrivate(data, to: configPath)
        guard FileManager.default.isExecutableFile(atPath: enginePath)
        else { throw TunnelError("Файлы VPN-службы повреждены. Переустановите службу") }
        let check = run(enginePath, ["check", "-c", configPath])
        guard check.status == 0 else {
            log("engine rejected config: \(check.output)")
            try? FileManager.default.removeItem(atPath: configPath)
            throw TunnelError("Движок не принял параметры ключа")
        }
        FileManager.default.createFile(atPath: engineLog, contents: nil, attributes: [.posixPermissions: 0o600])
        attempt += 1
        failures = 0
        tunnelID = id
        state = "connecting"
        status = "Подключение…"
        start(attempt)
    }

    func disconnect(_ reason: String = "Отключён") {
        attempt += 1
        if let p = process {
            process = nil
            p.terminate()
            let deadline = Date().addingTimeInterval(5)
            while p.isRunning && Date() < deadline { usleep(50_000) }
            if p.isRunning { kill(p.processIdentifier, SIGKILL); p.waitUntilExit() }
        }
        SystemDNS.restore()
        try? FileManager.default.removeItem(atPath: configPath)
        state = "off"
        status = reason
        tunnelID = ""
    }

    private func start(_ current: Int) {
        guard current == attempt else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: enginePath)
        p.arguments = ["run", "-c", configPath]
        p.currentDirectoryURL = URL(fileURLWithPath: root)
        p.standardInput = FileHandle.nullDevice
        if let h = FileHandle(forWritingAtPath: engineLog) {
            h.seekToEndOfFile()
            p.standardOutput = h
            p.standardError = h
        }
        p.terminationHandler = { [weak self] ended in
            self?.queue.async { self?.ended(current, ended.terminationStatus) }
        }
        do { try p.run() } catch { disconnect("Не удалось запустить движок"); return }
        process = p
        queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.started(current) }
    }

    private func ended(_ current: Int, _ code: Int32) {
        guard current == attempt else { return }
        process = nil
        failures += 1
        log("engine exited with \(code), failure \(failures)")
        if failures >= 5 { disconnect("Движок остановился. Подробности в журнале"); return }
        state = "connecting"
        status = "Восстановление…"
        queue.asyncAfter(deadline: .now() + Double(2 << failures)) { [weak self] in self?.start(current) }
    }

    private func started(_ current: Int) {
        guard current == attempt, process?.isRunning == true else { return }
        do { try SystemDNS.apply() } catch { disconnect(error.localizedDescription); return }
        // Один запрос через туннель, без постоянного опроса. Ждём вне очереди, чтобы работала отмена.
        DispatchQueue.global().async { [weak self] in
            var ok = false
            for _ in 0..<3 where !ok {
                ok = run("/usr/bin/curl", ["-q", "-sf", "-o", "/dev/null", "--noproxy", "*", "--max-time", "8",
                                          "https://www.gstatic.com/generate_204"]).status == 0
                if !ok { sleep(1) }
            }
            self?.queue.async {
                guard let self = self, current == self.attempt, self.process != nil else { return }
                self.state = "on"
                self.status = ok ? "Подключён" : "Туннель включён, но сайты не отвечают"
                if ok { self.failures = 0 }
            }
        }
    }
}

// MARK: - Запуск

// Для проверок при сборке: ключ из stdin, конфигурация в stdout. Прав root не требует.
if CommandLine.arguments.dropFirst().first == "--config" {
    do {
        let key = try AccessKey(readLine() ?? "")
        FileHandle.standardOutput.write(try engineConfig(key, serverIP: key.host))
        exit(0)
    } catch {
        log(error.localizedDescription)
        exit(1)
    }
}

guard geteuid() == 0, CommandLine.arguments.count == 2, let owner = uid_t(CommandLine.arguments[1]), owner >= 500 else {
    log("Helper requires root and a valid user UID")
    exit(1)
}
signal(SIGPIPE, SIG_IGN)
umask(0o077)
// Если Mac выключился с включённым VPN, возвращаем прежний DNS.
SystemDNS.restore()
try? FileManager.default.removeItem(atPath: configPath)

let engine = Engine()
var signalSources: [DispatchSourceSignal] = []
for number in [SIGTERM, SIGINT] {
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: engine.queue)
    source.setEventHandler { engine.disconnect(); exit(0) }
    source.resume()
    signalSources.append(source)
}

let path = socketPath(uid: owner)
unlink(path)
let server = socket(AF_UNIX, SOCK_STREAM, 0)
let bound = (try? withSocketAddress(path) { bind(server, $0, $1) }) ?? -1
guard server >= 0, bound == 0, chown(path, owner, gid_t.max) == 0, chmod(path, 0o600) == 0, listen(server, 8) == 0 else {
    log("Cannot open socket: \(String(cString: strerror(errno)))")
    exit(1)
}

func handle(_ client: Int32) {
    defer { close(client) }
    setTimeout(client, seconds: 5)
    var uid = uid_t.max, gid = gid_t.max
    guard getpeereid(client, &uid, &gid) == 0, uid == owner || uid == 0, let request = readMessage(client) else { return }
    let reply: [String: Any] = engine.queue.sync {
        do {
            switch request["command"] as? String {
            case "status": break
            case "connect": try engine.connect(id: request["id"] as? String ?? "", link: request["key"] as? String ?? "")
            case "disconnect": engine.disconnect()
            default: throw TunnelError("Неизвестная команда")
            }
            return engine.report()
        } catch {
            return ["error": error.localizedDescription]
        }
    }
    writeMessage(client, reply)
}

Thread.detachNewThread {
    while true {
        let client = accept(server, nil, nil)
        if client >= 0 { DispatchQueue.global().async { handle(client) } } else { usleep(100_000) }
    }
}
log("iTUNEL helper \(helperVersion) ready")
dispatchMain()
