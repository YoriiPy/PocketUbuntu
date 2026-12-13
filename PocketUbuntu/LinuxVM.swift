import Foundation
import SwiftUI
import UIKit
import Darwin

// Настоящее ядро Linux: QEMU aarch64 (форк UTM, dual JIT/TCI из LinovaVM)
// + Alpine Linux headless. Serial-консоль ttyAMA0 — настоящий Linux shell:
// apk ставит настоящие ELF aarch64 внутри гостя, сеть NAT (slirp),
// диск virtio-blk с apkovl + apk cache переживает перезапуск.

@_cdecl("pocket_linux_anchor")
func pocketLinuxAnchor() {}

enum LinuxMode: String {
    case tci = "TCI (без JIT)"
    case jit = "JIT"
}

@MainActor
final class LinuxVM: ObservableObject {
    static let shared = LinuxVM()

    @Published var lines: [String] = []
    @Published var running = false
    @Published var booted = false
    @Published var status = "Linux остановлен"
    @Published var mode: LinuxMode = .tci
    @Published var forceTCI = false
    @Published var ramMB = 768
    @Published var cores = 2

    private var serialFD: Int32 = -1
    private var qmpFD: Int32 = -1
    private var hasRun = false
    private var setupSent = false
    private var loginSeen = false
    private var partial = ""
    private let ioQueue = DispatchQueue(label: "pocket.linux.io")

    var enginePresent: Bool {
        FileManager.default.fileExists(atPath: Self.frameworkPath("qemu-tci-aarch64-softmmu"))
    }
    var alpinePresent: Bool {
        ["embedded-vmlinuz-virt", "embedded-initramfs-virt", "embedded-modloop-virt"].allSatisfy {
            FileManager.default.fileExists(atPath: Self.guestBundlePath + "/" + $0)
        }
    }
    var jitAvailable: Bool { Self.debuggerAttachedNow }

    static var debuggerAttachedNow: Bool {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        return sysctl(&mib, 4, &info, &size, nil, 0) == 0
            && (info.kp_proc.p_flag & 0x800) != 0
    }

    /// В LiveContainer Bundle.main — хост; гостевой бандл ищем через dladdr.
    static var guestBundlePath: String {
        var info = Dl_info()
        let fn: @convention(c) () -> Void = pocketLinuxAnchor
        if dladdr(unsafeBitCast(fn, to: UnsafeRawPointer.self), &info) != 0,
           let fname = info.dli_fname {
            var url = URL(fileURLWithPath: String(cString: fname))
            while url.pathExtension != "app" && url.path != "/" {
                url.deleteLastPathComponent()
            }
            if url.pathExtension == "app" { return url.path }
        }
        return Bundle.main.bundlePath
    }

    private static func frameworkPath(_ name: String) -> String {
        guestBundlePath + "/Frameworks/\(name).framework/\(name)"
    }

    private var dir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("PocketLinux", isDirectory: true)
    }
    private var socketDir: URL {
        URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("plnx", isDirectory: true)
    }

    func log(_ s: String) {
        lines.append(s)
        if lines.count > 800 { lines.removeFirst(lines.count - 800) }
    }

    // MARK: - Запуск

    func start() {
        guard !running else { return }
        guard !hasRun else {
            status = "QEMU уже запускался в этом процессе — перезапусти приложение для нового запуска Linux"
            log("[PocketLinux] " + status)
            return
        }
        guard enginePresent else {
            status = "Движок QEMU не встроен в эту сборку"
            log("[PocketLinux] ОШИБКА: " + status)
            return
        }
        guard alpinePresent else {
            status = "Alpine не встроен в эту сборку"
            log("[PocketLinux] ОШИБКА: " + status)
            return
        }
        mode = (!forceTCI && jitAvailable) ? .jit : .tci
        running = true
        booted = false
        setupSent = false
        loginSeen = false
        status = "Загрузка Linux (\(mode.rawValue))…"
        log("[PocketLinux] Старт QEMU Alpine, режим \(mode.rawValue), RAM \(ramMB) МБ, ядер \(cores)")
        if mode == .tci {
            log("[PocketLinux] Без JIT интерпретатор TCI: загрузка может занять несколько минут. JIT: LiveContainer + StikDebug legacy.js")
        }
        let chosenMode = mode
        let ram = min(max(ramMB,512),1536)
        let cpuCount = min(max(cores,1),4)
        UIDevice.current.isBatteryMonitoringEnabled = true
        if UIDevice.current.batteryLevel >= 0 && UIDevice.current.batteryLevel < 0.2 { log("[PocketLinux] ⚠️ Заряд ниже 20% — поставь на зарядку, JIT/TCI жрёт батарею") }
        ioQueue.async { [weak self] in
            self?.boot(mode: chosenMode, ramMB: ram, cores: cpuCount)
        }
    }

    private func boot(mode: LinuxMode, ramMB: Int, cores: Int) {
        do {
            let paths = try prepareFiles()
            let args = qemuArgs(paths: paths, mode: mode, ramMB: ramMB, cores: cores)
            let fwName = mode == .jit ? "qemu-aarch64-softmmu" : "qemu-tci-aarch64-softmmu"
            guard let handle = dlopen(Self.frameworkPath(fwName), RTLD_NOW | RTLD_LOCAL) else {
                throw NSError(domain: "PocketLinux", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "dlopen \(fwName): " + String(cString: dlerror())])
            }
            guard let i = dlsym(handle, "qemu_init"),
                  let m = dlsym(handle, "qemu_main_loop"),
                  let c = dlsym(handle, "qemu_cleanup") else {
                throw NSError(domain: "PocketLinux", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "в движке нет qemu_init/qemu_main_loop/qemu_cleanup"])
            }
            for sym in [i, m, c] {
                var dinfo = Dl_info()
                if dladdr(sym, &dinfo) == 0 || dinfo.dli_fname == nil
                    || !String(cString: dinfo.dli_fname).contains(fwName) {
                    throw NSError(domain: "PocketLinux", code: 4,
                                  userInfo: [NSLocalizedDescriptionKey: "qemu символы не из \(fwName)"])
                }
            }
            typealias InitFn = @convention(c) (Int32, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?,
                                               UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32
            typealias VoidFn = @convention(c) () -> Void
            let fnInit = unsafeBitCast(i, to: InitFn.self)
            let fnMain = unsafeBitCast(m, to: VoidFn.self)
            let fnCleanup = unsafeBitCast(c, to: VoidFn.self)

            var cargs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
            cargs.append(nil)
            var env: [UnsafeMutablePointer<CChar>?] = [strdup("HOME=/tmp"), nil]
            DispatchQueue.main.async { [weak self] in self?.hasRun = true }
            let rc = cargs.withUnsafeMutableBufferPointer { abuf in
                env.withUnsafeMutableBufferPointer { ebuf in
                    fnInit(Int32(args.count), abuf.baseAddress, ebuf.baseAddress)
                }
            }
            if rc != 0 {
                throw NSError(domain: "PocketLinux", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "qemu_init rc=\(rc)"])
            }
            connectSerial(paths: paths)
            connectQMP(paths: paths)
            DispatchQueue.main.async { [weak self] in
                self?.status = "Linux загружается…"
                self?.log("[PocketLinux] qemu_init OK, жду ядро и login")
            }
            fnMain()
            fnCleanup()
            DispatchQueue.main.async { [weak self] in
                self?.running = false
                self?.booted = false
                self?.status = "Linux остановлен. Для нового запуска перезапусти приложение"
                self?.log("[PocketLinux] QEMU завершён")
            }
        } catch {
            DispatchQueue.main.async { [weak self] in
                self?.running = false
                self?.status = "Ошибка: \(error.localizedDescription)"
                self?.log("[PocketLinux] ОШИБКА: \(error.localizedDescription)")
            }
        }
    }

    private struct Paths {
        var kernel: URL
        var initrd: URL
        var modloop: URL
        var disk: URL
        var serialSocket: URL
        var qmpSocket: URL
    }

    private func prepareFiles() throws -> Paths {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try fm.createDirectory(at: socketDir, withIntermediateDirectories: true)
        func seed(_ name: String) throws -> URL {
            let dst = dir.appendingPathComponent(name)
            let src = URL(fileURLWithPath: Self.guestBundlePath).appendingPathComponent(name)
            let srcSize = (try? fm.attributesOfItem(atPath: src.path)[.size] as? Int) ?? 0
            let dstSize = (try? fm.attributesOfItem(atPath: dst.path)[.size] as? Int) ?? 0
            if dstSize != srcSize {
                try? fm.removeItem(at: dst)
                try fm.copyItem(at: src, to: dst)
            }
            return dst
        }
        let kernel = try seed("embedded-vmlinuz-virt")
        let initrd = try seed("embedded-initramfs-virt")
        let modloop = try seed("embedded-modloop-virt")
        let disk = dir.appendingPathComponent("alpine-disk.img")
        if !fm.fileExists(atPath: disk.path) {
            fm.createFile(atPath: disk.path, contents: nil)
            let fh = try FileHandle(forWritingTo: disk)
            try fh.truncate(atOffset: 2 * 1024 * 1024 * 1024)
            try fh.close()
        }
        let serial = socketDir.appendingPathComponent("s.sock")
        let qmp = socketDir.appendingPathComponent("q.sock")
        try? fm.removeItem(at: serial)
        try? fm.removeItem(at: qmp)
        return Paths(kernel: kernel, initrd: initrd, modloop: modloop,
                     disk: disk, serialSocket: serial, qmpSocket: qmp)
    }

    private func qemuArgs(paths: Paths, mode: LinuxMode, ramMB: Int, cores: Int) -> [String] {
        func opt(_ p: String) -> String { p.replacingOccurrences(of: ",", with: ",,") }
        let accel = mode == .jit
            ? "tcg,thread=single,tb-size=32,split-wx=on"
            : "tcg,thread=multi,tb-size=32,split-wx=off"
        let cpu = mode == .jit ? "cortex-a72" : "max,sve=off,pmu=off"
        let bootargs = [
            "console=ttyAMA0,115200",
            "earlycon=pl011,0x9000000",
            "modules=virtio_pci,virtio_blk,virtio_net,squashfs,loop,overlay,vfat",
            "pkgs=alpine-base",
            "quiet", "loglevel=3", "mitigations=off", "nowatchdog",
            "skew_tick=1", "audit=0", "init_on_alloc=0", "init_on_free=0",
            "transparent_hugepage=never", "random.trust_cpu=on",
            "ip=dhcp",
            "alpine_repo=https://dl-cdn.alpinelinux.org/alpine/v3.21/main",
        ].joined(separator: " ")
        return [
            "qemu-system-aarch64",
            "-machine", "virt,gic-version=3,highmem=off,secure=off,virtualization=off",
            "-cpu", cpu,
            "-accel", accel,
            "-smp", "\(cores)",
            "-m", "\(ramMB)",
            "-kernel", paths.kernel.path,
            "-initrd", paths.initrd.path,
            "-append", bootargs,
            "-object", "iothread,id=io1",
            "-drive", "file=\(opt(paths.disk.path)),format=raw,if=none,id=disk0,cache=writeback,discard=unmap,detect-zeroes=unmap,aio=threads,werror=enospc,rerror=report",
            "-device", "virtio-blk-pci,id=blk0,drive=disk0,iothread=io1,num-queues=1",
            "-drive", "file=\(opt(paths.modloop.path)),format=raw,if=none,id=modloop0,readonly=on,cache=unsafe,aio=threads",
            "-device", "virtio-blk-pci,id=blk1,drive=modloop0,iothread=io1,num-queues=1",
            "-chardev", "socket,id=ser0,path=\(opt(paths.serialSocket.path)),server=on,wait=off",
            "-serial", "chardev:ser0",
            "-chardev", "socket,id=qmp0,path=\(opt(paths.qmpSocket.path)),server=on,wait=off",
            "-mon", "chardev=qmp0,mode=control",
            "-netdev", "user,id=net0,ipv6=off,hostname=pocketubuntu,hostfwd=tcp:127.0.0.1:2222-:22",
            "-device", "virtio-net-pci,id=nic0,netdev=net0,mac=52:54:00:70:6f:63,romfile=",
            "-rtc", "base=utc",
            "-nodefaults",
            "-no-reboot",
            "-display", "none",
        ]
    }

    // MARK: - Serial

    private func connectUnix(_ path: String) -> Int32 {
        for _ in 0..<100 {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            if fd < 0 { return -1 }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8)
            if bytes.count >= MemoryLayout.size(ofValue: addr.sun_path) { close(fd); return -1 }
            withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                for (idx, b) in bytes.enumerated() { raw[idx] = b }
            }
            let len = socklen_t(MemoryLayout<sockaddr_un>.size)
            let rc = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, len) }
            }
            if rc == 0 { return fd }
            close(fd)
            usleep(200_000)
        }
        return -1
    }

    private func connectSerial(paths: Paths) {
        let fd = connectUnix(paths.serialSocket.path)
        guard fd >= 0 else {
            DispatchQueue.main.async { [weak self] in self?.log("[PocketLinux] serial сокет не подключился") }
            return
        }
        DispatchQueue.main.async { [weak self] in self?.serialFD = fd }
        Thread.detachNewThread { [weak self] in
            var buf = [UInt8](repeating: 0, count: 8192)
            while true {
                let n = read(fd, &buf, buf.count)
                if n <= 0 { break }
                let text = String(decoding: buf[0..<n], as: UTF8.self)
                DispatchQueue.main.async { [weak self] in self?.ingest(text) }
            }
        }
    }

    private func connectQMP(paths: Paths) {
        let fd = connectUnix(paths.qmpSocket.path)
        guard fd >= 0 else { return }
        DispatchQueue.main.async { [weak self] in self?.qmpFD = fd }
        let hello = "{\"execute\":\"qmp_capabilities\"}\n"
        _ = hello.withCString { write(fd, $0, strlen($0)) }
        Thread.detachNewThread {
            var buf = [UInt8](repeating: 0, count: 4096)
            while read(fd, &buf, buf.count) > 0 { }
        }
    }

    private func ingest(_ text: String) {
        partial += text.replacingOccurrences(of: "\r", with: "")
        while let idx = partial.firstIndex(of: "\n") {
            let line = String(partial[partial.startIndex..<idx])
            partial = String(partial[partial.index(after: idx)...])
            if !line.isEmpty { log(line) }
            noteGuestLine(line)
        }
        if partial.contains("login:") && !loginSeen {
            loginSeen = true
            log("[PocketLinux] login prompt, вхожу root")
            sendRaw("root\n")
        }
        if loginSeen && !setupSent && partial.contains("#")
            && !FileManager.default.fileExists(atPath: dir.appendingPathComponent("setup-done").path) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.runSetup() }
        }
    }

    private func noteGuestLine(_ line: String) {
        if line.contains("POCKET_SETUP_DONE") {
            try? "done".write(to: dir.appendingPathComponent("setup-done"), atomically: true, encoding: .utf8)
            booted = true
            status = "Linux работает (\(mode.rawValue)). apk, git, python3 внутри гостя"
            log("[PocketLinux] Установка готова. Команды ниже — настоящий Linux")
        } else if line.contains("Welcome to Alpine") || line.contains("localhost login") {
            status = "Ядро загрузилось, вход в систему…"
        }
    }

    /// Первая установка после login: диск, apk cache, пакеты, пользователь.
    func runSetup() {
        guard running, !setupSent else { return }
        setupSent = true
        status = "Первая установка Alpine (apk, диск)…"
        for line in Self.setupLines {
            sendRaw(line + "\n")
            usleep(120_000)
        }
    }

    static let setupLines: [String] = [
        "mount -o remount,size=85% / 2>/dev/null; true",
        "CH=v3.21; grep -q community /etc/apk/repositories || echo https://dl-cdn.alpinelinux.org/alpine/$CH/community >> /etc/apk/repositories",
        "apk update",
        "mkdir -p /media/modloop && mount -t squashfs -o ro /dev/vdb /media/modloop 2>/dev/null; ln -sfn /media/modloop/modules /lib/modules; true",
        "apk add dosfstools e2fsprogs util-linux",
        "if [ ! -b /dev/vda1 ]; then echo -e 'o\\nn\\np\\n1\\n\\n\\nw' | fdisk /dev/vda; mdev -s; fi; blkid /dev/vda1 | grep -qi vfat || mkfs.vfat -n ALPINE /dev/vda1",
        "sync; mdev -s; sleep 1; mkdir -p /media/vda1; mount /dev/vda1 /media/vda1 || { sleep 2; mdev -s; mount /dev/vda1 /media/vda1; }",
        "mountpoint -q /media/vda1 && setup-apkcache /media/vda1/cache && touch /media/vda1/cache/.boot_repository",
        "apk add git python3 py3-pip openssh curl wget bash nano vim htop ca-certificates build-base nodejs npm unzip zip jq tree tmux screen doas iputils traceroute bind-tools net-tools iproute2 netcat-openbsd socat nmap tcpdump iperf3 rsync lftp busybox-extras cronie logrotate rsyslog fail2ban iptables nftables shadow coreutils findutils grep sed gawk tar gzip xz openssl sqlite file less procps util-linux e2fsprogs dosfstools || apk add git python3 curl bash",
        "apk cache sync",
        "adduser -D -s /bin/bash ubuntu 2>/dev/null; echo 'ubuntu:ubuntu' | chpasswd; echo 'root:root' | chpasswd",
        "apk add doas && echo 'permit persist :wheel' > /etc/doas.conf; addgroup ubuntu wheel",
        "printf 'auto lo\\niface lo inet loopback\\nauto eth0\\niface eth0 inet dhcp\\n' > /etc/network/interfaces; rc-update add networking default; rc-update add sshd default; ssh-keygen -A; rc-service sshd start",
        "sed -i '/^ttyAMA0/d' /etc/inittab; echo 'ttyAMA0::respawn:/bin/login -f root' >> /etc/inittab",
        "mkdir -p /etc/local.d && printf '#!/bin/sh\\nmkdir -p /media/modloop\\nmount -t squashfs -o ro /dev/vdb /media/modloop 2>/dev/null\\nln -sfn /media/modloop/modules /lib/modules\\n' > /etc/local.d/pocket.start && chmod +x /etc/local.d/pocket.start && rc-update add local default",
        "lbu include /home; lbu include /root; lbu exclude /home/ubuntu/.cache; lbu exclude /root/.cache",
        "mountpoint -q /media/vda1 && LBU_BACKUPDIR=/media/vda1 lbu commit -d",
        "echo IyEvYmluL3NoCm1rZGlyIC1wIC91c3IvbG9jYWwvYmluCncoKXsgcHJpbnRmICclc1xuJyAiJDIiID4gIi91c3IvbG9jYWwvYmluLyQxIjsgY2htb2QgK3ggIi91c3IvbG9jYWwvYmluLyQxIjsgfQp3IGFwdCAnIyEvYmluL3NoCmNhc2UgIiQxIiBpbgogdXBkYXRlKSBleGVjIGFwayB1cGRhdGU7OwogaW5zdGFsbCkgc2hpZnQ7IGV4ZWMgYXBrIGFkZCAiJEAiOzsKIHJlbW92ZXxwdXJnZSkgc2hpZnQ7IGV4ZWMgYXBrIGRlbCAiJEAiOzsKIHNlYXJjaCkgc2hpZnQ7IGV4ZWMgYXBrIHNlYXJjaCAiJEAiOzsKIHNob3cpIHNoaWZ0OyBleGVjIGFwayBpbmZvICIkQCI7OwogdXBncmFkZXxkaXN0LXVwZ3JhZGV8ZnVsbC11cGdyYWRlKSBleGVjIGFwayB1cGdyYWRlOzsKIGF1dG9yZW1vdmV8YXV0b2NsZWFufGNsZWFuKSBleGVjIGFwayBjYWNoZSBjbGVhbjs7CiBsaXN0KSBleGVjIGFwayBpbmZvOzsKICopIGVjaG8gImFwdCAoVWJ1bnR1IG1vZGUgLT4gYXBrKTogdXBkYXRlIGluc3RhbGwgcmVtb3ZlIHNlYXJjaCBzaG93IHVwZ3JhZGUiOzsKZXNhYycKY3AgL3Vzci9sb2NhbC9iaW4vYXB0IC91c3IvbG9jYWwvYmluL2FwdC1nZXQ7IGNobW9kICt4IC91c3IvbG9jYWwvYmluL2FwdC1nZXQKdyBkcGtnICcjIS9iaW4vc2gKY2FzZSAiJDEiIGluIC1sfC0tbGlzdCkgZXhlYyBhcGsgaW5mbzs7IC1pKSBlY2hvICJkcGtnOiAuZGViINC90LUg0LLRgdGC0LDQvdC10YIg0L3QsCBBbHBpbmUsINC40YHQv9C+0LvRjNC30YPQuSBhcHQgaW5zdGFsbCA80L/QsNC60LXRgj4iOzsgKikgZXhlYyBhcGsgaW5mbyAiJEAiOzsgZXNhYycKdyBzeXN0ZW1jdGwgJyMhL2Jpbi9zaApjYXNlICIkMSIgaW4KIHN0YXJ0fHN0b3B8cmVzdGFydHxyZWxvYWR8c3RhdHVzKSBhPSQxOyBzaGlmdDsgZXhlYyByYy1zZXJ2aWNlICIkMSIgIiRhIjs7CiBlbmFibGUpIHNoaWZ0OyBleGVjIHJjLXVwZGF0ZSBhZGQgIiQxIiBkZWZhdWx0OzsKIGRpc2FibGUpIHNoaWZ0OyBleGVjIHJjLXVwZGF0ZSBkZWwgIiQxIiBkZWZhdWx0OzsKIGlzLWFjdGl2ZSkgc2hpZnQ7IHJjLXNlcnZpY2UgIiQxIiBzdGF0dXM7OwogKikgZXhlYyByYy1zdGF0dXM7Owplc2FjJwp3IHNlcnZpY2UgJyMhL2Jpbi9zaApleGVjIHJjLXNlcnZpY2UgIiQxIiAiJHsyOi1zdGF0dXN9IicKdyBzbmFwICcjIS9iaW4vc2gKY2FzZSAiJDEiIGluIGluc3RhbGwpIHNoaWZ0OyBleGVjIGFwayBhZGQgIiRAIjs7IHJlbW92ZSkgc2hpZnQ7IGV4ZWMgYXBrIGRlbCAiJEAiOzsgbGlzdCkgZXhlYyBhcGsgaW5mbzs7ICopIGVjaG8gInNuYXAgKFVidW50dSBtb2RlIC0+IGFwayk6IGluc3RhbGwgcmVtb3ZlIGxpc3QiOzsgZXNhYycKdyB1ZncgJyMhL2Jpbi9zaAplY2hvICJ1ZncgKFVidW50dSBtb2RlKTog0LIg0LPQvtGB0YLQtSDQvdC10YIgdWZ3LCDRhNCw0LnRgNCy0L7QuyDigJQgaXB0YWJsZXMvbmZ0YWJsZXMiOyBhcGsgaW5mbyAtZSBpcHRhYmxlcyA+L2Rldi9udWxsIDI+JjEgJiYgaXB0YWJsZXMgLUwgLW4gfHwgZWNobyAi0YHRgtCw0YLRg9GBOiDQvdC10LDQutGC0LjQstC10L0gKNC/0LXRgdC+0YfQvdC40YbQsCBOQVQpIicKdyBsc2JfcmVsZWFzZSAnIyEvYmluL3NoCmVjaG8gIkRpc3RyaWJ1dG9yIElEOiBVYnVudHUgKFBvY2tldCwg0Y/QtNGA0L4gQWxwaW5lKSIKZWNobyAiRGVzY3JpcHRpb246ICAgIFBvY2tldCBVYnVudHUgNC4wLjEgKEFscGluZSBndWVzdCkiCmVjaG8gIlJlbGVhc2U6ICAgICAgICAyNC4wNCIKZWNobyAiQ29kZW5hbWU6ICAgICAgIG5vYmxlIicKdyBob3N0bmFtZWN0bCAnIyEvYmluL3NoCmVjaG8gIiBTdGF0aWMgaG9zdG5hbWU6IHBvY2tldCIKZWNobyAiICAgICAgIEljb24gbmFtZTogY29tcHV0ZXItdm0iCmVjaG8gIiAgT3BlcmF0aW5nIFN5c3RlbTogUG9ja2V0IFVidW50dSA0LjAuMSAoQWxwaW5lIGd1ZXN0KSIKZWNobyAiICAgICAgICAgICAgS2VybmVsOiBMaW51eCAoUUVNVSBhYXJjaDY0KSInCncgam91cm5hbGN0bCAnIyEvYmluL3NoCmV4ZWMgdGFpbCAtbiAxMDAgL3Zhci9sb2cvbWVzc2FnZXMgMj4vZGV2L251bGwgfHwgZG1lc2cgfCB0YWlsIC1uIDEwMCcKdyB1c2VybW9kICcjIS9iaW4vc2gKZWNobyAidXNlcm1vZCAoVWJ1bnR1IG1vZGUpOiDQs9GA0YPQv9C/0Ysg4oCUIGFkZGdyb3VwIDx1c2VyPiA8Z3JvdXA+IjsgWyAtbiAiJDMiIF0gJiYgYWRkZ3JvdXAgIiQzIiAiJDIiIDI+L2Rldi9udWxsOyB0cnVlJwp3IHN1ZG8gJyMhL2Jpbi9zaAppZiBbICIkKGlkIC11KSIgPSAwIF07IHRoZW4gZXhlYyAiJEAiOyBmaQpleGVjIGRvYXMgIiRAIicKdyB1YnVudHUgJyMhL2Jpbi9zaAplY2hvICJVYnVudHUgbW9kZTogYXB0L3N5c3RlbWN0bC9zZXJ2aWNlL3NuYXAvZHBrZy9zdWRvIC0+IEFscGluZSAoYXBrL09wZW5SQy9kb2FzKS4g0K/QtNGA0L4g0YfQtdGB0YLQvdC+IEFscGluZS4iJwpwcmludGYgJyVzXG4nICdleHBvcnQgUFMxPSJ1YnVudHVAcG9ja2V0Olx3XCQgIicgJ2FsaWFzIGxsPSJscyAtbGEiJyAnYWxpYXMgbGE9ImxzIC1BIicgPiAvZXRjL3Byb2ZpbGUuZC91YnVudHUuc2gKY2F0ID4gL2V0Yy9vcy1yZWxlYXNlIDw8J0VPRjInClBSRVRUWV9OQU1FPSJQb2NrZXQgVWJ1bnR1IDQuMC4xIChBbHBpbmUgZ3Vlc3QpIgpOQU1FPSJVYnVudHUiClZFUlNJT05fSUQ9IjI0LjA0IgpWRVJTSU9OPSIyNC4wNCBMVFMgKE5vYmxlLCBQb2NrZXQpIgpJRD11YnVudHUKSURfTElLRT1hbHBpbmUKRU9GMgplY2hvIFVCVU5UVV9NT0RFX0RPTkUK | base64 -d > /tmp/ubuntu-mode.sh && sh /tmp/ubuntu-mode.sh",
        "echo POCKET_SETUP_DONE; uname -a; cat /etc/alpine-release; ip addr show eth0 | grep inet",
    ]

    // MARK: - Ввод / остановка

    func send(_ command: String) {
        log("$ " + command)
        sendRaw(command + "\n")
    }

    func sendCtrlC() { sendRaw("\u{03}") }

    private func sendRaw(_ s: String) {
        let fd = serialFD
        guard fd >= 0 else {
            log("[PocketLinux] serial ещё не подключён")
            return
        }
        ioQueue.async {
            let bytes = Array(s.utf8)
            bytes.withUnsafeBufferPointer { buf in
                var sent = 0
                while sent < bytes.count {
                    let n = write(fd, buf.baseAddress!.advanced(by: sent), bytes.count - sent)
                    if n <= 0 { break }
                    sent += n
                }
            }
        }
    }

    func stop() {
        let fd = qmpFD
        guard fd >= 0 else { return }
        status = "Останавливаю Linux…"
        sendRaw("sync; poweroff\n")
        ioQueue.asyncAfter(deadline: .now() + 8) {
            let cmd = "{\"execute\":\"quit\"}\n"
            _ = cmd.withCString { write(fd, $0, strlen($0)) }
        }
    }

    func resetDisk() {
        guard !running else {
            log("[PocketLinux] Сначала останови Linux")
            return
        }
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("alpine-disk.img"))
        log("[PocketLinux] Диск Linux удалён, следующая загрузка — чистая установка")
    }
}

struct LinuxView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var vm = LinuxVM.shared
    @State private var input = ""
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            LinearGradient(colors: [app.theme.bg, Color.black.opacity(0.92)],
                           startPoint: .topLeading, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 8) {
                header
                output
                controls
                inputBar
            }.padding(.horizontal, 10).padding(.bottom, 6)
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text("Linux · Alpine aarch64").font(.title3.bold()).foregroundStyle(app.theme.fg)
                Text(vm.status).font(.caption).foregroundStyle(app.theme.fg.opacity(0.7))
                Text("QEMU dual: TCI без JIT · JIT через StikDebug legacy.js · NAT · SSH 127.0.0.1:2222")
                    .font(.caption2).foregroundStyle(app.theme.fg.opacity(0.55))
            }
            Spacer()
            Circle().fill(vm.booted ? Color.green : (vm.running ? Color.orange : Color.gray))
                .frame(width: 12, height: 12)
        }.padding(12).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
    }

    private var output: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(vm.lines.enumerated()), id: \.offset) { idx, line in
                        Text(line.isEmpty ? " " : line)
                            .font(.system(size: app.fontSize - 1, design: .monospaced))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled).id(idx)
                    }
                }.padding(12)
            }
            .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 18))
            .onChange(of: vm.lines.count) { _, _ in
                if !vm.lines.isEmpty { proxy.scrollTo(vm.lines.count - 1, anchor: .bottom) }
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 6) {
            if !vm.running {
                HStack(spacing: 6) {
                    Button("▶ Запустить") { vm.start() }
                        .frame(maxWidth: .infinity)
                    Toggle("Без JIT", isOn: $vm.forceTCI).fixedSize()
                    Button("Сброс") { vm.resetDisk() }
                }
                HStack(spacing: 12) {
                    Stepper("RAM \(vm.ramMB)", value: $vm.ramMB, in: 512...1536, step: 256)
                    Stepper("Ядер \(vm.cores)", value: $vm.cores, in: 1...4)
                }
            } else {
                HStack(spacing: 6) {
                    Button("Установка") { vm.runSetup() }
                    Button("Ctrl-C") { vm.sendCtrlC() }
                    Button("uname") { vm.send("uname -a; cat /etc/alpine-release") }
                    Button("apk") { vm.send("apk update") }
                    Button("Стоп") { vm.stop() }
                }
            }
        }.font(.caption.monospaced().bold()).foregroundStyle(app.theme.fg)
        .frame(maxWidth: .infinity)
    }

    private var inputBar: some View {
        HStack(spacing: 8) {
            Text("linux$").font(.caption.monospaced().bold()).foregroundStyle(app.theme.accent)
            TextField(vm.running ? "команда настоящего Linux" : "сначала запусти Linux", text: $input)
                .font(.system(size: app.fontSize, design: .monospaced))
                .foregroundStyle(app.theme.fg)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($focused)
                .onSubmit { submit() }
            HideKeyboardButton().foregroundStyle(app.theme.fg)
            Button("↵") { submit() }.foregroundStyle(app.theme.accent)
        }.padding(12).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private func submit() {
        let cmd = input.trimmingCharacters(in: .whitespaces)
        input = ""
        if !cmd.isEmpty { vm.send(cmd) }
        focused = true
    }
}
