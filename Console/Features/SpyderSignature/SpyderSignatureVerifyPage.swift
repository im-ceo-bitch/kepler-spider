#if SPYDER_MESSENGER_V2
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import Vision
import AVFoundation
#if !targetEnvironment(macCatalyst)
import VisionKit
#endif

@MainActor struct SpyderSignatureVerifyPage:View{
    typealias P=SignatureP
    let ticket:SpyderIdentitySessionTicket
    enum ImportKind:Equatable{case receipt,original}
    @EnvironmentObject private var access:WalletAccess
    @Environment(\.scenePhase) private var phase
    @State private var text=""
    @State private var evidence:P.Evidence?
    @State private var fingerprint:P.Fingerprint?
    @State private var onlineAt:Date?
    @State private var notice=""
    @State private var busy=false
    @State private var importing=false
    @State private var kind:ImportKind = .receipt
    @State private var scanning=false
    @State private var photo:PhotosPickerItem?
    @State private var job:Task<Void,Never>?
    @State private var generation=UUID()
    private var bound:Bool{access.isCurrentIdentity(ticket,active:true)}
    private var current:Bool{bound && phase == .active}
    private func valid(_ token:UUID)->Bool{current && generation==token && !Task.isCancelled}
    var body:some View{
        ScrollView{
            VStack(alignment:.leading,spacing:20){
                if bound{
                    WalletCard{
                        VStack(alignment:.leading,spacing:12){
                            Text(sidText("Доказательство","Evidence","Dalil")).font(.title2.bold())
                            Button{choose(.receipt)}label:{Label(sidText("Открыть JSON","Open JSON","JSON ochish"),systemImage:"doc").spyderPrimaryButton()}.buttonStyle(.plain).disabled(!current || busy)
                            TextField("https://id.spyder.ac/verify/…",text:$text).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).textFieldStyle(.roundedBorder).disabled(busy)
                            Button{open(text)}label:{Label(sidText("Проверить ссылку","Check link","Havolani tekshirish"),systemImage:"link").frame(maxWidth:.infinity,minHeight:44,alignment:.leading)}.disabled(!current || busy || P.parseVerification(text)==nil)
                            #if !targetEnvironment(macCatalyst)
                            if DataScannerViewController.isSupported{
                                Button{camera()}label:{Label(sidText("Сканировать QR","Scan QR","QR skanerlash"),systemImage:"qrcode.viewfinder").frame(maxWidth:.infinity,minHeight:44,alignment:.leading)}.disabled(!current || busy)
                            }
                            #endif
                            PhotosPicker(selection:$photo,matching:.images){Label(sidText("QR с фотографии","QR from photo","Rasmdan QR"),systemImage:"photo").frame(maxWidth:.infinity,minHeight:44,alignment:.leading)}.disabled(!current || busy)
                            Text(sidText("Сканируется QR ссылки проверки, а не декоративный знак Signature.","Scan the verification-link QR, not the decorative Signature mark.","Signature belgisi emas, tekshirish havolasining QR kodini skanerlang.")).font(.footnote).foregroundStyle(WalletTheme.secondary)
                        }
                    }
                    if let evidence{
                        WalletCard{
                            VStack(alignment:.leading,spacing:14){
                                SpyderSignatureEvidenceView(evidence:evidence)
                                Label(sidText("Криптографическая подпись проверена","Cryptographic signature checked","Kriptografik imzo tekshirildi"),systemImage:"checkmark.shield").font(.headline)
                                Button{choose(.original)}label:{Label(sidText("Выбрать исходный файл","Choose original file","Asl faylni tanlash"),systemImage:"doc.text.magnifyingglass").spyderPrimaryButton()}.buttonStyle(.plain).disabled(!current || busy)
                                if let fingerprint{
                                    if fingerprint==evidence.fingerprint{
                                        Label(sidText("Хеш оригинала совпадает","Original fingerprint matches","Asl fayl xeshi mos"),systemImage:"checkmark.circle").foregroundStyle(.green)
                                    }else{Label(sidText("Файл не совпадает","File does not match","Fayl mos emas"),systemImage:"xmark.circle").foregroundStyle(.red)}
                                }else{Text(sidText("Исходный файл ещё не проверен.","Original file not checked yet.","Asl fayl hali tekshirilmadi.")).foregroundStyle(WalletTheme.secondary)}
                                switch evidence{
                                case .local:
                                    Text(sidText("Проверены только ключ и байты. Владелец ключа и актуальность подписи внешне не подтверждены.","Only the key and bytes are checked. Signer identity and current validity are not externally confirmed.","Faqat kalit va baytlar tekshirildi. Egasi va joriy holati tashqi tasdiqlanmagan.")).font(.footnote).foregroundStyle(WalletTheme.secondary)
                                case .web(let receipt):
                                    if let onlineAt{
                                        Label(receipt.revokedAt==nil ? sidText("Не отозвана на момент запроса","Not revoked at check time","Tekshiruv vaqtida bekor qilinmagan"):sidText("Подпись отозвана","Signature revoked","Imzo bekor qilingan"),systemImage:receipt.revokedAt==nil ? "clock.badge.checkmark":"exclamationmark.shield").font(.subheadline).foregroundStyle(receipt.revokedAt==nil ? WalletTheme.ink:.red)
                                        Text(onlineAt.formatted(date:.abbreviated,time:.standard)).font(.caption)
                                    }else{Text(sidText("Актуальный статус отзыва не подтверждён.","Current revocation status not confirmed.","Bekor qilish holati tasdiqlanmagan.")).foregroundStyle(WalletTheme.secondary)}
                                    Button{recheck(receipt)}label:{Label(sidText("Проверить актуальный статус","Check current status","Joriy holatni tekshirish"),systemImage:"arrow.clockwise").frame(maxWidth:.infinity,minHeight:44,alignment:.leading)}.disabled(!current || busy)
                                }
                            }
                        }
                    }
                    if busy{ProgressView().frame(maxWidth:.infinity)}
                    if !notice.isEmpty{Text(notice).font(.footnote).foregroundStyle(WalletTheme.secondary)}
                }
            }.padding(WalletTheme.pageInset).frame(maxWidth:620).frame(maxWidth:.infinity)
        }.background(WalletTheme.canvas).foregroundStyle(WalletTheme.ink)
        .navigationTitle(sidText("Проверка","Verify","Tekshirish")).navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented:$importing,allowedContentTypes:[.item],allowsMultipleSelection:false){result in
            guard current else{return};do{if let url=try result.get().first{read(url,kind:kind)}}catch{notice=signatureMessage(error)}
        }
        #if !targetEnvironment(macCatalyst)
        .sheet(isPresented:$scanning){
            SpyderSignatureScanner{raw in scanning=false;if !raw.isEmpty{acceptQR(raw)}else{notice=sidText("Камера недоступна. Выбери фото или ссылку.","Camera unavailable. Choose a photo or link.","Kamera mavjud emas. Rasm yoki havolani tanlang.")}}
                .overlay(alignment:.topTrailing){Button(sidText("Закрыть","Close","Yopish")){scanning=false}.padding().background(.regularMaterial,in:Capsule()).padding()}
        }
        #endif
        .task(id:photo){
            guard let item=photo,current,!busy else{return}
            let token=generation;busy=true;notice="";defer{if generation==token{busy=false;if photo==item{photo=nil}}}
            do{
                guard let bytes=try await item.loadTransferable(type:Data.self),bytes.count<=20*1024*1024 else{throw P.Failure.limit}
                let worker=Task.detached(priority:.userInitiated){()->String? in
                    let req=VNDetectBarcodesRequest();req.symbologies=[.qr]
                    try VNImageRequestHandler(data:bytes).perform([req])
                    let urls=Set((req.results ?? []).compactMap(\.payloadStringValue).filter{P.parseVerification($0) != nil})
                    return urls.count==1 ? urls.first:nil
                }
                let raw=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
                guard valid(token) else{return}
                if let raw{text=raw;notice=sidText("Ссылка распознана. Нажми «Проверить ссылку».","Link recognized. Tap Check link.","Havola tanildi. Tekshirishni bosing.")}
                else{notice=sidText("На фото нужен один QR ссылки Spyder Signature.","Photo must contain one Spyder Signature verification QR.","Rasmda bitta Spyder Signature QR kodi bo‘lishi kerak.")}
            }catch{if valid(token){notice=signatureMessage(error)}}
        }
        .onChange(of:phase){_,v in if v == .background{reset()}}
        .onChange(of:access.identitySessionEpoch){_,_ in reset()}
        .onChange(of:access.unlocked){_,v in if !v{reset()}}
        .onDisappear{reset()}
        .privacySensitive().modifier(SIDPrivacyShield()).overlay{if phase != .active{WalletTheme.canvas.ignoresSafeArea()}}
    }
    private func reset(){generation=UUID();job?.cancel();job=nil;busy=false;importing=false;scanning=false;photo=nil;text="";evidence=nil;fingerprint=nil;onlineAt=nil;notice=""}
    private func choose(_ kind:ImportKind){guard current,!busy else{return};self.kind=kind;importing=true}
    private func acceptQR(_ raw:String){
        guard bound,P.parseVerification(raw) != nil else{notice=sidText("Это не ссылка проверки Spyder.","Not a Spyder verification link.","Bu Spyder tekshirish havolasi emas.");return}
        text=raw;notice=sidText("Ссылка распознана. Нажми «Проверить ссылку».","Link recognized. Tap Check link.","Havola tanildi. Tekshirishni bosing.")
    }
    #if !targetEnvironment(macCatalyst)
    private func camera(){
        guard current,!busy else{return}
        if AVCaptureDevice.authorizationStatus(for:.video) == .authorized,DataScannerViewController.isAvailable {scanning=true}
        else if AVCaptureDevice.authorizationStatus(for:.video) == .notDetermined{
            let token=generation
            Task{let ok=await AVCaptureDevice.requestAccess(for:.video);guard valid(token) else{return};if ok,DataScannerViewController.isAvailable{scanning=true}else{notice=sidText("Нет доступа к камере. Используй фото или ссылку.","Camera access unavailable. Use a photo or link.","Kamera ruxsati yo‘q. Rasm yoki havoladan foydalaning.")}}
        }else{notice=sidText("Нет доступа к камере. Используй фото или ссылку.","Camera access unavailable. Use a photo or link.","Kamera ruxsati yo‘q. Rasm yoki havoladan foydalaning.")}
    }
    #endif
    private func read(_ url:URL,kind:ImportKind){
        guard current,!busy else{return}
        let token=generation;busy=true;notice="";onlineAt=nil
        if kind == .receipt{evidence=nil;fingerprint=nil}else{fingerprint=nil}
        job=Task{
            defer{if generation==token{busy=false;job=nil}}
            do{
                switch kind{
                case .receipt:
                    let task=Task.detached(priority:.userInitiated){try SpyderSignatureCrypto.readReceipt(url)}
                    let value=try await withTaskCancellationHandler(operation:{try await task.value},onCancel:{task.cancel()})
                    guard valid(token) else{return};evidence=value
                case .original:
                    let task=Task.detached(priority:.userInitiated){try SpyderSignatureCrypto.fingerprint(url)}
                    let value=try await withTaskCancellationHandler(operation:{try await task.value},onCancel:{task.cancel()})
                    guard valid(token) else{return};fingerprint=value
                    if case .web(let old)? = evidence{try await fetch(old.id,expected:old,token:token)}
                }
            }catch{if valid(token){notice=signatureMessage(error)}}
        }
    }
    private func open(_ link:String){
        guard current,!busy,let id=P.parseVerification(link) else{return}
        evidence=nil;fingerprint=nil;onlineAt=nil;start(id,expected:nil)
    }
    private func recheck(_ value:P.Receipt){guard current,!busy else{return};onlineAt=nil;start(value.id,expected:value)}
    private func start(_ id:String,expected:P.Receipt?){
        let token=generation;busy=true;notice=""
        job=Task{
            defer{if generation==token{busy=false;job=nil}}
            do{try await fetch(id,expected:expected,token:token)}catch{if valid(token){notice=signatureMessage(error)}}
        }
    }
    private func fetch(_ id:String,expected:P.Receipt?,token:UUID) async throws{
        let reader=SpyderSignaturePublicReader()
        let receipt=try await reader.receipt(id,current:{valid(token)})
        if let expected{
            guard try receipt.proof.canonical()==expected.proof.canonical(),receipt.signature==expected.signature,receipt.commitment==expected.commitment,
                  expected.revokedAt==nil || receipt.revokedAt != nil else{throw P.Failure.changed}
        }
        guard valid(token) else{return}
        evidence = .web(receipt);onlineAt=Date()
    }
}
#if !targetEnvironment(macCatalyst)
@MainActor private struct SpyderSignatureScanner:UIViewControllerRepresentable{
    let result:(String)->Void
    func makeCoordinator()->Coordinator{Coordinator(result)}
    func makeUIViewController(context:Context)->DataScannerViewController{
        let scanner=DataScannerViewController(recognizedDataTypes:[.barcode(symbologies:[.qr])],qualityLevel:.balanced,recognizesMultipleItems:false,isHighlightingEnabled:true)
        scanner.delegate=context.coordinator
        do{try scanner.startScanning()}catch{context.coordinator.finish("")}
        return scanner
    }
    func updateUIViewController(_ controller:DataScannerViewController,context:Context){}
    static func dismantleUIViewController(_ controller:DataScannerViewController,coordinator:Coordinator){controller.stopScanning()}
    @MainActor final class Coordinator:NSObject,DataScannerViewControllerDelegate{
        let result:(String)->Void;var finished=false
        init(_ result:@escaping(String)->Void){self.result=result}
        func finish(_ value:String){guard !finished else{return};finished=true;Task{@MainActor in result(value)}}
        func dataScanner(_ dataScanner:DataScannerViewController,didTapOn item:RecognizedItem){
            guard case .barcode(let barcode)=item,let value=barcode.payloadStringValue else{return}
            dataScanner.stopScanning();finish(value)
        }
        func dataScanner(_ dataScanner:DataScannerViewController,becameUnavailableWithError error:DataScannerViewController.ScanningUnavailable){finish("")}
    }
}
#endif
#endif
