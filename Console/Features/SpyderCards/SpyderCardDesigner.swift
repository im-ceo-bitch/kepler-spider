#if SPYDER_MESSENGER_V2
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor struct SpyderCardDesigner: View {
    typealias C=SpyderCardPolicy
    enum Source:Equatable {case local(UUID),remote(String)}
    enum Mode:String,CaseIterable {case virtual,print,social,nfc
        var title:String {
            switch self{
            case .virtual:return sidText("Карта","Card","Karta")
            case .print:return sidText("Печать","Print","Bosma")
            case .social:return sidText("Соцсети","Social","Ijtimoiy")
            case .nfc:return "NFC"
            }
        }
    }
    private enum Action: String,Identifiable {
        case png,qr,vcard,pdf,printPNG,poster,movie,ndef,copy
        var id:String{rawValue}
        var title:String{
            switch self{
            case .png:return sidText("Поделиться двумя сторонами PNG","Share both sides as PNG","Ikki tomonni PNG ulashish")
            case .qr:return sidText("Экспорт QR","Export QR","QR eksport")
            case .vcard:return sidText("Контакт (.vcf)","Contact (.vcf)","Kontakt (.vcf)")
            case .pdf:return sidText("PDF для типографии","Print-ready PDF","Bosmaxona uchun PDF")
            case .printPNG:return sidText("PNG с вылетами","PNG with bleed","Qirqim zaxirali PNG")
            case .poster:return sidText("Поделиться изображением","Share image","Rasm ulashish")
            case .movie:return sidText("Видео 4 секунды","4-second video","4 soniyali video")
            case .ndef:return sidText("NDEF для записи метки","NDEF for writing a tag","Tegni yozish uchun NDEF")
            case .copy:return sidText("Копировать ссылку","Copy link","Havolani nusxalash")
            }
        }
    }
    private struct Loaded {
        var local:SpaceP.Local?=nil
        var remote:SpaceP.Remote?=nil
        var snapshot:C.Publication?=nil
        var content:SpaceP.Content?=nil
        var photos:[String:Data]=[:]
        var links:[C.Link]=[]
    }
    private enum Mutation:Equatable{case issue(String),revoke(C.Link)
        var isRevoke:Bool{if case .revoke=self{return true};return false}
    }
    let source:Source
    let ticket:SpyderIdentitySessionTicket
    @ObservedObject private var service:SpyderSpacesService
    init(source:Source,ticket:SpyderIdentitySessionTicket,service:SpyderSpacesService?){
        self.source=source;self.ticket=ticket
        _service=ObservedObject(wrappedValue:service ?? SpyderSpacesService())
    }
    @EnvironmentObject private var access:WalletAccess
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var colorScheme
    @State private var value:Loaded?
    @State private var options=C.Options()
    @State private var selectedLink:String?
    @State private var mode:Mode = .virtual
    @State private var back=false
    @State private var preview:UIImage?
    @State private var previewJob:Task<Void,Never>?
    @State private var previewEpoch=UUID()
    @State private var notice=""
    @State private var busy=false
    @State private var stale=false
    @State private var job:Task<Void,Never>?
    @State private var generation=UUID()
    @State private var pending:Action?
    @State private var mutation:Mutation?
    @State private var cardLabel=""
    @State private var export:SpyderCardExport?
    @State private var retainedExport:SpyderCardExport?
    private var local:Bool{if case .local=source{return true};return false}
    private var bound:Bool{access.isCurrentIdentity(ticket,active:true) && (local || service.connected)}
    private var current:Bool{bound && phase == .active}
    private var enabled:Bool{current && !busy && !stale}
    private var target:C.Target? {
        guard let value,let snapshot=value.snapshot else{return nil}
        if let selectedLink {
            guard let link=value.links.first(where:{$0.id==selectedLink && !$0.revoked}) else{return nil}
            return .card(snapshot,link:link)
        }
        return .profile(snapshot)
    }
    private var canExport:Bool{enabled && value?.content != nil && (local || target != nil)}
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                if bound {
                    if let value {
                        Text(value.content?.title ?? value.remote?.title ?? "Spyder Card").font(.title2.bold())
                        Text(local ? sidText("Локальная визитка · без ссылки","Local card · no public link","Mahalliy karta · havolasiz") : sidText("Только опубликованные данные","Published data only","Faqat e’lon qilingan ma’lumotlar")).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                        Picker(sidText("Формат","Format","Format"),selection:$mode){ForEach(Mode.allCases,id:\.self){Text($0.title).tag($0)}}.pickerStyle(.segmented)
                        if mode == .nfc { nfc(value) }
                        else if value.content != nil {
                            designControls(value)
                            previewCard
                            exports
                        } else {
                            Text(sidText("Сначала опубликуй доступное пространство. Черновик не используется для сетевых визиток.","Publish an open space first. Drafts are not used for network cards.","Avval ochiq makonni e’lon qiling. Qoralama tarmoq kartalari uchun ishlatilmaydi.")).foregroundStyle(WalletTheme.secondary)
                        }
                    }
                    Button{refresh()}label:{Label(sidText("Обновить данные","Refresh data","Ma’lumotlarni yangilash"),systemImage:"arrow.clockwise")}.disabled(busy || !current)
                    if busy{ProgressView().frame(maxWidth:.infinity)}
                    if !notice.isEmpty{Text(notice).font(.footnote).foregroundStyle(WalletTheme.secondary)}
                }else{Text(sidText("Сеанс завершён. Вернись в Spyder ID.","Session ended. Return to Spyder ID.","Seans tugadi. Spyder ID ga qayting.")).foregroundStyle(WalletTheme.secondary)}
            }.padding(WalletTheme.pageInset).frame(maxWidth:620).frame(maxWidth:.infinity)
        }.background(WalletTheme.canvas).foregroundStyle(WalletTheme.ink)
        .navigationTitle("Spyder Card").navigationBarTitleDisplayMode(.inline)
        .onAppear{options.systemDark=colorScheme == .dark;if value==nil{refresh()}}
        .onChange(of:options){_,_ in redraw()}
        .onChange(of:colorScheme){_,v in options.systemDark=v == .dark}
        .onChange(of:mode){_,_ in redraw()}
        .onChange(of:back){_,_ in redraw()}
        .onChange(of:selectedLink){_,_ in redraw()}
        .onChange(of:phase){_,next in if next == .background{reset()}else if next == .active && current{if value==nil{refresh()}else if preview==nil{redraw()}}}
        .onChange(of:access.identitySessionEpoch){_,_ in reset()}
        .onChange(of:access.unlocked){_,v in if !v{reset()}}
        .onChange(of:service.connected){_,v in if !v && !local{reset()}}
        .onDisappear{reset()}
        .confirmationDialog(pending?.title ?? "",isPresented:Binding(get:{pending != nil},set:{if !$0{pending=nil}}),titleVisibility:.visible,presenting:pending){ action in
            Button(sidText("Продолжить","Continue","Davom etish")){pending=nil;perform(action)}
            Button(sidText("Отмена","Cancel","Bekor qilish"),role:.cancel){pending=nil}
        }message:{_ in
            Text(local ? sidText("Выбранные видимые контакты и фото будут переданы получателю. Публичная страница не создаётся.","Selected visible contacts and photos will be shared with the recipient. No public page is created.","Tanlangan ko‘rinadigan kontaktlar va rasmlar oluvchiga beriladi. Ochiq sahifa yaratilmaydi.") : sidText("Экспорт использует текущую публикацию. Уже сохранённые получателем файлы нельзя отозвать.","Export uses the current publication. Copies already saved by recipients cannot be revoked.","Eksport joriy e’longa asoslanadi. Saqlangan nusxalarni qaytarib bo‘lmaydi."))
        }
        .confirmationDialog(sidText("Подтвердить действие с NFC?","Confirm NFC action?","NFC amalini tasdiqlaysizmi?"),isPresented:Binding(get:{mutation != nil},set:{if !$0{mutation=nil}}),titleVisibility:.visible,presenting:mutation){ action in
            Button(sidText("Подтвердить","Confirm","Tasdiqlash"),role:action.isRevoke ? .destructive:nil){mutation=nil;change(action)}
            Button(sidText("Отмена","Cancel","Bekor qilish"),role:.cancel){mutation=nil}
        }message:{action in Text(action.isRevoke ? sidText("Ссылка карты перестанет открываться. Отзыв необратим.","The card link will stop resolving. Revocation is irreversible.","Karta havolasi ochilmaydi. Bekor qilish qaytarilmaydi."):sidText("Создаётся отдельная ссылка на опубликованный сайт.","Issue a separate link to the published site.","E’lon qilingan sayt uchun alohida havola yaratiladi."))}
        .sheet(item:$export,onDismiss:{retainedExport?.remove();retainedExport=nil}){ item in
            SpyderCardShareSheet(export:item){item.remove();export=nil;retainedExport=nil}
        }
        .privacySensitive().modifier(SIDPrivacyShield())
        .overlay{if phase != .active{WalletTheme.canvas.ignoresSafeArea()}}
    }
    private func designControls(_ value:Loaded)->some View{
        WalletCard{
            VStack(alignment:.leading,spacing:12){
                Picker(sidText("Дизайн","Design","Dizayn"),selection:$options.theme){
                    ForEach(C.Theme.allCases,id:\.self){Text($0 == .site ? sidText("Как на сайте","Match site","Sayt kabi"):$0.rawValue).tag($0)}
                }
                if value.content?.kind == .business,let sections=value.content?.studio?.sections{
                    Picker(sidText("Владелец карточки","Card person","Karta egasi"),selection:$options.personIndex){
                        Text(sidText("Компания","Company","Kompaniya")).tag(nil as Int?)
                        ForEach(sections.indices.filter{sections[$0].kind == .person},id:\.self){ i in Text(sections[i].title).tag(Optional(i)) }
                    }
                }
                Toggle(sidText("Показывать видимые контакты","Include visible contacts","Ko‘rinadigan kontaktlarni qo‘shish"),isOn:$options.contacts)
                if value.snapshot != nil {
                    Picker(sidText("Ссылка","Link","Havola"),selection:$selectedLink){
                        Text(sidText("Сайт","Website","Sayt")).tag(nil as String?)
                        ForEach(value.links.filter{!$0.revoked}){Text($0.label).tag(Optional($0.id))}
                    }
                }
                if mode == .print {
                    Picker(sidText("Размер","Size","O‘lcham"),selection:$options.paper){
                        Text("NFC · 85.60 × 53.98 mm").tag(C.Paper.nfc)
                        Text("90 × 50 mm").tag(C.Paper.classic)
                        Text("85 × 55 mm").tag(C.Paper.euro)
                    }
                    Text("300 dpi · RGB · 3 mm bleed").font(.caption).foregroundStyle(WalletTheme.secondary)
                }
                if mode == .social{
                    Picker(sidText("Размер","Size","O‘lcham"),selection:$options.social){
                        ForEach(C.Social.allCases,id:\.self){Text("\($0.width) × \($0.height)").tag($0)}
                    }
                }
                if mode != .social{
                    Picker(sidText("Сторона","Side","Tomon"),selection:$back){
                        Text(sidText("Лицевая","Front","Old")).tag(false)
                        Text(sidText("Обратная","Back","Orqa")).tag(true)
                    }.pickerStyle(.segmented)
                }
            }.disabled(!enabled)
        }
    }
    private var previewCard:some View{
        Group{
            if let preview {Image(uiImage:preview).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius:mode == .print ? 0:20)).accessibilityLabel(sidText("Предпросмотр визитки","Card preview","Karta ko‘rinishi"))}
            else{Text(sidText("Предпросмотр недоступен","Preview unavailable","Ko‘rinish mavjud emas")).font(.subheadline).foregroundStyle(WalletTheme.secondary).frame(maxWidth:.infinity,minHeight:100)}
        }
    }
    private var exports:some View{
        WalletCard{
            VStack(alignment:.leading,spacing:9){
                if mode == .virtual{
                    exportButton(.png);exportButton(.vcard)
                    if !local{exportButton(.qr);exportButton(.copy)}
                }else if mode == .print{exportButton(.pdf);exportButton(.printPNG)}
                else if mode == .social{exportButton(.poster);exportButton(.movie)}
            }.disabled(!canExport)
        }
    }
    private func exportButton(_ action:Action)->some View{
        Button{pending=action}label:{Label(action.title,systemImage:"square.and.arrow.up").font(.headline).frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())}.buttonStyle(.plain).foregroundStyle(WalletTheme.accentText)
    }
    private func nfc(_ value:Loaded)->some View{
        WalletCard{
            VStack(alignment:.leading,spacing:14){
                if local{
                    Text(sidText("NFC требует опубликованный сайт и отдельную ссылку карты.","NFC requires a published site and a separate card link.","NFC uchun e’lon qilingan sayt va alohida karta havolasi kerak.")).foregroundStyle(WalletTheme.secondary)
                }else if value.remote?.owner == true{
                    Text("\(value.links.filter{!$0.revoked}.count)/10 · \(value.links.count)/64").font(.caption).foregroundStyle(WalletTheme.secondary)
                    ForEach(value.links){link in
                        VStack(alignment:.leading,spacing:6){
                            HStack{
                                Text(link.label).font(.headline)
                                Spacer()
                                if link.revoked{Text(sidText("Отозвана","Revoked","Bekor qilingan")).font(.caption)}
                                else if selectedLink==link.id{Image(systemName:"checkmark.circle.fill")}
                            }
                            if !link.revoked{
                                Button(sidText("Выбрать карту","Select card","Kartani tanlash")){selectedLink=link.id}.disabled(!enabled || value.snapshot==nil)
                                if service.writable{Button(sidText("Отозвать","Revoke","Bekor qilish"),role:.destructive){mutation = .revoke(link)}.disabled(!enabled)}
                            }
                        }.padding(.vertical,4)
                        Divider()
                    }
                    if value.snapshot != nil,service.writable,C.mayIssue(value.links){
                        TextField(sidText("Название физической карты","Physical card label","Jismoniy karta nomi"),text:$cardLabel).textFieldStyle(.roundedBorder)
                        Button{if let label=C.label(cardLabel){mutation = .issue(label)}}label:{Label(sidText("Выпустить ссылку карты","Issue card link","Karta havolasini chiqarish"),systemImage:"plus").spyderPrimaryButton()}.buttonStyle(.plain).disabled(!enabled || C.label(cardLabel)==nil)
                    }
                    if target?.physical==true{
                        exportButton(.copy).disabled(!canExport)
                        exportButton(.qr).disabled(!canExport)
                        exportButton(.ndef).disabled(!canExport)
                        Text(sidText("NDEF и ссылка предназначены для записи через NFC-приложение. Метку можно скопировать; это не доказательство личности.","NDEF and the link can be written using an NFC app. Tags are copyable; they are not proof of identity.","NDEF va havola NFC ilovasi orqali yoziladi. Tegni nusxalash mumkin; u shaxsni tasdiqlamaydi.")).font(.footnote).foregroundStyle(WalletTheme.secondary)
                    }
                }else{Text(sidText("Управление физическими картами доступно владельцу сайта.","Physical cards are managed by the site owner.","Jismoniy kartalarni sayt egasi boshqaradi.")).foregroundStyle(WalletTheme.secondary)}
            }
        }
    }
    private func reset(){
        generation=UUID();job?.cancel();job=nil;previewEpoch=UUID();previewJob?.cancel();previewJob=nil;busy=false;value=nil;preview=nil;notice="";stale=false;pending=nil;mutation=nil;selectedLink=nil;options.personIndex=nil;cardLabel=""
        // A system share activity already explicitly granted access to its files.
        // Do not remove them while the receiving extension is reading them.
        if export==nil{retainedExport?.remove();retainedExport=nil}
    }
    private func refresh(){
        guard current,!busy else{return}
        generation=UUID();let token=generation;busy=true;stale=true;notice="";previewEpoch=UUID();previewJob?.cancel();previewJob=nil;preview=nil
        job=Task{
            defer{if generation==token{busy=false;job=nil}}
            do{
                let next=try await read(token)
                guard valid(token) else{return}
                value=next;stale=false
                if options.personIndex != nil, (try? C.person(next.content ?? .init(),options:options)) == nil {options.personIndex=nil}
                if let selectedLink,!next.links.contains(where:{$0.id==selectedLink && !$0.revoked}){self.selectedLink=nil}
                if next.content==nil && next.remote?.owner==true{mode = .nfc}
                redraw()
            }catch{if valid(token){value=nil;notice=message(error)}}
        }
    }
    private func valid(_ token:UUID)->Bool{current && token==generation && !Task.isCancelled}
    private func read(_ token:UUID) async throws -> Loaded{
        switch source{
        case .local(let id):
            let store=try SpyderSpaceLocalStore(identity:ticket.identityID)
            guard let row=try store.list().first(where:{$0.id==id && !$0.archived}) else{throw C.Failure.changed}
            return Loaded(local:row,content:row.draft.content.publicProjection,photos:try store.assets(for:row))
        case .remote(let id):
            guard SpyderSpacesService.cardsEnabled,let row=try await service.list().first(where:{$0.id==id}),valid(token) else{throw C.Failure.unavailable}
            let links=row.owner ? try await service.cardLinks(row):[]
            guard valid(token) else{throw C.Failure.unavailable}
            guard row.publicURL != nil else{
                guard row.owner else{throw C.Failure.unpublished}
                return Loaded(remote:row,links:links)
            }
            let reader=SpyderCardPublicationReader()
            let snapshot=try await reader.publication(row,current:{valid(token)})
            let photos=try await reader.photos(snapshot,current:{valid(token)})
            guard let latest=try await service.list().first(where:{$0.id==id}),latest.publication==row.publication,latest.handle==row.handle,latest.slug==row.slug,latest.owner==row.owner,valid(token) else{throw C.Failure.changed}
            return Loaded(remote:latest,snapshot:snapshot,content:snapshot.content,photos:photos,links:links)
        }
    }
    private func artwork()->SpyderCardArtwork?{
        guard let value,let content=value.content,let person=try? C.person(content,options:options),local || target != nil else{return nil}
        let photo=SpyderSpaceImage.preview(person.photo.flatMap{value.photos[$0]},maxPixel:1200)
        guard person.photo==nil || photo != nil else{return nil}
        let labels=SpyderCardRenderLabels(local:sidText("Локальная визитка","Local card","Mahalliy karta"),contact:sidText("Контакты","Contact","Kontakt"),scan:sidText("Открыть сайт","Open site","Saytni ochish"),nfc:sidText("Физическая карта","Physical card","Jismoniy karta"),site:"Spyder ID")
        return SpyderCardArtwork(content:content,person:person,target:target,options:options,photo:photo,labels:labels)
    }
    private func redraw(){
        previewJob?.cancel();previewEpoch=UUID();let token=previewEpoch
        preview=nil
        guard current,!stale,mode != .nfc,let art=artwork() else{return}
        let chosen=mode,side:SpyderCardRenderer.Side=back ? .back:.front
        previewJob=Task{
            let work=Task.detached(priority:.userInitiated){
                try Task.checkCancellation()
                let image:UIImage
                if chosen == .social{image=try SpyderCardRenderer.poster(art)}else{image=try SpyderCardRenderer.card(art,side:side,printMode:chosen == .print)}
                try Task.checkCancellation();return image
            }
            defer{if previewEpoch==token{previewJob=nil}}
            do{
                let image=try await withTaskCancellationHandler(operation:{try await work.value},onCancel:{work.cancel()})
                guard current,!Task.isCancelled,previewEpoch==token,!stale else{return}
                preview=image
            }catch{if current,!Task.isCancelled,previewEpoch==token{notice=message(error)}}
        }
    }
    private func verify(_ old:Loaded,art:SpyderCardArtwork,token:UUID) async throws{
        guard valid(token) else{throw C.Failure.unavailable}
        switch source{
        case .local(let id):
            let records=try SpyderSpaceLocalStore(identity:ticket.identityID).list()
            guard let row=records.first(where:{$0.id==id && !$0.archived}),row==old.local else{throw C.Failure.changed}
        case .remote(let id):
            guard let oldRow=old.remote,let snapshot=old.snapshot,let target=art.target,
                  let row=try await service.list().first(where:{$0.id==id}),row.publicURL != nil,row.publication==oldRow.publication,row.handle==oldRow.handle,row.slug==oldRow.slug,valid(token) else{throw C.Failure.changed}
            let reader=SpyderCardPublicationReader()
            let publicNow=try await reader.publication(row,current:{valid(token)})
            guard publicNow==snapshot else{throw C.Failure.changed}
            if target.physical{
                guard row.owner,let link=try await service.cardLinks(row).first(where:{!$0.revoked && C.Target.card(snapshot,link:$0)==target}) else{throw C.Failure.changed}
                try await reader.resolve(link,expected:snapshot,current:{valid(token)})
            }
        }
        guard valid(token) else{throw C.Failure.unavailable}
    }
    private func perform(_ action:Action){
        guard canExport,let old=value,let art=artwork() else{return}
        let token=generation;busy=true;notice=""
        job=Task{
            var output:SpyderCardExport?
            defer{output?.remove();if generation==token{busy=false;job=nil}}
            do{
                try await verify(old,art:art,token:token)
                if action == .copy{
                    guard let url=art.target?.url,valid(token) else{throw C.Failure.invalid}
                    UIPasteboard.general.setItems([[UTType.plainText.identifier:url.absoluteString]],options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(300)])
                    notice=sidText("Ссылка скопирована","Link copied","Havola nusxalandi");return
                }
                let worker=Task.detached(priority:.userInitiated){try await Self.render(action,art:art)}
                let result=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                output=result.0
                try await verify(old,art:art,token:token)
                guard valid(token) else{return}
                retainedExport=result.0;export=result.0;output=nil
                if result.1{notice=sidText("Видео недоступно, подготовлен PNG.","Video unavailable; PNG prepared instead.","Video mavjud emas; PNG tayyorlandi.")}
            }catch{if valid(token){stale = !local || (error as? C.Failure) == .changed;notice=message(error);if stale{preview=nil}}}
        }
    }
    nonisolated private static func render(_ action:Action,art:SpyderCardArtwork) async throws -> (SpyderCardExport,Bool){
        let directory=try SpyderCardExport.directory()
        var success=false;defer{if !success{try? FileManager.default.removeItem(at:directory)}}
        let prefix=art.target==nil ? "spyder-local-":"spyder-"
        var files:[URL]=[],fallback=false
        func file(_ bytes:Data,_ name:String)throws{files.append(try SpyderCardExport.write(bytes,name:prefix+name,in:directory))}
        func png(_ image:UIImage)throws->Data{guard let bytes=image.pngData() else{throw C.Failure.encoding};return bytes}
        try Task.checkCancellation()
        switch action{
        case .png,.printPNG:
            let printMode=action == .printPNG
            try file(png(SpyderCardRenderer.card(art,side:.front,printMode:printMode)),"front.png")
            try file(png(SpyderCardRenderer.card(art,side:.back,printMode:printMode)),"back.png")
        case .pdf:try file(SpyderCardRenderer.pdf(art),"print.pdf")
        case .vcard:try file(C.vcard(art.person,target:art.target),"contact.vcf")
        case .qr:guard let target=art.target else{throw C.Failure.invalid};try file(png(SpyderCardRenderer.qrImage(target)),"qr.png")
        case .ndef:guard let target=art.target else{throw C.Failure.invalid};try file(C.ndef(target),"card.ndef")
        case .poster:try file(png(SpyderCardRenderer.poster(art)),"social.png")
        case .movie:
            let poster=try SpyderCardRenderer.poster(art)
            let url=directory.appendingPathComponent(prefix+"social.mp4")
            do{try await SpyderCardMovie.write(poster:poster,to:url);files.append(url)}
            catch{try Task.checkCancellation();try? FileManager.default.removeItem(at:url);try file(png(poster),"social.png");fallback=true}
        case .copy:throw C.Failure.invalid
        }
        try Task.checkCancellation();success=true
        return (SpyderCardExport(directory:directory,files:files),fallback)
    }
    private func change(_ action:Mutation){
        guard enabled,let old=value?.remote,old.owner,service.writable else{return}
        let token=generation;busy=true;stale=true;notice=""
        job=Task{
            defer{if generation==token{busy=false;job=nil}}
            do{
                guard let row=try await service.list().first(where:{$0.id==old.id}),row.owner,valid(token) else{throw C.Failure.changed}
                switch action{
                case .issue(let label):
                    guard row.publication==old.publication,row.publicURL != nil,let snapshot=value?.snapshot else{throw C.Failure.changed}
                    let reader=SpyderCardPublicationReader()
                    guard try await reader.publication(row,current:{valid(token)})==snapshot else{throw C.Failure.changed}
                    let link=try await service.issueCard(row,label:label)
                    guard valid(token) else{return};selectedLink=link.id;cardLabel=""
                case .revoke(let link):
                    try await service.revokeCard(row,link:link)
                    guard valid(token) else{return};if selectedLink==link.id{selectedLink=nil}
                }
                let next=try await read(token)
                guard valid(token) else{return}
                value=next;stale=false;redraw()
                notice=sidText("Состояние обновлено","State updated","Holat yangilandi")
            }catch{if valid(token){notice=sidText("Изменение не подтверждено. Обнови список перед повторным действием.","Change not confirmed. Refresh the list before trying again.","O‘zgarish tasdiqlanmadi. Qayta urinishdan oldin ro‘yxatni yangilang.");preview=nil}}
        }
    }
    private func message(_ error:Error)->String{
        if let failure=error as? C.Failure{
            switch failure{
            case .changed,.unpublished:return sidText("Публикация или ссылка изменилась. Обнови данные.","Publication or link changed. Refresh data.","E’lon yoki havola o‘zgardi. Ma’lumotlarni yangilang.")
            case .encoding:return sidText("Не удалось создать файл.","Could not create the file.","Fayl yaratilmadi.")
            default:return sidText("Карточка недоступна. Проверь данные и попробуй ещё раз.","Card unavailable. Check data and try again.","Karta mavjud emas. Ma’lumotlarni tekshiring.")
            }
        }
        return spaceNotice(error)
    }
}
#endif
