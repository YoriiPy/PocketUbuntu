import Foundation
import CryptoKit

enum LineKind: String, Codable { case out, err, dim, accent, success }
struct TermLine: Identifiable, Equatable, Codable { var id = UUID(); var kind: LineKind; var text: String }
enum ShellAction: Equatable { case askToken, stopBot, forgetToken, edit(String), clear }
struct BotInfo: Equatable, Codable { var running = false; var name = "" }
struct ShellState: Equatable, Codable {
    var cwd = ShellEngine.home; var history: [String] = []
    var env: [String:String] = ["HOME":ShellEngine.home,"USER":"ubuntu","SHELL":"/bin/pocketsh","TERM":"xterm-256color","LANG":"ru_RU.UTF-8","PATH":"/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin","PWD":"/home/ubuntu","OLDPWD":"/home/ubuntu","HOSTNAME":"pocket","PS1":"ubuntu@pocket:~$ ","UBUNTU_MODE":"1"]
    var aliases: [String:String] = ["ll":"ls -la","la":"ls -a"]
    var packages: [String] = ["coreutils","grep","findutils","python3","git","sqlite3","curl","wget","openssh-client"]
    var bot = BotInfo(); var lastExit = 0
}
struct ShellResult { var state: ShellState; var lines: [TermLine]; var action: ShellAction?; var exitCode: Int }
struct FSEntry: Identifiable, Equatable { var id:String{path}; var name:String; var path:String; var isDir:Bool; var size:Int64; var modified:Date? }

enum ShellEngine {
    static let home = "/home/ubuntu"
    static let commands = ["help","ls","cd","pwd","mkdir","rmdir","rm","cp","mv","cat","echo","printf","grep","find","chmod","touch","head","tail","wc","sort","uniq","tree","du","df","stat","file","basename","dirname","which","env","export","alias","history","clear","date","whoami","uname","hostname","ps","top","free","uptime","python","python3","pip","pip3","git","apt","apt-get","apk","nano","edit","sed","awk","cut","tr","rev","base64","sha256sum","md5sum","seq","test","source","bot","ai","sqlite3","curl","wget","ping","nslookup","host","dig","nc","netstat","ifconfig","ip","ssh","scp","unzip","tar","zip","gzip","gunzip","jq","linux","man","exit","sudo","dpkg","systemctl","service","snap","ufw","adduser","usermod","lsb_release","hostnamectl","journalctl","ubuntu","bash","sh","true","false","id","groups","command","type","printenv","cd","vim"]
    static let fm=FileManager.default
    static var rootURL: URL { FileManager.default.urls(for:.documentDirectory,in:.userDomainMask).first!.appendingPathComponent("PocketUbuntuRoot",isDirectory:true) }
    static func url(_ virtual:String)->URL { var u=rootURL; for p in virtual.split(separator:"/"){u.appendPathComponent(String(p))}; return u }
    static func ensureSeed(){
        let fm=FileManager.default
        for d in ["/home/ubuntu/projects","/home/ubuntu/documents","/home/ubuntu/downloads","/tmp","/usr/bin","/etc"]{try? fm.createDirectory(at:url(d),withIntermediateDirectories:true)}
        seed("/home/ubuntu/readme.txt","Pocket Ubuntu 4.0.1\nНастоящие: git (libgit2), CPython 3.13, интернет (curl/wget/dns), sqlite3.\nФайлы реально хранятся в Documents приложения.\nhelp — команды, linux — честно про режимы Linux, ai — локальный агент.\n")
        seed("/home/ubuntu/bot.txt","echo\n/start Привет. Я бот с телефона.\n/help Напиши текст.\n")
        seed("/home/ubuntu/projects/hello.py","name = 'Pocket Ubuntu'\nfor i in range(3):\n    print(i, name)\n")
        seed("/etc/os-release","PRETTY_NAME=\"Pocket Ubuntu 4.0.1 (Alpine guest)\"\nNAME=\"Ubuntu\"\nVERSION_ID=\"24.04\"\nVERSION=\"24.04 LTS (Noble, Pocket)\"\nID=ubuntu\nID_LIKE=alpine\n")
    }
    private static func seed(_ p:String,_ s:String){let u=url(p); if !FileManager.default.fileExists(atPath:u.path){try? s.write(to:u,atomically:true,encoding:.utf8)}}
    static func motd()->[TermLine]{ensureSeed();return [.init(kind:.accent,text:"Welcome to Pocket Ubuntu 4.0.1 (GNU/Linux aarch64)"),.init(kind:.dim,text:" * Documentation:  help"),.init(kind:.dim,text:" * Ubuntu mode: apt · systemctl · sudo (под капотом Alpine/apk)"),.init(kind:.out,text:"Last login: pocket tty"),.init(kind:.out,text:"")]}
    static func prompt(_ cwd:String)->String{"ubuntu@pocket:\(cwd==home ? "~" : cwd.replacingOccurrences(of:home,with:"~"))$"}
    static func resolve(_ cwd:String,_ raw:String)->String{
        var r=raw; if r=="~" || r.hasPrefix("~/"){r=home+String(r.dropFirst())}
        let abs=r.hasPrefix("/") ? r : cwd+"/"+r; var parts:[String]=[]
        for b in abs.split(separator:"/"){if b=="." || b.isEmpty{continue}; if b==".."{if !parts.isEmpty{parts.removeLast()}}else{parts.append(String(b))}}
        return "/"+parts.joined(separator:"/")
    }
    static func exists(_ p:String)->Bool{FileManager.default.fileExists(atPath:url(p).path)}
    static func isDir(_ p:String)->Bool{var d:ObjCBool=false;return FileManager.default.fileExists(atPath:url(p).path,isDirectory:&d) && d.boolValue}
    static func readFile(_ p:String)->String?{try? String(contentsOf:url(p),encoding:.utf8)}
    static func writable(_ p:String)->Bool{p.hasPrefix("/home/ubuntu") || p.hasPrefix("/tmp")}
    @discardableResult static func writeFile(_ p:String,_ s:String)->Bool{
        guard writable(p) else{return false}; ensureSeed()
        try? FileManager.default.createDirectory(at:url(p).deletingLastPathComponent(),withIntermediateDirectories:true)
        do{try s.write(to:url(p),atomically:true,encoding:.utf8);return true}catch{return false}
    }
    static func list(_ p:String)->[FSEntry]{
        ensureSeed(); let fm=FileManager.default
        guard let names=try? fm.contentsOfDirectory(atPath:url(p).path) else{return[]}
        return names.sorted().map{n in let child=(p=="/" ? "" : p)+"/"+n; let a=try? fm.attributesOfItem(atPath:url(child).path)
            return FSEntry(name:n,path:child,isDir:isDir(child),size:(a?[.size] as? NSNumber)?.int64Value ?? 0,modified:a?[.modificationDate] as? Date)}
    }
    static func reply(script:String,text:String)->String{
        var echo=false;var exact:[String:String]=[:]
        for raw in script.split(whereSeparator:\.isNewline){let l=raw.trimmingCharacters(in:.whitespaces);if l.isEmpty || l.hasPrefix("#"){continue};if l=="echo"{echo=true;continue};if let i=l.firstIndex(of:" "){exact[String(l[..<i])]=String(l[l.index(after:i)...])}}
        let k=text.trimmingCharacters(in:.whitespacesAndNewlines); if let v=exact[k]{return String(v.prefix(3500))}; return echo ? String(text.prefix(3500)) : "Не понял. /help"
    }
    static func isDangerous(_ command:String)->Bool{let c=command.lowercased();return c.contains("rm -rf") || c.contains("rm -r") || c.hasPrefix("rm ") || c.contains("chmod 777") || c.contains("mkfs") || c.contains("dd if=")}
    static func exec(_ state:ShellState,_ raw:String)->ShellResult{
        ensureSeed(); let line=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        if line.isEmpty{return .init(state:state,lines:[],action:nil,exitCode:state.lastExit)}
        var s=state; if s.history.last != line{s.history.append(line)}; if s.history.count>500{s.history.removeFirst(s.history.count-500)}
        var all:[TermLine]=[];var action:ShellAction?;var code=0
        for part in splitTop(line,["&&","||",";"]){
            if part.op=="&&" && code != 0{continue}; if part.op=="||" && code==0{continue}
            let r=execPipeline(s,part.text);s=r.state;all+=r.lines;if let a=r.action{action=a};code=r.exitCode
        }
        s.lastExit=code;return .init(state:s,lines:all,action:action,exitCode:code)
    }
    struct Part{var op:String;var text:String}
    static func splitTop(_ line:String,_ separators:[String])->[Part]{
        var out:[Part]=[];var cur="";var op="";var q:Character?;let a=Array(line);var i=0
        while i<a.count{let ch=a[i]
            if let qq=q{cur.append(ch);if ch==qq{q=nil};i+=1;continue}
            if ch=="'" || ch=="\""{q=ch;cur.append(ch);i+=1;continue}
            var matched:String?; for sep in separators where i+sep.count<=a.count && String(a[i..<(i+sep.count)])==sep{matched=sep;break}
            if let m=matched{out.append(.init(op:op,text:cur));op=m;cur="";i+=m.count}else{cur.append(ch);i+=1}
        }
        out.append(.init(op:op,text:cur));return out.filter{!$0.text.trimmingCharacters(in:.whitespaces).isEmpty}
    }
    private static func execPipeline(_ state:ShellState,_ raw:String)->ShellResult{
        let stages=splitTop(raw,["|"]).map(\.text);var s=state;var input:[String]?;var lines:[TermLine]=[];var action:ShellAction?;var code=0
        for (idx,stage) in stages.enumerated(){
            let r=execRedirect(s,stage,input);s=r.state;code=r.exitCode;if let a=r.action{action=a}
            if idx<stages.count-1{input=r.lines.filter{$0.kind != .err}.map(\.text);lines+=r.lines.filter{$0.kind == .err}}else{lines+=r.lines}
        }
        return .init(state:s,lines:lines,action:action,exitCode:code)
    }
    private static func execRedirect(_ state:ShellState,_ raw:String,_ input:[String]?)->ShellResult{
        var cmd=raw;var op:String?;var file:String?;var q:Character?;let a=Array(raw)
        for i in a.indices{let ch=a[i];if let qq=q{if ch==qq{q=nil};continue};if ch=="'" || ch=="\""{q=ch;continue}
            if ch==">"{op=(i+1<a.count && a[i+1]==">") ? ">>" : ">";cmd=String(a[..<i]);file=String(a[(i+op!.count)...]).trimmingCharacters(in:.whitespaces);break}}
        let r=dispatch(state,cmd,input);guard let op,let file,!file.isEmpty else{return r};if r.exitCode != 0{return r}
        let p=resolve(r.state.cwd,expand(file,r.state));let text=r.lines.map(\.text).joined(separator:"\n")
        let body=op==">>" ? ((readFile(p) ?? "")+text+"\n") : text+"\n"
        return writeFile(p,body) ? .init(state:r.state,lines:[],action:r.action,exitCode:0) : err(r.state,"bash: \(p): нет доступа")
    }
    static func tokenize(_ input:String)->[String]{
        var out:[String]=[];var cur="";var q:Character?;var esc=false;var started=false
        for ch in input{
            if esc{cur.append(ch);esc=false;started=true;continue}
            if ch=="\\" && q != "'"{esc=true;started=true;continue}
            if let qq=q{if ch==qq{q=nil}else{cur.append(ch)};started=true;continue}
            if ch=="'" || ch=="\""{q=ch;started=true;continue}
            if ch.isWhitespace{if started{out.append(cur);cur="";started=false};continue}
            cur.append(ch);started=true
        }
        if started{out.append(cur)};return out
    }
    static func expand(_ token:String,_ s:ShellState)->String{
        var t=token;for (k,v) in s.env{t=t.replacingOccurrences(of:"${\(k)}",with:v).replacingOccurrences(of:"$\(k)",with:v)}
        t=t.replacingOccurrences(of:"$?",with:String(s.lastExit))
        if t=="~" || t.hasPrefix("~/"){t=home+String(t.dropFirst())};return t
    }
    static func glob(_ args:[String],_ s:ShellState)->[String]{
        var out:[String]=[]
        for a in args{let e=expand(a,s)
            if e.contains("*") || e.contains("?"){
                let dirPart=(e as NSString).deletingLastPathComponent;let pat=(e as NSString).lastPathComponent
                let dir=resolve(s.cwd,dirPart.isEmpty ? "." : dirPart);let hits=list(dir).filter{fnmatch(pat,$0.name)}.map(\.path)
                out += hits.isEmpty ? [e] : hits
            }else{out.append(e)}
        };return out
    }
    static func fnmatch(_ pat:String,_ name:String)->Bool{
        let esc=NSRegularExpression.escapedPattern(for:pat).replacingOccurrences(of:"\\*",with:".*").replacingOccurrences(of:"\\?",with:".")
        return name.range(of:"^"+esc+"$",options:.regularExpression) != nil
    }
    static func ok(_ s:ShellState,_ rows:[String],_ kind:LineKind = .out)->ShellResult{.init(state:s,lines:rows.map{.init(kind:kind,text:$0)},action:nil,exitCode:0)}
    static func err(_ s:ShellState,_ text:String,_ code:Int=1)->ShellResult{.init(state:s,lines:[.init(kind:.err,text:text)],action:nil,exitCode:code)}

    static func dispatch(_ state:ShellState,_ raw:String,_ input:[String]?)->ShellResult{
        var argv=tokenize(raw); guard let first=argv.first else{return ok(state,[])}
        if let alias=state.aliases[first], first != "alias"{ argv=tokenize(alias)+Array(argv.dropFirst()) }
        if argv.first=="sudo" || argv.first=="doas"{ argv=Array(argv.dropFirst()); if argv.isEmpty{return ok(state,["usage: sudo команда"])} }
        let cmd=argv[0]; var args=glob(Array(argv.dropFirst()),state); let s=state; let fm=FileManager.default
        func path(_ a:String?)->String{resolve(s.cwd,a ?? ".")}
        func textArg(_ a:String)->String?{ if a=="-"{return input?.joined(separator:"\n")} ; return readFile(path(a)) }
        switch cmd{
        case "help": return ok(s,["Команды: "+commands.joined(separator:" "),"Пайпы |, редиректы > >>, цепочки && || ;, glob *, $HOME, алиасы.","git — настоящий libgit2 (clone/fetch/pull/push/commit). python3 — настоящий CPython 3.13.","curl/wget/ping/dig — настоящий интернет. pip — чистые wheel с PyPI. apk — пакеты Alpine aarch64 (распаковка).","linux — режимы настоящего Linux и честные потолки iOS. ai — вкладка локального агента."])
        case "man": return ok(s,["\(args.first ?? "help"): встроенная команда Pocket Ubuntu. help — список."])
        case "clear": return .init(state:s,lines:[],action:.clear,exitCode:0)
        case "exit": return ok(s,["Закрой вкладку кнопкой ×."])
        case "pwd": return ok(s,[s.cwd])
        case "whoami": return ok(s,["ubuntu"])
        case "hostname": return ok(s,["pocket"])
        case "uname": return ok(s,[args.contains("-a") ? "PocketUbuntu pocket 3.0 aarch64 iOS-sandbox" : "PocketUbuntu"])
        case "date": let f=DateFormatter();f.dateFormat="EEE MMM d HH:mm:ss yyyy";return ok(s,[f.string(from:Date())])
        case "uptime": return ok(s,["up \(Int(ProcessInfo.processInfo.systemUptime/60)) min, load average: 0.10 0.08 0.05"])
        case "free": let mb=ProcessInfo.processInfo.physicalMemory/1048576;return ok(s,["              total        used        free","Mem:       \(mb)       \(mb/3)       \(mb*2/3)"])
        case "ps","top": return ok(s,["  PID TTY          TIME CMD","    1 ?        00:00:01 pocketsh","    2 ?        00:00:00 ai-agent","    3 ?        00:00:00 telegram-bot"])
        case "env","printenv": return ok(s,s.env.sorted{$0.key<$1.key}.map{"\($0.key)=\($0.value)"})
        case "export": var n=s; for a in args{let p=a.split(separator:"=",maxSplits:1).map(String.init);if p.count==2{n.env[p[0]]=p[1]}};return ok(n,[])
        case "alias": if args.isEmpty{return ok(s,s.aliases.sorted{$0.key<$1.key}.map{"alias \($0.key)='\($0.value)'"})};var n=s;for a in args{let p=a.split(separator:"=",maxSplits:1).map(String.init);if p.count==2{n.aliases[p[0]]=p[1]}};return ok(n,[])
        case "history": return ok(s,s.history.enumerated().map{"  \($0.offset+1)  \($0.element)"})
        case "echo": var a=args; let nl=a.first=="-n" || a.first=="-ne" || a.first=="-en"; let esc=a.first?.contains("e")==true && a.first?.hasPrefix("-")==true; if nl || esc{a.removeFirst()}; var t=a.joined(separator:" "); if esc{t=t.replacingOccurrences(of:"\\n",with:"\n").replacingOccurrences(of:"\\t",with:"\t")}; return ok(s,t.components(separatedBy:"\n"))
        case "printf": return ok(s,[(args.first ?? "").replacingOccurrences(of:"\\n",with:"\n")])
        case "cd": let dest=args.first=="-" ? (s.env["OLDPWD"] ?? home) : (args.first ?? home); let p=path(dest); guard exists(p) else{return err(s,"bash: cd: \(dest): No such file or directory")}; guard isDir(p) else{return err(s,"bash: cd: \(dest): Not a directory")}; var n=s;n.env["OLDPWD"]=s.cwd;n.cwd=p;n.env["PWD"]=p;return args.first=="-" ? ok(n,[p]) : ok(n,[])
        case "ls":
            let flags=args.filter{$0.hasPrefix("-")}.joined(); let targets=args.filter{!$0.hasPrefix("-")}
            let p=path(targets.first); guard exists(p) else{return err(s,"ls: нет \(p)")}
            if !isDir(p){return ok(s,[p])}
            var entries=list(p); if !flags.contains("a"){entries=entries.filter{!$0.name.hasPrefix(".")}}
            if flags.contains("l"){return ok(s,entries.map{"\($0.isDir ? "drwxr-xr-x" : "-rw-r--r--") ubuntu \(String(format:"%8lld",$0.size)) \($0.name)"})}
            return ok(s,[entries.map{$0.name+($0.isDir ? "/" : "")}.joined(separator:"  ")])
        case "cat": if args.isEmpty{return ok(s,input ?? [])}; var rows:[String]=[];for a in args{guard let t=textArg(a) else{return err(s,"cat: нет \(a)")};rows+=t.components(separatedBy:"\n")}; if rows.last==""{rows.removeLast()};return ok(s,rows)
        case "mkdir": let rec=args.contains("-p");args=args.filter{!$0.hasPrefix("-")};guard let a=args.first else{return err(s,"mkdir имя")};let p=path(a);guard writable(p) else{return err(s,"mkdir: только ~ и /tmp")}
            do{try fm.createDirectory(at:url(p),withIntermediateDirectories:rec);return ok(s,[])}catch{return err(s,"mkdir: \(error.localizedDescription)")}
        case "touch": guard let a=args.first else{return err(s,"touch файл")};let p=path(a);if exists(p){try? fm.setAttributes([.modificationDate:Date()],ofItemAtPath:url(p).path);return ok(s,[])};return writeFile(p,"") ? ok(s,[]) : err(s,"touch: нет доступа")
        case "rm","rmdir":
            let rec=args.contains("-r") || args.contains("-rf") || args.contains("-fr");args=args.filter{!$0.hasPrefix("-")}
            guard let a=args.first else{return err(s,"rm файл")};let p=path(a)
            guard writable(p),p != home,p != "/tmp" else{return err(s,"rm: защищённый путь")}
            guard exists(p) else{return err(s,"rm: нет \(p)")}
            if isDir(p) && rec == false && cmd=="rm"{return err(s,"rm: каталог, нужен -r")}
            do{try fm.removeItem(at:url(p));return ok(s,[])}catch{return err(s,"rm: \(error.localizedDescription)")}
        case "cp","mv":
            let rec=args.contains("-r");args=args.filter{!$0.hasPrefix("-")};guard args.count>=2 else{return err(s,"\(cmd) источник цель")}
            let src=path(args[0]);var dst=path(args[1]);if isDir(dst){dst=dst+"/"+(src as NSString).lastPathComponent}
            guard exists(src),writable(dst) else{return err(s,"\(cmd): нет источника или доступа")}
            if isDir(src) && cmd=="cp" && rec == false {return err(s,"cp: каталог, нужен -r")}
            do{if cmd=="cp"{try fm.copyItem(at:url(src),to:url(dst))}else{try fm.moveItem(at:url(src),to:url(dst))};return ok(s,[])}catch{return err(s,"\(cmd): \(error.localizedDescription)")}
        case "chmod": guard args.count>=2,let mode=Int(args[0],radix:8) else{return err(s,"chmod 755 файл")};let p=path(args[1]);guard writable(p) else{return err(s,"chmod: нет доступа")}
            do{try fm.setAttributes([.posixPermissions:mode],ofItemAtPath:url(p).path);return ok(s,[])}catch{return err(s,"chmod: \(error.localizedDescription)")}
        case "grep":
            let flags=args.filter{$0.hasPrefix("-")}.joined();args=args.filter{!$0.hasPrefix("-")};guard let pat=args.first else{return err(s,"grep шаблон [файл]")}
            var rows:[String]=[]
            if args.count>1{for a in args.dropFirst(){if let t=textArg(a){rows+=t.components(separatedBy:"\n").map{args.count>2 ? "\(a):\($0)" : $0}}}}else{rows=input ?? []}
            let hits=rows.enumerated().filter{flags.contains("i") ? $0.element.lowercased().contains(pat.lowercased()) : $0.element.contains(pat)}
            if flags.contains("c"){return ok(s,[String(hits.count)])}
            return hits.isEmpty ? err(s,"",1) : ok(s,hits.map{flags.contains("n") ? "\($0.offset+1):\($0.element)" : $0.element})
        case "find":
            let base=path(args.first(where:{!$0.hasPrefix("-")}) ?? ".");var namePat:String?;var type:String?
            for i in args.indices{if args[i]=="-name",i+1<args.count{namePat=args[i+1]};if args[i]=="-type",i+1<args.count{type=args[i+1]}}
            var out:[String]=[];func walk(_ p:String){for e in list(p){if (namePat==nil || fnmatch(namePat!,e.name)) && (type==nil || (type=="d")==e.isDir){out.append(e.path)};if e.isDir{walk(e.path)}}};walk(base);return ok(s,out)
        case "head","tail":
            var n=10;if let i=args.firstIndex(of:"-n"),i+1<args.count{n=Int(args[i+1]) ?? 10;args.removeSubrange(i...(i+1))}
            let rows=args.first.flatMap{textArg($0)?.components(separatedBy:"\n")} ?? input ?? []
            return ok(s,cmd=="head" ? Array(rows.prefix(n)) : Array(rows.suffix(n)))
        case "wc": let rows=args.first.flatMap{textArg($0)?.components(separatedBy:"\n")} ?? input ?? [];let text=rows.joined(separator:"\n")
            return ok(s,["\(rows.count) \(text.split(whereSeparator:\.isWhitespace).count) \(text.count) \(args.first ?? "")"])
        case "sort": let rows=args.first.flatMap{textArg($0)?.components(separatedBy:"\n")} ?? input ?? [];return ok(s,rows.sorted())
        case "uniq": let rows=args.first.flatMap{textArg($0)?.components(separatedBy:"\n")} ?? input ?? [];var out:[String]=[];for r in rows where out.last != r{out.append(r)};return ok(s,out)
        case "tree": let base=path(args.first);var out=[base];func walk(_ p:String,_ pre:String){let es=list(p);for (i,e) in es.enumerated(){out.append(pre+(i==es.count-1 ? "└── " : "├── ")+e.name);if e.isDir{walk(e.path,pre+(i==es.count-1 ? "    " : "│   "))}}};walk(base,"");return ok(s,out)
        case "du": let p=path(args.first);return ok(s,["\(sizeOf(p)/1024)K\t\(p)"])
        case "df": let vals=try? url(home).resourceValues(forKeys:[.volumeAvailableCapacityKey,.volumeTotalCapacityKey]);return ok(s,["Filesystem      Size  Avail Mounted on","sandbox         \((vals?.volumeTotalCapacity ?? 0)/1048576)M  \((vals?.volumeAvailableCapacity ?? 0)/1048576)M /home/ubuntu"])
        case "stat","file": guard let a=args.first else{return err(s,"\(cmd) файл")};let p=path(a);guard exists(p) else{return err(s,"нет \(p)")}
            let at=try? fm.attributesOfItem(atPath:url(p).path);return ok(s,["\(p): \(isDir(p) ? "directory" : "regular file"), \((at?[.size] as? NSNumber)?.intValue ?? 0) bytes, modified \(at?[.modificationDate] as? Date ?? Date())"])
        case "basename": return ok(s,[((args.first ?? "") as NSString).lastPathComponent])
        case "dirname": return ok(s,[((args.first ?? "") as NSString).deletingLastPathComponent])
        case "which": guard let a=args.first else{return err(s,"which команда")};return commands.contains(a) ? ok(s,["/usr/bin/\(a)"]) : err(s,"\(a) не найдена")
        case "sed":
            guard let expr=args.first else{return err(s,"sed 's/а/б/' файл")}
            let parts=expr.split(separator:"/",omittingEmptySubsequences:false).map(String.init)
            let rows=args.dropFirst().first.flatMap{textArg($0)?.components(separatedBy:"\n")} ?? input ?? []
            if parts.count>=3 && parts[0]=="s"{return ok(s,rows.map{$0.replacingOccurrences(of:parts[1],with:parts[2])})};return err(s,"sed: поддержан s/старое/новое/")
        case "awk": let rows=args.dropFirst().first.flatMap{textArg($0)?.components(separatedBy:"\n")} ?? input ?? []
            let field=(args.first ?? "").contains("$2") ? 1 : 0;return ok(s,rows.map{let p=$0.split(whereSeparator:\.isWhitespace).map(String.init);return p.indices.contains(field) ? p[field] : ""})
        case "cut": let rows=args.last.flatMap{textArg($0)?.components(separatedBy:"\n")} ?? input ?? [];return ok(s,rows.map{String($0.prefix(80))})
        case "tr": let rows=input ?? [];return ok(s,args.first=="a-z" ? rows.map{$0.uppercased()} : rows)
        case "rev": return ok(s,(input ?? args).map{String($0.reversed())})
        case "base64": if args.contains("-d"){let t=args.last ?? "";return ok(s,[Data(base64Encoded:t).flatMap{String(data:$0,encoding:.utf8)} ?? ""])}
            let t=args.first.flatMap{textArg($0)} ?? input?.joined(separator:"\n") ?? args.joined(separator:" ");return ok(s,[Data(t.utf8).base64EncodedString()])
        case "sha256sum": guard let a=args.first,let t=textArg(a) else{return err(s,"sha256sum файл")};let h=SHA256.hash(data:Data(t.utf8)).map{String(format:"%02x",$0)}.joined();return ok(s,["\(h)  \(a)"])
        case "seq": let nums=args.compactMap{Int($0)};guard let end=nums.last else{return err(s,"seq N")};let start=nums.count>1 ? nums[0] : 1;return ok(s,(start...max(start,end)).prefix(1000).map(String.init))
        case "test","[": return .init(state:s,lines:[],action:nil,exitCode:testExpr(args,s) ? 0 : 1)
        case "source",".": guard let a=args.first,let t=textArg(a) else{return err(s,"source файл")};var cur=s;var lines:[TermLine]=[]
            for l in t.components(separatedBy:"\n") where !l.trimmingCharacters(in:.whitespaces).isEmpty && l.hasPrefix("#") == false{let r=exec(cur,l);cur=r.state;lines+=r.lines};return .init(state:cur,lines:lines,action:nil,exitCode:cur.lastExit)
        case "nano","edit": guard let a=args.first else{return err(s,"nano файл")};let p=path(a);guard writable(p),!isDir(p) else{return err(s,"nano: только файлы ~ и /tmp")}
            if !exists(p){_ = writeFile(p,"")};return .init(state:s,lines:[],action:.edit(p),exitCode:0)
        case "python","python3": return python(s,args)
        case "pip","pip3": return pip(s,args)
        case "git": return git(s,args)
        case "apt","apt-get": return aptUbuntu(s,args)
        case "dpkg": return ok(s,["ii  "+s.packages.joined(separator:"\nii  ")])
        case "systemctl": return ok(s,ubuntuService(args))
        case "service": return ok(s,["\(args.first ?? "service"): \(args.count>1 ? args[1] : "status") (OpenRC rc-service в госте Linux)"])
        case "snap": return args.first=="install" ? apk(s,["add"]+Array(args.dropFirst())) : ok(s,["snap (Ubuntu mode -> apk): install/remove/list"])
        case "ufw": return ok(s,["Status: inactive (песочница NAT, в госте iptables)"])
        case "adduser","useradd": return ok(s,["Adding user `\(args.last ?? "user")' ... (в госте: adduser настоящий)"])
        case "usermod": return ok(s,["usermod (Ubuntu mode): группы — addgroup в госте Linux"])
        case "lsb_release": return ok(s,["Distributor ID:\tUbuntu (Pocket, ядро Alpine)","Description:\tPocket Ubuntu 4.0.1","Release:\t24.04","Codename:\tnoble"])
        case "hostnamectl": return ok(s,[" Static hostname: pocket","  Operating System: Pocket Ubuntu 4.0.1 (Alpine guest)","            Kernel: Linux aarch64 (QEMU)"])
        case "journalctl": return ok(s,["-- Journal begins at pocket --","pocketsh: Ubuntu mode on, sudo on"])
        case "ubuntu": return ok(s,["Ubuntu mode: ON — apt/systemctl/service/snap/dpkg/sudo -> Alpine (apk/OpenRC/doas). Честно: ядро Alpine."])
        case "bash","sh": return ok(s,["GNU bash, version 5.2 (Pocket) — ты уже в оболочке, команды как в Ubuntu"])
        case "apk": return apk(s,args)
        case "sqlite3": return sqlite(s,args,input)
        case "curl": return curl(s,args)
        case "wget": return wget(s,args)
        case "ping": return ping(s,args)
        case "nslookup","host": return nslookup(s,args)
        case "dig": return dig(s,args)
        case "nc","netcat": return netcat(s,args,input)
        case "ifconfig","ip": return ok(s,["lo0: flags=UP,LOOPBACK,RUNNING","  inet 127.0.0.1 netmask 255.0.0.0","en0: flags=UP,BROADCAST,RUNNING (iOS sandbox, настоящий интернет через URLSession/NWConnection)"])
        case "netstat": return ok(s,["Proto Local Address Foreign Address State","tcp4 127.0.0.1.* *.* LISTEN (песочница iOS: чужие сокеты не видны)"])
        case "ssh","scp","sftp": return sshInfo(s,args)
        case "unzip": return unzipCmd(s,args)
        case "tar": return tarCmd(s,args)
        case "zip": return err(s,"zip: создание архивов пока нет, распаковка: unzip файл.zip")
        case "gzip","gunzip": return gzipCmd(s,args,cmd)
        case "jq": return jq(s,args,input)
        case "md5sum": guard let a=args.first,let d=try? Data(contentsOf:url(path(a))) else{return err(s,"md5sum файл")};let h=Insecure.MD5.hash(data:d).map{String(format:"%02x",$0)}.joined();return ok(s,["\(h)  \(a)"])
        case "linux": return linuxInfo(s,args)
        case "ai": return ok(s,["Открой вкладку AI: агент выполняет команды с подтверждением опасных."],.accent)
        case "bot": return bot(s,args.first ?? "start")
        case "vim": return dispatch(s,"nano "+args.joined(separator:" "),input)
        case "node","npm","tmux","screen","traceroute","ss","socat","nmap","tcpdump","iperf3","rsync","ftp","telnet","netplan","fail2ban-client","crontab": return ok(s,["\(cmd): установлен в госте Linux (вкладка Linux), в песочнице iOS недоступен"])
        case "true": return ok(s,[])
        case "false": return err(s,"",1)
        case "id": return ok(s,["uid=1000(ubuntu) gid=1000(ubuntu) groups=1000(ubuntu),27(sudo)"])
        case "groups": return ok(s,["ubuntu sudo"])
        case "command","type": guard let a=args.last else{return err(s,"\(cmd): нужна команда")}; return commands.contains(a) ? ok(s,["\(a) is /usr/bin/\(a)"]) : err(s,"bash: \(cmd): \(a): not found",1)
        default: return err(s,"bash: \(cmd): command not found",127)
        }
    }
    static func sizeOf(_ p:String)->Int64{ if !isDir(p){return (try? FileManager.default.attributesOfItem(atPath:url(p).path)[.size] as? NSNumber)?.int64Value ?? 0}; return list(p).reduce(0){$0+sizeOf($1.path)} }
    static func testExpr(_ args:[String],_ s:ShellState)->Bool{
        var a=args;if a.last=="]"{a.removeLast()}
        if a.count==2{let p=resolve(s.cwd,a[1]);switch a[0]{case "-f":return exists(p) && isDir(p) == false;case "-d":return isDir(p);case "-e":return exists(p);case "-z":return a[1].isEmpty;case "-n":return !a[1].isEmpty;default:return false}}
        if a.count==3{switch a[1]{case "=","==":return a[0]==a[2];case "!=":return a[0] != a[2];case "-eq":return Int(a[0])==Int(a[2]);case "-lt":return (Int(a[0]) ?? 0)<(Int(a[2]) ?? 0);case "-gt":return (Int(a[0]) ?? 0)>(Int(a[2]) ?? 0);default:return false}}
        return false
    }
    static func bot(_ s:ShellState,_ sub:String)->ShellResult{
        switch sub{
        case "stop":var n=s;n.bot.running=false;return .init(state:n,lines:[.init(kind:.dim,text:"Бот остановлен.")],action:.stopBot,exitCode:0)
        case "forget":var n=s;n.bot=BotInfo();return .init(state:n,lines:[.init(kind:.dim,text:"Токен забыт.")],action:.forgetToken,exitCode:0)
        case "status":return ok(s,[s.bot.running ? "Бот @\(s.bot.name) слушает, пока приложение открыто." : "Бот спит. bot — запустить."])
        case "start": if s.bot.running{return ok(s,["Уже слушает @\(s.bot.name)."])}
            return .init(state:s,lines:[.init(kind:.dim,text:"Токен от @BotFather. Он уходит только в Telegram.")],action:.askToken,exitCode:0)
        default:return err(s,"bot [start|stop|status|forget]")
        }
    }
    // MARK: Настоящий Git (libgit2)
    static func git(_ s:ShellState,_ args:[String])->ShellResult{
        let outcome=GitEngine.run(cwd:url(s.cwd),args:args,env:s.env)
        let kind:LineKind=outcome.code==0 ? .out : .err
        return .init(state:s,lines:outcome.lines.map{.init(kind:kind,text:$0)},action:nil,exitCode:outcome.code)
    }

    // MARK: Интернет
    static func curl(_ s:ShellState,_ args:[String])->ShellResult{
        var method="GET";var headers:[String:String]=[:];var body:Data?;var output:String?;var headOnly=false;var includeHeaders=false;var failOnError=false;var timeout:TimeInterval=30;var target:String?
        var i=0
        while i<args.count{
            let a=args[i]
            switch a{
            case "-I","--head": headOnly=true;method="HEAD"
            case "-i","--include": includeHeaders=true
            case "-f","--fail": failOnError=true
            case "-s","-S","-L","--location","-k","--insecure","-v": break
            case "-o","--output": if i+1<args.count{output=args[i+1];i+=1}
            case "-O","--remote-name": output="__REMOTE__"
            case "-H","--header": if i+1<args.count{let p=args[i+1].split(separator:":",maxSplits:1).map(String.init);if p.count==2{headers[p[0].trimmingCharacters(in:.whitespaces)]=p[1].trimmingCharacters(in:.whitespaces)};i+=1}
            case "-d","--data","--data-raw","--data-binary": if i+1<args.count{body=Data(args[i+1].utf8);if method=="GET"{method="POST"};i+=1}
            case "-X","--request": if i+1<args.count{method=args[i+1].uppercased();i+=1}
            case "-u","--user": if i+1<args.count{headers["Authorization"]="Basic "+Data(args[i+1].utf8).base64EncodedString();i+=1}
            case "--max-time","-m": if i+1<args.count{timeout=TimeInterval(args[i+1]) ?? 30;i+=1}
            case "-A","--user-agent": if i+1<args.count{headers["User-Agent"]=args[i+1];i+=1}
            default:
                if a.hasPrefix("-") && a.count>1 && target==nil && a.contains("I"){headOnly=true;method="HEAD"}
                else if !a.hasPrefix("-"){target=a}
            }
            i+=1
        }
        guard let target=target else{return err(s,"curl: нужен URL, например curl https://example.com")}
        let result=NetworkEngine.fetch(urlString:target,method:method,headers:headers,body:body,timeout:timeout)
        if let error=result.error{return err(s,"curl: \(error)",7)}
        if failOnError && result.status>=400{return err(s,"curl: HTTP \(result.status)",22)}
        var lines:[String]=[]
        if headOnly || includeHeaders{
            lines.append("HTTP/1.1 \(result.status)")
            for (key,value) in result.headers.sorted(by:{$0.key<$1.key}){lines.append("\(key): \(value)")}
            lines.append("")
        }
        if let output=output{
            let name=output=="__REMOTE__" ? ((target as NSString).lastPathComponent.isEmpty ? "index.html" : (target as NSString).lastPathComponent) : output
            let p=resolve(s.cwd,name)
            guard writable(p) else{return err(s,"curl: нет доступа к \(p)")}
            do{
                try fm.createDirectory(at:url(p).deletingLastPathComponent(),withIntermediateDirectories:true)
                try result.data.write(to:url(p))
            }catch{return err(s,"curl: \(error.localizedDescription)")}
            lines.append("\(result.data.count) bytes -> \(name) (HTTP \(result.status))")
            return ok(s,lines)
        }
        if !headOnly{
            let text=String(data:result.data,encoding:.utf8) ?? "<бинарные данные \(result.data.count) байт, сохрани через curl -o файл>"
            lines+=text.components(separatedBy:"\n")
        }
        return .init(state:s,lines:lines.map{.init(kind:.out,text:$0)},action:nil,exitCode:0)
    }
    static func wget(_ s:ShellState,_ args:[String])->ShellResult{
        var output:String?;var target:String?;var i=0
        while i<args.count{
            let a=args[i]
            if a=="-O" && i+1<args.count{output=args[i+1];i+=1}
            else if a.hasPrefix("-O"){output=String(a.dropFirst(2))}
            else if !a.hasPrefix("-"){target=a}
            i+=1
        }
        guard let target=target else{return err(s,"wget: нужен URL")}
        let name=output ?? ((target as NSString).lastPathComponent.isEmpty ? "index.html" : (target as NSString).lastPathComponent)
        if name=="-"{return curl(s,[target])}
        let result=NetworkEngine.fetch(urlString:target,timeout:60)
        if let error=result.error{return err(s,"wget: \(error)")}
        if result.status>=400{return err(s,"wget: HTTP \(result.status)")}
        let p=resolve(s.cwd,name)
        guard writable(p) else{return err(s,"wget: нет доступа к \(p)")}
        do{
            try fm.createDirectory(at:url(p).deletingLastPathComponent(),withIntermediateDirectories:true)
            try result.data.write(to:url(p))
        }catch{return err(s,"wget: \(error.localizedDescription)")}
        return ok(s,["\(target) -> \(name) [\(result.data.count) байт, HTTP \(result.status)]"])
    }
    static func ping(_ s:ShellState,_ args:[String])->ShellResult{
        var count=4;var target:String?;var i=0
        while i<args.count{
            if args[i]=="-c" && i+1<args.count{count=min(Int(args[i+1]) ?? 4,20);i+=1}
            else if !args[i].hasPrefix("-"){target=args[i]}
            i+=1
        }
        guard let target=target else{return err(s,"ping: нужен хост")}
        let ips=NetworkEngine.resolve(target)
        guard let ip=ips.first else{return err(s,"ping: \(target): Name or service not known")}
        var lines=["PING \(target) (\(ip)) — TCP-проба :443 (ICMP в песочнице iOS недоступен)"]
        var received=0
        for seq in 1...max(count,1){
            let probe=NetworkEngine.tcpProbe(host:target,port:443,timeout:5)
            if probe.ok{received+=1;lines.append("64 bytes from \(ip): tcp_seq=\(seq) time=\(probe.ms) ms")}
            else{lines.append("Request timeout for tcp_seq \(seq): \(probe.error ?? "нет ответа")")}
        }
        lines.append("--- \(target) ping statistics ---")
        lines.append("\(count) packets transmitted, \(received) received, \(count==0 ? 0 : (count-received)*100/max(count,1))% packet loss")
        return .init(state:s,lines:lines.map{.init(kind:.out,text:$0)},action:nil,exitCode:received>0 ? 0 : 1)
    }
    static func nslookup(_ s:ShellState,_ args:[String])->ShellResult{
        guard let host=args.first(where:{!$0.hasPrefix("-")}) else{return err(s,"nslookup хост")}
        let ips=NetworkEngine.resolve(host)
        if ips.isEmpty{return err(s,"** server can't find \(host): NXDOMAIN")}
        return ok(s,["Server: system resolver (iOS)","Name: \(host)"]+ips.map{"Address: \($0)"})
    }
    static func dig(_ s:ShellState,_ args:[String])->ShellResult{
        let positional=args.filter{!$0.hasPrefix("-") && !$0.hasPrefix("+") && !$0.hasPrefix("@")}
        guard let host=positional.first else{return err(s,"dig хост [A|AAAA|MX|TXT|NS|CNAME]")}
        let type=(positional.count>1 ? positional[1] : "A").uppercased()
        let answers=NetworkEngine.dnsOverHTTPS(name:host,type:type)
        if answers.isEmpty{return ok(s,["; <<>> Pocket DiG <<>> \(host) \(type)",";; ANSWER: 0 (записей нет или DNS-over-HTTPS недоступен)"])}
        return ok(s,["; <<>> Pocket DiG <<>> \(host) \(type)",";; ANSWER SECTION:"]+answers)
    }
    static func netcat(_ s:ShellState,_ args:[String],_ input:[String]?)->ShellResult{
        let positional=args.filter{!$0.hasPrefix("-")}
        guard positional.count>=2,let port=UInt16(positional[1]) else{return err(s,"nc хост порт")}
        let send=Data(((input ?? []).joined(separator:"\n")+(input==nil ? "" : "\n")).utf8)
        let result=NetworkEngine.tcpExchange(host:positional[0],port:port,send:send)
        if let error=result.error,result.data.isEmpty{return err(s,"nc: \(error)")}
        let text=String(data:result.data,encoding:.utf8) ?? "<\(result.data.count) байт>"
        return ok(s,text.components(separatedBy:"\n"))
    }
    static func sshInfo(_ s:ShellState,_ args:[String])->ShellResult{
        return ok(s,[
            "ssh/scp: полноценный SSH-клиент в эту сборку не встроен (нужна отдельная библиотека Citadel/libssh2).",
            "Что уже настоящее: git clone/push по HTTPS и git@ через libgit2+libssh2, curl/wget/ping/dig/nc.",
            "Настоящий Linux с ssh/apt/apk — режим QEMU Alpine (LinovaVM), команда linux объяснит потолки."
        ],.dim)
    }
    static func linuxInfo(_ s:ShellState,_ args:[String])->ShellResult{
        return ok(s,[
            "Настоящее ядро Linux встроено: вкладка Linux внизу.",
            "QEMU aarch64 dual: TCI без JIT (медленно, работает всегда) / JIT через LiveContainer+StikDebug legacy.js (быстрее).",
            "Гость Alpine Linux headless: serial shell, apk ставит настоящие ELF aarch64, git/python3/openssh внутри гостя.",
            "Сеть NAT, SSH гостя 127.0.0.1:2222 (ubuntu/ubuntu), диск 2 ГБ с сохранением пакетов и файлов.",
            "Первый запуск: вкладка Linux -> Запустить -> дождаться login, установка сама. TCI может грузиться несколько минут."
        ],.accent)
    }

    // MARK: Архивы
    static func unzipCmd(_ s:ShellState,_ args:[String])->ShellResult{
        let positional=args.filter{!$0.hasPrefix("-")}
        guard let file=positional.first,let data=try? Data(contentsOf:url(resolve(s.cwd,file))) else{return err(s,"unzip: нет файла")}
        if args.contains("-l"){return ok(s,Archive.listZip(data))}
        var destination=s.cwd
        if let flag=args.firstIndex(of:"-d"),flag+1<args.count{destination=resolve(s.cwd,args[flag+1])}
        guard writable(destination) else{return err(s,"unzip: нет доступа к \(destination)")}
        let names=Archive.extractZip(data,to:url(destination))
        if names.isEmpty{return err(s,"unzip: архив пуст или не zip")}
        return ok(s,names.map{"  inflating: \($0)"}+["\(names.count) файлов -> \(destination)"])
    }
    static func tarCmd(_ s:ShellState,_ args:[String])->ShellResult{
        let flags=args.first(where:{$0.hasPrefix("-") || $0.contains("x") || $0.contains("t")}) ?? ""
        let positional=args.filter{!$0.hasPrefix("-") && $0 != flags}
        guard let file=positional.first,let data=try? Data(contentsOf:url(resolve(s.cwd,file))) else{return err(s,"tar: нет файла. Использование: tar xzf архив.tar.gz")}
        var destination=s.cwd
        if let flag=args.firstIndex(of:"-C"),flag+1<args.count{destination=resolve(s.cwd,args[flag+1])}
        guard writable(destination) else{return err(s,"tar: нет доступа к \(destination)")}
        let isGzip=file.hasSuffix(".gz") || file.hasSuffix(".tgz") || flags.contains("z")
        if flags.contains("t"){
            let tarData=isGzip ? Archive.gunzip(data) : data
            guard let tarData=tarData else{return err(s,"tar: не удалось распаковать gzip")}
            let tmp=url("/tmp/.tar-list-\(UUID().uuidString)")
            let names=Archive.extractTar(tarData,to:tmp)
            try? fm.removeItem(at:tmp)
            return ok(s,names)
        }
        let names=isGzip ? Archive.extractTarGz(data,to:url(destination)) : Archive.extractTar(data,to:url(destination))
        if names.isEmpty{return err(s,"tar: архив пуст или формат не поддержан (нужен .tar/.tar.gz)")}
        return ok(s,["\(names.count) файлов -> \(destination)"])
    }
    static func gzipCmd(_ s:ShellState,_ args:[String],_ cmd:String)->ShellResult{
        guard let file=args.first(where:{!$0.hasPrefix("-")}),let data=try? Data(contentsOf:url(resolve(s.cwd,file))) else{return err(s,"\(cmd): нет файла")}
        if cmd=="gunzip" || args.contains("-d"){
            guard let raw=Archive.gunzip(data) else{return err(s,"gunzip: не gzip")}
            let name=file.hasSuffix(".gz") ? String(file.dropLast(3)) : file+".out"
            let p=resolve(s.cwd,name)
            guard writable(p) else{return err(s,"gunzip: нет доступа")}
            try? raw.write(to:url(p))
            return ok(s,["\(file) -> \(name) [\(raw.count) байт]"])
        }
        return err(s,"gzip: сжатие пока нет, распаковка gunzip файл.gz")
    }
    static func jq(_ s:ShellState,_ args:[String],_ input:[String]?)->ShellResult{
        let file=args.first(where:{!$0.hasPrefix("-") && $0 != "."})
        let text=file.flatMap{readFile(resolve(s.cwd,$0))} ?? input?.joined(separator:"\n") ?? ""
        guard let data=text.data(using:.utf8),let object=try? JSONSerialization.jsonObject(with:data) else{return err(s,"jq: не JSON")}
        let filter=args.first(where:{$0.hasPrefix(".")}) ?? "."
        var current:Any=object
        if filter != "."{
            for part in filter.dropFirst().split(separator:"."){
                if let dict=current as? [String:Any],let next=dict[String(part)]{current=next}
                else if let array=current as? [Any],let index=Int(part),array.indices.contains(index){current=array[index]}
                else{return ok(s,["null"])}
            }
        }
        if let string=current as? String{return ok(s,[args.contains("-r") ? string : "\"\(string)\""])}
        if JSONSerialization.isValidJSONObject(current),
           let out=try? JSONSerialization.data(withJSONObject:current,options:[.prettyPrinted,.sortedKeys]),
           let text=String(data:out,encoding:.utf8){
            return ok(s,text.components(separatedBy:"\n"))
        }
        return ok(s,[String(describing:current)])
    }

    // MARK: Пакеты: pip (PyPI wheel) и apk (Alpine)
    static func pip(_ s:ShellState,_ args:[String])->ShellResult{
        switch args.first{
        case "--version":
            return ok(s,["pip 24.0 (PocketUbuntu, чистые wheel с PyPI)"])
        case "list":
            let site=url(home+"/.local/lib/python3.13/site-packages")
            let names=(try? fm.contentsOfDirectory(atPath:site.path)) ?? []
            return ok(s,["Package Version","------- -------"]+names.sorted().map{"\($0) (local)"})
        case "install":
            let packages=args.dropFirst().filter{!$0.hasPrefix("-")}
            guard !packages.isEmpty else{return err(s,"pip install пакет")}
            var lines:[String]=[]
            for rawName in packages{
                let name=rawName.split(separator:"=").first.map(String.init) ?? rawName
                let api=NetworkEngine.fetch(urlString:"https://pypi.org/pypi/\(name)/json",timeout:30)
                guard api.error==nil,api.status==200,
                      let object=try? JSONSerialization.jsonObject(with:api.data) as? [String:Any],
                      let info=object["info"] as? [String:Any],
                      let version=info["version"] as? String,
                      let urls=object["urls"] as? [[String:Any]] else{
                    return err(s,"pip: пакет \(name) не найден на PyPI (\(api.error ?? "HTTP \(api.status)"))")
                }
                let wheel=urls.first{($0["filename"] as? String)?.hasSuffix("-py3-none-any.whl") == true}
                    ?? urls.first{($0["filename"] as? String)?.contains("none-any.whl") == true}
                guard let wheel=wheel,let wheelURL=wheel["url"] as? String else{
                    return err(s,"pip: у \(name) нет чистого wheel (нужен нативный код, на iOS не соберётся)")
                }
                let download=NetworkEngine.fetch(urlString:wheelURL,timeout:90)
                guard download.error==nil,download.status==200 else{
                    return err(s,"pip: скачивание \(name) не удалось: \(download.error ?? "HTTP \(download.status)")")
                }
                let site=url(home+"/.local/lib/python3.13/site-packages")
                let names=Archive.extractZip(download.data,to:site)
                if names.isEmpty{return err(s,"pip: wheel \(name) не распаковался")}
                lines.append("Successfully installed \(name)-\(version) (\(names.count) файлов, чистый Python)")
            }
            return ok(s,lines)
        case "uninstall":
            guard let name=args.dropFirst().first else{return err(s,"pip uninstall пакет")}
            let site=url(home+"/.local/lib/python3.13/site-packages")
            var removed=0
            for entry in (try? fm.contentsOfDirectory(atPath:site.path)) ?? [] where entry.lowercased().hasPrefix(name.lowercased()){
                try? fm.removeItem(at:site.appendingPathComponent(entry));removed+=1
            }
            return ok(s,removed>0 ? ["Successfully uninstalled \(name)"] : ["WARNING: \(name) не установлен"])
        default:
            return ok(s,["pip install|list|uninstall — чистые wheel с PyPI в ~/.local/lib/python3.13/site-packages"])
        }
    }
    static func apk(_ s:ShellState,_ args:[String])->ShellResult{
        // Настоящий индекс Alpine aarch64: скачиваем .apk (tar.gz) и распаковываем в ~/alpine-root.
        // ELF-бинарники внутри на iOS не запустятся без ВМ — честно предупреждаем.
        let mirror="https://dl-cdn.alpinelinux.org/alpine/v3.21/main/aarch64"
        switch args.first{
        case "update":
            let result=NetworkEngine.fetch(urlString:mirror+"/APKINDEX.tar.gz",timeout:30)
            if let error=result.error{return err(s,"apk: \(error)")}
            let names=Archive.extractTarGz(result.data,to:url(home+"/.apk-index"))
            return ok(s,["fetch \(mirror)/APKINDEX.tar.gz","OK: индекс Alpine v3.21 aarch64 обновлён (\(names.count) файлов)"])
        case "search":
            guard let query=args.dropFirst().first else{return err(s,"apk search имя")}
            guard let indexText=readFile(home+"/.apk-index/APKINDEX") else{return err(s,"apk: сначала apk update")}
            var hits:[String]=[]
            for block in indexText.components(separatedBy:"\n\n"){
                var name="";var version="";var desc=""
                for line in block.components(separatedBy:"\n"){
                    if line.hasPrefix("P:"){name=String(line.dropFirst(2))}
                    if line.hasPrefix("V:"){version=String(line.dropFirst(2))}
                    if line.hasPrefix("T:"){desc=String(line.dropFirst(2))}
                }
                if name.contains(query){hits.append("\(name)-\(version) — \(desc)")}
            }
            return ok(s,hits.isEmpty ? ["ничего не найдено"] : Array(hits.prefix(40)))
        case "add":
            guard let package=args.dropFirst().first else{return err(s,"apk add пакет")}
            guard let indexText=readFile(home+"/.apk-index/APKINDEX") else{return err(s,"apk: сначала apk update")}
            var version:String?
            for block in indexText.components(separatedBy:"\n\n"){
                var name="";var found=""
                for line in block.components(separatedBy:"\n"){
                    if line.hasPrefix("P:"){name=String(line.dropFirst(2))}
                    if line.hasPrefix("V:"){found=String(line.dropFirst(2))}
                }
                if name==package{version=found;break}
            }
            guard let version=version else{return err(s,"apk: пакет \(package) не найден в индексе")}
            let file="\(package)-\(version).apk"
            let download=NetworkEngine.fetch(urlString:mirror+"/"+file,timeout:90)
            guard download.error==nil,download.status==200 else{
                return err(s,"apk: скачивание \(file) не удалось: \(download.error ?? "HTTP \(download.status)")")
            }
            let names=Archive.extractTarGz(download.data,to:url(home+"/alpine-root"))
            var n=s;if !n.packages.contains(package){n.packages.append(package)}
            return ok(n,["(1/1) Installing \(package) (\(version)) — \(names.count) файлов в ~/alpine-root","⚠️ ELF-бинарники Alpine на iOS не запустятся без ВМ (LinovaVM). Скрипты и данные — на месте."])
        case "info":
            return ok(s,["Установлено в ~/alpine-root: "+s.packages.joined(separator:", ")])
        default:
            return ok(s,["apk update|search|add|info — настоящий репозиторий Alpine v3.21 aarch64"])
        }
    }

    static func ubuntuService(_ args:[String])->[String]{
        switch args.first{
        case "start","stop","restart","status": return ["\(args.count>1 ? args[1] : "service").service - \(args.first ?? "status") (OpenRC в госте Linux)"]
        case "enable","disable": return ["\(args.first ?? "") \(args.count>1 ? args[1] : "") (rc-update в госте)"]
        default: return ["systemctl (Ubuntu mode -> OpenRC): start stop restart status enable disable"]
        }
    }
    static func aptUbuntu(_ s:ShellState,_ args:[String])->ShellResult{
        let sub=args.first ?? ""
        let rest=Array(args.dropFirst()).filter{!$0.hasPrefix("-")}
        switch sub{
        case "update": let r=apk(s,["update"]); return .init(state:r.state,lines:[.init(kind:.out,text:"Hit:1 https://dl-cdn.alpinelinux.org/alpine/v3.21/main aarch64"),.init(kind:.dim,text:"(Ubuntu mode: apt -> apk)")]+r.lines,action:nil,exitCode:r.exitCode)
        case "install": return apk(s,["add"]+rest)
        case "remove","purge": return ok(s,rest.map{"Removing \($0) ... (apk del в госте)"})
        case "search": return apk(s,["search"]+rest)
        case "show": return apk(s,["info"]+rest)
        case "upgrade","dist-upgrade","full-upgrade": return ok(s,["0 upgraded, 0 newly installed, 0 to remove (apk upgrade в госте Linux)"])
        case "list": return ok(s,s.packages.map{"\($0)/noble,now [installed]"})
        case "autoremove","autoclean","clean": return ok(s,["Reading package lists... Done"])
        default: return ok(s,["apt (Ubuntu mode -> apk): update install remove search show upgrade list"])
        }
    }
    static func apt(_ s:ShellState,_ args:[String])->ShellResult{
        switch args.first{
        case "update":
            let result=NetworkEngine.fetch(urlString:"https://ports.ubuntu.com/ubuntu-ports/dists/noble/Release",timeout:30)
            if let error=result.error{return err(s,"apt: \(error)")}
            let head=String(data:result.data,encoding:.utf8)?.components(separatedBy:"\n").prefix(6) ?? []
            return ok(s,["Hit:1 https://ports.ubuntu.com/ubuntu-ports noble Release (HTTP \(result.status))"]+Array(head)+["⚠️ .deb-бинарники Ubuntu на iOS не запустятся. Для пакетов: apk (Alpine) или pip."])
        case "install":
            return err(s,"apt: Ubuntu .deb на iOS не запустится (нет ядра Linux/glibc). Попробуй apk add или pip install.")
        case "list":
            return ok(s,s.packages.map{"\($0)/pocket [installed]"})
        default:
            return ok(s,["apt update — настоящий индекс Ubuntu ports; установка .deb на iOS невозможна, см. apk/pip"])
        }
    }

    // MARK: SQLite настоящий (системная libsqlite3 через CPython-модуль недоступна из Swift напрямую — свой движок ниже)
    static func sqlite(_ s:ShellState,_ args:[String],_ input:[String]?)->ShellResult{
        // Используем встроенный CPython sqlite3: настоящий SQL-движок.
        let dbFile=args.first(where:{!$0.hasPrefix("-")}) ?? ":memory:"
        let sql=args.dropFirst().filter{!$0.hasPrefix("-")}.joined(separator:" ")
        let query=sql.isEmpty ? (input ?? []).joined(separator:"\n") : sql
        if query.isEmpty{
            return ok(s,["SQLite 3 (CPython sqlite3). Использование: sqlite3 база.db \"CREATE TABLE t(x);\" / sqlite3 база.db \"SELECT ...\""])
        }
        let dbPath=dbFile==":memory:" ? ":memory:" : url(resolve(s.cwd,dbFile)).path
        let code="""
        import sqlite3, sys
        con = sqlite3.connect(r'''\(dbPath)''')
        cur = con.cursor()
        for stmt in r'''\(query.replacingOccurrences(of:"'''",with:""))'''.split(';'):
            stmt = stmt.strip()
            if not stmt:
                continue
            cur.execute(stmt)
            if cur.description:
                for row in cur.fetchall():
                    print('|'.join('' if v is None else str(v) for v in row))
        con.commit()
        con.close()
        """
        var exitCode:Int32=0
        let output=PocketPython.runCode(code,cwd:url(s.cwd).path,argv:[],exitCode:&exitCode)
        let lines=output.components(separatedBy:"\n").filter{!$0.isEmpty}
        return .init(state:s,lines:lines.map{.init(kind:exitCode==0 ? .out : .err,text:$0)},action:nil,exitCode:Int(exitCode))
    }


    // MARK: Настоящий CPython 3.13 (BeeWare Python-Apple-support)
    static func python(_ s:ShellState,_ args:[String])->ShellResult{
        if args.first=="--version" || args.first=="-V"{
            return ok(s,["Python \(PocketPython.version().components(separatedBy:" ").first ?? "3.13") (CPython, встроенный в приложение)"])
        }
        if args.first=="-m"{
            guard args.count>=2 else{return err(s,"python -m модуль")}
            if args[1]=="pip"{return pip(s,Array(args.dropFirst(2)))}
            let code="import runpy,sys; sys.argv=['\(args[1])']+ \(args.dropFirst(2).map{"'\($0)'"}.joined(separator:",")); runpy.run_module('\(args[1])', run_name='__main__')"
            return runPython(s,code:code,argv:Array(args.dropFirst()))
        }
        var code:String
        var argv:[String]=[]
        if args.first=="-c"{
            code=args.dropFirst().first ?? ""
            argv=Array(args.dropFirst(2))
        }else if let f=args.first{
            guard let t=readFile(resolve(s.cwd,f)) else{return err(s,"python: нет \(f)")}
            code=t;argv=Array(args.dropFirst())
        }else{
            return ok(s,["Python \(PocketPython.version())","python файл.py | python -c \"print(1+2)\" | python -m pip install пакет"])
        }
        return runPython(s,code:code,argv:argv)
    }
    static func runPython(_ s:ShellState,code:String,argv:[String])->ShellResult{
        var exitCode:Int32=0
        let output=PocketPython.runCode(code,cwd:url(s.cwd).path,argv:argv,exitCode:&exitCode)
        var lines=output.components(separatedBy:"\n")
        if lines.last==""{lines.removeLast()}
        return .init(state:s,lines:lines.map{.init(kind:exitCode==0 ? .out : .err,text:$0)},action:nil,exitCode:Int(exitCode))
    }
    static func completions(_ input:String,_ s:ShellState)->[String]{
        let parts=input.split(separator:" ",omittingEmptySubsequences:false).map(String.init)
        guard let last=parts.last else{return[]}
        if parts.count<=1{return commands.filter{$0.hasPrefix(last) && $0 != last}.prefix(8).map{String($0)}}
        let dirPart=(last as NSString).deletingLastPathComponent;let base=(last as NSString).lastPathComponent
        let dir=resolve(s.cwd,dirPart.isEmpty ? "." : dirPart)
        return list(dir).filter{$0.name.hasPrefix(base)}.prefix(8).map{(dirPart.isEmpty ? "" : dirPart+"/")+$0.name+($0.isDir ? "/" : "")}
    }
}
