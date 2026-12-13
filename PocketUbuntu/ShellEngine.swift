import Foundation

enum LineKind {
    case out, err, dim
}

struct TermLine: Identifiable, Equatable {
    let id = UUID()
    var kind: LineKind
    var text: String
}

enum ShellAction: Equatable {
    case askToken
    case stopBot
    case forgetToken
    case edit(String)
    case clear
}

struct VNode: Codable, Equatable {
    var dir: [String: VNode]?
    var text: String?

    static func directory(_ entries: [String: VNode] = [:]) -> VNode {
        VNode(dir: entries, text: nil)
    }

    static func file(_ text: String) -> VNode {
        VNode(dir: nil, text: text)
    }

    var isDir: Bool { dir != nil }
}

struct BotInfo: Equatable {
    var running = false
    var name = ""
}

struct ShellState: Equatable {
    var cwd = ShellEngine.home
    var root = ShellEngine.seed()
    var history: [String] = []
    var bot = BotInfo()
}

enum ShellEngine {
    static let home = "/home/ubuntu"
    static let defaultBot = """
    echo
    /start Привет. Я бот с телефона. Пока открыт терминал, я отвечаю.
    /help Напиши текст, и я повторю его.

    """

    static func seed() -> VNode {
        .directory([
            "home": .directory([
                "ubuntu": .directory([
                    "readme.txt": .file("""
                    Pocket Ubuntu — терминал на iPhone.
                    Это не виртуальная машина и не полный Ubuntu.
                    bot.txt задаёт ответы бота.
                    Команда bot запускает его, пока приложение открыто.

                    """),
                    "bot.txt": .file(defaultBot),
                ]),
            ]),
        ])
    }

    static func motd() -> [TermLine] {
        [
            .init(kind: .out, text: "Pocket Ubuntu — терминал"),
            .init(kind: .dim, text: "Файлы хранятся на этом телефоне."),
            .init(kind: .dim, text: "Бот отвечает, только пока приложение открыто."),
            .init(kind: .out, text: ""),
            .init(kind: .dim, text: "  bot            запустить бота"),
            .init(kind: .dim, text: "  nano bot.txt   править ответы"),
            .init(kind: .dim, text: "  help           все команды"),
            .init(kind: .out, text: ""),
        ]
    }

    static func prompt(_ cwd: String) -> String {
        let where_ = cwd == home ? "~" : cwd.replacingOccurrences(of: home, with: "~")
        return "ubuntu@pocket:\(where_)$"
    }

    static func reply(script: String, text: String) -> String {
        var echo = false
        var exact: [String: String] = [:]
        for raw in script.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line == "echo" { echo = true; continue }
            guard let space = line.firstIndex(of: " ") else { continue }
            exact[String(line[..<space])] = String(line[line.index(after: space)...])
        }
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hit = exact[key] { return String(hit.prefix(3500)) }
        if echo { return String(text.prefix(3500)) }
        return "Не понял. Напиши /help"
    }

    static func readFile(_ root: VNode, _ path: String) -> String? {
        guard let node = walk(root, path), node.text != nil else { return nil }
        return node.text
    }

    static func writeFile(_ root: VNode, _ path: String, _ text: String) -> VNode? {
        guard path.hasPrefix("/home/") else { return nil }
        let parts = split(path)
        guard let name = parts.last else { return nil }
        let parentPath = "/" + parts.dropLast().joined(separator: "/")
        guard var parent = walk(root, parentPath), parent.isDir else { return nil }
        parent.dir?[name] = .file(String(text.prefix(32_000)))
        return setAt(root, parentPath, parent)
    }

    static func exec(_ state: ShellState, _ raw: String) -> (ShellState, [TermLine], ShellAction?) {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty { return (state, [], nil) }
        var next = state
        if next.history.last != line { next.history.append(line) }
        if next.history.count > 40 { next.history.removeFirst(next.history.count - 40) }
        let redir = splitRedir(line)
        if redir.op != nil && (redir.file ?? "").isEmpty {
            return (next, [.init(kind: .err, text: "Нет имени файла после >")], nil)
        }
        let argv = tokenize(redir.cmd)
        guard let cmd = argv.first else {
            return (next, [.init(kind: .err, text: "Пустая команда")], nil)
        }
        let run = dispatch(next, cmd, Array(argv.dropFirst()))
        guard let op = redir.op, let file = redir.file else { return run }
        if run.1.contains(where: { $0.kind == .err }) { return run }
        let text = run.1.filter { $0.kind == .out }.map(\.text).joined(separator: "\n")
        let path = resolve(run.0.cwd, file)
        let prev = readFile(run.0.root, path) ?? ""
        let body = op == ">>" ? (prev.isEmpty ? text : prev + "\n" + text) : text
        let stored = body.hasSuffix("\n") ? body : body + "\n"
        guard let root = writeFile(run.0.root, path, stored) else {
            return (run.0, [.init(kind: .err, text: "Не могу записать \(path)")], nil)
        }
        var written = run.0
        written.root = root
        return (written, [], run.2)
    }

    private static func dispatch(_ state: ShellState, _ cmd: String, _ args: [String]) -> (ShellState, [TermLine], ShellAction?) {
        switch cmd {
        case "help":
            return ok(state, [
                "help                 эти команды",
                "ls  cd  pwd  cat     файлы",
                "mkdir  rm  touch     создать и удалить",
                "echo текст > файл    записать строку",
                "nano bot.txt         править ответы бота",
                "bot                  запустить бота",
                "bot stop             остановить",
                "bot forget           забыть токен",
                "clear                очистить экран",
                "",
                "Это не Ubuntu. apt ничего не ставит.",
            ])
        case "clear":
            return (state, [], .clear)
        case "pwd":
            return ok(state, [state.cwd])
        case "whoami":
            return ok(state, ["ubuntu"])
        case "uname":
            return ok(state, ["Linux pocket aarch64"])
        case "date":
            return ok(state, [Date().description])
        case "apt", "apt-get":
            return ok(state, ["Пакетов нет. Уже внутри: команды и bot."])
        case "ls":
            return ls(state, args.first)
        case "cd":
            return cd(state, args.first ?? home)
        case "cat":
            return cat(state, args.first)
        case "mkdir":
            return mkdir(state, args.first)
        case "touch":
            return touch(state, args.first)
        case "rm":
            return rm(state, args.first)
        case "echo":
            return ok(state, [args.joined(separator: " ")])
        case "nano", "edit":
            return edit(state, args.first)
        case "bot":
            return bot(state, args.first ?? "start")
        default:
            return err(state, "\(cmd): команда не найдена. Набери help")
        }
    }

    private static func bot(_ state: ShellState, _ sub: String) -> (ShellState, [TermLine], ShellAction?) {
        switch sub {
        case "stop":
            var next = state
            next.bot.running = false
            return (next, [.init(kind: .dim, text: "Бот остановлен.")], .stopBot)
        case "forget":
            var next = state
            next.bot = BotInfo()
            return (next, [.init(kind: .dim, text: "Токен забыт на этом телефоне.")], .forgetToken)
        case "status":
            if !state.bot.running { return ok(state, ["Бот спит. Команда: bot"]) }
            return ok(state, ["Бот @\(state.bot.name) слушает, пока приложение открыто."])
        case "start":
            if state.bot.running {
                return ok(state, ["Уже слушает @\(state.bot.name). bot stop — остановить."])
            }
            return (state, [.init(kind: .dim, text: "Токен от @BotFather. Он уходит только в Telegram.")], .askToken)
        default:
            return err(state, "bot [start|stop|status|forget]")
        }
    }

    private static func edit(_ state: ShellState, _ name: String?) -> (ShellState, [TermLine], ShellAction?) {
        guard let name else { return err(state, "nano bot.txt") }
        let path = resolve(state.cwd, name)
        if let node = walk(state.root, path), node.isDir {
            return err(state, "\(path): это каталог")
        }
        guard path.hasPrefix("/home/ubuntu/") else { return err(state, "Править можно только файлы в ~") }
        return (state, [], .edit(path))
    }

    private static func ls(_ state: ShellState, _ name: String?) -> (ShellState, [TermLine], ShellAction?) {
        let path = resolve(state.cwd, name ?? ".")
        guard let node = walk(state.root, path) else { return err(state, "ls: нет \(path)") }
        if !node.isDir { return ok(state, [path]) }
        let names = node.dir?.keys.sorted().joined(separator: "  ") ?? ""
        return ok(state, [names])
    }

    private static func cd(_ state: ShellState, _ raw: String) -> (ShellState, [TermLine], ShellAction?) {
        let path = resolve(state.cwd, raw == "~" ? home : raw)
        guard let node = walk(state.root, path), node.isDir else {
            return err(state, "cd: нет каталога \(path)")
        }
        var next = state
        next.cwd = path
        return (next, [], nil)
    }

    private static func cat(_ state: ShellState, _ name: String?) -> (ShellState, [TermLine], ShellAction?) {
        guard let name else { return err(state, "cat файл") }
        let path = resolve(state.cwd, name)
        guard let node = walk(state.root, path) else { return err(state, "cat: нет \(path)") }
        if node.isDir { return err(state, "cat: \(path) — каталог") }
        let rows = (node.text ?? "").replacingOccurrences(of: "\n$", with: "", options: .regularExpression).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return ok(state, rows)
    }

    private static func mkdir(_ state: ShellState, _ name: String?) -> (ShellState, [TermLine], ShellAction?) {
        guard let name else { return err(state, "mkdir имя") }
        let path = resolve(state.cwd, name)
        guard path.hasPrefix("/home/") else { return err(state, "Каталоги только внутри /home") }
        if walk(state.root, path) != nil { return err(state, "mkdir: \(path) уже есть") }
        let parts = split(path)
        let parentPath = "/" + parts.dropLast().joined(separator: "/")
        guard var parent = walk(state.root, parentPath), parent.isDir else {
            return err(state, "mkdir: нет \(parentPath)")
        }
        parent.dir?[parts.last!] = .directory()
        guard let root = setAt(state.root, parentPath, parent) else { return err(state, "mkdir: не вышло") }
        var next = state
        next.root = root
        return (next, [], nil)
    }

    private static func touch(_ state: ShellState, _ name: String?) -> (ShellState, [TermLine], ShellAction?) {
        guard let name else { return err(state, "touch имя") }
        let path = resolve(state.cwd, name)
        if walk(state.root, path) != nil { return (state, [], nil) }
        guard let root = writeFile(state.root, path, "") else { return err(state, "touch: не могу \(path)") }
        var next = state
        next.root = root
        return (next, [], nil)
    }

    private static func rm(_ state: ShellState, _ name: String?) -> (ShellState, [TermLine], ShellAction?) {
        guard let name else { return err(state, "rm файл") }
        let path = resolve(state.cwd, name)
        guard path.hasPrefix("/home/ubuntu/") else { return err(state, "Удалять можно только свои файлы в ~") }
        guard let node = walk(state.root, path) else { return err(state, "rm: нет \(path)") }
        if node.isDir { return err(state, "rm: каталог не удаляю") }
        let parts = split(path)
        let parentPath = "/" + parts.dropLast().joined(separator: "/")
        guard var parent = walk(state.root, parentPath), parent.isDir else { return err(state, "rm: нет родителя") }
        parent.dir?.removeValue(forKey: parts.last!)
        guard let root = setAt(state.root, parentPath, parent) else { return err(state, "rm: не вышло") }
        var next = state
        next.root = root
        return (next, [], nil)
    }

    static func resolve(_ cwd: String, _ raw: String) -> String {
        let homePath = raw == "~" || raw.hasPrefix("~/") ? home + raw.dropFirst() : raw
        let abs = homePath.hasPrefix("/") ? String(homePath) : cwd + "/" + homePath
        var parts: [String] = []
        for bit in abs.split(separator: "/") {
            if bit == "." || bit.isEmpty { continue }
            if bit == ".." { if !parts.isEmpty { parts.removeLast() } }
            else { parts.append(String(bit)) }
        }
        return "/" + parts.joined(separator: "/")
    }

    private static func ok(_ state: ShellState, _ rows: [String]) -> (ShellState, [TermLine], ShellAction?) {
        (state, rows.map { .init(kind: .out, text: $0) }, nil)
    }

    private static func err(_ state: ShellState, _ text: String) -> (ShellState, [TermLine], ShellAction?) {
        (state, [.init(kind: .err, text: text)], nil)
    }

    private static func splitRedir(_ line: String) -> (cmd: String, op: String?, file: String?) {
        var quote: Character?
        let chars = Array(line)
        for i in chars.indices {
            let ch = chars[i]
            if let q = quote {
                if ch == q { quote = nil }
                continue
            }
            if ch == "'" || ch == "\"" { quote = ch; continue }
            if ch == ">" {
                let op = i + 1 < chars.count && chars[i + 1] == ">" ? ">>" : ">"
                let file = String(chars[(i + op.count)...]).trimmingCharacters(in: .whitespaces)
                return (String(chars[..<i]).trimmingCharacters(in: .whitespaces), op, file)
            }
        }
        return (line, nil, nil)
    }

    private static func tokenize(_ input: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var quote: Character?
        for ch in input {
            if let q = quote {
                if ch == q { quote = nil } else { cur.append(ch) }
                continue
            }
            if ch == "'" || ch == "\"" { quote = ch; continue }
            if ch.isWhitespace {
                if !cur.isEmpty { out.append(cur); cur = "" }
                continue
            }
            cur.append(ch)
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    private static func split(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }

    private static func walk(_ root: VNode, _ path: String) -> VNode? {
        if path == "/" { return root }
        var node = root
        for bit in split(path) {
            guard let next = node.dir?[bit] else { return nil }
            node = next
        }
        return node
    }

    private static func setAt(_ root: VNode, _ path: String, _ value: VNode) -> VNode? {
        if path == "/" { return value.isDir ? value : nil }
        let parts = split(path)
        func clone(_ dir: VNode, _ depth: Int) -> VNode? {
            guard var entries = dir.dir else { return nil }
            let name = parts[depth]
            if depth == parts.count - 1 {
                entries[name] = value
                return .directory(entries)
            }
            guard let child = entries[name], child.isDir, let next = clone(child, depth + 1) else { return nil }
            entries[name] = next
            return .directory(entries)
        }
        return clone(root, 0)
    }
}
