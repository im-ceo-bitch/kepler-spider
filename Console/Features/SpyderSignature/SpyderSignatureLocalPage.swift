#if SPYDER_MESSENGER_V2
import SwiftUI
import UniformTypeIdentifiers

@MainActor struct SpyderSignatureLocalPage:View{
    typealias P=SignatureP
    let ticket:SpyderIdentitySessionTicket
    @EnvironmentObject private var access:WalletAccess
    @Environment(\.scenePhase) private var phase
    @State private var records:[SpyderSignatureLocalStore.Record]=[]
    @State private var fingerprint:P.Fingerprint?
    @State private var label=""
    @State private var importing=false
    @State private var busy=false
    @State private var notice=""
    @State private var confirm=false
    @State private var deleting:SpyderSignatureLocalStore.Record?
    @State private var job:Task<Void,Never>?
    @State private var generation=UUID()
    @State private var exported:SpyderCardExport?
    @State private var retained:SpyderCardExport?
    private var bound:Bool{access.isCurrentIdentity(ticket,active:true)}
    private var current:Bool{bound && phase == .active}
    private func valid(_ token:UUID)->Bool{bound && phase != .background && token==generation && !Task.isCancelled}
    private var canSign:Bool{current && !busy && fingerprint != nil && P.label(label) != nil && records.count<128}
    var body:some View{
        ScrollView{
            VStack(alignment:.leading,spacing:20){
                if bound{
                    WalletCard{
                        VStack(alignment:.leading,spacing:12){
                            Text(sidText("Новая подпись","New signature","Yangi imzo")).font(.title2.bold())
                            Text(sidText("Оригинал остаётся у тебя. Используется ключ Secure Enclave; подтверждение устройства потребуется при подписи.","The original stays with you. A Secure Enclave key requires device authentication to sign.","Asl fayl sizda qoladi. Secure Enclave kaliti imzolashda qurilma tasdig‘ini talab qiladi.")).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                            Button{importing=true}label:{Label(sidText("Выбрать файл","Choose file","Fayl tanlash"),systemImage:"doc.badge.plus").spyderPrimaryButton()}.buttonStyle(.plain).disabled(busy || !current)
                            if let fingerprint{
                                SpyderSignatureFingerprintView(fingerprint:fingerprint)
                                TextField(sidText("Приватное название","Private label","Maxfiy nom"),text:$label).textFieldStyle(.roundedBorder).disabled(busy)
                                Button{confirm=true}label:{Label(sidText("Подписать","Sign","Imzolash"),systemImage:"signature").spyderPrimaryButton()}.buttonStyle(.plain).disabled(!canSign)
                            }
                            if busy{ProgressView()}
                            if !notice.isEmpty{Text(notice).font(.footnote).foregroundStyle(WalletTheme.secondary)}
                        }
                    }
                    Text(sidText("История на устройстве","On-device history","Qurilmadagi tarix")).font(.title3.bold())
                    if records.isEmpty{Text(sidText("Подписанных файлов пока нет.","No signed files yet.","Hali imzolangan fayllar yo‘q.")).foregroundStyle(WalletTheme.secondary)}
                    ForEach(records){record in
                        WalletCard{
                            VStack(alignment:.leading,spacing:10){
                                Text(record.label).font(.headline)
                                SpyderSignatureEvidenceView(evidence:.local(record.receipt))
                                Button{share(record)}label:{Label(sidText("Поделиться JSON и печатью","Share JSON and seal","JSON va muhrni ulashish"),systemImage:"square.and.arrow.up").frame(maxWidth:.infinity,minHeight:44,alignment:.leading)}.disabled(busy || !current)
                                Button(sidText("Удалить из истории","Remove from history","Tarixdan o‘chirish"),role:.destructive){deleting=record}.disabled(busy || !current)
                            }
                        }
                    }
                }
            }.padding(WalletTheme.pageInset).frame(maxWidth:620).frame(maxWidth:.infinity)
        }.background(WalletTheme.canvas).foregroundStyle(WalletTheme.ink).navigationTitle(sidText("Локальная подпись","Local signature","Mahalliy imzo")).navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented:$importing,allowedContentTypes:[.item],allowsMultipleSelection:false){result in
            guard current else{return}
            do{guard let url=try result.get().first else{return};read(url)}catch{notice=signatureMessage(error)}
        }
        .confirmationDialog(sidText("Подписать этот хеш?","Sign this fingerprint?","Ushbu xeshni imzolaysizmi?"),isPresented:$confirm,titleVisibility:.visible){
            Button(sidText("Подтвердить подпись","Confirm signature","Imzoni tasdiqlash")){sign()}
            Button(sidText("Отмена","Cancel","Bekor qilish"),role:.cancel){}
        }message:{Text(sidText("Подпись подтверждает владение отдельным ключом, а не юридическую личность. Копии нельзя отозвать.","This proves control of a separate key, not legal identity. Copies cannot be revoked.","Bu alohida kalitni tasdiqlaydi, yuridik shaxsni emas. Nusxalarni qaytarib bo‘lmaydi."))}
        .confirmationDialog(sidText("Удалить локальную запись?","Remove local record?","Mahalliy yozuv o‘chirilsinmi?"),isPresented:Binding(get:{deleting != nil},set:{if !$0{deleting=nil}}),titleVisibility:.visible,presenting:deleting){record in
            Button(sidText("Удалить","Remove","O‘chirish"),role:.destructive){remove(record)}
        } message:{_ in Text(sidText("Это не отзывает уже отправленную подпись.","This does not revoke exported evidence.","Bu yuborilgan dalilni bekor qilmaydi."))}
        .sheet(item:$exported,onDismiss:{retained?.remove();retained=nil}){item in SpyderCardShareSheet(export:item){item.remove();exported=nil;retained=nil}}
        .onAppear{load()}
        .onChange(of:phase){_,v in if v == .background{reset()}else if v == .active && !busy{load()}}
        .onChange(of:access.identitySessionEpoch){_,_ in reset()}
        .onChange(of:access.unlocked){_,v in if !v{reset()}}
        .onDisappear{reset()}
        .privacySensitive().modifier(SIDPrivacyShield()).overlay{if phase != .active{WalletTheme.canvas.ignoresSafeArea()}}
    }
    private func load(){
        guard current else{return}
        do{records=try store().list()}catch{records=[];notice=signatureMessage(error)}
    }
    private func store()throws->SpyderSignatureLocalStore{try .init(identity:ticket.identityID)}
    private func reset(){generation=UUID();job?.cancel();job=nil;busy=false;records=[];fingerprint=nil;label="";confirm=false;deleting=nil;importing=false;notice="";if exported==nil{retained?.remove();retained=nil}}
    private func read(_ url:URL){
        guard current,!busy else{return}
        fingerprint=nil;busy=true;notice="";let token=generation
        job=Task{
            defer{if generation==token{busy=false;job=nil}}
            do{
                let work=Task.detached(priority:.userInitiated){try SpyderSignatureCrypto.fingerprint(url)}
                let value=try await withTaskCancellationHandler(operation:{try await work.value},onCancel:{work.cancel()})
                guard valid(token) else{return}
                fingerprint=value;label=P.label(url.deletingPathExtension().lastPathComponent) ?? ""
            }catch{if valid(token){notice=signatureMessage(error)}}
        }
    }
    private func sign(){
        guard canSign,let fingerprint,let title=P.label(label) else{return}
        let token=generation;busy=true;notice=""
        let reason=sidText("Подтверди подпись документа Spyder","Authenticate to sign this Spyder document","Spyder hujjati imzosini tasdiqlang")
        job=Task{
            defer{if generation==token{busy=false;job=nil}}
            do{
                guard try store().list().count<128 else{throw P.Failure.limit}
                let key=try await SpyderSignatureKeyStore.shared.publicKey(identity:ticket.identityID,realm:.local,reason:reason)
                guard valid(token) else{return}
                let proof=P.LocalProof(protocol:P.localProtocol,receiptId:try SpyderSignatureCrypto.randomID(),digest:fingerprint.digest,bytes:fingerprint.bytes,createdAt:P.now(),publicKey:key)
                let body=try proof.canonical()
                let signature=try await SpyderSignatureKeyStore.shared.sign(identity:ticket.identityID,realm:.local,expectedPublicKey:key,body:body,reason:reason)
                guard valid(token) else{return}
                let receipt=P.LocalReceipt(proof:proof,signature:signature,commitment:try SpyderSignatureCrypto.commitment(body,signature:signature,local:true),identity:"device-key",anchor:"not-anchored")
                guard SpyderSignatureCrypto.verifies(.local(receipt)) else{throw P.Failure.invalid}
                try store().append(.init(label:title,receipt:receipt))
                records=try store().list();self.fingerprint=nil;label=""
                notice=sidText("Подпись создана и проверена криптографически.","Signature created and cryptographically checked.","Imzo yaratildi va kriptografik tekshirildi.")
            }catch{if valid(token){notice=signatureMessage(error)}}
        }
    }
    private func remove(_ record:SpyderSignatureLocalStore.Record){
        guard current,!busy else{return}
        do{try store().remove(record);records=try store().list();deleting=nil}catch{notice=signatureMessage(error)}
    }
    private func share(_ record:SpyderSignatureLocalStore.Record){
        guard current,!busy,exported==nil else{return}
        do{guard try store().list().contains(record) else{throw P.Failure.changed}
            let output=try SpyderSignatureExport.make(.local(record.receipt),onlineConfirmed:false)
            retained=output;exported=output
        }catch{notice=signatureMessage(error)}
    }
}
#endif
