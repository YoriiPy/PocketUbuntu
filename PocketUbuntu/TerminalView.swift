import SwiftUI

struct TerminalView: View {
    @State private var shell = ShellState()
    @State private var lines = ShellEngine.motd()
    @State private var input = ""
    @State private var askingToken = false
    @State private var session: Session?
    @State private var editPath: String?
    @State private var draft = ""
    @FocusState private var focused: Bool

    private let fsKey = "pocket-ubuntu-fs"
    private let tokenKey = "pocket-ubuntu-token"

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.55, green: 0.16, blue: 0.08), Color(red: 0.10, green: 0.02, blue: 0.08)],
                startPoint: .topLeading,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 10) {
                header
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(lines) { line in
                                Text(line.text.isEmpty ? " " : line.text)
                                    .font(.system(size: 14, design: .monospaced))
                                    .foregroundStyle(color(line.kind))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(line.id)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .onChange(of: lines.count) { _, _ in
                        if let last = lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
                if editPath != nil {
                    editor
                } else {
                    dock
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .onAppear(perform: restore)
        .task(id: session?.token) { await listen() }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("исходники на Mac")
                    .font(.subheadline)
                    .foregroundStyle(Color(red: 0.83, green: 0.74, blue: 0.78))
                Text("Pocket Ubuntu")
                    .font(.title3.weight(.medium))
            }
            Spacer()
            HStack(spacing: 6) {
                Circle()
                    .fill(session == nil ? Color.gray : Color(red: 0.91, green: 0.33, blue: 0.13))
                    .frame(width: 7, height: 7)
                Text(session.map { "@\($0.name)" } ?? "бот спит")
                    .font(.system(size: 12, design: .monospaced))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(.white.opacity(0.22), lineWidth: 1)
        )
    }

    private var dock: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                key("stop.fill") { if session != nil { stopBot() } }
                Button("Запустить бота") {
                    askingToken = false
                    run("bot")
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color(red: 0.16, green: 0.04, blue: 0.03))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color(red: 0.91, green: 0.33, blue: 0.13), in: Capsule())
            }
            HStack(spacing: 8) {
                Text(askingToken ? "token" : ShellEngine.prompt(shell.cwd))
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Color(red: 0.91, green: 0.33, blue: 0.13))
                    .lineLimit(1)
                TextField(askingToken ? "токен BotFather" : "команда", text: $input)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(size: 16, design: .monospaced))
                    .focused($focused)
                    .onSubmit(submit)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(.black.opacity(0.28), in: Capsule())
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(.white.opacity(0.22), lineWidth: 1)
        )
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(editPath ?? "")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Color(red: 0.83, green: 0.74, blue: 0.78))
                .lineLimit(1)
            TextEditor(text: $draft)
                .font(.system(size: 15, design: .monospaced))
                .scrollContentBackground(.hidden)
                .frame(height: 160)
            HStack {
                Button("Сохранить", action: saveDraft)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Color(red: 0.91, green: 0.33, blue: 0.13), in: Capsule())
                    .foregroundStyle(Color(red: 0.16, green: 0.04, blue: 0.03))
                Button("Отмена") { editPath = nil }
                    .frame(minHeight: 44)
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    private func key(_ system: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system)
                .frame(width: 44, height: 44)
                .background(.white.opacity(0.12), in: Circle())
        }
        .buttonStyle(.plain)
    }

    private func color(_ kind: LineKind) -> Color {
        switch kind {
        case .out: Color(red: 0.97, green: 0.95, blue: 0.92)
        case .err: Color(red: 0.91, green: 0.33, blue: 0.13)
        case .dim: Color(red: 0.83, green: 0.74, blue: 0.78)
        }
    }

    private func restore() {
        if let data = UserDefaults.standard.data(forKey: fsKey),
           let root = try? JSONDecoder().decode(VNode.self, from: data) {
            shell.root = root
        }
        focused = true
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(shell.root) {
            UserDefaults.standard.set(data, forKey: fsKey)
        }
    }

    private func push(_ kind: LineKind, _ text: String) {
        lines.append(.init(kind: kind, text: text))
        if lines.count > 220 { lines.removeFirst(lines.count - 220) }
    }

    private func submit() {
        let raw = input
        input = ""
        if askingToken {
            let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { return }
            Task { await begin(token) }
            return
        }
        run(raw)
    }

    private func run(_ raw: String) {
        let shown = ShellEngine.prompt(shell.cwd)
        let result = ShellEngine.exec(shell, raw)
        shell = result.0
        persist()
        lines.append(.init(kind: .out, text: "\(shown) \(raw)"))
        lines.append(contentsOf: result.1)
        switch result.2 {
        case .clear:
            lines = ShellEngine.motd()
        case .stopBot:
            session = nil
        case .forgetToken:
            session = nil
            UserDefaults.standard.removeObject(forKey: tokenKey)
        case .edit(let path):
            draft = ShellEngine.readFile(shell.root, path) ?? ""
            editPath = path
        case .askToken:
            if let saved = UserDefaults.standard.string(forKey: tokenKey) {
                Task { await begin(saved) }
            } else {
                askingToken = true
            }
        case nil:
            break
        }
    }

    private func begin(_ token: String) async {
        askingToken = false
        push(.dim, "Проверяю токен…")
        switch await TelegramClient.getMe(token: token) {
        case .failure(let message):
            push(.err, message.message)
            askingToken = true
        case .success(let name):
            UserDefaults.standard.set(token, forKey: tokenKey)
            shell.bot = BotInfo(running: true, name: name)
            session = Session(token: token, name: name)
            push(.out, "@\(name) слушает. Напиши ему в Telegram.")
            push(.dim, "Не закрывай приложение: бот жив, только пока экран открыт.")
        }
    }

    private func stopBot() {
        session = nil
        shell.bot.running = false
        push(.dim, "Бот остановлен.")
    }

    private func saveDraft() {
        guard let path = editPath else { return }
        let text = draft.hasSuffix("\n") ? draft : draft + "\n"
        guard let root = ShellEngine.writeFile(shell.root, path, text) else {
            push(.err, "Не сохранилось.")
            return
        }
        shell.root = root
        persist()
        push(.dim, "Записал \(path)")
        editPath = nil
    }

    private func listen() async {
        guard let session else { return }
        var offset = 0
        while !Task.isCancelled {
            switch await TelegramClient.getUpdates(token: session.token, offset: offset) {
            case .failure(let message):
                push(.err, message.message)
                if message.message.localizedCaseInsensitiveContains("unauthorized") {
                    self.session = nil
                    shell.bot.running = false
                    return
                }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            case .success(let updates):
                for update in updates {
                    offset = update.updateId + 1
                    guard !update.text.isEmpty else { continue }
                    let script = ShellEngine.readFile(shell.root, "/home/ubuntu/bot.txt") ?? ""
                    let answer = ShellEngine.reply(script: script, text: update.text)
                    push(.dim, "< \(update.name): \(update.text)")
                    switch await TelegramClient.send(token: session.token, chatId: update.chatId, text: answer) {
                    case .success:
                        push(.out, "> \(answer)")
                    case .failure(let message):
                        push(.err, message.message)
                    }
                    if Task.isCancelled { return }
                }
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
        }
    }
}

private struct Session: Equatable {
    var token: String
    var name: String
}
