import Foundation
import SwiftUI
import BackgroundTasks

struct TerminalSession: Identifiable, Codable, Equatable {
    var id=UUID(); var title="bash"; var shell=ShellState(); var lines:[TermLine]=ShellEngine.motd(); var historyIndex:Int?
}
enum AppTheme:String,CaseIterable,Identifiable{
    case ubuntu="Ubuntu",matrix="Зелёно-чёрная",redViolet="Красно-фиолетовая",greenBeige="Зелёно-бежевая",dracula="Dracula",solarized="Solarized",nord="Nord",gruvbox="Gruvbox",catppuccin="Catppuccin",light="Светлая"
    var id:String{rawValue}
    var bg:Color{switch self{
        case .ubuntu:Color(red:0.16,green:0.04,blue:0.10)
        case .matrix:.black
        case .redViolet:Color(red:0.16,green:0.03,blue:0.18)
        case .greenBeige:Color(red:0.93,green:0.90,blue:0.80)
        case .dracula:Color(red:0.16,green:0.16,blue:0.21)
        case .solarized:Color(red:0.0,green:0.17,blue:0.21)
        case .nord:Color(red:0.18,green:0.20,blue:0.25)
        case .gruvbox:Color(red:0.16,green:0.13,blue:0.10)
        case .catppuccin:Color(red:0.12,green:0.12,blue:0.18)
        case .light:Color(red:0.96,green:0.94,blue:0.92)}}
    var fg:Color{switch self{
        case .greenBeige:Color(red:0.15,green:0.22,blue:0.14)
        case .light:.black
        case .matrix:Color(red:0.2,green:1.0,blue:0.35)
        default:.white}}
    var accent:Color{switch self{
        case .ubuntu:Color(red:0.91,green:0.33,blue:0.13)
        case .matrix:.green
        case .redViolet:Color(red:0.95,green:0.25,blue:0.45)
        case .greenBeige:Color(red:0.25,green:0.48,blue:0.28)
        case .dracula:Color(red:0.74,green:0.58,blue:0.98)
        case .solarized:Color(red:0.15,green:0.55,blue:0.82)
        case .nord:Color(red:0.53,green:0.75,blue:0.82)
        case .gruvbox:Color(red:0.98,green:0.74,blue:0.18)
        case .catppuccin:Color(red:0.80,green:0.65,blue:0.97)
        case .light:Color(red:0.91,green:0.33,blue:0.13)}}
}

@MainActor final class AppState: ObservableObject{
    @Published var sessions:[TerminalSession]=[TerminalSession()]
    @Published var selectedSession:UUID?
    @Published var theme:AppTheme = .ubuntu
    @Published var fontSize:Double = 14
    @Published var aiMessages:[AIMessage]=[.init(role:"assistant",text:"Я локальный агент Pocket Ubuntu. Напиши задачу обычными словами: создам папку, найду файлы, проанализирую проект. Опасные команды — только после подтверждения.")]
    @Published var tasks:[AgentTask]=[]
    @Published var memory=AgentMemory()
    @Published var pendingPlan:(reply:String,commands:[String])?
    @Published var aiBusy=false
    @Published var externalEnabled=false
    @Published var externalEndpoint="https://api.openai.com/v1/chat/completions"
    @Published var externalModel="gpt-4o-mini"
    @Published var botSession:(token:String,name:String)?
    @Published var askingToken=false
    private var botOffset=0
    private var agentShell=ShellState()

    init(){load();selectedSession=sessions.first?.id;ShellEngine.ensureSeed()}
    var currentIndex:Int{sessions.firstIndex{$0.id==selectedSession} ?? 0}
    func newSession(){var s=TerminalSession();s.title="bash \(sessions.count+1)";sessions.append(s);selectedSession=s.id;save()}
    func closeSession(_ id:UUID){guard sessions.count>1 else{return};sessions.removeAll{$0.id==id};if selectedSession==id{selectedSession=sessions.first?.id};save()}

    @Published var runningSessions:Set<UUID>=[]
    func runInTerminal(_ raw:String,sessionId:UUID?=nil){
        let idx=sessionId.flatMap{id in sessions.firstIndex{$0.id==id}} ?? currentIndex
        let sessionId=sessions[idx].id
        guard !runningSessions.contains(sessionId) else{
            sessions[idx].lines.append(.init(kind:.dim,text:"⏳ предыдущая команда ещё выполняется…"))
            return
        }
        let shown=ShellEngine.prompt(sessions[idx].shell.cwd)
        sessions[idx].lines.append(.init(kind:.accent,text:"\(shown) \(raw)"))
        runningSessions.insert(sessionId)
        let shell=sessions[idx].shell
        Task.detached(priority:.userInitiated){
            let r=ShellEngine.exec(shell,raw)
            await MainActor.run{
                self.runningSessions.remove(sessionId)
                guard let i=self.sessions.firstIndex(where:{$0.id==sessionId}) else{return}
                self.sessions[i].shell=r.state
                self.sessions[i].lines+=r.lines
                if self.sessions[i].lines.count>600{self.sessions[i].lines.removeFirst(self.sessions[i].lines.count-600)}
                self.handleAction(r.action,idx:i)
                self.save()
            }
        }
    }
    private func handleAction(_ action:ShellAction?,idx:Int){
        switch action{
        case .clear:sessions[idx].lines=ShellEngine.motd()
        case .stopBot:botSession=nil
        case .forgetToken:botSession=nil;Keychain.set("","telegram-token")
        case .askToken:
            if let saved=Keychain.get("telegram-token"),!saved.isEmpty{Task{await beginBot(saved)}}
            else{askingToken=true}
        case .edit:break // handled by view via notification below
        case nil:break
        }
        if case .edit(let p)=action{NotificationCenter.default.post(name:.pocketEdit,object:p)}
    }
    func beginBot(_ token:String)async{
        askingToken=false
        switch await TelegramClient.getMe(token:token){
        case .failure(let e):appendLine(.err,e.message);askingToken=true
        case .success(let name):
            Keychain.set(token,"telegram-token");botSession=(token,name)
            for i in sessions.indices{sessions[i].shell.bot=BotInfo(running:true,name:name)}
            appendLine(.success,"@\(name) слушает, пока приложение открыто.")
            Task{await listenBot()}
        }
        save()
    }
    private func listenBot()async{
        while let session=botSession{
            if case .success(let updates)=await TelegramClient.getUpdates(token:session.token,offset:botOffset){
                for u in updates{
                    botOffset=max(botOffset,u.updateId+1)
                    let script=ShellEngine.readFile(ShellEngine.home+"/bot.txt") ?? ""
                    let reply=ShellEngine.reply(script:script,text:u.text)
                    _=await TelegramClient.send(token:session.token,chatId:u.chatId,text:reply)
                    appendLine(.dim,"\(u.name): \(u.text) → \(reply)")
                }
            }
            try? await Task.sleep(nanoseconds:2_000_000_000)
        }
    }
    func appendLine(_ kind:LineKind,_ text:String){let i=currentIndex;sessions[i].lines.append(.init(kind:kind,text:text));save()}

    // MARK: AI
    func sendAI(_ prompt:String){
        let text=prompt.trimmingCharacters(in:.whitespacesAndNewlines);guard !text.isEmpty else{return}
        aiMessages.append(.init(role:"user",text:text))
        if text.lowercased().hasPrefix("запомни"){
            let fact=String(text.dropFirst(7)).trimmingCharacters(in:.whitespaces)
            if !fact.isEmpty{memory.facts.append(fact)}
        }
        if externalEnabled{
            aiBusy=true
            Task{
                do{
                    let reply=try await ExternalModel.chat(endpoint:externalEndpoint,model:externalModel,key:Keychain.get("external-key") ?? "",messages:aiMessages)
                    aiMessages.append(.init(role:"assistant",text:reply.isEmpty ? "Пустой ответ модели." : reply))
                }catch{aiMessages.append(.init(role:"assistant",text:"Внешняя модель недоступна: \(error.localizedDescription). Локальный агент продолжает работать."))}
                aiBusy=false;save()
            }
            save();return
        }
        let plan=AgentPlanner.plan(for:text,shell:agentShell,memory:memory)
        aiMessages.append(.init(role:"assistant",text:plan.reply))
        if !plan.commands.isEmpty{
            if plan.dangerous{pendingPlan=(plan.reply,plan.commands)}
            else{enqueue(title:text,commands:plan.commands)}
        }
        save()
    }
    func confirmPending(){
        guard let p=pendingPlan else{return};pendingPlan=nil
        enqueue(title:"Подтверждённая задача",commands:p.commands)
    }
    func enqueue(title:String,commands:[String]){
        var t=AgentTask(title:title,commands:commands);t.status="queued";tasks.append(t)
        BackgroundAgent.schedule();save()
        Task{await runTasks()}
    }
    func runTasks()async{
        guard !aiBusy else{return};aiBusy=true
        while let idx=tasks.firstIndex(where:{$0.status=="queued" || $0.status=="running"}){
            tasks[idx].status="running"
            while tasks[idx].index<tasks[idx].commands.count{
                if tasks[idx].status=="paused" || tasks[idx].status=="cancelled"{break}
                let cmd=tasks[idx].commands[tasks[idx].index]
                let shellSnapshot=agentShell;let r=await Task.detached(priority:.userInitiated){ShellEngine.exec(shellSnapshot,cmd)}.value;agentShell=r.state
                tasks[idx].log.append("$ \(cmd)")
                tasks[idx].log+=r.lines.map(\.text)
                tasks[idx].index+=1;save()
                try? await Task.sleep(nanoseconds:150_000_000)
            }
            if tasks[idx].status=="running"{
                tasks[idx].status="done"
                aiMessages.append(.init(role:"assistant",text:"Готово: \(tasks[idx].title)\n"+tasks[idx].log.suffix(12).joined(separator:"\n")))
                BackgroundAgent.notify(title:"Pocket Ubuntu AI",body:"Задача завершена: \(tasks[idx].title)")
            }
            save()
        }
        aiBusy=false;save()
    }
    func pauseTask(_ id:UUID){if let i=tasks.firstIndex(where:{$0.id==id}){tasks[i].status="paused";save()}}
    func resumeTask(_ id:UUID){if let i=tasks.firstIndex(where:{$0.id==id}){tasks[i].status="queued";save();Task{await runTasks()}}}
    func cancelTask(_ id:UUID){if let i=tasks.firstIndex(where:{$0.id==id}){tasks[i].status="cancelled";save()}}
    func handleBackground(_ task:BGProcessingTask){
        BackgroundAgent.schedule()
        let work=Task{await runTasks();task.setTaskCompleted(success:true)}
        task.expirationHandler={work.cancel();task.setTaskCompleted(success:false)}
    }

    // MARK: persistence
    private var storeURL:URL{FileManager.default.urls(for:.documentDirectory,in:.userDomainMask).first!.appendingPathComponent("pocket-state.json")}
    struct Store:Codable{var sessions:[TerminalSession];var theme:String;var fontSize:Double;var aiMessages:[AIMessage];var tasks:[AgentTask];var memory:AgentMemory;var externalEnabled:Bool;var externalEndpoint:String;var externalModel:String;var agentShell:ShellState}
    func save(){
        let store=Store(sessions:sessions,theme:theme.rawValue,fontSize:fontSize,aiMessages:Array(aiMessages.suffix(200)),tasks:tasks,memory:memory,externalEnabled:externalEnabled,externalEndpoint:externalEndpoint,externalModel:externalModel,agentShell:agentShell)
        if let data=try? JSONEncoder().encode(store){try? data.write(to:storeURL,options:.atomic)}
    }
    private func load(){
        guard let data=try? Data(contentsOf:storeURL),let s=try? JSONDecoder().decode(Store.self,from:data) else{return}
        sessions=s.sessions.isEmpty ? [TerminalSession()] : s.sessions
        theme=AppTheme(rawValue:s.theme) ?? .ubuntu;fontSize=s.fontSize;aiMessages=s.aiMessages;tasks=s.tasks;memory=s.memory
        externalEnabled=s.externalEnabled;externalEndpoint=s.externalEndpoint;externalModel=s.externalModel;agentShell=s.agentShell
        for i in tasks.indices where tasks[i].status=="running"{tasks[i].status="queued"}
    }
}
extension Notification.Name{static let pocketEdit=Notification.Name("pocketEdit")}
