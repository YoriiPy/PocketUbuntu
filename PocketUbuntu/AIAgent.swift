import Foundation
import BackgroundTasks
import UserNotifications
import Security

struct AIMessage: Identifiable, Codable, Equatable { var id=UUID(); var role:String; var text:String; var date=Date() }
struct AgentTask: Identifiable, Codable, Equatable {
    var id=UUID(); var title:String; var commands:[String]; var index=0; var status="queued" // queued running paused done failed cancelled
    var log:[String]=[]; var created=Date(); var priority=1
}
struct AgentMemory: Codable, Equatable { var facts:[String]=[]; var preferences:[String]=[] }

enum Keychain {
    static func set(_ value:String,_ key:String){
        let data=Data(value.utf8)
        let q:[String:Any]=[kSecClass as String:kSecClassGenericPassword,kSecAttrAccount as String:key]
        SecItemDelete(q as CFDictionary)
        var add=q;add[kSecValueData as String]=data;SecItemAdd(add as CFDictionary,nil)
    }
    static func get(_ key:String)->String?{
        let q:[String:Any]=[kSecClass as String:kSecClassGenericPassword,kSecAttrAccount as String:key,kSecReturnData as String:true,kSecMatchLimit as String:kSecMatchLimitOne]
        var out:AnyObject?;guard SecItemCopyMatching(q as CFDictionary,&out)==errSecSuccess,let d=out as? Data else{return nil}
        return String(data:d,encoding:.utf8)
    }
}

/// Local agent: deterministic planner + retrieval over the sandbox.
/// Honest scope: this is NOT a bundled LLM and not ChatGPT-level.
/// An optional user-configured OpenAI-compatible endpoint can be enabled in Settings.
enum AgentPlanner {
    static func plan(for prompt:String,shell:ShellState,memory:AgentMemory)->(reply:String,commands:[String],dangerous:Bool){
        let p=prompt.lowercased()
        func has(_ words:[String])->Bool{words.contains{p.contains($0)}}
        if has(["запомни","remember"]){
            return ("Запомнил локально. Факт сохранён в памяти агента на устройстве.",[],false)
        }
        if has(["создай папку","создай каталог","mkdir","create folder"]){
            let name=extractName(prompt) ?? "project"
            return ("Создам папку \(name) и проверю содержимое.",["mkdir -p \(name)","ls -la"],false)
        }
        if has(["найди все python","python-файл","python файлы","find python"]){
            return ("Ищу Python-файлы в домашнем каталоге.",["find ~ -name '*.py'"],false)
        }
        if has(["найди файл","найти файл","find file"]){
            let name=extractName(prompt) ?? "*.txt"
            return ("Ищу \(name).",["find ~ -name '*\(name)*'"],false)
        }
        if has(["проанализируй проект","анализ проекта","структуру проекта","analyze project"]){
            return ("Собираю дерево, размеры и список файлов.",["tree ~","du ~","find ~ -type f"],false)
        }
        if has(["telegram-бот","телеграм-бот","telegram bot","создай бота"]){
            let cmds=["mkdir -p projects/telegram-bot",
                      "echo '# Telegram bot (Pocket Ubuntu)' > projects/telegram-bot/README.md",
                      "echo 'print(\"bot skeleton\")' > projects/telegram-bot/main.py",
                      "ls -la projects/telegram-bot"]
            return ("Создам каркас Telegram-бота. Настоящий бот в фоне iOS не живёт: запуск — командой bot, пока приложение открыто.",cmds,false)
        }
        if has(["создай проект","новый проект","create project"]){
            let name=extractName(prompt) ?? "my-project"
            return ("Создам проект \(name) с README и main.py.",
                    ["mkdir -p projects/\(name)","echo '# \(name)' > projects/\(name)/README.md","echo 'print(\"hello\")' > projects/\(name)/main.py","tree projects/\(name)"],false)
        }
        if has(["освободи место","очисти","clean","free space"]){
            return ("Сначала покажу размеры. Удаление потребует подтверждения.",["du ~","ls -la"],false)
        }
        if has(["удали","delete","remove"]){
            let name=extractName(prompt) ?? ""
            if name.isEmpty{return ("Что именно удалить? Напиши имя файла или папки.",[],false)}
            return ("Удаление необратимо. Подтверди выполнение.",["rm -r \(name)"],true)
        }
        if has(["почему не запускается","ошибка","error","debug","исправь"]){
            return ("Проверю файлы проекта и попробую запустить Python-скрипты на настоящем CPython.",["ls -la","find ~ -name '*.py'","cat readme.txt"],false)
        }
        if has(["склонируй","clone","клонируй"]) || prompt.contains("github.com"){
            if let url=prompt.split(whereSeparator:\.isWhitespace).map(String.init).first(where:{$0.contains("://") || $0.hasPrefix("git@")}){
                return ("Склонирую настоящий репозиторий через libgit2: \(url)",["git clone \(url)","ls -la"],false)
            }
            return ("Пришли URL репозитория, например: склонируй https://github.com/user/repo",["git --version"],false)
        }
        if has(["установи","install","зависимости"]){
            let pkg=extractName(prompt) ?? "requests"
            return ("Установлю чистый Python-пакет \(pkg) с PyPI через pip.",["pip install \(pkg)","pip list"],false)
        }
        if has(["скачай","download","curl","wget"]) && prompt.contains("http"){
            if let url=prompt.split(whereSeparator:\.isWhitespace).map(String.init).first(where:{$0.hasPrefix("http")}){
                return ("Скачаю \(url) настоящим curl.",["curl -O \(url)","ls -la"],false)
            }
        }
        if has(["статус git","git status","коммит","commit"]){
            return ("Проверю настоящий git-статус репозитория.",["git status","git log --oneline -n5"],false)
        }
        if has(["покажи файлы","список файлов","что в папке","ls"]){
            return ("Показываю текущий каталог.",["pwd","ls -la"],false)
        }
        if has(["сколько места","размер","disk","df"]){return ("Проверяю место.",["df","du ~"],false)}
        if has(["привет","hello","здравствуй"]){
            return ("Привет! Я локальный агент Pocket Ubuntu. Могу создавать папки и проекты, искать файлы, анализировать проект, запускать команды. Напиши задачу обычными словами.",[],false)
        }
        if has(["что ты умеешь","помощь","help","возможности"]){
            return ("Умею: папки/проекты, поиск файлов, анализ дерева, настоящий CPython, git clone/commit, pip с PyPI, curl, память, очередь задач, подтверждение опасных команд. Честно: встроенной LLM уровня ChatGPT здесь нет — это локальный планировщик; внешнюю модель можно подключить в Настройках.",[],false)
        }
        if has(["кто ты","что ты"]){
            return ("Я локальный агент внутри песочницы Pocket Ubuntu. Выполняю реальные команды: git, CPython, интернет, файлы. Не выдаю себя за ChatGPT.",[],false)
        }
        // Direct shell command passthrough
        let first=ShellEngine.tokenize(prompt).first ?? ""
        if ShellEngine.commands.contains(first){
            return ("Выполню команду в терминале.",[prompt],ShellEngine.isDangerous(prompt))
        }
        let facts=memory.facts.isEmpty ? "" : " Помню: "+memory.facts.suffix(3).joined(separator:"; ")
        return ("Понял задачу частично. Локальный планировщик силён в файловых задачах: «создай папку X», «найди все python-файлы», «проанализируй проект», «создай telegram-бота». Для свободного диалога уровня ChatGPT подключи внешнюю модель в Настройках.\(facts)",[],false)
    }
    static func extractName(_ prompt:String)->String?{
        let words=prompt.split(whereSeparator:\.isWhitespace).map(String.init)
        let stop:Set<String>=["создай","папку","каталог","проект","файл","удали","найди","create","folder","project","delete","file","для","мой","моего"]
        for w in words.reversed(){
            let clean=w.trimmingCharacters(in:CharacterSet(charactersIn:"«»\"'.,:;"))
            if clean.count>=2 && stop.contains(clean.lowercased()) == false && clean.range(of:"^[A-Za-z0-9_.-]+$",options:.regularExpression) != nil{return clean}
        }
        return nil
    }
}

enum ExternalModel {
    static func chat(endpoint:String,model:String,key:String,messages:[AIMessage])async throws->String{
        guard let url=URL(string:endpoint) else{throw TgError("Плохой адрес модели")}
        var req=URLRequest(url:url);req.httpMethod="POST";req.timeoutInterval=60
        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        if !key.isEmpty{req.setValue("Bearer \(key)",forHTTPHeaderField:"Authorization")}
        let body:[String:Any]=["model":model,"messages":messages.suffix(20).map{["role":$0.role,"content":$0.text]}]
        req.httpBody=try JSONSerialization.data(withJSONObject:body)
        let (data,resp)=try await URLSession.shared.data(for:req)
        guard (resp as? HTTPURLResponse)?.statusCode==200 else{throw TgError("Модель ответила ошибкой")}
        let json=try JSONSerialization.jsonObject(with:data) as? [String:Any]
        let choices=json?["choices"] as? [[String:Any]]
        let msg=choices?.first?["message"] as? [String:Any]
        return msg?["content"] as? String ?? ""
    }
}

enum BackgroundAgent {
    static let taskId="com.pocket.ubuntu.agent"
    static func register(handler:@escaping (BGProcessingTask)->Void){
        BGTaskScheduler.shared.register(forTaskWithIdentifier:taskId,using:nil){task in
            if let t=task as? BGProcessingTask{handler(t)}else{task.setTaskCompleted(success:false)}
        }
    }
    static func schedule(){
        let req=BGProcessingTaskRequest(identifier:taskId)
        req.requiresNetworkConnectivity=false;req.requiresExternalPower=false
        req.earliestBeginDate=Date(timeIntervalSinceNow:60)
        try? BGTaskScheduler.shared.submit(req)
    }
    static func notify(title:String,body:String){
        let c=UNMutableNotificationContent();c.title=title;c.body=body;c.sound = .default
        let req=UNNotificationRequest(identifier:UUID().uuidString,content:c,trigger:nil)
        UNUserNotificationCenter.current().add(req)
    }
    static func requestNotifications(){
        UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound,.badge]){_,_ in}
    }
}
