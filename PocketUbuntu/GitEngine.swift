import Foundation
import libgit2

// Настоящий Git через libgit2 (тот же движок, что в GitHub Desktop):
// реальные .git, объекты, packfile, HTTPS/SSH транспорт.
enum GitEngine {
    private static var initialized = false
    private static let lock = NSLock()

    static func ensureInit() {
        lock.lock()
        defer { lock.unlock() }
        if !initialized {
            git_libgit2_init()
            initialized = true
        }
    }

    static func lastError() -> String {
        if let error = git_error_last(), let message = error.pointee.message {
            return String(cString: message)
        }
        return "неизвестная ошибка libgit2"
    }

    private final class CredentialBox {
        var username: String
        var password: String
        init(username: String, password: String) {
            self.username = username
            self.password = password
        }
    }

    private static func credentialsCallback() -> git_credential_acquire_cb {
        return { out, _, usernameFromURL, _, payload in
            guard let out = out, let payload = payload else { return -1 }
            let box = Unmanaged<CredentialBox>.fromOpaque(payload).takeUnretainedValue()
            let user = usernameFromURL.map { String(cString: $0) } ?? box.username
            return git_credential_userpass_plaintext_new(out, user, box.password)
        }
    }

    private static func makeBox(env: [String: String]) -> CredentialBox {
        let token = env["GITHUB_TOKEN"] ?? env["GIT_TOKEN"] ?? env["GIT_PASSWORD"] ?? ""
        let user = env["GIT_USERNAME"] ?? (token.isEmpty ? "git" : "x-access-token")
        return CredentialBox(username: user, password: token)
    }

    private static func openRepo(cwd: URL) -> OpaquePointer? {
        ensureInit()
        var repo: OpaquePointer?
        let code = git_repository_open_ext(&repo, cwd.path, 0, nil)
        return code == 0 ? repo : nil
    }

    private static func workdir(_ repo: OpaquePointer) -> String {
        if let path = git_repository_workdir(repo) { return String(cString: path) }
        return ""
    }

    private static func headBranch(_ repo: OpaquePointer) -> String {
        var head: OpaquePointer?
        guard git_repository_head(&head, repo) == 0, let head = head else { return "HEAD" }
        defer { git_reference_free(head) }
        if let name = git_reference_shorthand(head) { return String(cString: name) }
        return "HEAD"
    }

    private static func oidString(_ oid: UnsafePointer<git_oid>) -> String {
        if let text = git_oid_tostr_s(oid) { return String(cString: text) }
        return ""
    }

    struct Outcome {
        var lines: [String]
        var code: Int
    }

    private static func fail(_ message: String) -> Outcome {
        Outcome(lines: ["git: \(message)"], code: 1)
    }

    static func run(cwd: URL, args: [String], env: [String: String]) -> Outcome {
        ensureInit()
        guard let sub = args.first else {
            return Outcome(lines: ["git clone|init|status|add|commit|log|diff|branch|checkout|switch|remote|fetch|pull|push|config|tag|stash|reset|show|rev-parse"], code: 0)
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "--version", "version":
            var major: Int32 = 0
            var minor: Int32 = 0
            var rev: Int32 = 0
            git_libgit2_version(&major, &minor, &rev)
            return Outcome(lines: ["git version 2.47.0 (libgit2 \(major).\(minor).\(rev), PocketUbuntu)"], code: 0)
        case "clone":
            return clone(cwd: cwd, args: rest, env: env)
        case "init":
            let target = rest.first.map { cwd.appendingPathComponent($0) } ?? cwd
            try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            var repo: OpaquePointer?
            let code = git_repository_init(&repo, target.path, 0)
            if code != 0 { return fail(lastError()) }
            if let repo = repo { git_repository_free(repo) }
            return Outcome(lines: ["Initialized empty Git repository in \(target.path)/.git/"], code: 0)
        default:
            break
        }
        guard let repo = openRepo(cwd: cwd) else {
            return fail("not a git repository (or any of the parent directories): .git")
        }
        defer { git_repository_free(repo) }
        switch sub {
        case "status":
            return status(repo)
        case "add":
            return add(repo, args: rest)
        case "rm":
            return removeFromIndex(repo, args: rest)
        case "commit":
            return commit(repo, args: rest, env: env)
        case "log":
            return log(repo, args: rest)
        case "diff":
            return diff(repo, staged: rest.contains("--cached") || rest.contains("--staged"))
        case "branch":
            return branch(repo, args: rest)
        case "checkout", "switch":
            return checkout(repo, args: rest, create: rest.contains("-b") || rest.contains("-c"))
        case "remote":
            return remote(repo, args: rest)
        case "fetch":
            return fetch(repo, args: rest, env: env)
        case "pull":
            return pull(repo, args: rest, env: env)
        case "push":
            return push(repo, args: rest, env: env)
        case "config":
            return config(repo, args: rest)
        case "rev-parse":
            return revParse(repo, args: rest)
        case "show":
            return show(repo, args: rest)
        case "tag":
            return tag(repo, args: rest)
        case "stash":
            return stash(repo, args: rest, env: env)
        case "reset":
            return reset(repo, args: rest)
        case "restore":
            return restore(repo, args: rest)
        default:
            return fail("'\(sub)' is not a git command. See 'git --help'.")
        }
    }

    private static func clone(cwd: URL, args: [String], env: [String: String]) -> Outcome {
        var positional: [String] = []
        var branchName: String?
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "-b" || arg == "--branch", index + 1 < args.count {
                branchName = args[index + 1]
                index += 2
            } else if arg.hasPrefix("-") {
                index += 1
            } else {
                positional.append(arg)
                index += 1
            }
        }
        guard let url = positional.first else { return fail("clone: нужен URL репозитория") }
        var name = positional.count > 1 ? positional[1] : (url as NSString).lastPathComponent
        if name.hasSuffix(".git") { name = String(name.dropLast(4)) }
        if name.isEmpty { name = "repo" }
        let target = name.hasPrefix("/") ? URL(fileURLWithPath: name) : cwd.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: target.path),
           let contents = try? FileManager.default.contentsOfDirectory(atPath: target.path),
           !contents.isEmpty {
            return fail("destination path '\(name)' already exists and is not an empty directory")
        }
        var options = git_clone_options()
        git_clone_options_init(&options, UInt32(GIT_CLONE_OPTIONS_VERSION))
        let box = makeBox(env: env)
        options.fetch_opts.callbacks.credentials = credentialsCallback()
        options.fetch_opts.callbacks.payload = Unmanaged.passUnretained(box).toOpaque()
        var repo: OpaquePointer?
        let code: Int32
        if let branchName = branchName {
            code = branchName.withCString { branchCString in
                options.checkout_branch = branchCString
                return git_clone(&repo, url, target.path, &options)
            }
        } else {
            code = git_clone(&repo, url, target.path, &options)
        }
        if code != 0 {
            // libgit2 build may lack HTTPS transport registration on iOS
            // ("unsupported URL protocol"): fall back to GitHub zipball.
            if let fallback = cloneViaGitHubZip(url: url, target: target, name: name, branch: branchName, env: env) {
                return fallback
            }
            return fail("clone failed: \(lastError())")
        }
        if let repo = repo { git_repository_free(repo) }
        return Outcome(lines: ["Cloning into '\(name)'...", "done. cd \(name)"], code: 0)
    }

    private static func cloneViaGitHubZip(url: String, target: URL, name: String, branch: String?, env: [String: String]) -> Outcome? {
        guard let parsed = URL(string: url), parsed.host == "github.com" else { return nil }
        let parts = parsed.path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        let owner = parts[0]
        var repoName = parts[1]
        if repoName.hasSuffix(".git") { repoName = String(repoName.dropLast(4)) }
        let ref = branch ?? "HEAD"
        guard let zipURL = URL(string: "https://api.github.com/repos/\(owner)/\(repoName)/zipball/\(ref)") else { return nil }
        var request = URLRequest(url: zipURL)
        request.setValue("PocketUbuntu", forHTTPHeaderField: "User-Agent")
        let token = env["GITHUB_TOKEN"] ?? env["GIT_TOKEN"] ?? ""
        if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        var data: Data?
        var status = 0
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { d, r, _ in
            data = d
            status = (r as? HTTPURLResponse)?.statusCode ?? 0
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 120)
        guard status == 200, let zip = data, !zip.isEmpty else { return nil }
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("clone-\(UUID().uuidString)")
        let extracted = Archive.extractZip(zip, to: tmp)
        guard !extracted.isEmpty,
              let top = (try? fm.contentsOfDirectory(atPath: tmp.path))?.first else { return nil }
        let src = tmp.appendingPathComponent(top)
        try? fm.createDirectory(at: target, withIntermediateDirectories: true)
        for item in (try? fm.contentsOfDirectory(atPath: src.path)) ?? [] {
            try? fm.moveItem(at: src.appendingPathComponent(item), to: target.appendingPathComponent(item))
        }
        try? fm.removeItem(at: tmp)
        var repo: OpaquePointer?
        if git_repository_init(&repo, target.path, 0) == 0, let repo = repo {
            var remote: OpaquePointer?
            git_remote_create(&remote, repo, "origin", url)
            if let remote = remote { git_remote_free(remote) }
            git_repository_free(repo)
        }
        return Outcome(lines: ["Cloning into '\(name)'...", "done (GitHub zip fallback, HTTPS). cd \(name)"], code: 0)
    }

    private static func status(_ repo: OpaquePointer) -> Outcome {
        var options = git_status_options()
        git_status_options_init(&options, UInt32(GIT_STATUS_OPTIONS_VERSION))
        options.show = GIT_STATUS_SHOW_INDEX_AND_WORKDIR
        options.flags = GIT_STATUS_OPT_INCLUDE_UNTRACKED.rawValue | GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS.rawValue | GIT_STATUS_OPT_RENAMES_HEAD_TO_INDEX.rawValue
        var list: OpaquePointer?
        guard git_status_list_new(&list, repo, &options) == 0, let list = list else {
            return fail(lastError())
        }
        defer { git_status_list_free(list) }
        var lines = ["On branch \(headBranch(repo))"]
        let count = git_status_list_entrycount(list)
        if count == 0 {
            lines.append("nothing to commit, working tree clean")
            return Outcome(lines: lines, code: 0)
        }
        for i in 0..<count {
            guard let entry = git_status_byindex(list, i) else { continue }
            let flags = entry.pointee.status.rawValue
            let delta = entry.pointee.index_to_workdir ?? entry.pointee.head_to_index
            var path = ""
            if let delta = delta, let newPath = delta.pointee.new_file.path {
                path = String(cString: newPath)
            }
            func mark(_ bit: git_status_t) -> Bool { flags & bit.rawValue != 0 }
            var xy = "  "
            if mark(GIT_STATUS_WT_NEW) { xy = "??" }
            else if mark(GIT_STATUS_INDEX_NEW) { xy = "A " }
            else if mark(GIT_STATUS_INDEX_MODIFIED) && mark(GIT_STATUS_WT_MODIFIED) { xy = "MM" }
            else if mark(GIT_STATUS_INDEX_MODIFIED) { xy = "M " }
            else if mark(GIT_STATUS_WT_MODIFIED) { xy = " M" }
            else if mark(GIT_STATUS_INDEX_DELETED) { xy = "D " }
            else if mark(GIT_STATUS_WT_DELETED) { xy = " D" }
            else if mark(GIT_STATUS_INDEX_RENAMED) { xy = "R " }
            else if mark(GIT_STATUS_CONFLICTED) { xy = "UU" }
            lines.append("\(xy) \(path)")
        }
        return Outcome(lines: lines, code: 0)
    }

    private static func index(_ repo: OpaquePointer) -> OpaquePointer? {
        var index: OpaquePointer?
        return git_repository_index(&index, repo) == 0 ? index : nil
    }

    private static func add(_ repo: OpaquePointer, args: [String]) -> Outcome {
        guard let index = index(repo) else { return fail(lastError()) }
        defer { git_index_free(index) }
        let paths = args.filter { !$0.hasPrefix("-") }
        if paths.isEmpty || paths.contains(".") || args.contains("-A") || args.contains("--all") {
            var pathspec = git_strarray()
            var star: UnsafeMutablePointer<CChar>? = strdup("*")
            withUnsafeMutablePointer(to: &star) { pointer in
                pathspec.strings = pointer
                pathspec.count = 1
                _ = git_index_add_all(index, &pathspec, 0, nil, nil)
                _ = git_index_update_all(index, &pathspec, nil, nil)
            }
            free(star)
        } else {
            let root = workdir(repo)
            for path in paths {
                let relative = path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
                if git_index_add_bypath(index, relative) != 0 {
                    _ = git_index_remove_bypath(index, relative)
                }
            }
        }
        if git_index_write(index) != 0 { return fail(lastError()) }
        return Outcome(lines: [], code: 0)
    }

    private static func removeFromIndex(_ repo: OpaquePointer, args: [String]) -> Outcome {
        guard let index = index(repo) else { return fail(lastError()) }
        defer { git_index_free(index) }
        for path in args.filter({ !$0.hasPrefix("-") }) {
            _ = git_index_remove_bypath(index, path)
            if !args.contains("--cached") {
                try? FileManager.default.removeItem(atPath: workdir(repo) + path)
            }
        }
        _ = git_index_write(index)
        return Outcome(lines: [], code: 0)
    }

    private static func signature(_ repo: OpaquePointer, env: [String: String]) -> UnsafeMutablePointer<git_signature>? {
        var signature: UnsafeMutablePointer<git_signature>?
        if git_signature_default(&signature, repo) == 0 { return signature }
        let name = env["GIT_AUTHOR_NAME"] ?? "Pocket Ubuntu"
        let email = env["GIT_AUTHOR_EMAIL"] ?? "ubuntu@pocket.local"
        return git_signature_now(&signature, name, email) == 0 ? signature : nil
    }

    private static func commit(_ repo: OpaquePointer, args: [String], env: [String: String]) -> Outcome {
        var message = ""
        if let flagIndex = args.firstIndex(of: "-m"), flagIndex + 1 < args.count {
            message = args[flagIndex + 1]
        } else {
            message = args.filter { !$0.hasPrefix("-") }.joined(separator: " ")
        }
        if message.isEmpty { return fail("commit: нужно сообщение: git commit -m \"...\"") }
        if args.contains("-a") || args.contains("--all") {
            _ = add(repo, args: ["."])
        }
        guard let index = index(repo) else { return fail(lastError()) }
        defer { git_index_free(index) }
        var treeOID = git_oid()
        guard git_index_write_tree(&treeOID, index) == 0 else { return fail(lastError()) }
        var tree: OpaquePointer?
        guard git_tree_lookup(&tree, repo, &treeOID) == 0, let tree = tree else { return fail(lastError()) }
        defer { git_tree_free(tree) }
        guard let author = signature(repo, env: env) else { return fail("не заданы user.name/user.email: git config user.name \"Имя\"") }
        defer { git_signature_free(author) }
        var parent: OpaquePointer?
        var parentCount = 0
        var headOID = git_oid()
        if git_reference_name_to_id(&headOID, repo, "HEAD") == 0,
           git_commit_lookup(&parent, repo, &headOID) == 0 {
            parentCount = 1
        }
        defer { if let parent = parent { git_commit_free(parent) } }
        var commitOID = git_oid()
        var parents: [OpaquePointer?] = [parent]
        let code = parents.withUnsafeMutableBufferPointer { buffer -> Int32 in
            git_commit_create(&commitOID, repo, "HEAD", author, author, nil, message, tree, parentCount, buffer.baseAddress)
        }
        if code != 0 { return fail(lastError()) }
        let short = String(oidString(&commitOID).prefix(7))
        return Outcome(lines: ["[\(headBranch(repo)) \(short)] \(message)"], code: 0)
    }

    private static func log(_ repo: OpaquePointer, args: [String]) -> Outcome {
        var limit = 20
        for arg in args where arg.hasPrefix("-n") {
            limit = Int(arg.dropFirst(2)) ?? limit
        }
        if let flagIndex = args.firstIndex(of: "-n"), flagIndex + 1 < args.count {
            limit = Int(args[flagIndex + 1]) ?? limit
        }
        let oneline = args.contains("--oneline")
        var walker: OpaquePointer?
        guard git_revwalk_new(&walker, repo) == 0, let walker = walker else { return fail(lastError()) }
        defer { git_revwalk_free(walker) }
        git_revwalk_sorting(walker, GIT_SORT_TIME.rawValue)
        if git_revwalk_push_head(walker) != 0 { return fail("нет коммитов") }
        var lines: [String] = []
        var oid = git_oid()
        var shown = 0
        while shown < limit && git_revwalk_next(&oid, walker) == 0 {
            var commit: OpaquePointer?
            guard git_commit_lookup(&commit, repo, &oid) == 0, let commit = commit else { continue }
            let summary = git_commit_summary(commit).map { String(cString: $0) } ?? ""
            let full = oidString(&oid)
            if oneline {
                lines.append("\(String(full.prefix(7))) \(summary)")
            } else {
                let author = git_commit_author(commit)
                let name = author?.pointee.name.map { String(cString: $0) } ?? ""
                let email = author?.pointee.email.map { String(cString: $0) } ?? ""
                let date = Date(timeIntervalSince1970: TimeInterval(git_commit_time(commit)))
                let formatter = DateFormatter()
                formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy Z"
                lines.append("commit \(full)")
                lines.append("Author: \(name) <\(email)>")
                lines.append("Date:   \(formatter.string(from: date))")
                lines.append("")
                lines.append("    \(summary)")
                lines.append("")
            }
            git_commit_free(commit)
            shown += 1
        }
        return Outcome(lines: lines, code: 0)
    }

    private static func diff(_ repo: OpaquePointer, staged: Bool) -> Outcome {
        var diff: OpaquePointer?
        let code: Int32
        if staged {
            var headOID = git_oid()
            var tree: OpaquePointer?
            if git_reference_name_to_id(&headOID, repo, "HEAD") == 0 {
                var commit: OpaquePointer?
                if git_commit_lookup(&commit, repo, &headOID) == 0, let commit = commit {
                    _ = git_commit_tree(&tree, commit)
                    git_commit_free(commit)
                }
            }
            code = git_diff_tree_to_index(&diff, repo, tree, nil, nil)
            if let tree = tree { git_tree_free(tree) }
        } else {
            code = git_diff_index_to_workdir(&diff, repo, nil, nil)
        }
        guard code == 0, let diff = diff else { return fail(lastError()) }
        defer { git_diff_free(diff) }
        let buffer = NSMutableString()
        let printCode = git_diff_print(diff, GIT_DIFF_FORMAT_PATCH, { _, _, line, payload in
            guard let line = line, let payload = payload else { return 0 }
            let text = Unmanaged<NSMutableString>.fromOpaque(payload).takeUnretainedValue()
            let origin = Character(UnicodeScalar(UInt8(bitPattern: line.pointee.origin)))
            if let content = line.pointee.content {
                let length = Int(line.pointee.content_len)
                let chunk = Data(bytes: content, count: length)
                if origin == "+" || origin == "-" || origin == " " {
                    text.append(String(origin))
                }
                text.append(String(data: chunk, encoding: .utf8) ?? "")
            }
            return 0
        }, Unmanaged.passUnretained(buffer).toOpaque())
        if printCode != 0 { return fail(lastError()) }
        let text = buffer as String
        return Outcome(lines: text.isEmpty ? [] : text.components(separatedBy: "\n"), code: 0)
    }

    private static func branch(_ repo: OpaquePointer, args: [String]) -> Outcome {
        let positional = args.filter { !$0.hasPrefix("-") }
        if args.contains("-d") || args.contains("-D"), let name = positional.first {
            var branch: OpaquePointer?
            guard git_branch_lookup(&branch, repo, name, GIT_BRANCH_LOCAL) == 0, let branch = branch else {
                return fail(lastError())
            }
            let code = git_branch_delete(branch)
            git_reference_free(branch)
            return code == 0 ? Outcome(lines: ["Deleted branch \(name)"], code: 0) : fail(lastError())
        }
        if let name = positional.first {
            var headOID = git_oid()
            guard git_reference_name_to_id(&headOID, repo, "HEAD") == 0 else { return fail("нет коммитов") }
            var commit: OpaquePointer?
            guard git_commit_lookup(&commit, repo, &headOID) == 0, let commit = commit else { return fail(lastError()) }
            defer { git_commit_free(commit) }
            var branch: OpaquePointer?
            let code = git_branch_create(&branch, repo, name, commit, 0)
            if let branch = branch { git_reference_free(branch) }
            return code == 0 ? Outcome(lines: [], code: 0) : fail(lastError())
        }
        var iterator: OpaquePointer?
        guard git_branch_iterator_new(&iterator, repo, GIT_BRANCH_ALL) == 0, let iterator = iterator else {
            return fail(lastError())
        }
        defer { git_branch_iterator_free(iterator) }
        var lines: [String] = []
        while true {
            var branch: OpaquePointer?
            var type = GIT_BRANCH_LOCAL
            if git_branch_next(&branch, &type, iterator) != 0 { break }
            guard let branch = branch else { continue }
            var namePointer: UnsafePointer<CChar>?
            _ = git_branch_name(&namePointer, branch)
            let name = namePointer.map { String(cString: $0) } ?? ""
            let isHead = git_branch_is_head(branch) == 1
            lines.append("\(isHead ? "* " : "  ")\(name)")
            git_reference_free(branch)
        }
        return Outcome(lines: lines, code: 0)
    }

    private static func checkout(_ repo: OpaquePointer, args: [String], create: Bool) -> Outcome {
        let positional = args.filter { !$0.hasPrefix("-") }
        guard let name = positional.first else { return fail("checkout: нужна ветка") }
        if create {
            let created = branch(repo, args: [name])
            if created.code != 0 { return created }
        }
        let refName = "refs/heads/\(name)"
        var reference: OpaquePointer?
        if git_reference_lookup(&reference, repo, refName) != 0 {
            // Возможно, коммит или тег: detached HEAD
            var object: OpaquePointer?
            guard git_revparse_single(&object, repo, name) == 0, let object = object else {
                return fail("pathspec '\(name)' did not match any branch or commit")
            }
            defer { git_object_free(object) }
            var options = git_checkout_options()
            git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
            options.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
            guard git_checkout_tree(repo, object, &options) == 0 else { return fail(lastError()) }
            _ = git_repository_set_head_detached(repo, git_object_id(object))
            return Outcome(lines: ["Note: switching to '\(name)' (detached HEAD)"], code: 0)
        }
        if let reference = reference { git_reference_free(reference) }
        guard git_repository_set_head(repo, refName) == 0 else { return fail(lastError()) }
        var options = git_checkout_options()
        git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
        options.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
        guard git_checkout_head(repo, &options) == 0 else { return fail(lastError()) }
        return Outcome(lines: ["Switched to branch '\(name)'"], code: 0)
    }

    private static func remote(_ repo: OpaquePointer, args: [String]) -> Outcome {
        switch args.first {
        case "add":
            guard args.count >= 3 else { return fail("remote add <имя> <url>") }
            var remote: OpaquePointer?
            let code = git_remote_create(&remote, repo, args[1], args[2])
            if let remote = remote { git_remote_free(remote) }
            return code == 0 ? Outcome(lines: [], code: 0) : fail(lastError())
        case "remove", "rm":
            guard args.count >= 2 else { return fail("remote remove <имя>") }
            return git_remote_delete(repo, args[1]) == 0 ? Outcome(lines: [], code: 0) : fail(lastError())
        case "set-url":
            guard args.count >= 3 else { return fail("remote set-url <имя> <url>") }
            return git_remote_set_url(repo, args[1], args[2]) == 0 ? Outcome(lines: [], code: 0) : fail(lastError())
        default:
            var list = git_strarray()
            guard git_remote_list(&list, repo) == 0 else { return fail(lastError()) }
            defer { git_strarray_dispose(&list) }
            var lines: [String] = []
            for i in 0..<list.count {
                guard let namePointer = list.strings?[i] else { continue }
                let name = String(cString: namePointer)
                var remote: OpaquePointer?
                if git_remote_lookup(&remote, repo, name) == 0, let remote = remote {
                    let url = git_remote_url(remote).map { String(cString: $0) } ?? ""
                    if args.contains("-v") {
                        lines.append("\(name)\t\(url) (fetch)")
                        lines.append("\(name)\t\(url) (push)")
                    } else {
                        lines.append(name)
                    }
                    git_remote_free(remote)
                }
            }
            return Outcome(lines: lines, code: 0)
        }
    }

    private static func fetchRemote(_ repo: OpaquePointer, name: String, env: [String: String]) -> Int32 {
        var remote: OpaquePointer?
        guard git_remote_lookup(&remote, repo, name) == 0, let remote = remote else { return -1 }
        defer { git_remote_free(remote) }
        var options = git_fetch_options()
        git_fetch_options_init(&options, UInt32(GIT_FETCH_OPTIONS_VERSION))
        let box = makeBox(env: env)
        options.callbacks.credentials = credentialsCallback()
        options.callbacks.payload = Unmanaged.passUnretained(box).toOpaque()
        return git_remote_fetch(remote, nil, &options, nil)
    }

    private static func fetch(_ repo: OpaquePointer, args: [String], env: [String: String]) -> Outcome {
        let name = args.first(where: { !$0.hasPrefix("-") }) ?? "origin"
        return fetchRemote(repo, name: name, env: env) == 0
            ? Outcome(lines: ["From \(name): fetch завершён"], code: 0)
            : fail("fetch failed: \(lastError())")
    }

    private static func pull(_ repo: OpaquePointer, args: [String], env: [String: String]) -> Outcome {
        let name = args.first(where: { !$0.hasPrefix("-") }) ?? "origin"
        guard fetchRemote(repo, name: name, env: env) == 0 else {
            return fail("pull failed: \(lastError())")
        }
        let branchName = headBranch(repo)
        var fetchHeadOID = git_oid()
        // FETCH_HEAD может отсутствовать; берём remote-tracking ветку
        let remoteRef = "refs/remotes/\(name)/\(branchName)"
        if git_reference_name_to_id(&fetchHeadOID, repo, remoteRef) != 0 {
            return fail("нет ветки \(name)/\(branchName) после fetch")
        }
        var annotated: OpaquePointer?
        guard git_annotated_commit_lookup(&annotated, repo, &fetchHeadOID) == 0, let annotated = annotated else {
            return fail(lastError())
        }
        defer { git_annotated_commit_free(annotated) }
        var analysis = GIT_MERGE_ANALYSIS_NONE
        var preference = GIT_MERGE_PREFERENCE_NONE
        var heads: [OpaquePointer?] = [annotated]
        let analysisCode = heads.withUnsafeMutableBufferPointer { buffer in
            git_merge_analysis(&analysis, &preference, repo, buffer.baseAddress, 1)
        }
        guard analysisCode == 0 else { return fail(lastError()) }
        if analysis.rawValue & GIT_MERGE_ANALYSIS_UP_TO_DATE.rawValue != 0 {
            return Outcome(lines: ["Already up to date."], code: 0)
        }
        if analysis.rawValue & GIT_MERGE_ANALYSIS_FASTFORWARD.rawValue != 0 {
            var reference: OpaquePointer?
            let refName = "refs/heads/\(branchName)"
            guard git_reference_lookup(&reference, repo, refName) == 0, let reference = reference else {
                return fail(lastError())
            }
            var newReference: OpaquePointer?
            let setCode = git_reference_set_target(&newReference, reference, &fetchHeadOID, "pull: fast-forward")
            git_reference_free(reference)
            if let newReference = newReference { git_reference_free(newReference) }
            guard setCode == 0 else { return fail(lastError()) }
            var options = git_checkout_options()
            git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
            options.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
            guard git_checkout_head(repo, &options) == 0 else { return fail(lastError()) }
            return Outcome(lines: ["Fast-forward to \(String(oidString(&fetchHeadOID).prefix(7)))"], code: 0)
        }
        return fail("ветки разошлись: нужен merge/rebase вручную (fetch уже сделан)")
    }

    private static func push(_ repo: OpaquePointer, args: [String], env: [String: String]) -> Outcome {
        let positional = args.filter { !$0.hasPrefix("-") }
        let name = positional.first ?? "origin"
        let branchName = positional.count > 1 ? positional[1] : headBranch(repo)
        var remote: OpaquePointer?
        guard git_remote_lookup(&remote, repo, name) == 0, let remote = remote else {
            return fail("remote '\(name)' не найден")
        }
        defer { git_remote_free(remote) }
        var options = git_push_options()
        git_push_options_init(&options, UInt32(GIT_PUSH_OPTIONS_VERSION))
        let box = makeBox(env: env)
        options.callbacks.credentials = credentialsCallback()
        options.callbacks.payload = Unmanaged.passUnretained(box).toOpaque()
        let refspecText = "refs/heads/\(branchName):refs/heads/\(branchName)"
        var refspec = git_strarray()
        var specPointer: UnsafeMutablePointer<CChar>? = strdup(refspecText)
        var code: Int32 = -1
        withUnsafeMutablePointer(to: &specPointer) { pointer in
            refspec.strings = pointer
            refspec.count = 1
            code = git_remote_push(remote, &refspec, &options)
        }
        free(specPointer)
        if code != 0 {
            let hint = (env["GITHUB_TOKEN"] ?? env["GIT_TOKEN"] ?? "").isEmpty
                ? " Для приватного репозитория: export GITHUB_TOKEN=... (токен не сохраняется в .git/config)"
                : ""
            return fail("push failed: \(lastError()).\(hint)")
        }
        return Outcome(lines: ["To \(name)", "   \(branchName) -> \(branchName)"], code: 0)
    }

    private static func config(_ repo: OpaquePointer, args: [String]) -> Outcome {
        var config: OpaquePointer?
        guard git_repository_config(&config, repo) == 0, let config = config else { return fail(lastError()) }
        defer { git_config_free(config) }
        if args.contains("--list") || args.contains("-l") {
            var iterator: UnsafeMutablePointer<git_config_iterator>?
            guard git_config_iterator_new(&iterator, config) == 0, let iterator = iterator else { return fail(lastError()) }
            defer { git_config_iterator_free(iterator) }
            var lines: [String] = []
            while true {
                var entry: UnsafeMutablePointer<git_config_entry>?
                if git_config_next(&entry, iterator) != 0 { break }
                if let entry = entry, let name = entry.pointee.name, let value = entry.pointee.value {
                    lines.append("\(String(cString: name))=\(String(cString: value))")
                }
            }
            return Outcome(lines: lines, code: 0)
        }
        let positional = args.filter { !$0.hasPrefix("-") }
        guard let key = positional.first else { return fail("config <ключ> [значение]") }
        if positional.count >= 2 {
            return git_config_set_string(config, key, positional[1]) == 0
                ? Outcome(lines: [], code: 0)
                : fail(lastError())
        }
        var value: UnsafePointer<CChar>?
        guard git_config_get_string(&value, config, key) == 0, let value = value else {
            return fail("ключ \(key) не задан")
        }
        return Outcome(lines: [String(cString: value)], code: 0)
    }

    private static func revParse(_ repo: OpaquePointer, args: [String]) -> Outcome {
        if args.contains("--abbrev-ref") {
            return Outcome(lines: [headBranch(repo)], code: 0)
        }
        let spec = args.first(where: { !$0.hasPrefix("-") }) ?? "HEAD"
        var object: OpaquePointer?
        guard git_revparse_single(&object, repo, spec) == 0, let object = object else {
            return fail(lastError())
        }
        defer { git_object_free(object) }
        if let oid = git_object_id(object) {
            return Outcome(lines: [oidString(oid)], code: 0)
        }
        return fail("не удалось разрешить \(spec)")
    }

    private static func show(_ repo: OpaquePointer, args: [String]) -> Outcome {
        let spec = args.first(where: { !$0.hasPrefix("-") }) ?? "HEAD"
        var object: OpaquePointer?
        guard git_revparse_single(&object, repo, spec) == 0, let object = object else {
            return fail(lastError())
        }
        defer { git_object_free(object) }
        let type = git_object_type(object)
        if type == GIT_OBJECT_BLOB {
            var blob: OpaquePointer?
            guard git_blob_lookup(&blob, repo, git_object_id(object)) == 0, let blob = blob else { return fail(lastError()) }
            defer { git_blob_free(blob) }
            let size = Int(git_blob_rawsize(blob))
            if let raw = git_blob_rawcontent(blob) {
                let data = Data(bytes: raw, count: size)
                return Outcome(lines: (String(data: data, encoding: .utf8) ?? "").components(separatedBy: "\n"), code: 0)
            }
            return Outcome(lines: [], code: 0)
        }
        return log(repo, args: ["-n1"])
    }

    private static func tag(_ repo: OpaquePointer, args: [String]) -> Outcome {
        if args.contains("-d"), let name = args.first(where: { !$0.hasPrefix("-") }) {
            return git_tag_delete(repo, name) == 0
                ? Outcome(lines: ["Deleted tag '\(name)'"], code: 0)
                : fail(lastError())
        }
        if let name = args.first(where: { !$0.hasPrefix("-") }) {
            var headOID = git_oid()
            guard git_reference_name_to_id(&headOID, repo, "HEAD") == 0 else { return fail("нет коммитов") }
            var object: OpaquePointer?
            guard git_object_lookup(&object, repo, &headOID, GIT_OBJECT_COMMIT) == 0, let object = object else {
                return fail(lastError())
            }
            defer { git_object_free(object) }
            var tagOID = git_oid()
            let code = git_tag_create_lightweight(&tagOID, repo, name, object, 0)
            return code == 0 ? Outcome(lines: [], code: 0) : fail(lastError())
        }
        var list = git_strarray()
        guard git_tag_list(&list, repo) == 0 else { return fail(lastError()) }
        defer { git_strarray_dispose(&list) }
        var lines: [String] = []
        for i in 0..<list.count {
            if let pointer = list.strings?[i] { lines.append(String(cString: pointer)) }
        }
        return Outcome(lines: lines, code: 0)
    }

    private static func stash(_ repo: OpaquePointer, args: [String], env: [String: String]) -> Outcome {
        switch args.first {
        case "pop", "apply":
            var options = git_stash_apply_options()
            git_stash_apply_options_init(&options, UInt32(GIT_STASH_APPLY_OPTIONS_VERSION))
            let code = args.first == "pop"
                ? git_stash_pop(repo, 0, &options)
                : git_stash_apply(repo, 0, &options)
            return code == 0 ? Outcome(lines: ["stash применён"], code: 0) : fail(lastError())
        case "list":
            var lines: [String] = []
            let buffer = NSMutableString()
            _ = git_stash_foreach(repo, { index, message, oid, payload in
                guard let payload = payload else { return 0 }
                let text = Unmanaged<NSMutableString>.fromOpaque(payload).takeUnretainedValue()
                let summary = message.map { String(cString: $0) } ?? ""
                text.append("stash@{\(index)}: \(summary)\n")
                return 0
            }, Unmanaged.passUnretained(buffer).toOpaque())
            let text = buffer as String
            lines = text.isEmpty ? [] : text.components(separatedBy: "\n").filter { !$0.isEmpty }
            return Outcome(lines: lines, code: 0)
        case "drop":
            return git_stash_drop(repo, 0) == 0 ? Outcome(lines: ["Dropped stash@{0}"], code: 0) : fail(lastError())
        default:
            guard let author = signature(repo, env: env) else { return fail("не заданы user.name/user.email") }
            defer { git_signature_free(author) }
            var oid = git_oid()
            let message = args.filter { $0 != "push" && $0 != "-m" }.joined(separator: " ")
            let code = git_stash_save(&oid, repo, author, message.isEmpty ? nil : message, GIT_STASH_INCLUDE_UNTRACKED.rawValue)
            return code == 0
                ? Outcome(lines: ["Saved working directory and index state \(String(oidString(&oid).prefix(7)))"], code: 0)
                : fail(lastError())
        }
    }

    private static func reset(_ repo: OpaquePointer, args: [String]) -> Outcome {
        let mode: git_reset_t
        if args.contains("--hard") { mode = GIT_RESET_HARD }
        else if args.contains("--soft") { mode = GIT_RESET_SOFT }
        else { mode = GIT_RESET_MIXED }
        let spec = args.first(where: { !$0.hasPrefix("-") }) ?? "HEAD"
        var object: OpaquePointer?
        guard git_revparse_single(&object, repo, spec) == 0, let object = object else {
            return fail(lastError())
        }
        defer { git_object_free(object) }
        var options = git_checkout_options()
        git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
        options.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
        let code = git_reset(repo, object, mode, &options)
        return code == 0 ? Outcome(lines: ["HEAD is now at \(spec)"], code: 0) : fail(lastError())
    }

    private static func restore(_ repo: OpaquePointer, args: [String]) -> Outcome {
        let paths = args.filter { !$0.hasPrefix("-") }
        if paths.isEmpty { return fail("restore <файл>") }
        var options = git_checkout_options()
        git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
        options.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue
        var pointers: [UnsafeMutablePointer<CChar>?] = paths.map { strdup($0) }
        var code: Int32 = -1
        pointers.withUnsafeMutableBufferPointer { buffer in
            options.paths.strings = buffer.baseAddress
            options.paths.count = paths.count
            code = git_checkout_index(repo, nil, &options)
        }
        for pointer in pointers { free(pointer) }
        return code == 0 ? Outcome(lines: [], code: 0) : fail(lastError())
    }
}
