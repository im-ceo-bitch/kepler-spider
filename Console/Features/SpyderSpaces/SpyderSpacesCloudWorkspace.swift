#if SPYDER_MESSENGER_V2
import SwiftUI
import UIKit

/// Sheet-owned service lifetime; child navigation does not recreate the
/// authentication session. No connection on ordinary Spyder ID tab switching.
@MainActor struct SpyderSpacesCloudWorkspace: View {
    let ticket:SpyderIdentitySessionTicket
    @EnvironmentObject private var access:WalletAccess
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @StateObject private var service=SpyderSpacesService()
    @State private var rows:[SpaceP.Remote]=[]
    @State private var locals:[SpaceP.Local]=[]
    @State private var busy=false
    @State private var loaded=false
    @State private var stale=false
    @State private var notice=""
    @State private var create=false
    @State private var importing:SpaceP.Local?
    @State private var job:Task<Void,Never>?
    @State private var generation=UUID()
    private var boundSession:Bool{access.isCurrentIdentity(ticket,active:true)}
    private var current:Bool{boundSession && phase == .active}
    var body:some View {
        NavigationStack {
            List {
                if service.connected && boundSession {
                    Section {
                        Button { refresh() } label:{ Label(sidText("Обновить сайты","Refresh sites","Saytlarni yangilash"),systemImage:"arrow.clockwise").frame(minHeight:44) }.disabled(busy)
                        if loaded && !stale && service.writable {
                            Button { create=true } label:{ Label(sidText("Создать сайт","Create site","Sayt yaratish"),systemImage:"plus").frame(minHeight:44) }.disabled(busy)
                        }
                        if busy{ ProgressView() }
                    }
                    if loaded {
                        Section {
                            if rows.isEmpty { Text(sidText("Пока нет сетевых пространств","No web spaces yet","Hali veb-makonlar yo‘q")).foregroundStyle(WalletTheme.secondary) }
                            ForEach(rows) { row in
                                NavigationLink {
                                    SpyderSpaceRemoteDetail(initial:row,ticket:ticket,onRefresh:{ new in rows=new;loaded=true;stale=false },onUncertain:{ stale=true })
                                        .environmentObject(service)
                                } label: {
                                    VStack(alignment:.leading,spacing:5){
                                        Text(row.title).font(.headline)
                                        Text("@" + row.handle + "/" + row.slug).font(.caption).foregroundStyle(WalletTheme.secondary)
                                        Text(stale ? sidText("Требуется обновление","Refresh required","Yangilash kerak") : remoteStatus(row)).font(.caption).foregroundStyle(WalletTheme.secondary)
                                    }.frame(minHeight:56,alignment:.leading)
                                }.disabled(stale)
                            }
                        } header:{ Text(sidText("Сайты","Sites","Saytlar")) }
                        if service.writable,!stale,!locals.isEmpty {
                            Section {
                                ForEach(locals){ local in
                                    Button { importing=local } label:{
                                        VStack(alignment:.leading,spacing:4){
                                            Text(local.draft.content.title)
                                            Text("/"+local.slug).font(.caption).foregroundStyle(WalletTheme.secondary)
                                        }.frame(minHeight:44,alignment:.leading)
                                    }.disabled(busy)
                                }
                            } header:{ Text(sidText("Перенести локальный черновик","Transfer local draft","Mahalliy qoralamani ko‘chirish")) }
                            footer:{ Text(sidText("Создаётся новый закрытый сайт. Существующие сайты не перезаписываются, а локальный черновик остаётся на устройстве.","Creates a new private site. Existing sites are not overwritten and the local draft remains on this device.","Yangi yopiq sayt yaratiladi. Mavjud saytlar almashtirilmaydi, mahalliy qoralama qurilmada qoladi.")) }
                        }
                    }
                    Button(sidText("Завершить сеанс","End session","Seansni yakunlash"),role:.destructive){reset();service.disconnect()}
                } else {
                    Section {
                        Text(sidText("Вход существующим Spyder ID. Приватные ключи и фраза восстановления не передаются сервису.","Sign in with your existing Spyder ID. Private keys and recovery phrase are never sent to the service.","Mavjud Spyder ID bilan kiring. Maxfiy kalitlar va tiklash iborasi servisga yuborilmaydi."))
                        if service.connecting { ProgressView(sidText("Подтверждаем устройство","Verifying device","Qurilma tasdiqlanmoqda"));Button(sidText("Отмена","Cancel","Bekor qilish")){service.clear()} }
                        else { Button(sidText("Подключиться","Connect","Ulanish")){ service.connect(wallet:access) }.disabled(!current || !SpyderSpacesService.enabled) }
                    }
                }
                if !service.notice.isEmpty { Text(service.notice).font(.footnote).foregroundStyle(WalletTheme.secondary) }
                if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(WalletTheme.secondary) }
            }.navigationTitle("id.spyder.ac").navigationBarTitleDisplayMode(.inline)
            .toolbar{ToolbarItem(placement:.cancellationAction){Button(sidText("Закрыть","Close","Yopish")){reset();service.clear();dismiss()}}}
            .sheet(isPresented:$create){
                SpyderSpaceCreateView(ticket:ticket,remote:true){slug,content in
                    do {
                        _ = try await service.create(slug:slug,content:content)
                        guard current else{throw SpaceP.Failure.denied}
                        refresh()
                    } catch { stale=true; throw error }
                }
            }
            .confirmationDialog(sidText("Отправить черновик на сервер?","Send draft to server?","Qoralama serverga yuborilsinmi?"),isPresented:Binding(get:{importing != nil},set:{if !$0{importing=nil}}),titleVisibility:.visible,presenting:importing){ local in
                Button(sidText("Создать закрытый сайт","Create private site","Yopiq sayt yaratish")){ transfer(local) }
                Button(sidText("Отмена","Cancel","Bekor qilish"),role:.cancel){}
            } message:{ _ in Text(sidText("Все поля и фотографии, включая скрытые поля, будут переданы id.spyder.ac. Ничего не публикуется автоматически. При сбое проверь список сайтов перед повтором.","All fields and photographs, including hidden fields, will be sent to id.spyder.ac. Nothing is automatically published. If interrupted, check the site list before retrying.","Barcha maydonlar va rasmlar, jumladan yashirinlari, id.spyder.ac saytiga yuboriladi. Hech narsa avtomatik e’lon qilinmaydi. Uzilish bo‘lsa, qayta urinishdan oldin ro‘yxatni tekshiring.")) }
        }
        .onAppear{service.updatePhase(phase)}
        .onChange(of:service.connected){_,connected in if connected {if current{refresh()}} else{reset()}}
        .onChange(of:access.identitySessionEpoch){_,_ in reset();service.clear();dismiss()}
        .onChange(of:access.unlocked){_,value in if !value{reset();service.clear();dismiss()}}
        .onChange(of:phase){_,value in service.updatePhase(value);if value == .background{reset();dismiss()}else if value == .active,service.connected,!loaded,!busy{refresh()} }
        .onDisappear{reset();service.clear()}
        .privacySensitive().modifier(SIDPrivacyShield()).overlay{if phase != .active{WalletTheme.canvas.ignoresSafeArea()}}
    }
    private func reset(){ generation=UUID();job?.cancel();job=nil;rows=[];locals=[];loaded=false;stale=false;busy=false;create=false;importing=nil;notice="" }
    private func refresh(){
        guard current,service.connected,!busy else{return}
        let attempt=UUID();generation=attempt;busy=true;notice=""
        job=Task{@MainActor in
            defer{if generation == attempt{busy=false;job=nil}}
            do{
                let result=try await service.list()
                guard current,generation == attempt,!Task.isCancelled else{return}
                rows=result;loaded=true;stale=false
                do{locals=try SpyderSpaceLocalStore(identity:ticket.identityID).list().filter{!$0.archived}}
                catch{locals=[];notice=spaceNotice(error)}
            }catch{if current,generation == attempt{rows=[];loaded=false;notice=spaceNotice(error)}}
        }
    }
    private func transfer(_ local:SpaceP.Local){
        guard current,service.writable,loaded,!stale,!busy else{return}
        importing=nil;busy=true;notice="";let attempt=UUID();generation=attempt
        job=Task{@MainActor in
            defer{if generation == attempt{busy=false;job=nil}}
            do{
                let assets=try SpyderSpaceLocalStore(identity:ticket.identityID).assets(for:local)
                _ = try await service.importDraft(local,assets:assets)
                let result=try await service.list()
                guard current,generation == attempt,!Task.isCancelled else{return}
                rows=result;loaded=true;stale=false
                notice=sidText("Закрытый черновик сохранён на сервере. Локальная копия сохранена.","Private draft saved to the server. Local copy retained.","Yopiq qoralama serverda saqlandi. Mahalliy nusxa saqlandi.")
            }catch{
                guard current,generation == attempt else{return}
                rows=[];loaded=false
                notice=sidText("Перенос не подтверждён. Закрытый черновик мог быть создан; обнови список. Локальная копия не изменена.","Transfer not confirmed. A private draft may have been created; refresh the list. The local copy is unchanged.","Ko‘chirish tasdiqlanmadi. Yopiq qoralama yaratilgan bo‘lishi mumkin; ro‘yxatni yangilang. Mahalliy nusxa o‘zgarmadi.")
            }
        }
    }
}

private func remoteStatus(_ row:SpaceP.Remote)->String{
    if row.archived == true{return sidText("В архиве","Archived","Arxivda")}
    if let p=row.publication{
        let value=p.visibility == .private ? sidText("Закрытая версия","Private snapshot","Yopiq versiya") : sidText("Опубликовано","Published","E’lon qilingan") + " · " + spaceVisibilityTitle(p.visibility)
        return p.version == row.version ? value : value + " · " + sidText("Есть новый черновик","Newer draft","Yangi qoralama")
    }
    return sidText("Не опубликовано","Not published","E’lon qilinmagan")
}

@MainActor private struct SpyderSpaceRemoteDetail:View{
    let initial:SpaceP.Remote
    let ticket:SpyderIdentitySessionTicket
    let onRefresh:([SpaceP.Remote])->Void
    let onUncertain:()->Void
    @EnvironmentObject private var service:SpyderSpacesService
    @EnvironmentObject private var access:WalletAccess
    @Environment(\.scenePhase) private var phase
    @State private var record:SpaceP.Remote?
    @State private var initialized=false
    @State private var needsRefresh=false
    @State private var busy=false
    @State private var notice=""
    @State private var review=false
    @State private var confirm:SpyderSpacesService.Operation?
    @State private var task:Task<Void,Never>?
    private var boundSession:Bool{access.isCurrentIdentity(ticket,active:true) && service.connected}
    private var current:Bool{boundSession && phase == .active}
    var body:some View{
        List{
            if let row=record,boundSession{
                Section {
                    VStack(alignment:.leading,spacing:7){
                        Text(row.title).font(.title2.bold())
                        Text("@"+row.handle+"/"+row.slug).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                        Text(needsRefresh ? sidText("Требуется обновление","Refresh required","Yangilash kerak") : remoteStatus(row)).font(.footnote).foregroundStyle(WalletTheme.secondary)
                        Text(sidText("Версия черновика","Draft version","Qoralama versiyasi")+" \(row.version)").font(.caption).foregroundStyle(WalletTheme.secondary)
                    }.padding(.vertical,6)
                    if !needsRefresh,SpyderSpacesService.cardsEnabled,(row.owner || row.publicURL != nil) {
                        NavigationLink { SpyderCardDesigner(source:.remote(row.id),ticket:ticket,service:service) } label:{Label("Spyder Card",systemImage:"person.crop.rectangle")}
                    }
                    if !needsRefresh,let url=row.publicURL {
                        ShareLink(item:url){Label(sidText("Поделиться опубликованным сайтом","Share published site","E’lon qilingan saytni ulashish"),systemImage:"square.and.arrow.up")}
                        Link(destination:url){Label(sidText("Открыть опубликованный сайт","Open published site","E’lon qilingan saytni ochish"),systemImage:"safari")}
                    }
                }
                if row.archived != true {
                    Section {
                        NavigationLink {
                            SpyderSpaceEditor(title:row.title,initial:row.draft,ticket:ticket,remote:true,editable:row.canEdit && service.writable,visibilityEditable:row.canPublish,loadAssets:{try await service.loadAssets(row)},saveDraft:{draft,assets in
                                guard current else{throw SpaceP.Failure.denied}
                                do{
                                    let updated=try await service.save(row,draft:draft,staged:assets)
                                    guard current,!Task.isCancelled else{throw SpaceP.Failure.denied}
                                    record=updated
                                    do{let rows=try await service.list();guard current else{throw SpaceP.Failure.denied};onRefresh(rows)}
                                    catch{onUncertain()}
                                }catch{needsRefresh=true;onUncertain();throw error}
                            })
                        } label:{Label(row.canEdit && service.writable ? sidText("Редактировать Studio","Edit Studio","Studiyani tahrirlash") : sidText("Читать черновик","View draft","Qoralamani ko‘rish"),systemImage:"pencil.and.outline")}.disabled(needsRefresh)
                        if !needsRefresh,row.canPublish && service.writable {
                            Button{review=true}label:{Label(sidText("Проверить и опубликовать","Review & publish","Tekshirish va e’lon qilish"),systemImage:"globe")}
                            if row.publication != nil { Button(sidText("Снять с публикации","Unpublish","E’lonni olib tashlash"),role:.destructive){confirm = .unpublish} }
                        }
                        if !needsRefresh,row.owner{
                            NavigationLink { SpyderSpaceMembersView(row:row,ticket:ticket).environmentObject(service) } label:{Label(sidText("Доступ команды","Team access","Jamoa ruxsatlari"),systemImage:"person.2")}
                        }
                    }
                }
                if !needsRefresh,row.owner && !row.isDefault && service.writable{
                    Section {
                        Button(row.archived == true ? sidText("Восстановить","Restore","Tiklash") : sidText("Архивировать","Archive","Arxivlash"),role:row.archived == true ? nil : .destructive){confirm=row.archived == true ? .restore:.archive}
                    }
                }
            }
            Section{
                Button{refresh()}label:{Label(sidText("Обновить состояние","Refresh state","Holatni yangilash"),systemImage:"arrow.clockwise")}.disabled(busy || !current)
                if busy{ProgressView()}
                if !notice.isEmpty{Text(notice).font(.footnote).foregroundStyle(WalletTheme.secondary)}
            }
        }.disabled(busy || !current)
        .navigationTitle(sidText("Сайт","Site","Sayt")).navigationBarTitleDisplayMode(.inline)
        .onAppear{if !initialized && current{initialized=true;record=initial}}
        .onChange(of:service.connected){_,value in if !value{task?.cancel();record=nil;review=false;confirm=nil}}
        .onChange(of:phase){_,value in if value == .background{task?.cancel();record=nil;review=false;confirm=nil}}
        .sheet(isPresented:$review){
            if let row=record {
                SpyderSpacePublishReview(row:row,ticket:ticket) { review=false;mutate(row,.publish) }.environmentObject(service)
            }
        }
        .confirmationDialog(sidText("Подтвердить изменение сайта?","Confirm site change?","Sayt o‘zgarishi tasdiqlansinmi?"),isPresented:Binding(get:{confirm != nil},set:{if !$0{confirm=nil}}),titleVisibility:.visible,presenting:confirm){operation in
            Button(sidText("Подтвердить","Confirm","Tasdiqlash"),role:operation == .restore ? nil:.destructive){if let row=record{mutate(row,operation)}}
            Button(sidText("Отмена","Cancel","Bekor qilish"),role:.cancel){}
        }message:{operation in
            Text(operation == .restore ? sidText("Вернётся закрытый черновик; публикация не восстановится автоматически.","Restores a private draft; publication is not restored automatically.","Yopiq qoralama tiklanadi; e’lon avtomatik tiklanmaydi.") : sidText("Сайт станет недоступен посетителям после подтверждения сервером. Уже сохранённые посетителями копии не удаляются.","The site becomes unavailable after server confirmation. Copies already saved by visitors are not removed.","Server tasdiqlasa, sayt tashrifchilarga yopiladi. Avval saqlangan nusxalar o‘chmaydi."))
        }
    }
    private func refresh(){
        guard current,!busy else{return};busy=true;notice=""
        task=Task{@MainActor in
            defer{busy=false;task=nil}
            do{let rows=try await service.list();guard current,!Task.isCancelled else{return};record=rows.first{$0.id==initial.id};needsRefresh=false;onRefresh(rows);if record==nil{notice=sidText("Доступ больше не найден","Access no longer found","Kirish topilmadi")}}
            catch{if current{record=nil;notice=spaceNotice(error);onUncertain()}}
        }
    }
    private func mutate(_ row:SpaceP.Remote,_ operation:SpyderSpacesService.Operation){
        guard current,!busy,record==row else{return}
        confirm=nil;needsRefresh=true;busy=true;notice="";onUncertain()
        task=Task{@MainActor in
            defer{busy=false;task=nil}
            do{try await service.mutate(row,operation:operation);let rows=try await service.list();guard current,!Task.isCancelled else{return};record=rows.first{$0.id==row.id};needsRefresh=false;onRefresh(rows)}
            catch{if current{notice=spaceNotice(error);record=nil}}
        }
    }
}

@MainActor private struct SpyderSpacePublishReview:View{
    let row:SpaceP.Remote
    let ticket:SpyderIdentitySessionTicket
    let publish:()->Void
    @EnvironmentObject private var service:SpyderSpacesService
    @EnvironmentObject private var access:WalletAccess
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var images:[String:UIImage]=[:]
    @State private var loaded=false
    @State private var notice=""
    @State private var checked=false
    private var current:Bool{access.isCurrentIdentity(ticket,active:phase == .active) && service.connected && service.writable}
    var body:some View{
        NavigationStack{
            ScrollView{
                VStack(alignment:.leading,spacing:18){
                    Text(spaceVisibilityTitle(row.visibility)).font(.title2.bold())
                    Text(row.visibility == .unlisted ? sidText("Любой, кто знает или угадает ссылку, сможет увидеть эти данные.","Anyone who knows or guesses the link can view these details.","Havolani bilgan yoki topgan har kim ma’lumotlarni ko‘ra oladi.") : row.visibility == .public ? sidText("Эти данные смогут увидеть все посетители сайта.","All visitors will be able to view these details.","Barcha tashrifchilar ma’lumotlarni ko‘ra oladi.") : sidText("Закрытая версия недоступна посетителям. Предыдущая открытая публикация будет заменена.","A private snapshot is unavailable to visitors. It replaces the previous open publication.","Yopiq versiya tashrifchilarga ko‘rinmaydi. Oldingi ochiq e’lon almashtiriladi."))
                    Text(sidText("Проверь контакты сотрудников и фотографии. Скрытие основных контактов не скрывает отдельные секции.","Review staff contacts and photographs. Hiding main contacts does not hide individual sections.","Xodimlarning kontaktlari va rasmlarini tekshiring. Asosiy kontaktlarni yashirish alohida bo‘limlarni yashirmaydi.")).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                    if loaded {
                        SpyderSpacePreview(content:row.content,images:images)
                        Toggle(sidText("Я проверил содержимое и доступ","I reviewed content and visibility","Mazmun va ko‘rinishni tekshirdim"),isOn:$checked)
                        Button(row.visibility == .private ? sidText("Применить закрытую версию","Apply private snapshot","Yopiq versiyani qo‘llash") : sidText("Опубликовать версию","Publish version","Versiyani e’lon qilish")){guard current,checked else{return};publish()}.buttonStyle(SpyderActionButtonStyle()).disabled(!checked || !current)
                    }else if notice.isEmpty{ProgressView()}else{Text(notice)}
                }.padding(20).frame(maxWidth:620).frame(maxWidth:.infinity)
            }.navigationTitle(sidText("Проверка публикации","Publication review","E’lonni tekshirish")).navigationBarTitleDisplayMode(.inline)
                .toolbar{ToolbarItem(placement:.cancellationAction){Button(sidText("Отмена","Cancel","Bekor qilish")){dismiss()}}}
        }.task{
            do{let assets=try await service.loadAssets(row);guard current,!Task.isCancelled else{return};var result:[String:UIImage]=[:]
                for(key,data)in assets{guard let image=SpyderSpaceImage.preview(data)else{throw SpaceP.Failure.invalid};result[key]=image}
                images=result;loaded=true
            }catch{if current{notice=spaceNotice(error)}}
        }.onChange(of:phase){_,value in if value == .background{images=[:];checked=false;dismiss()}}
        .onChange(of:service.connected){_,value in if !value{dismiss()}}
        .privacySensitive().modifier(SIDPrivacyShield())
    }
}

@MainActor private struct SpyderSpaceMembersView:View{
    let row:SpaceP.Remote
    let ticket:SpyderIdentitySessionTicket
    @EnvironmentObject private var service:SpyderSpacesService
    @EnvironmentObject private var access:WalletAccess
    @Environment(\.scenePhase)private var phase
    @State private var members:[SpaceP.Member]=[]
    @State private var handle=""
    @State private var edit=false
    @State private var publish=false
    @State private var loaded=false
    @State private var busy=false
    @State private var notice=""
    @State private var confirmGrant=false
    @State private var revoke:SpaceP.Member?
    @State private var task:Task<Void,Never>?
    private var current:Bool{access.isCurrentIdentity(ticket,active:phase == .active) && service.connected && row.owner}
    var body:some View{
        Form{
            if loaded && current{
                Section{
                    if members.isEmpty{Text(sidText("Нет дополнительных участников","No additional members","Qo‘shimcha a’zolar yo‘q")).foregroundStyle(WalletTheme.secondary)}
                    ForEach(members){ member in
                        VStack(alignment:.leading,spacing:6){
                            Text("@"+member.handle).font(.headline)
                            Text(sidText("Чтение черновика","Read draft","Qoralamani o‘qish")).font(.caption)
                            if member.permissions.contains("edit"){Text(sidText("Редактирование","Edit","Tahrirlash")).font(.caption)}
                            if member.permissions.contains("publish"){Text(sidText("Публикация","Publish","E’lon qilish")).font(.caption)}
                            if service.writable{
                                Button(sidText("Изменить права","Change permissions","Ruxsatlarni o‘zgartirish")){handle=member.handle;edit=member.permissions.contains("edit");publish=member.permissions.contains("publish")}
                                Button(sidText("Отозвать доступ","Revoke access","Kirishni bekor qilish"),role:.destructive){revoke=member}
                            }
                        }.padding(.vertical,5)
                    }
                }header:{Text(sidText("Участники","Members","A’zolar"))}
                if service.writable{
                    Section{
                        TextField(sidText("Имя участника без @","Member handle without @","A’zo nomi @ siz"),text:$handle).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Toggle(sidText("Редактирование","Edit","Tahrirlash"),isOn:$edit)
                        Toggle(sidText("Публикация","Publish","E’lon qilish"),isOn:$publish)
                        Button(sidText("Установить доступ","Set permissions","Ruxsat berish")){confirmGrant=true}.disabled(!SpaceP.handle(handle) || handle==row.handle)
                    }footer:{Text(sidText("Любой участник получает чтение черновика. Права проверяются сервером на каждом запросе; публичная должность не связана с доступом.","Every member receives draft read access. The server checks permissions on each request; a public role does not grant access.","Har bir a’zo qoralamani o‘qiy oladi. Server har so‘rovda ruxsatni tekshiradi; ommaviy lavozim kirish huquqi emas."))}
                }
            }
            Section{
                Button(sidText("Обновить","Refresh","Yangilash")){run(nil)}.disabled(!current)
                if busy{ProgressView()}
                if !notice.isEmpty{Text(notice).font(.footnote).foregroundStyle(WalletTheme.secondary)}
            }
        }.disabled(busy || !current).navigationTitle(sidText("Доступ команды","Team access","Jamoa ruxsatlari"))
        .task{if !loaded{run(nil)}}
        .onDisappear{task?.cancel();members=[];loaded=false}
        .onChange(of:service.connected){_,value in if !value{task?.cancel();members=[];loaded=false}}
        .confirmationDialog(sidText("Предоставить доступ к черновику?","Grant draft access?","Qoralamaga ruxsat berilsinmi?"),isPresented:$confirmGrant,titleVisibility:.visible){
            Button(sidText("Подтвердить","Confirm","Tasdiqlash")){let h=handle,e=edit,p=publish;run{try await service.grantMember(row,handle:h,edit:e,publish:p)}}
            Button(sidText("Отмена","Cancel","Bekor qilish"),role:.cancel){}
        }message:{Text(sidText("Участник сможет видеть и скрытые поля черновика, а при выбранном разрешении — редактировать или публиковать сайт.","The member can view hidden draft fields and, if permitted, edit or publish the site.","A’zo yashirin qoralama maydonlarini ko‘ra oladi, ruxsat berilsa saytni tahrirlaydi yoki e’lon qiladi."))}
        .confirmationDialog(sidText("Отозвать доступ?","Revoke access?","Kirish bekor qilinsinmi?"),isPresented:Binding(get:{revoke != nil},set:{if !$0{revoke=nil}}),titleVisibility:.visible,presenting:revoke){member in
            Button(sidText("Отозвать","Revoke","Bekor qilish"),role:.destructive){run{try await service.revokeMember(row,handle:member.handle)}}
            Button(sidText("Отмена","Cancel","Bekor qilish"),role:.cancel){}
        }
    }
    private func run(_ operation:(() async throws->Void)?){
        guard current,!busy else{return};busy=true;notice=""
        task=Task{@MainActor in
            defer{busy=false;task=nil}
            do{if let operation{try await operation()};let result=try await service.members(row);guard current,!Task.isCancelled else{return};members=result;loaded=true}
            catch{if current{members=[];loaded=false;notice=spaceNotice(error)}}
        }
    }
}
#endif
