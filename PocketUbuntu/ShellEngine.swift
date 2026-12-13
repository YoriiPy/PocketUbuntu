import Foundation
import CryptoKit

enum LineKind: String, Codable { case out, err, dim, accent, success }
struct TermLine: Identifiable, Equatable, Codable { var id = UUID(); var kind: LineKind; var text: String }
enum ShellAction: Equatable { case askToken, stopBot, forgetToken, edit(String), clear }
struct BotInfo: Equatable, Codable { var running = false; var name = "" }
struct ShellState: Equatable, Codable {
    var cwd = ShellEngine.home; var history: [String] = []
    var env: [String:String] = ["HOME":ShellEngine.home,"USER":"ubuntu","SHELL":"/bin/pocketsh","TERM":"xterm-256color","LANG":"ru_RU.UTF-8","PATH":"/usr/local/bin:/usr/bin:/bin"]
    var aliases: [String:String] = ["ll":"ls -la","la":"ls -a"]
    var packages: [String] = ["coreutils","grep","findutils","python3-lite","git-lite","sqlite-lite"]
    var bot = BotInfo(); var lastExit = 0
}
struct ShellResult { var state: ShellState; var lines: [TermLine]; var action: ShellAction?; var exitCode: Int }
struct FSEntry: Identifiable, Equatable { var id:String{path}; var name:String; var path:String; var isDir:Bool; var size:Int64; var modified:Date? }

enum ShellEngine {
    static let home = "/home/ubuntu"
    static let commands = ["help","ls","cd","pwd","mkdir","rmdir","rm","cp","mv","cat","echo","printf","grep","find","chmod","touch","head","tail","wc","sort","uniq","tree","du","df","stat","file","basename","dirname","which","env","export","alias","history","clear","date","whoami","uname","hostname","ps","top","free","uptime","python","python3","git","apt","apt-get","nano","edit","sed","awk","cut","tr","rev","base64","sha256sum","seq","test","source","bot","ai","sqlite3","curl","wget","man","exit"]
    static var rootURL: URL { FileManager.default.urls(for:.documentDirectory,in:.userDomainMask).first!.appendingPathComponent("PocketUbuntuRoot",isDirectory:true) }
    static func url(_ virtual:String)->URL { var u=rootURL; for p in virtual.split(separator:"/"){u.appendPathComponent(String(p))}; return u }
    static func ensureSeed(){
        let fm=FileManager.default
        for d in ["/home/ubuntu/projects","/home/ubuntu/documents","/home/ubuntu/downloads","/tmp","/usr/bin","/etc"]{try? fm.createDirectory(at:url(d),withIntermediateDirectories:true)}
        seed("/home/ubuntu/readme.txt","Pocket Ubuntu 2.0\nЛокальный Linux-подобный терминал внутри песочницы iOS.\nЭто не ВМ и не полный Ubuntu: команды выполняет встроенный runtime,\nфайлы реально хранятся в Documents приложения.\nhelp — команды, ai — локальный агент.\n")
        seed("/home/ubuntu/bot.txt","echo\n/start Привет. Я бот с телефона.\n/help Напиши текст.\n")
        seed("/home/ubuntu/projects/hello.py","name = 'Pocket Ubuntu'\nfor i in range(3):\n    print(i, name)\n")
        seed("/etc/os-release","NAME=\"Pocket Ubuntu\"\nID=pocketubuntu\nVERSION=\"2.0\"\n")
    }
    private static func seed(_ p:String,_ s:String){let u=url(p); if !FileManager.default.fileExists(atPath:u.path){try? s.write(to:u,atomically:true,encoding:.utf8)}}
    static func motd()->[TermLine]{ensureSeed();return [.init(kind:.accent,text:"Pocket Ubuntu 2.0 — локальный терминал + AI"),.init(kind:.dim,text:"Реальные файлы песочницы iOS. Не ВМ и не полный Ubuntu."),.init(kind:.out,text:"help · ls · python projects/hello.py · ai"),.init(kind:.out,text:"")]}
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
        for part in splitTop(line,[" && "," || ",";"]){
            if part.op==" && " && code != 0{continue}; if part.op==" || " && code==0{continue}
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
        let cmd=argv[0]; var args=glob(Array(argv.dropFirst()),state); let s=state; let fm=FileManager.default
        func path(_ a:String?)->String{resolve(s.cwd,a ?? ".")}
        func textArg(_ a:String)->String?{ if a=="-"{return input?.joined(separator:"\n")} ; return readFile(path(a)) }
        switch cmd{
        case "help": return ok(s,["Команды: "+commands.joined(separator:" "),"Пайпы |, редиректы > >>, цепочки && || ;, glob *, $HOME, алиасы.","python — встроенный поднабор Python; git/apt — локальные lite-версии.","ai — вкладка локального агента. Это не ВМ и не полный Ubuntu."])
        case "man": return ok(s,["\(args.first ?? "help"): встроенная команда Pocket Ubuntu. help — список."])
        case "clear": return .init(state:s,lines:[],action:.clear,exitCode:0)
        case "exit": return ok(s,["Закрой вкладку кнопкой ×."])
        case "pwd": return ok(s,[s.cwd])
        case "whoami": return ok(s,["ubuntu"])
        case "hostname": return ok(s,["pocket"])
        case "uname": return ok(s,[args.contains("-a") ? "PocketUbuntu pocket 2.0 aarch64 iOS-sandbox" : "PocketUbuntu"])
        case "date": let f=DateFormatter();f.dateFormat="EEE MMM d HH:mm:ss yyyy";return ok(s,[f.string(from:Date())])
        case "uptime": return ok(s,["up \(Int(ProcessInfo.processInfo.systemUptime/60)) min, load average: 0.10 0.08 0.05"])
        case "free": let mb=ProcessInfo.processInfo.physicalMemory/1048576;return ok(s,["              total        used        free","Mem:       \(mb)       \(mb/3)       \(mb*2/3)"])
        case "ps","top": return ok(s,["  PID TTY          TIME CMD","    1 ?        00:00:01 pocketsh","    2 ?        00:00:00 ai-agent","    3 ?        00:00:00 telegram-bot"])
        case "env","printenv": return ok(s,s.env.sorted{$0.key<$1.key}.map{"\($0.key)=\($0.value)"})
        case "export": var n=s; for a in args{let p=a.split(separator:"=",maxSplits:1).map(String.init);if p.count==2{n.env[p[0]]=p[1]}};return ok(n,[])
        case "alias": if args.isEmpty{return ok(s,s.aliases.sorted{$0.key<$1.key}.map{"alias \($0.key)='\($0.value)'"})};var n=s;for a in args{let p=a.split(separator:"=",maxSplits:1).map(String.init);if p.count==2{n.aliases[p[0]]=p[1]}};return ok(n,[])
        case "history": return ok(s,s.history.enumerated().map{"  \($0.offset+1)  \($0.element)"})
        case "echo": let nl=args.first=="-n"; if nl{args.removeFirst()}; return ok(s,[args.joined(separator:" ")])
        case "printf": return ok(s,[(args.first ?? "").replacingOccurrences(of:"\\n",with:"\n")])
        case "cd": let p=path(args.first ?? home); guard isDir(p) else{return err(s,"cd: нет каталога \(p)")}; var n=s;n.cwd=p;return ok(n,[])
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
        case "git": return git(s,args)
        case "apt","apt-get": return apt(s,args)
        case "sqlite3": return ok(s,["SQLite-lite: базы — файлы песочницы. Полный SQL-движок в этой сборке не встроен."])
        case "curl","wget": return err(s,"Сеть из shell отключена. Внешняя модель/Telegram включаются отдельно в настройках.")
        case "ai": return ok(s,["Открой вкладку AI: агент выполняет команды с подтверждением опасных."],.accent)
        case "bot": return bot(s,args.first ?? "start")
        default: return err(s,"\(cmd): команда не найдена. help",127)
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
    static func apt(_ s:ShellState,_ args:[String])->ShellResult{
        let catalog=["coreutils","grep","findutils","python3-lite","git-lite","sqlite-lite","curl-lite","nano","tree","htop-lite"]
        switch args.first{
        case "list":return ok(s,catalog.map{"\($0)/pocket \(s.packages.contains($0) ? "[installed]" : "")"})
        case "search":let q=args.dropFirst().first ?? "";return ok(s,catalog.filter{$0.contains(q)})
        case "install":guard let p=args.dropFirst().first,catalog.contains(p) else{return err(s,"apt: пакет не найден в локальном каталоге")};var n=s;if !n.packages.contains(p){n.packages.append(p)};return ok(n,["\(p) установлен в локальный runtime (без загрузки бинарников)."])
        case "remove":var n=s;n.packages.removeAll{$0==args.dropFirst().first};return ok(n,["Удалено из локального реестра."])
        case "update":return ok(s,["Локальный каталог актуален. Сеть не использовалась."])
        default:return ok(s,["apt list|search|install|remove — локальный каталог, не Ubuntu archive."])
        }
    }
    static func git(_ s:ShellState,_ args:[String])->ShellResult{
        let meta=resolve(s.cwd,".pocket-git.json")
        switch args.first{
        case "init":_ = writeFile(meta,"{\"commits\":[]}");return ok(s,["Initialized empty Pocket Git repository in \(s.cwd)"])
        case "status":let files=list(s.cwd).filter{!$0.name.hasPrefix(".")}.map(\.name);return ok(s,["On branch main","Файлы: "+files.joined(separator:", ")])
        case "add":return ok(s,["Добавлено в индекс: "+args.dropFirst().joined(separator:" ")])
        case "commit":let msg=args.joined(separator:" ");let h=SHA256.hash(data:Data((msg+Date().description).utf8)).prefix(4).map{String(format:"%02x",$0)}.joined()
            var old=readFile(meta) ?? "{\"commits\":[]}";old=old.replacingOccurrences(of:"]}",with:"\"\(h) \(msg)\" ]}");_ = writeFile(meta,old);return ok(s,["[main \(h)] \(msg)"])
        case "log":return ok(s,[(readFile(meta) ?? "нет репозитория")])
        case "diff":return ok(s,["Diff lite: сравни файлы через cat/grep. Полный Git не встроен."])
        default:return ok(s,["git init|status|add|commit|log — локальная lite-версия, не полный Git."])
        }
    }

    // MARK: Python subset (honest: not CPython)
    static func python(_ s:ShellState,_ args:[String])->ShellResult{
        if args.first=="--version" || args.first=="-V"{return ok(s,["Python 3.12 pocket-lite (поднабор, не CPython)"])}
        var code:String
        if args.first=="-c"{code=args.dropFirst().joined(separator:" ")}
        else if let f=args.first{guard let t=readFile(resolve(s.cwd,f)) else{return err(s,"python: нет \(f)")};code=t}
        else{return ok(s,["python файл.py | python -c \"print(1+2)\""])}
        var vars:[String:PyVal]=[:];var out:[String]=[]
        let lines=code.components(separatedBy:"\n");var i=0
        while i<lines.count{
            let raw=lines[i];let line=raw.trimmingCharacters(in:.whitespaces);i+=1
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("import ") || line.hasPrefix("from "){continue}
            if line.hasPrefix("for ") && line.hasSuffix(":"){
                // for x in range(n): / range(a,b)
                let inner=String(line.dropFirst(4).dropLast())
                let sides=inner.components(separatedBy:" in ");guard sides.count==2 else{return err(s,"SyntaxError: \(line)")}
                let varName=sides[0].trimmingCharacters(in:.whitespaces)
                let rangeExpr=sides[1].trimmingCharacters(in:.whitespaces)
                guard rangeExpr.hasPrefix("range(") && rangeExpr.hasSuffix(")") else{return err(s,"Поддержан только range() в for")}
                let nums=String(rangeExpr.dropFirst(6).dropLast()).split(separator:",").compactMap{Int($0.trimmingCharacters(in:.whitespaces))}
                let seq=nums.count==1 ? Array(0..<nums[0]) : (nums.count>=2 ? Array(nums[0]..<nums[1]) : [])
                var body:[String]=[];while i<lines.count && (lines[i].hasPrefix(" ") || lines[i].hasPrefix("\t") || lines[i].isEmpty){body.append(lines[i].trimmingCharacters(in:.whitespaces));i+=1}
                for v in seq.prefix(1000){vars[varName] = .num(Double(v));for b in body{if let e=pyLine(b,&vars,&out){return err(s,e)}}}
                continue
            }
            if let e=pyLine(line,&vars,&out){return err(s,e)}
        }
        return ok(s,out)
    }
    enum PyVal{case num(Double),str(String),bool(Bool)
        var text:String{switch self{case .num(let n):return n==n.rounded() && abs(n)<1e15 ? String(Int(n)) : String(n);case .str(let s):return s;case .bool(let b):return b ? "True" : "False"}}
        var number:Double?{if case .num(let n)=self{return n};return nil}
    }
    static func pyLine(_ line:String,_ vars:inout [String:PyVal],_ out:inout [String])->String?{
        if line.hasPrefix("print(") && line.hasSuffix(")"){
            let inner=String(line.dropFirst(6).dropLast())
            let parts=splitArgs(inner);var vals:[String]=[]
            for p in parts{guard let v=pyEval(p,vars) else{return "NameError/ValueError: \(p)"};vals.append(v.text)}
            out.append(vals.joined(separator:" "));return nil
        }
        if let eq=line.range(of:"="),!line.contains("=="){
            let name=String(line[..<eq.lowerBound]).trimmingCharacters(in:.whitespaces)
            let expr=String(line[eq.upperBound...]).trimmingCharacters(in:.whitespaces)
            guard name.range(of:"^[A-Za-z_][A-Za-z0-9_]*$",options:.regularExpression) != nil,let v=pyEval(expr,vars) else{return "SyntaxError: \(line)"}
            vars[name]=v;return nil
        }
        if let v=pyEval(line,vars){out.append(v.text);return nil}
        return "SyntaxError: неподдерживаемая строка: \(line)"
    }
    static func splitArgs(_ s:String)->[String]{var out:[String]=[];var cur="";var q:Character?;var depth=0
        for ch in s{if let qq=q{cur.append(ch);if ch==qq{q=nil};continue};if ch=="'" || ch=="\""{q=ch;cur.append(ch);continue}
            if ch=="("{depth+=1};if ch==")"{depth-=1};if ch=="," && depth==0{out.append(cur.trimmingCharacters(in:.whitespaces));cur=""}else{cur.append(ch)}}
        if !cur.isEmpty{out.append(cur.trimmingCharacters(in:.whitespaces))};return out}
    static func pyEval(_ exprRaw:String,_ vars:[String:PyVal])->PyVal?{
        let e=exprRaw.trimmingCharacters(in:.whitespaces)
        if (e.hasPrefix("'") && e.hasSuffix("'")) || (e.hasPrefix("\"") && e.hasSuffix("\"")){return .str(String(e.dropFirst().dropLast()))}
        if e=="True"{return .bool(true)};if e=="False"{return .bool(false)}
        if let v=vars[e]{return v}
        if e.hasPrefix("len(") && e.hasSuffix(")"){if let v=pyEval(String(e.dropFirst(4).dropLast()),vars){return .num(Double(v.text.count))};return nil}
        if e.hasPrefix("str(") && e.hasSuffix(")"){if let v=pyEval(String(e.dropFirst(4).dropLast()),vars){return .str(v.text)};return nil}
        if e.hasPrefix("int(") && e.hasSuffix(")"){if let v=pyEval(String(e.dropFirst(4).dropLast()),vars),let n=v.number ?? Double(v.text){return .num(Double(Int(n)))};return nil}
        // binary ops lowest precedence first, outside quotes/parens
        for ops in [["==","!=","<=",">=","<",">"],["+","-"],["*","/","%"]]{
            if let (l,op,r)=splitOp(e,ops),let a=pyEval(l,vars),let b=pyEval(r,vars){
                if op=="+" && (a.number==nil || b.number==nil){return .str(a.text+b.text)}
                guard let x=a.number,let y=b.number else{return nil}
                switch op{case "+":return .num(x+y);case "-":return .num(x-y);case "*":return .num(x*y)
                case "/":return y==0 ? nil : .num(x/y);case "%":return y==0 ? nil : .num(x.truncatingRemainder(dividingBy:y))
                case "==":return .bool(x==y);case "!=":return .bool(x != y);case "<":return .bool(x<y);case ">":return .bool(x>y)
                case "<=":return .bool(x<=y);case ">=":return .bool(x>=y);default:return nil}
            }
        }
        if e.hasPrefix("(") && e.hasSuffix(")"){return pyEval(String(e.dropFirst().dropLast()),vars)}
        if e.hasPrefix("-"),let v=pyEval(String(e.dropFirst()),vars),let n=v.number{return .num(-n)}
        if let n=Double(e){return .num(n)}
        return nil
    }
    static func splitOp(_ e:String,_ ops:[String])->(String,String,String)?{
        let a=Array(e);var depth=0;var q:Character?;var i=a.count-1
        while i>0{let ch=a[i]
            if let qq=q{if ch==qq{q=nil};i-=1;continue}
            if ch=="'" || ch=="\""{q=ch;i-=1;continue}
            if ch==")"{depth+=1};if ch=="("{depth-=1}
            if depth==0{for op in ops{let o=Array(op);if i+o.count<=a.count && Array(a[i..<(i+o.count)])==o{
                // avoid unary minus / exponent confusion
                if op=="-" && "*/%+-(".contains(a[i-1]){continue}
                return (String(a[..<i]),op,String(a[(i+o.count)...]))}}}
            i-=1}
        return nil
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
