#if SPYDER_MESSENGER_V2
import SwiftUI
import UniformTypeIdentifiers

@MainActor struct SpyderSignatureNetworkPage:View{
    typealias P=SignatureP
    private enum Mode:String,CaseIterable{case sign,request}
    private enum Operation:Equatable{
        case sign,request,revoke(P.PrivateReceipt),close(P.SigningRequest)
        var destructive:Bool{switch self{case .revoke,.close:return true;default:return false}}
    }
    let ticket:SpyderIdentitySessionTicket
    @EnvironmentObject private var access:WalletAccess
    @Environment(\.scenePhase) private var phase
    @StateObject private var service=SpyderSignatureService()
    @State private var context:P.Context?
    @State private var receipts:[P.PrivateReceipt]=[]
    @State private var requests:[P.SigningRequest]=[]
    @State private var mode:Mode = .sign
    @State private var selectedBusiness:String?
    @State private var selectedRequest:P.SigningRequest?
    @State private var fingerprint:P.Fingerprint?
    @State private var label=""
    @State private var recipient=""
    @State private var importing=false
    @State private var confirmation:Operation?
    @State private var busy=false
    @State private var stale=true
    @State private var notice=""
    @State private var generation=UUID()
    @State private var job:Task<Void,Never>?
    @State private var exported:SpyderCardExport?
    @State private var retained:SpyderCardExport?
    private var bound:Bool{access.isCurrentIdentity(ticket,active:true)}
    private var current:Bool{bound && phase == .active}
    private var editable:Bool{current && service.connected && service.writable && !stale && !busy}
    private func valid(_ token:UUID)->Bool{bound && phase != .background && service.connected && generation==token && !Task.isCancelled}
    private var selected:P.Business?{context?.businesses.first(where:{$0.spaceId==selectedBusiness})}
    private var canSubmit:Bool{
        guard editable,let context,let fingerprint,P.label(label) != nil else{return false}
        if mode == .request{return SpyderSpacePolicy.handle(recipient) && recipient != context.handle}
        guard selectedBusiness==nil || selected != nil else{return false}
        return selectedRequest.map{$0.maySign(handle:context.handle,fingerprint:fingerprint,now:P.now())} ?? true
    }
    var body:some View{
        ScrollView{
            VStack(alignment:.leading,spacing:20){
                if bound{
                    WalletCard{
                        VStack(alignment:.leading,spacing:12){
                            Text(sidText("Сетевые печати","Network seals","Tarmoq muhrlari")).font(.title2.bold())
                            Text(sidText("Личные и корпоративные записи сервиса. Хеш и публичный ключ доступны по ссылке; оригинал не загружается.","Personal and business service receipts. The hash and public key are accessible by link; the original is not uploaded.","Shaxsiy va biznes yozuvlari. Xesh va ochiq kalit havolada; asl fayl yuklanmaydi.")).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                            if service.connected{
                                if let context{Text("@"+context.handle).font(.headline)}
                                Button{service.disconnect();resetData()}label:{Label(sidText("Отключиться","Disconnect","Uzish"),systemImage:"rectangle.portrait.and.arrow.right")}.disabled(service.connecting || busy)
                                Button{refresh()}label:{Label(sidText("Обновить записи","Refresh records","Yozuvlarni yangilash"),systemImage:"arrow.clockwise")}.disabled(!current || busy)
                                if stale{Text(sidText("Требуется обновление перед новым действием.","Refresh required before another action.","Yangi amaldan oldin yangilash kerak.")).font(.footnote).foregroundStyle(WalletTheme.secondary)}
                            }else if SpyderSignatureService.enabled{
                                Button{service.connect(wallet:access)}label:{Text(sidText("Подключить Spyder ID","Connect Spyder ID","Spyder ID ni ulash")).spyderPrimaryButton()}.buttonStyle(.plain).disabled(!current || service.connecting)
                            }else{Text(sidText("Шлюз отключён.","Gateway disabled.","Shlyuz o‘chirilgan.")).foregroundStyle(WalletTheme.secondary)}
                            if service.connecting || busy{ProgressView()}
                            if !service.notice.isEmpty{Text(service.notice).font(.footnote).foregroundStyle(WalletTheme.secondary)}
                            if !notice.isEmpty{Text(notice).font(.footnote).foregroundStyle(WalletTheme.secondary)}
                        }
                    }
                    if service.connected,let context{
                        composer(context)
                        Text(sidText("Подписи","Signatures","Imzolar")).font(.title3.bold())
                        if receipts.isEmpty{Text(sidText("Нет выпущенных подписей.","No issued signatures.","Chiqarilgan imzolar yo‘q.")).foregroundStyle(WalletTheme.secondary)}
                        ForEach(receipts){record in receiptRow(record)}
                        Text(sidText("Запросы подписи","Signing requests","Imzo so‘rovlari")).font(.title3.bold())
                        if requests.isEmpty{Text(sidText("Запросов пока нет.","No requests yet.","Hali so‘rovlar yo‘q.")).foregroundStyle(WalletTheme.secondary)}
                        ForEach(requests){request in requestRow(request,context:context)}
                    }
                }
            }.padding(WalletTheme.pageInset).frame(maxWidth:620).frame(maxWidth:.infinity)
        }.background(WalletTheme.canvas).foregroundStyle(WalletTheme.ink).navigationTitle("Signature").navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented:$importing,allowedContentTypes:[.item],allowsMultipleSelection:false){result in
            guard editable else{return};do{if let url=try result.get().first{read(url)}}catch{notice=signatureMessage(error)}
        }
        .confirmationDialog(sidText("Подтвердить действие?","Confirm action?","Amalni tasdiqlaysizmi?"),isPresented:Binding(get:{confirmation != nil},set:{if !$0{confirmation=nil}}),titleVisibility:.visible,presenting:confirmation){operation in
            Button(sidText("Подтвердить","Confirm","Tasdiqlash"),role:operation.destructive ? .destructive:nil){confirmation=nil;perform(operation)}
            Button(sidText("Отмена","Cancel","Bekor qilish"),role:.cancel){confirmation=nil}
        }message:{operation in Text(operation.destructive ? sidText("Отзыв печати необратим, закрытый запрос нельзя завершить. Уже переданные копии не удаляются.","Revocation is irreversible; closed requests cannot be completed. Copies already shared are not deleted.","Bekor qilish qaytarilmaydi; yopilgan so‘rov tugallanmaydi. Ulashilgan nusxalar o‘chirilmaydi."):sidText("На сервер уйдут хеш, размер, название и необходимые данные аккаунта. Хеш может раскрыть угадываемое содержимое. Оригинал не отправляется.","The hash, size, label and necessary account data go to the server. A hash may expose guessable content. The original is not sent.","Xesh, hajm, nom va hisob ma’lumotlari serverga yuboriladi. Xesh taxmin qilinadigan mazmunni ochishi mumkin. Asl fayl yuborilmaydi."))}
        .sheet(item:$exported,onDismiss:{retained?.remove();retained=nil}){item in SpyderCardShareSheet(export:item){item.remove();exported=nil;retained=nil}}
        .onAppear{service.updatePhase(phase)}
        .onChange(of:phase){_,v in service.updatePhase(v);if v == .background{resetData()}else if v == .active && service.connected && stale && !busy{refresh()}}
        .onChange(of:service.connected){_,value in if value{refresh()}else{resetData()}}
        .onChange(of:access.identitySessionEpoch){_,_ in service.clear();resetData()}
        .onChange(of:access.unlocked){_,v in if !v{service.clear();resetData()}}
        .onChange(of:mode){_,v in if v == .request{selectedRequest=nil;selectedBusiness=nil}}
        .onDisappear{service.clear();resetData()}
        .privacySensitive().modifier(SIDPrivacyShield()).overlay{if phase != .active{WalletTheme.canvas.ignoresSafeArea()}}
    }
    private func composer(_ context:P.Context)->some View{
        WalletCard{
            VStack(alignment:.leading,spacing:12){
                Picker(sidText("Действие","Action","Amal"),selection:$mode){
                    Text(sidText("Подписать","Sign","Imzolash")).tag(Mode.sign)
                    Text(sidText("Запросить","Request","So‘rash")).tag(Mode.request)
                }.pickerStyle(.segmented)
                if mode == .sign{
                    Picker(sidText("От имени","Sign as","Nomidan"),selection:$selectedBusiness){
                        Text(sidText("Личный аккаунт","Personal account","Shaxsiy hisob")).tag(nil as String?)
                        ForEach(context.businesses){Text($0.title).tag(Optional($0.spaceId))}
                    }
                    if let request=selectedRequest{
                        Text(sidText("Запрос от","Request from","So‘rov yuboruvchi")+" @"+request.sender).font(.subheadline)
                        Button(sidText("Отменить выбор запроса","Clear request selection","So‘rov tanlovini bekor qilish")){selectedRequest=nil;fingerprint=nil;label=""}
                    }
                }else{
                    TextField(sidText("Имя адресата (без @)","Recipient handle (without @)","Qabul qiluvchi nomi (@ siz)"),text:$recipient).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                }
                Button{importing=true}label:{Label(sidText("Выбрать оригинал","Choose original","Asl faylni tanlash"),systemImage:"doc.badge.plus").frame(maxWidth:.infinity,minHeight:44,alignment:.leading)}
                if let fingerprint{SpyderSignatureFingerprintView(fingerprint:fingerprint)}
                TextField(sidText("Название документа","Document label","Hujjat nomi"),text:$label).textFieldStyle(.roundedBorder)
                if let request=selectedRequest,let fingerprint,request.fingerprint != fingerprint {Text(sidText("Файл не совпадает с запросом.","File does not match the request.","Fayl so‘rovga mos emas.")).foregroundStyle(.red).font(.footnote)}
                Button{confirmation=mode == .sign ? .sign:.request}label:{Text(mode == .sign ? sidText("Подписать","Sign","Imzolash"):sidText("Отправить запрос","Send request","So‘rov yuborish")).spyderPrimaryButton()}.buttonStyle(.plain).disabled(!canSubmit)
                if !service.writable{Text(sidText("Сеанс допускает только чтение.","This session is read-only.","Seans faqat o‘qish uchun.")).font(.footnote)}
            }.disabled(!editable)
        }
    }
    private func receiptRow(_ record:P.PrivateReceipt)->some View{
        WalletCard{
            VStack(alignment:.leading,spacing:10){
                Text(record.label).font(.headline)
                SpyderSignatureEvidenceView(evidence:.web(record.receipt))
                if record.receipt.revokedAt==nil{
                    Button{share(record)}label:{Label(sidText("Поделиться доказательством","Share evidence","Dalilni ulashish"),systemImage:"square.and.arrow.up").frame(maxWidth:.infinity,minHeight:44,alignment:.leading)}.disabled(busy || !current || stale)
                    if service.writable{Button(sidText("Отозвать печать","Revoke seal","Muhrni bekor qilish"),role:.destructive){confirmation = .revoke(record)}.disabled(!editable)}
                }
            }
        }
    }
    private func requestRow(_ request:P.SigningRequest,context:P.Context)->some View{
        WalletCard{
            VStack(alignment:.leading,spacing:9){
                Text(request.label).font(.headline)
                Text("@"+request.sender+" → @"+request.recipient).font(.subheadline)
                Text(requestStatus(request)).font(.caption).foregroundStyle(WalletTheme.secondary)
                SpyderSignatureFingerprintView(fingerprint:request.fingerprint)
                if request.state == .pending,request.expiresAt>P.now(){
                    if request.recipient==context.handle{
                        Button(sidText("Ответить подписью","Respond by signing","Imzo bilan javob berish")){mode = .sign;selectedRequest=request;label=request.label;fingerprint=nil;selectedBusiness=nil}.disabled(!editable)
                    }
                    Button(sidText("Закрыть запрос","Close request","So‘rovni yopish"),role:.destructive){confirmation = .close(request)}.disabled(!editable)
                }else if let id=request.receiptId,let url=P.verificationURL(id){Text(url.absoluteString).font(.caption).textSelection(.enabled)}
            }
        }
    }
    private func requestStatus(_ request:P.SigningRequest)->String{
        let state:P.RequestState=request.state == .pending && request.expiresAt<=P.now() ? .expired:request.state
        switch state {
        case .pending:return sidText("Ожидает","Pending","Kutilmoqda")
        case .closed:return sidText("Закрыт","Closed","Yopilgan")
        case .completed:return sidText("Подписан","Completed","Imzolangan")
        case .expired:return sidText("Истёк","Expired","Muddati tugagan")
        }
    }
    private func resetData(){
        generation=UUID();job?.cancel();job=nil;busy=false;stale=true;context=nil;receipts=[];requests=[];fingerprint=nil;label="";recipient="";selectedBusiness=nil;selectedRequest=nil;importing=false;confirmation=nil;notice="";if exported==nil{retained?.remove();retained=nil}
    }
    private func refresh(){
        guard current,service.connected,!busy else{return}
        let token=generation;busy=true;stale=true;notice=""
        job=Task{
            defer{if generation==token{busy=false;job=nil}}
            do{try await reload(token);notice=""}catch{if valid(token){notice=signatureMessage(error)}}
        }
    }
    private func reload(_ token:UUID) async throws{
        let c=try await service.context()
        let r=try await service.receipts(expected:c)
        let q=try await service.requests(expected:c)
        guard valid(token),phase == .active else{throw P.Failure.denied}
        context=c;receipts=r;requests=q;stale=false
        if let id=selectedBusiness,!c.businesses.contains(where:{$0.spaceId==id}){selectedBusiness=nil}
        if let selectedRequest{
            if let new=q.first(where:{$0.id==selectedRequest.id && $0.state == .pending}){self.selectedRequest=new}
            else{self.selectedRequest=nil;fingerprint=nil;label=""}
        }
    }
    private func read(_ url:URL){
        guard editable else{return}
        let token=generation;busy=true;fingerprint=nil;notice=""
        job=Task{
            defer{if generation==token{busy=false;job=nil}}
            do{
                let worker=Task.detached(priority:.userInitiated){try SpyderSignatureCrypto.fingerprint(url)}
                let value=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                guard valid(token),phase == .active else{return}
                fingerprint=value;if selectedRequest==nil{label=P.label(url.deletingPathExtension().lastPathComponent) ?? ""}
            }catch{if valid(token){notice=signatureMessage(error)}}
        }
    }
    private func perform(_ operation:Operation){
        guard editable,let old=context else{return}
        if !operation.destructive && !canSubmit{return}
        let token=generation,chosen=selected,request=selectedRequest,hash=fingerprint,title=P.label(label),to=recipient
        busy=true;stale=true;notice=""
        let reason=sidText("Подтверди подпись документа Spyder","Authenticate to sign this Spyder document","Spyder hujjati imzosini tasdiqlang")
        job=Task{
            defer{if generation==token{busy=false;job=nil}}
            do{
                let latest=try await service.context()
                guard valid(token),latest.handle==old.handle else{throw P.Failure.changed}
                switch operation{
                case .sign:
                    guard let hash,let title,chosen.map({latest.businesses.contains($0)}) ?? true else{throw P.Failure.changed}
                    if let request{
                        guard let fresh=try await service.requests(expected:latest).first(where:{$0.id==request.id}),fresh==request,fresh.maySign(handle:latest.handle,fingerprint:hash,now:P.now()) else{throw P.Failure.changed}
                    }
                    let key=try await SpyderSignatureKeyStore.shared.publicKey(identity:ticket.identityID,realm:.web,reason:reason)
                    guard valid(token),phase == .active else{throw P.Failure.denied}
                    let proof=try await service.prepare(label:title,fingerprint:hash,business:chosen,request:request,expected:latest,publicKey:key)
                    guard valid(token) else{throw P.Failure.denied}
                    let signature=try await SpyderSignatureKeyStore.shared.sign(identity:ticket.identityID,realm:.web,expectedPublicKey:key,body:proof.canonical(),reason:reason)
                    guard valid(token),phase == .active,proof.matches(latest,business:chosen,fingerprint:hash,publicKey:key,now:P.now()) else{throw P.Failure.denied}
                    _=try await service.complete(proof,signature:signature)
                    fingerprint=nil;label="";selectedRequest=nil
                case .request:
                    guard let hash,let title else{throw P.Failure.invalid}
                    _=try await service.createRequest(recipient:to,label:title,fingerprint:hash,expected:latest)
                    fingerprint=nil;label="";recipient=""
                case .revoke(let record):
                    let current=try await service.receipts(expected:latest)
                    guard current.contains(record) else{throw P.Failure.changed}
                    try await service.revoke(record.receipt,expected:latest)
                case .close(let request):
                    let current=try await service.requests(expected:latest)
                    guard current.contains(request) else{throw P.Failure.changed}
                    try await service.closeRequest(request,expected:latest)
                }
                guard valid(token) else{return}
                try await reload(token)
                notice=sidText("Состояние подтверждено сервером.","State confirmed by server.","Holat server orqali tasdiqlandi.")
            }catch{if valid(token){notice=sidText("Результат не подтверждён. Обнови список, не повторяй действие автоматически.","Result not confirmed. Refresh the list; do not retry automatically.","Natija tasdiqlanmadi. Ro‘yxatni yangilang; avtomatik qayta urinmang.")}}
        }
    }
    private func share(_ record:P.PrivateReceipt){
        guard current,service.connected,!busy,!stale,exported==nil else{return}
        let token=generation;busy=true;notice=""
        job=Task{
            var output:SpyderCardExport?
            defer{output?.remove();if generation==token{busy=false;job=nil}}
            do{
                let reader=SpyderSignaturePublicReader()
                let receipt=try await reader.receipt(record.id,current:{valid(token) && phase == .active})
                guard receipt.revokedAt==nil,try receipt.proof.canonical()==record.receipt.proof.canonical(),receipt.signature==record.receipt.signature,
                      receipt.commitment==record.receipt.commitment else{throw P.Failure.changed}
                output=try SpyderSignatureExport.make(.web(receipt),onlineConfirmed:true)
                let latest=try await reader.receipt(record.id,current:{valid(token) && phase == .active})
                guard latest.revokedAt==nil,latest==receipt,valid(token),let result=output else{throw P.Failure.changed}
                retained=result;exported=result;output=nil
            }catch{if valid(token){notice=signatureMessage(error)}}
        }
    }
}
#endif
