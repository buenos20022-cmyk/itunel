import AppKit
import Security

// MARK: - Список туннелей: названия в файле, ключи в Keychain

struct Item: Codable, Equatable {
    let id: String
    var name: String
    let address: String
}

final class Store {
    private struct File: Codable { var items: [Item]; var selected: String }
    private static let service = "uk.inspired20000.itunel.tunnels"
    private let url: URL
    private(set) var items: [Item] = []
    private(set) var selected = ""

    init() throws {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("iTUNEL")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appendingPathComponent("tunnels.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard let file = try? JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        else { throw TunnelError("Повреждён список туннелей: \(url.path). Файл не изменён.") }
        items = file.items
        selected = file.selected
    }

    private func save(_ newItems: [Item], _ newSelected: String) throws {
        try JSONEncoder().encode(File(items: newItems, selected: newSelected)).write(to: url, options: .atomic)
        items = newItems
        selected = newSelected
    }

    private static func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id]
    }

    private static func cleanName(_ s: String) -> String {
        String(s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(60))
    }

    func add(name: String, link: String) throws {
        let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = try AccessKey(link)
        var title = Store.cleanName(name)
        if title.isEmpty { title = Store.cleanName(key.label) }
        if title.isEmpty { title = key.host }
        let item = Item(id: UUID().uuidString, name: title, address: key.address)
        var q = Store.query(item.id)
        q[kSecAttrLabel as String] = "iTUNEL: " + title
        q[kSecValueData as String] = Data(link.utf8)
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw TunnelError("Не удалось сохранить ключ в Keychain (\(status))") }
        do { try save(items + [item], selected.isEmpty ? item.id : selected) }
        catch { SecItemDelete(Store.query(item.id) as CFDictionary); throw error }
    }

    func key(_ id: String) throws -> String {
        var q = Store.query(id), result: CFTypeRef?
        q[kSecReturnData as String] = true
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, let link = String(data: data, encoding: .utf8)
        else { throw TunnelError("Ключ недоступен в Keychain (\(status)). Разрешите доступ или добавьте туннель заново") }
        return link
    }

    func rename(_ id: String, _ name: String) throws {
        let title = Store.cleanName(name)
        guard !title.isEmpty else { throw TunnelError("Введите название") }
        var copy = items
        guard let i = copy.firstIndex(where: { $0.id == id }) else { return }
        copy[i].name = title
        try save(copy, selected)
    }

    func remove(_ id: String) throws {
        let rest = items.filter { $0.id != id }
        try save(rest, selected == id ? rest.first?.id ?? "" : selected)
        let status = SecItemDelete(Store.query(id) as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound { throw TunnelError("Туннель удалён из списка, но ключ остался в Keychain (\(status))") }
    }

    func select(_ id: String) throws { if id != selected { try save(items, id) } }
}

// MARK: - Окно

final class AppDelegate: NSObject, NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private let store: Store
    private let work = DispatchQueue(label: "itunel.client")
    private var window: NSWindow!
    private var statusItem: NSStatusItem!
    private var polling = false
    private var installed = false, working = false
    private var state = "off", status = "", activeID = ""
    private var shownMark = ""

    private let statusDot = NSImageView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private let emptyLabel = NSTextField(labelWithString: "Добавьте ссылку ss:// или vless:// от своего сервера")
    private let toggle = NSButton(title: "Подключить", target: nil, action: nil)
    private let addButton = NSButton(title: "Добавить…", target: nil, action: nil)
    private let renameButton = NSButton(title: "Переименовать…", target: nil, action: nil)
    private let removeButton = NSButton(title: "Удалить…", target: nil, action: nil)
    private let installButton = NSButton(title: "Установить или обновить VPN-службу…", target: nil, action: nil)

    init(store: Store) { self.store = store }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()
        buildWindow()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        refresh()
        poll()
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.poll() }
        showWindow()
    }

    // Нужен, чтобы в полях ввода работали Cmd+V, Cmd+C и Cmd+A.
    private func buildMainMenu() {
        let main = NSMenu(), appItem = NSMenuItem(), editItem = NSMenuItem()
        let app = NSMenu(), edit = NSMenu(title: "Правка")
        app.addItem(withTitle: "Завершить iTUNEL", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        edit.addItem(withTitle: "Вырезать", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Скопировать", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Вставить", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Выбрать всё", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        appItem.submenu = app
        editItem.submenu = edit
        main.addItem(appItem)
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    private func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 400),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "iTUNEL"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 400, height: 320)

        statusLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 3
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        emptyLabel.textColor = .secondaryLabelColor

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tunnel"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 44
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(renameTunnel)
        table.setAccessibilityLabel("Туннели")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        for (button, action) in [(toggle, #selector(toggleVPN)), (addButton, #selector(addTunnel)), (renameButton, #selector(renameTunnel)),
                                 (removeButton, #selector(removeTunnel)), (installButton, #selector(installService))] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
        }
        toggle.controlSize = .large
        toggle.keyEquivalent = "\r"
        let buttons = NSStackView(views: [addButton, renameButton, removeButton])
        let statusRow = NSStackView(views: [statusDot, statusLabel])
        statusRow.spacing = 8
        statusDot.setContentHuggingPriority(.required, for: .horizontal)
        statusDot.setAccessibilityElement(false)
        let stack = NSStackView(views: [statusRow, toggle, installButton, scroll, emptyLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = window.contentView!
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            toggle.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            statusRow.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -40),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 90)
        ])
        window.center()
    }

    @objc private func showWindow() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool { showWindow(); return true }

    // MARK: Состояние

    private var locked: Bool { working || state != "off" }

    private func refresh() {
        table.reloadData()
        if let row = store.items.firstIndex(where: { $0.id == store.selected }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        updateControls()
    }

    private func updateControls() {
        let active = store.items.first { $0.id == activeID }
        if !installed && !working { statusLabel.stringValue = "Установите или обновите VPN-службу" }
        else { statusLabel.stringValue = status + (state == "on" && active != nil ? " · " + active!.name : "") }
        toggle.title = state == "on" ? "Отключить" : state == "connecting" ? "Отменить" : "Подключить"
        toggle.isEnabled = !working && installed && (state != "off" || !store.selected.isEmpty)
        installButton.isHidden = installed
        installButton.isEnabled = !working
        emptyLabel.isHidden = !store.items.isEmpty
        table.isEnabled = !locked
        renameButton.isEnabled = !store.selected.isEmpty
        removeButton.isEnabled = !store.selected.isEmpty && !locked
        showIndicator()
        // Перерисовываем список, только когда изменилась отметка: иначе сбивались бы выбор и прокрутка.
        let mark = activeID + state + status
        if mark != shownMark {
            shownMark = mark
            let rows = IndexSet(integersIn: 0..<store.items.count)
            table.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0))
            if let row = store.items.firstIndex(where: { $0.id == activeID }) { table.scrollRowToVisible(row) }
        }
        statusItem?.button?.setAccessibilityLabel("iTUNEL: " + statusLabel.stringValue)
    }

    private var connected: Bool { state == "on" && status == "Подключён" }
    private var indicatorColor: NSColor { connected ? .systemGreen : state != "off" || working ? .systemOrange : .systemGray }

    /// Зелёный: VPN работает. Оранжевый: подключается или сайты через туннель не отвечают. Серый: выключен.
    private func showIndicator() {
        let color = indicatorColor
        let name = connected ? "checkmark.shield.fill" : state != "off" || working ? "shield.lefthalf.filled" : "shield.slash"
        func symbol(_ name: String, size: CGFloat) -> NSImage? {
            NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .medium))
        }
        statusDot.image = symbol("circle.fill", size: 14)
        statusDot.contentTintColor = color
        var icon = symbol(name, size: 16)
        if color != .systemGray {
            // В строке меню обычные значки одноцветные, цвет задаём явно.
            icon = icon?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: connected ? [.white, color] : [color])))
            icon?.isTemplate = false
        }
        statusItem?.button?.image = icon
        statusItem?.button?.toolTip = "iTUNEL: " + statusLabel.stringValue
    }

    private func accept(_ reply: [String: Any]) {
        installed = (reply["version"] as? Int ?? 0) >= helperVersion
        state = reply["state"] as? String ?? "off"
        status = reply["status"] as? String ?? ""
        activeID = reply["id"] as? String ?? ""
    }

    private func poll() {
        guard !polling, !working else { return }
        polling = true
        work.async {
            let reply = try? askHelper(["command": "status"], timeout: 5)
            DispatchQueue.main.async {
                self.polling = false
                guard !self.working else { return }
                if let reply = reply { self.accept(reply) } else { self.installed = false; self.state = "off"; self.activeID = "" }
                self.updateControls()
            }
        }
    }

    private func show(_ error: Error) {
        showWindow()
        let alert = NSAlert()
        alert.messageText = error.localizedDescription
        alert.alertStyle = .warning
        alert.beginSheetModal(for: window)
    }

    private func perform(_ text: String, _ job: @escaping () throws -> [String: Any]) {
        working = true
        status = text
        updateControls()
        work.async {
            let result = Result { try job() }
            DispatchQueue.main.async {
                self.working = false
                switch result {
                case .success(let reply): self.accept(reply)
                case .failure(let error): self.status = "Отключён"; self.state = "off"; self.show(error)
                }
                self.updateControls()
                self.poll()
            }
        }
    }

    // MARK: Действия

    @objc private func toggleVPN() {
        guard !working, installed else { return }
        if state != "off" { perform("Отключение…") { try askHelper(["command": "disconnect"]) }; return }
        do {
            let id = store.selected
            guard !id.isEmpty else { return }
            let key = try store.key(id)
            perform("Подключение…") { try askHelper(["command": "connect", "id": id, "key": key], timeout: 60) }
        } catch { show(error) }
    }

    private func form(title: String, button: String, name: String, withKey: Bool) -> (name: String, key: String)? {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Отмена")
        let nameField = NSTextField(string: name), keyField = NSTextField()
        // Ссылка видна целиком и переносится по строкам.
        keyField.cell?.wraps = true
        keyField.cell?.isScrollable = false
        keyField.lineBreakMode = .byCharWrapping
        keyField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        nameField.placeholderString = withKey ? "Название (можно не заполнять)" : "Название"
        keyField.placeholderString = "Ссылка ss:// или vless://"
        nameField.setAccessibilityLabel("Название")
        keyField.setAccessibilityLabel("Ссылка")
        nameField.frame = NSRect(x: 0, y: 0, width: 420, height: 24)
        keyField.frame = NSRect(x: 0, y: 34, width: 420, height: 90)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: withKey ? 124 : 24))
        box.addSubview(nameField)
        if withKey { box.addSubview(keyField); keyField.nextKeyView = nameField }
        alert.accessoryView = box
        alert.window.initialFirstResponder = withKey ? keyField : nameField
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn ? (nameField.stringValue, keyField.stringValue) : nil
    }

    private func change(_ action: () throws -> Void) {
        do { try action() } catch { show(error) }
        refresh()
    }

    @objc private func addTunnel() {
        guard let f = form(title: "Новый туннель", button: "Добавить", name: "", withKey: true) else { return }
        change { try store.add(name: f.name, link: f.key) }
    }

    @objc private func renameTunnel() {
        guard let item = store.items.first(where: { $0.id == store.selected }),
              let f = form(title: "Название туннеля", button: "Сохранить", name: item.name, withKey: false) else { return }
        change { try store.rename(item.id, f.name) }
    }

    @objc private func removeTunnel() {
        guard !locked, let item = store.items.first(where: { $0.id == store.selected }) else { return }
        let alert = NSAlert()
        alert.messageText = "Удалить «\(item.name)»?"
        alert.informativeText = "Ключ будет удалён с этого Mac. Чтобы вернуть туннель, понадобится ссылка."
        alert.addButton(withTitle: "Удалить")
        alert.addButton(withTitle: "Отмена")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        change { try store.remove(item.id) }
    }

    @objc private func installService() {
        let app = Bundle.main.bundlePath
        guard app.hasPrefix("/Applications/") else {
            show(TunnelError("Сначала перенесите iTUNEL в папку «Программы» и откройте оттуда"))
            return
        }
        func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let resources = Bundle.main.resourcePath!
        let command = "/bin/bash \(quoted(resources + "/install-helper.sh")) \(quoted(resources)) \(getuid())"
        let literal = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        perform("Установка службы…") {
            let p = Process(), errors = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", "do shell script \"\(literal)\" with administrator privileges"]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = errors
            try p.run()
            let text = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw TunnelError("Не удалось установить службу. " + text.prefix(300)) }
            for _ in 0..<20 {
                if let reply = try? askHelper(["command": "status"], timeout: 3) { return reply }
                usleep(250_000)
            }
            throw TunnelError("Служба установлена, но не отвечает")
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard state != "off" || working else { return .terminateNow }
        work.async {
            _ = try? askHelper(["command": "disconnect"], timeout: 15)
            DispatchQueue.main.async { NSApp.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }

    // MARK: Меню и таблица

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        menu.addItem(withTitle: statusLabel.stringValue, action: nil, keyEquivalent: "").isEnabled = false
        let t = menu.addItem(withTitle: toggle.title, action: #selector(toggleVPN), keyEquivalent: "")
        t.target = self
        t.isEnabled = toggle.isEnabled
        menu.addItem(.separator())
        menu.addItem(withTitle: "Открыть iTUNEL", action: #selector(showWindow), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Завершить и отключить VPN", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "").target = NSApp
    }

    func numberOfRows(in tableView: NSTableView) -> Int { store.items.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let item = store.items[row]
        let name = NSTextField(labelWithString: item.name), address = NSTextField(labelWithString: item.address)
        name.lineBreakMode = .byTruncatingTail
        address.lineBreakMode = .byTruncatingMiddle
        address.font = .systemFont(ofSize: 11)
        address.textColor = .secondaryLabelColor
        for label in [name, address] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        let stack = NSStackView(views: [name, address])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        guard item.id == activeID, state != "off" else { return stack }
        // Отметка туннеля, через который сейчас идёт подключение.
        let dot = NSImageView()
        dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        dot.contentTintColor = indicatorColor
        let mark = NSTextField(labelWithString: connected ? "Подключён" : state == "on" ? "Нет ответа" : "Подключение…")
        mark.font = .systemFont(ofSize: 12, weight: .semibold)
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        for view in [dot, mark] { view.setContentHuggingPriority(.required, for: .horizontal) }
        mark.setContentCompressionResistancePriority(.required, for: .horizontal)
        stack.setHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [stack, dot, mark])
        row.spacing = 6
        row.distribution = .fill
        return row
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard row >= 0, row < store.items.count, !locked else { return }
        do { try store.select(store.items[row].id) } catch { show(error) }
        updateControls()
    }
}

signal(SIGPIPE, SIG_IGN)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
do {
    let delegate = AppDelegate(store: try Store())
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
} catch {
    let alert = NSAlert()
    alert.messageText = error.localizedDescription
    alert.runModal()
    exit(1)
}
