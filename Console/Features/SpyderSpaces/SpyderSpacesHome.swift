#if SPYDER_MESSENGER_V2
import SwiftUI

/// Entry from Spyder ID. Only local metadata loads on entering this screen.
/// Website sessions and transfers require an explicit separate action.
@MainActor struct SpyderSpacesHome: View {
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.scenePhase) private var phase
    @State private var ticket: SpyderIdentitySessionTicket?
    @State private var spaces: [SpaceP.Local] = []
    @State private var error = ""
    @State private var loaded = false
    @State private var create = false
    @State private var cloud = false
    @State private var confirm: LocalAction?
    private struct LocalAction: Identifiable {
        enum Kind: Equatable { case archive, restore, delete }
        let id = UUID()
        let record: SpaceP.Local
        let kind: Kind
        var title: String {
            switch kind {
            case .archive: return sidText("Архивировать черновик?", "Archive draft?", "Qoralama arxivlansinmi?")
            case .restore: return sidText("Восстановить черновик?", "Restore draft?", "Qoralama tiklansinmi?")
            case .delete: return sidText("Удалить локальный черновик?", "Delete local draft?", "Mahalliy qoralama o‘chirilsinmi?")
            }
        }
    }
    private var boundSession: Bool { ticket.map{access.isCurrentIdentity($0,active:true)} ?? false }
    private var current: Bool { boundSession && phase == .active }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:20) {
                if boundSession && loaded {
                    HStack(alignment:.center) {
                        VStack(alignment:.leading,spacing:6) {
                            Text(sidText("Твои пространства", "Your spaces", "Makonlaringiz")).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                            Text(sidText("Создай личную страницу или сайт бизнеса.", "Create a personal site or a business page.", "Shaxsiy sahifa yoki biznes saytini yarating."))
                                .font(.subheadline).foregroundStyle(WalletTheme.secondary)
                        }
                        Spacer(minLength:4)
                    }
                    Button { create = true } label:{ Label(sidText("Создать пространство", "Create a space", "Makon yaratish"),systemImage:"plus").spyderPrimaryButton() }
                        .buttonStyle(.plain).disabled(spaces.count >= SpaceP.maxSpaces)
                    if spaces.count >= SpaceP.maxSpaces { Text(sidText("Лимит: 32 пространства, включая архив.", "Limit: 32 spaces including archived drafts.", "Chegara: arxiv bilan 32 makon.")).font(.footnote) }
                    let active = spaces.filter{!$0.archived}
                    if active.isEmpty {
                        WalletCard {
                            VStack(alignment:.leading,spacing:10) {
                                Image(systemName:"rectangle.on.rectangle").font(.title)
                                Text(sidText("Пока нет пространств", "No spaces yet", "Hali makonlar yo‘q")).font(.headline)
                                Text(sidText("Личный, деловой или отдельный профиль для друзей. Все черновики сначала остаются на устройстве.", "Personal, business or a separate profile for friends. Drafts start on this device.", "Shaxsiy, biznes yoki do‘stlar uchun profil. Qoralamalar avval qurilmada saqlanadi."))
                                    .font(.subheadline).foregroundStyle(WalletTheme.secondary)
                            }
                        }
                    }
                    ForEach(active) { record in row(record) }
                    let archived = spaces.filter(\.archived)
                    if !archived.isEmpty {
                        Text(sidText("Архив", "Archive", "Arxiv")).font(.title3.bold())
                        ForEach(archived) { record in row(record) }
                    }
                    Text(sidText("Локальные черновики не синхронизируются автоматически и могут быть потеряны при удалении приложения.", "Local drafts do not sync automatically and may be lost if the app is deleted.", "Mahalliy qoralamalar avtomatik sinxronlanmaydi va ilova o‘chirilsa yo‘qolishi mumkin."))
                        .font(.footnote).foregroundStyle(WalletTheme.secondary)
                    WalletCard {
                        VStack(alignment:.leading,spacing:12) {
                            Label("id.spyder.ac",systemImage:"globe").font(.headline)
                            if SpyderSpacesService.enabled {
                                Text(sidText("Управляй сетевыми сайтами и командой. Перенос локального черновика выполняется только по твоему выбору.", "Manage web sites and team permissions. Transfer a local draft only by explicit choice.", "Veb-saytlar va jamoani boshqaring. Mahalliy qoralama faqat tanlovingiz bilan ko‘chiriladi.")).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                                Button(sidText("Подключить веб-кабинет", "Connect web workspace", "Veb-kabinetni ulash")){ cloud=true }
                                    .buttonStyle(SpyderActionButtonStyle(.secondary))
                            } else {
                                Text(sidText("Сейчас доступна локальная Studio. Публикация и общая команда включатся после проверки единого входа и API сайта.", "Local Studio is available. Publishing and team access require the reviewed unified sign-in and website API.", "Mahalliy Studiya mavjud. E’lon qilish va jamoa uchun yagona kirish va sayt API tekshirilishi kerak.")).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                                Label(sidText("Веб-подключение ещё не включено", "Web connection not enabled", "Veb-ulanish hali yoqilmagan"),systemImage:"clock").font(.footnote).foregroundStyle(WalletTheme.secondary)
                            }
                        }
                    }
                } else if error.isEmpty {
                    WalletCard {
                        VStack(alignment:.leading,spacing:10) {
                            Text(sidText("Локальный ID недоступен", "Local ID unavailable", "Mahalliy ID mavjud emas")).font(.headline)
                            Button(sidText("Обновить", "Refresh", "Yangilash")){reload()}.buttonStyle(SpyderActionButtonStyle(.secondary))
                        }
                    }
                }
                if !error.isEmpty {
                    WalletCard {
                        VStack(alignment:.leading,spacing:10) {
                            Text(error).font(.subheadline)
                            Button(sidText("Обновить", "Refresh", "Yangilash")) { reload() }.buttonStyle(SpyderActionButtonStyle(.secondary))
                        }
                    }
                }
            }.padding(WalletTheme.pageInset).frame(maxWidth:620).frame(maxWidth:.infinity)
        }.background(WalletTheme.canvas).foregroundStyle(WalletTheme.ink)
        .navigationTitle("Spyder Spaces").navigationBarTitleDisplayMode(.inline)
        .onAppear { reload() }
        .onChange(of:access.identitySessionEpoch) { _,_ in clear(); if phase == .active { reload() } }
        .onChange(of:access.unlocked) { _,value in if !value { clear() } }
        .onChange(of:phase) { _,value in if value == .background { clear() } else if value == .active { reload() } }
        .privacySensitive().modifier(SIDPrivacyShield()).overlay { if phase != .active { WalletTheme.canvas.ignoresSafeArea() } }
        .sheet(isPresented:$create) {
            if let ticket {
                SpyderSpaceCreateView(ticket:ticket,remote:false) { slug,content in
                    guard access.isCurrentIdentity(ticket,active:phase == .active) else { throw SpaceP.Failure.denied }
                    _ = try SpyderSpaceLocalStore(identity:ticket.identityID).create(slug:slug,content:content)
                    reload()
                }
            }
        }
        .sheet(isPresented:$cloud) {
            if let ticket,SpyderSpacesService.enabled { SpyderSpacesCloudWorkspace(ticket:ticket) }
        }
        .confirmationDialog(confirm?.title ?? "",isPresented:Binding(get:{confirm != nil},set:{if !$0 { confirm=nil }}),titleVisibility:.visible,presenting:confirm) { action in
            Button(action.kind == .delete ? sidText("Удалить", "Delete", "O‘chirish") : sidText("Подтвердить", "Confirm", "Tasdiqlash"),role:action.kind == .delete ? .destructive : nil) {
                apply(action)
            }
            Button(sidText("Отмена", "Cancel", "Bekor qilish"),role:.cancel) { confirm=nil }
        } message:{ _ in Text(sidText("Изменение относится только к файлам этого устройства, не к сайту.", "This affects this device’s draft only, not a website.", "Amal faqat ushbu qurilmadagi qoralamaga tegishli, saytga emas.")) }
    }
    private func row(_ record:SpaceP.Local) -> some View {
        HStack(spacing:14) {
            if !record.archived,let ticket {
                NavigationLink {
                    SpyderSpaceEditor(title:record.draft.content.title,initial:record.draft,ticket:ticket,remote:false,editable:true,visibilityEditable:true,loadAssets:{
                        guard access.isCurrentIdentity(ticket,active:phase == .active) else { throw SpaceP.Failure.denied }
                        return try SpyderSpaceLocalStore(identity:ticket.identityID).assets(for:record)
                    },saveDraft:{ draft,photos in
                        guard access.isCurrentIdentity(ticket,active:phase == .active) else { throw SpaceP.Failure.denied }
                        _ = try SpyderSpaceLocalStore(identity:ticket.identityID).save(expected:record,draft:draft,staged:photos)
                        reload()
                    })
                } label:{ rowContent(record) }.buttonStyle(.plain)
            } else { rowContent(record) }
            Menu {
                if record.archived {
                    Button(sidText("Восстановить", "Restore", "Tiklash")) { confirm = .init(record:record,kind:.restore) }
                    Button(sidText("Удалить локально", "Delete locally", "Mahalliy o‘chirish"),role:.destructive) { confirm = .init(record:record,kind:.delete) }
                } else { Button(sidText("В архив", "Archive", "Arxivga")) { confirm = .init(record:record,kind:.archive) } }
            } label:{ Image(systemName:"ellipsis").font(.headline).frame(width:44,height:44).background(WalletTheme.canvas,in:Circle()) }
                .accessibilityLabel(sidText("Действия пространства", "Space actions", "Makon amallari"))
        }.padding(16).background(WalletTheme.surface,in:RoundedRectangle(cornerRadius:28,style:.continuous))
    }
    private func rowContent(_ record:SpaceP.Local)->some View {
        HStack(spacing:12) {
            Image(systemName:record.draft.content.kind == .business ? "building.2" : "person.crop.square")
                .font(.title2).frame(width:46,height:46).background(WalletTheme.canvas,in:RoundedRectangle(cornerRadius:19)).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:5) {
                Text(record.draft.content.title).font(.headline).fixedSize(horizontal:false,vertical:true)
                Text("/" + record.slug + " · " + record.draft.content.template.rawValue).font(.caption).foregroundStyle(WalletTheme.secondary)
                Text(record.archived ? sidText("В архиве", "Archived", "Arxivda") : sidText("Локальный черновик", "Local draft", "Mahalliy qoralama")).font(.caption).foregroundStyle(WalletTheme.secondary)
            }.frame(maxWidth:.infinity,minHeight:56,alignment:.leading)
            if !record.archived { Image(systemName:"chevron.right").font(.footnote).foregroundStyle(WalletTheme.secondary).accessibilityHidden(true) }
        }.contentShape(Rectangle())
    }
    private func clear() { ticket=nil; spaces=[]; error=""; loaded=false; create=false; cloud=false; confirm=nil }
    private func reload() {
        guard phase == .active,let next=access.identityTicket,access.isCurrentIdentity(next,active:true) else { clear(); return }
        do {
            let rows = try SpyderSpaceLocalStore(identity:next.identityID).list()
            ticket=next; spaces=rows; loaded=true; error=""
        } catch { ticket=next; spaces=[]; loaded=false; self.error=spaceNotice(error) }
    }
    private func apply(_ action:LocalAction) {
        guard current,let ticket else { return }
        do {
            let store=try SpyderSpaceLocalStore(identity:ticket.identityID)
            switch action.kind {
            case .archive: try store.archive(expected:action.record,archived:true)
            case .restore: try store.archive(expected:action.record,archived:false)
            case .delete: try store.deleteArchived(expected:action.record)
            }
            reload()
        } catch { self.error=spaceNotice(error) }
        confirm=nil
    }
}

@MainActor struct SpyderSpaceCreateView: View {
    let ticket:SpyderIdentitySessionTicket
    let remote:Bool
    let create: (String,SpaceP.Content) async throws -> Void
    @EnvironmentObject private var access:WalletAccess
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var type = "personal"
    @State private var name = ""
    @State private var slug = "personal"
    @State private var template:SpaceP.Template = .pure
    @State private var busy=false
    @State private var notice=""
    @State private var remoteUncertain=false
    @State private var job:Task<Void,Never>?
    private var current:Bool { access.isCurrentIdentity(ticket,active:phase == .active) }
    private var valid:Bool { SpaceP.present(name,max:120) && SpaceP.slug(slug) }
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    Picker(sidText("Назначение", "Purpose", "Maqsad"),selection:$type) {
                        Text(sidText("Личное", "Personal", "Shaxsiy")).tag("personal")
                        Text(sidText("Бизнес", "Business", "Biznes")).tag("business")
                        Text(sidText("Для друзей", "Friends", "Do‘stlar")).tag("friends")
                    }
                    TextField(sidText("Название сайта", "Site title", "Sayt nomi"),text:$name)
                    TextField(sidText("Адрес пространства", "Space slug", "Makon manzili"),text:$slug).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Picker(sidText("Шаблон", "Template", "Andoza"),selection:$template) {
                        ForEach(SpaceP.Template.allCases,id:\.self){Text($0.rawValue).tag($0)}
                    }
                } footer:{ Text(sidText("Адрес: 1–63 латинских букв, цифр или дефис внутри. Друзья — отдельное личное пространство. Сайт не публикуется при создании.", "Slug: 1–63 lowercase Latin letters, digits or internal hyphens. Friends is a separate personal space. Creation does not publish the site.", "Manzil: 1–63 lotin harfi, raqam yoki ichki tire. Do‘stlar alohida shaxsiy makon. Yaratishda sayt e’lon qilinmaydi.")) }
                if remote { Text(sidText("Название и адрес будут сохранены на id.spyder.ac как закрытый черновик.", "Title and slug will be saved to id.spyder.ac as a private draft.", "Nomi va manzili id.spyder.ac saytida yopiq qoralama sifatida saqlanadi.")).font(.footnote) }
                if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(WalletTheme.secondary) }
                if busy { ProgressView() }
            }.disabled(busy || !current)
            .navigationTitle(sidText("Новое пространство", "New space", "Yangi makon")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button(sidText("Отмена","Cancel","Bekor qilish")){ job?.cancel(); dismiss() }.disabled(busy) }
                ToolbarItem(placement:.confirmationAction) { Button(sidText("Создать","Create","Yaratish")){ submit() }.disabled(!valid || !current || busy || remoteUncertain) }
            }
        }.onChange(of:type) { _,value in
            slug=value; template=value == "business" ? .corporate : value == "friends" ? .creator : .pure
        }
        .onChange(of:phase){ _,value in if value == .background { job?.cancel(); dismiss() } }
        .onChange(of:access.identitySessionEpoch){ _,_ in job?.cancel(); dismiss() }
        .onDisappear{job?.cancel()}
        .interactiveDismissDisabled(busy)
        .privacySensitive().modifier(SIDPrivacyShield())
    }
    private func submit(){
        guard current,valid,!busy,!remoteUncertain else{return}; busy=true; notice=""
        let content=SpaceP.Content(title:name.trimmingCharacters(in:.whitespacesAndNewlines),template:template,kind:type == "business" ? .business : .personal)
        let address=slug
        job=Task { @MainActor in
            defer{busy=false;job=nil}
            do{try await create(address,content);guard current,!Task.isCancelled else{return};dismiss()}
            catch{if current,!Task.isCancelled{notice=spaceNotice(error);remoteUncertain=remote}}
        }
    }
}
#endif
