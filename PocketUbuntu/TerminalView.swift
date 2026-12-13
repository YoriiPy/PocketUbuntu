import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Vision
import PDFKit


func hideKeyboard(){UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil)}
struct HideKeyboardButton:View{var body:some View{Button{hideKeyboard()}label:{Image(systemName:"keyboard.chevron.compact.down")}.accessibilityLabel("Убрать клавиатуру")}}
extension View{func keyboardHideToolbar()->some View{toolbar{ToolbarItemGroup(placement:.keyboard){Spacer();Button("Убрать клавиатуру"){hideKeyboard()}}}}}

struct RootView:View{
    @EnvironmentObject var app:AppState
    var body:some View{
        TabView{
            TerminalView().keyboardHideToolbar().tabItem{Label("Терминал",systemImage:"terminal.fill")}
            LinuxView().keyboardHideToolbar().tabItem{Label("Linux",systemImage:"cpu.fill")}
            FilesView().keyboardHideToolbar().tabItem{Label("Файлы",systemImage:"folder.fill")}
            AIView().keyboardHideToolbar().tabItem{Label("AI",systemImage:"sparkles")}
            SettingsView().keyboardHideToolbar().tabItem{Label("Настройки",systemImage:"gearshape.fill")}
        }.tint(app.theme.accent)
    }
}

struct TerminalView:View{
    @EnvironmentObject var app:AppState
    @State private var input=""
    @State private var editPath:String?
    @State private var draft=""
    @FocusState private var focused:Bool
    var session:TerminalSession{app.sessions[app.currentIndex]}
    var body:some View{
        ZStack{
            LinearGradient(colors:[app.theme.bg,app.theme.bg.opacity(0.85),Color.black.opacity(0.9)],startPoint:.topLeading,endPoint:.bottom).ignoresSafeArea()
            VStack(spacing:8){
                header;tabStrip;output;suggestions;extraKeys;inputBar
            }.padding(.horizontal,10).padding(.bottom,6)
        }
        .onAppear{focused=true}
        .onReceive(NotificationCenter.default.publisher(for:.pocketEdit)){note in
            if let p=note.object as? String{editPath=p;draft=ShellEngine.readFile(p) ?? ""}
        }
        .sheet(isPresented:Binding(get:{editPath != nil},set:{if !$0{editPath=nil}})){
            editor
        }
    }
    private var header:some View{
        HStack{
            VStack(alignment:.leading,spacing:1){
                Text("Pocket Ubuntu").font(.title3.bold()).foregroundStyle(app.theme.fg)
                Text("локальный терминал · песочница iOS").font(.caption).foregroundStyle(app.theme.fg.opacity(0.65))
            }
            Spacer()
            if let bot=app.botSession{Label("@\(bot.name)",systemImage:"paperplane.fill").font(.caption).foregroundStyle(app.theme.accent)}
            Button{app.runInTerminal("clear")}label:{Image(systemName:"trash")}.foregroundStyle(app.theme.fg)
        }.padding(12).background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:20))
    }
    private var tabStrip:some View{
        ScrollView(.horizontal,showsIndicators:false){
            HStack(spacing:6){
                ForEach(app.sessions){s in
                    HStack(spacing:4){
                        Text(s.title).font(.caption.monospaced())
                        if app.sessions.count>1{Button{app.closeSession(s.id)}label:{Image(systemName:"xmark").font(.caption2)}}
                    }
                    .padding(.horizontal,10).padding(.vertical,6)
                    .background(s.id==app.selectedSession ? app.theme.accent : Color.white.opacity(0.14),in:Capsule())
                    .foregroundStyle(s.id==app.selectedSession ? .white : app.theme.fg)
                    .onTapGesture{app.selectedSession=s.id}
                }
                Button{app.newSession()}label:{Image(systemName:"plus").padding(7).background(Color.white.opacity(0.14),in:Circle())}
                    .foregroundStyle(app.theme.fg)
            }
        }
    }
    private var output:some View{
        ScrollViewReader{proxy in
            ScrollView{
                LazyVStack(alignment:.leading,spacing:2){
                    ForEach(session.lines){line in
                        Text(line.text.isEmpty ? " " : line.text)
                            .font(.system(size:app.fontSize,design:.monospaced))
                            .foregroundStyle(color(line.kind))
                            .frame(maxWidth:.infinity,alignment:.leading)
                            .textSelection(.enabled).id(line.id)
                    }
                }.padding(12)
            }
            .background(Color.black.opacity(app.theme == .light ? 0.06 : 0.35),in:RoundedRectangle(cornerRadius:18))
            .onChange(of:session.lines.count){_,_ in if let last=session.lines.last{proxy.scrollTo(last.id,anchor:.bottom)}}
        }
    }
    private var suggestions:some View{
        let items=input.isEmpty ? [] : ShellEngine.completions(input,session.shell)
        return Group{if !items.isEmpty{
            ScrollView(.horizontal,showsIndicators:false){HStack(spacing:6){
                ForEach(items,id:\.self){item in
                    Button(item){
                        var parts=input.split(separator:" ",omittingEmptySubsequences:false).map(String.init)
                        if parts.isEmpty{parts=[item]}else{parts[parts.count-1]=item}
                        input=parts.joined(separator:" ")+(item.hasSuffix("/") ? "" : " ")
                    }.font(.caption.monospaced()).padding(.horizontal,9).padding(.vertical,5)
                    .background(Color.white.opacity(0.14),in:Capsule()).foregroundStyle(app.theme.fg)
                }
            }}
        }}
    }
    private var extraKeys:some View{
        ScrollView(.horizontal,showsIndicators:false){HStack(spacing:6){
            key("Tab"){if let c=ShellEngine.completions(input,session.shell).first{
                var parts=input.split(separator:" ",omittingEmptySubsequences:false).map(String.init)
                if parts.isEmpty{parts=[c]}else{parts[parts.count-1]=c};input=parts.joined(separator:" ")}}
            key("↑"){historyMove(-1)};key("↓"){historyMove(1)}
            key("Ctrl-C"){input="";app.appendLine(.dim,"^C")}
            key("Ctrl-L"){app.runInTerminal("clear")}
            key("|"){input+=" | "};key(">"){input+=" > "};key("~"){input+="~/"}
            key("ls"){input="ls -la"};key("help"){input="help"};key("⌨↓"){hideKeyboard()}
        }}
    }
    private func key(_ title:String,_ action:@escaping()->Void)->some View{
        Button(title,action:action).font(.caption.monospaced().bold())
            .padding(.horizontal,11).padding(.vertical,7)
            .background(Color.white.opacity(0.14),in:RoundedRectangle(cornerRadius:9)).foregroundStyle(app.theme.fg)
    }
    private var inputBar:some View{
        HStack(spacing:8){
            Text(app.askingToken ? "token" : ShellEngine.prompt(session.shell.cwd))
                .font(.system(size:12,design:.monospaced)).foregroundStyle(app.theme.accent).lineLimit(1)
            TextField(app.askingToken ? "токен BotFather" : "команда",text:$input)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .font(.system(size:16,design:.monospaced)).foregroundStyle(app.theme.fg)
                .focused($focused).onSubmit(submit)
            HideKeyboardButton().foregroundStyle(app.theme.fg)
            Button(action:submit){Image(systemName:"arrow.up.circle.fill").font(.title2).foregroundStyle(app.theme.accent)}
        }.padding(.horizontal,12).frame(minHeight:50)
        .background(.ultraThinMaterial,in:Capsule())
    }
    private var editor:some View{
        NavigationStack{
            VStack{
                Text(editPath ?? "").font(.caption.monospaced()).foregroundStyle(.secondary)
                TextEditor(text:$draft).font(.system(size:15,design:.monospaced))
            }.padding()
            .navigationTitle("Редактор").navigationBarTitleDisplayMode(.inline)
            .toolbar{
                ToolbarItem(placement:.cancellationAction){Button("Отмена"){editPath=nil}}
                            ToolbarItem(placement:.keyboard){Button("Убрать клавиатуру"){hideKeyboard()}}
                ToolbarItem(placement:.keyboard){Button("Убрать клавиатуру"){hideKeyboard()}}
                ToolbarItem(placement:.confirmationAction){Button("Сохранить"){
                    if let p=editPath{ _=ShellEngine.writeFile(p,draft);app.appendLine(.success,"Записал \(p)")}
                    editPath=nil
                }}
            }
        }
    }
    private func submit(){
        let raw=input;input=""
        if app.askingToken{
            let token=raw.trimmingCharacters(in:.whitespacesAndNewlines)
            if !token.isEmpty{Task{await app.beginBot(token)}};return
        }
        app.runInTerminal(raw)
    }
    private func historyMove(_ delta:Int){
        let hist=session.shell.history;guard !hist.isEmpty else{return}
        var idx=app.sessions[app.currentIndex].historyIndex ?? hist.count
        idx=min(max(0,idx+delta),hist.count)
        app.sessions[app.currentIndex].historyIndex=idx
        input=idx<hist.count ? hist[idx] : ""
    }
    private func color(_ kind:LineKind)->Color{
        switch kind{case .out:app.theme.fg;case .err:.red;case .dim:app.theme.fg.opacity(0.6);case .accent:app.theme.accent;case .success:.green}
    }
}

struct FilesView:View{
    @EnvironmentObject var app:AppState
    @State private var path=ShellEngine.home
    @State private var editPath:String?
    @State private var draft=""
    @State private var newName=""
    @State private var showNew=false
    @State private var refresh=0
    var body:some View{
        NavigationStack{
            List{
                if path != "/"{
                    Button{path=(path as NSString).deletingLastPathComponent;if path.isEmpty{path="/"}}label:{Label("..",systemImage:"arrow.up.folder")}
                }
                ForEach(ShellEngine.list(path)){e in
                    HStack{
                        Image(systemName:e.isDir ? "folder.fill" : "doc.text").foregroundStyle(app.theme.accent)
                        VStack(alignment:.leading){Text(e.name);Text(e.isDir ? "папка" : "\(e.size) байт").font(.caption).foregroundStyle(.secondary)}
                        Spacer()
                        if !e.isDir{ShareLink(item:ShellEngine.url(e.path)){Image(systemName:"square.and.arrow.up")}}
                    }
                    .contentShape(Rectangle())
                    .onTapGesture{if e.isDir{path=e.path}else{editPath=e.path;draft=ShellEngine.readFile(e.path) ?? ""}}
                    .swipeActions{
                        if ShellEngine.writable(e.path){
                            Button(role:.destructive){try? FileManager.default.removeItem(at:ShellEngine.url(e.path));refresh+=1}label:{Label("Удалить",systemImage:"trash")}
                        }
                    }
                }
            }
            .id(refresh)
            .navigationTitle(path).navigationBarTitleDisplayMode(.inline)
            .toolbar{Button{showNew=true}label:{Image(systemName:"plus")}}
            .alert("Новый файл или папка",isPresented:$showNew){
                TextField("имя или имя/",text:$newName)
                Button("Создать"){
                    let target=path+"/"+newName
                    if newName.hasSuffix("/"){try? FileManager.default.createDirectory(at:ShellEngine.url(target),withIntermediateDirectories:true)}
                    else{_ = ShellEngine.writeFile(target,"")}
                    newName="";refresh+=1
                }
                Button("Отмена",role:.cancel){}
            }
            .sheet(isPresented:Binding(get:{editPath != nil},set:{if !$0{editPath=nil}})){
                NavigationStack{
                    TextEditor(text:$draft).font(.system(size:15,design:.monospaced)).padding()
                        .navigationTitle(editPath ?? "").navigationBarTitleDisplayMode(.inline)
                        .toolbar{
                            ToolbarItem(placement:.cancellationAction){Button("Отмена"){editPath=nil}}
                            ToolbarItem(placement:.keyboard){Button("Убрать клавиатуру"){hideKeyboard()}}
                ToolbarItem(placement:.keyboard){Button("Убрать клавиатуру"){hideKeyboard()}}
                            ToolbarItem(placement:.confirmationAction){Button("Сохранить"){
                                if let p=editPath{_ = ShellEngine.writeFile(p,draft)};editPath=nil}}
                        }
                }
            }
        }
    }
}

struct AIView:View{
    @EnvironmentObject var app:AppState
    @State private var input=""
    @State private var importing=false
    var body:some View{
        NavigationStack{
            VStack(spacing:8){
                ScrollViewReader{proxy in
                    ScrollView{
                        LazyVStack(alignment:.leading,spacing:10){
                            ForEach(app.aiMessages){m in
                                HStack{
                                    if m.role=="user"{Spacer()}
                                    Text(m.text).textSelection(.enabled)
                                        .padding(11)
                                        .background(m.role=="user" ? app.theme.accent : Color.secondary.opacity(0.16),
                                                    in:RoundedRectangle(cornerRadius:16))
                                        .foregroundStyle(m.role=="user" ? .white : .primary)
                                    if m.role != "user"{Spacer()}
                                }.id(m.id)
                            }
                            if app.aiBusy{ProgressView("Агент выполняет задачу…")}
                        }.padding()
                    }
                    .onChange(of:app.aiMessages.count){_,_ in if let last=app.aiMessages.last{proxy.scrollTo(last.id,anchor:.bottom)}}
                }
                if let plan=app.pendingPlan{
                    VStack(alignment:.leading,spacing:6){
                        Text("⚠️ Опасные команды").bold()
                        ForEach(plan.commands,id:\.self){Text($0).font(.caption.monospaced())}
                        HStack{
                            Button("Выполнить",role:.destructive){app.confirmPending()}
                            Button("Отменить"){app.pendingPlan=nil}
                        }
                    }.padding().background(Color.red.opacity(0.12),in:RoundedRectangle(cornerRadius:14)).padding(.horizontal)
                }
                if !app.tasks.isEmpty{
                    List(app.tasks){t in
                        VStack(alignment:.leading,spacing:4){
                            HStack{Text(t.title).lineLimit(1);Spacer();Text(t.status).font(.caption).foregroundStyle(.secondary)}
                            ProgressView(value:Double(t.index),total:Double(max(1,t.commands.count)))
                            HStack{
                                if t.status=="running" || t.status=="queued"{Button("Пауза"){app.pauseTask(t.id)}}
                                if t.status=="paused"{Button("Продолжить"){app.resumeTask(t.id)}}
                                if t.status != "done" && t.status != "cancelled"{Button("Стоп",role:.destructive){app.cancelTask(t.id)}}
                            }.font(.caption)
                        }
                    }.frame(maxHeight:170)
                }
                HStack(spacing:8){
                    Button{importing=true}label:{Image(systemName:"paperclip")}
                    HideKeyboardButton()
                    TextField("Задача обычными словами…",text:$input,axis:.vertical)
                        .lineLimit(1...4).textFieldStyle(.roundedBorder)
                    Button{let t=input;input="";app.sendAI(t)}label:{Image(systemName:"arrow.up.circle.fill").font(.title2)}
                        .disabled(input.trimmingCharacters(in:.whitespaces).isEmpty)
                }.padding(.horizontal).padding(.bottom,6)
            }
            .navigationTitle("Локальный AI-агент").navigationBarTitleDisplayMode(.inline)
            .fileImporter(isPresented:$importing,allowedContentTypes:[.text,.pdf,.image]){result in
                if case .success(let url)=result{importFile(url)}
            }
        }
    }
    private func importFile(_ url:URL){
        let access=url.startAccessingSecurityScopedResource();defer{if access{url.stopAccessingSecurityScopedResource()}}
        let ext=url.pathExtension.lowercased()
        if ext=="pdf",let doc=PDFDocument(url:url){
            let text=(0..<min(doc.pageCount,10)).compactMap{doc.page(at:$0)?.string}.joined(separator:"\n")
            app.sendAI("Проанализируй документ \(url.lastPathComponent): "+String(text.prefix(3000)))
            return
        }
        if ["png","jpg","jpeg","heic"].contains(ext),let data=try? Data(contentsOf:url){
            let handler=VNImageRequestHandler(data:data)
            let req=VNRecognizeTextRequest{request,_ in
                let text=(request.results as? [VNRecognizedTextObservation] ?? []).compactMap{$0.topCandidates(1).first?.string}.joined(separator:"\n")
                DispatchQueue.main.async{app.sendAI("Текст со скриншота: "+String(text.prefix(3000)))}
            }
            req.recognitionLanguages=["ru-RU","en-US"]
            try? handler.perform([req]);return
        }
        if let text=try? String(contentsOf:url,encoding:.utf8){
            app.sendAI("Проанализируй файл \(url.lastPathComponent): "+String(text.prefix(3000)))
        }
    }
}

struct SettingsView:View{
    @EnvironmentObject var app:AppState
    @State private var apiKey=""
    var body:some View{
        NavigationStack{
            Form{
                Section("Тема"){
                    Picker("Тема",selection:$app.theme){ForEach(AppTheme.allCases){t in HStack{Circle().fill(t.accent).frame(width:14,height:14);Text(t.rawValue)}.tag(t)}}
                    HStack{Text("Шрифт");Slider(value:$app.fontSize,in:11...20,step:1);Text("\(Int(app.fontSize))")}
                }
                Section("Локальный AI"){
                    Text("Встроенный агент — локальный планировщик команд, не LLM уровня ChatGPT. Работает офлайн, опасные команды подтверждает.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Разрешить уведомления задач"){BackgroundAgent.requestNotifications()}
                    Button("Запланировать фоновую задачу"){BackgroundAgent.schedule();BackgroundAgent.requestNotifications()}
                    Text("Фон iOS ограничен: BackgroundTasks может отложить работу; состояние очереди сохраняется и возобновляется.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Внешняя модель (необязательно)"){
                    Toggle("Использовать внешнюю модель",isOn:$app.externalEnabled)
                    TextField("Endpoint",text:$app.externalEndpoint).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Модель",text:$app.externalModel).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("API-ключ (Keychain)",text:$apiKey)
                    Button("Сохранить ключ"){Keychain.set(apiKey,"external-key");apiKey=""}
                    Text("По умолчанию выключено. При включении сообщения уходят на указанный endpoint.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Telegram-бот"){
                    if let bot=app.botSession{Text("@\(bot.name) слушает, пока приложение открыто")}
                    Button("Запустить / остановить"){app.runInTerminal(app.botSession==nil ? "bot" : "bot stop")}
                }
                Section("О приложении"){
                    Text("Pocket Ubuntu 2.0").bold()
                    Text("Linux-подобный runtime в песочнице iOS. Не ВМ, не полный Ubuntu, без системного shell. Python/git/apt — lite-поднаборы. Файлы реально хранятся в Documents.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Настройки")
            .onChange(of:app.theme){_,_ in app.save()}
            .onChange(of:app.fontSize){_,_ in app.save()}
            .onChange(of:app.externalEnabled){_,_ in app.save()}
        }
    }
}
