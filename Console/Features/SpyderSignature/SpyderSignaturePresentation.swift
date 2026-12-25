#if SPYDER_MESSENGER_V2
import SwiftUI
import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins

typealias SignatureP=SpyderSignaturePolicy

func signatureMessage(_ error:Error)->String{
    switch error as? SignatureP.Failure{
    case .limit?:return sidText("Превышен лимит размера или числа записей.","File size or record limit exceeded.","Fayl hajmi yoki yozuvlar chegarasi oshdi.")
    case .changed?:return sidText("Данные изменились. Обнови состояние и проверь оригинал.","Data changed. Refresh and check the original.","Ma’lumot o‘zgardi. Yangilang va asl faylni tekshiring.")
    case .denied?:return sidText("Действие не разрешено или подтверждение отменено.","Action denied or confirmation canceled.","Amal rad etildi yoki tasdiq bekor qilindi.")
    case .corrupt?:return sidText("Не удалось проверить сохранённые записи. Они не удалены.","Saved records could not be verified. They were not deleted.","Saqlangan yozuvlar tekshirilmadi. Ular o‘chirilmadi.")
    default:return sidText("Операция не подтверждена. Проверь данные и попробуй снова.","Operation not confirmed. Check the data and retry.","Amal tasdiqlanmadi. Ma’lumotni tekshirib qayta urining.")
    }
}

struct SpyderSignatureFingerprintView:View{
    let fingerprint:SignatureP.Fingerprint
    var body:some View{
        VStack(alignment:.leading,spacing:6){
            Text(ByteCountFormatter.string(fromByteCount:fingerprint.bytes,countStyle:.file)).font(.subheadline)
            Text("SHA-256").font(.caption.weight(.semibold)).foregroundStyle(WalletTheme.secondary)
            Text(fingerprint.digest).font(.system(.caption,design:.monospaced)).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
        }
    }
}

struct SpyderSignatureEvidenceView:View{
    let evidence:SignatureP.Evidence
    var body:some View{
        VStack(alignment:.leading,spacing:12){
            switch evidence{
            case .local(let value):
                Label(sidText("Подпись ключом устройства","Device-key signature","Qurilma kaliti imzosi"),systemImage:"lock.shield").font(.headline)
                Text(sidText("Личность и полномочия не удостоверены. Нет публичного отзыва.","Identity and authority are not certified. No public revocation.","Shaxs va vakolat tasdiqlanmagan. Ochiq bekor qilish yo‘q.")).font(.footnote).foregroundStyle(WalletTheme.secondary)
                Text(Date(timeIntervalSince1970:Double(value.proof.createdAt)),style:.date).font(.caption)
            case .web(let value):
                Label("@"+value.proof.handle,systemImage:"person.crop.circle").font(.headline)
                if let business=value.proof.business{Text(business).font(.title3.bold())}
                Text(value.proof.scope == .business ? sidText("Бизнес-пространство","Business space","Biznes makoni"):sidText("Личный аккаунт","Personal account","Shaxsiy hisob")).font(.subheadline)
                Text(sidText("Аккаунт сервиса · без блокчейн-якоря","Service account · not blockchain anchored","Xizmat hisobi · blokcheyn tasdig‘isiz")).font(.footnote).foregroundStyle(WalletTheme.secondary)
                if value.revokedAt != nil {Label(sidText("Отозвана в записи","Revoked in receipt","Yozuvda bekor qilingan"),systemImage:"xmark.seal").foregroundStyle(.red).font(.subheadline)}
                Text(Date(timeIntervalSince1970:Double(value.proof.createdAt)),style:.date).font(.caption)
            }
            SpyderSignatureFingerprintView(fingerprint:evidence.fingerprint)
            if let key=SpyderSignatureCrypto.keyFingerprint(evidence.publicKey){
                Text(sidText("Отпечаток ключа","Key fingerprint","Kalit izi")).font(.caption.weight(.semibold))
                Text(key).font(.system(.caption,design:.monospaced)).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            }
        }
    }
}

@MainActor enum SpyderSignatureExport {
    typealias P=SignatureP
    private static func qr(_ id:String)throws->UIImage{
        guard let url=P.verificationURL(id) else{throw P.Failure.invalid}
        let filter=CIFilter.qrCodeGenerator();filter.message=Data(url.absoluteString.utf8);filter.correctionLevel="M"
        let context=CIContext()
        guard let output=filter.outputImage,let cg=context.createCGImage(output,from:output.extent.integral),cg.width==cg.height,(21...177).contains(cg.width) else{throw P.Failure.invalid}
        let step=352/(cg.width+8),side=(cg.width+8)*step
        guard step>=4 else{throw P.Failure.limit}
        let format=UIGraphicsImageRendererFormat();format.scale=1;format.opaque=true
        return UIGraphicsImageRenderer(size:CGSize(width:side,height:side),format:format).image{render in
            UIColor.white.setFill();UIRectFill(CGRect(x:0,y:0,width:side,height:side))
            render.cgContext.interpolationQuality = .none
            UIImage(cgImage:cg).draw(in:CGRect(x:step*4,y:step*4,width:step*cg.width,height:step*cg.height))
        }
    }
    static func make(_ evidence:P.Evidence,onlineConfirmed:Bool)throws->SpyderCardExport{
        guard SpyderSignatureCrypto.verifies(evidence) else{throw P.Failure.invalid}
        let bytes:Data,signer:String,subtitle:String,qrImage:UIImage?
        switch evidence{
        case .local(let value):
            bytes=try JSONEncoder().encode(value);signer="DEVICE KEY";subtitle="LOCAL · NO PUBLIC VERIFICATION";qrImage=nil
        case .web(let value):
            guard onlineConfirmed,value.revokedAt==nil else{throw P.Failure.revoked}
            bytes=try value.publicJSON();signer=value.proof.business ?? "@"+value.proof.handle
            subtitle="SERVICE ACCOUNT · NOT BLOCKCHAIN ANCHORED";qrImage=try qr(value.id)
        }
        // The approved component remains static. Only the separate QR encodes
        // a verification link. A PNG alone is not evidence; JSON stays separate.
        let view=VStack(spacing:24){
            Text("Spyder Signature").font(.system(size:54,weight:.semibold)).foregroundStyle(.white)
            SpyderSignatureView().frame(width:450,height:420)
            Text(signer).font(.system(size:44,weight:.bold)).lineLimit(2).minimumScaleFactor(0.6).foregroundStyle(.white)
            Text(subtitle).font(.system(size:23,weight:.semibold)).foregroundStyle(.white)
            if let qrImage{
                Image(uiImage:qrImage).interpolation(.none).resizable().frame(width:CGFloat(qrImage.cgImage?.width ?? 400),height:CGFloat(qrImage.cgImage?.height ?? 400))
            }else{
                Text("Verify using the accompanying JSON and original file.").font(.system(size:29)).foregroundStyle(.white).multilineTextAlignment(.center)
            }
            Text("SHA-256  "+evidence.fingerprint.digest).font(.system(size:19,design:.monospaced)).foregroundStyle(.white).lineLimit(3)
        }.padding(50).frame(width:1080,height:1350).background(Color(red:16.0/255,green:16.0/255,blue:16.0/255))
        let renderer=ImageRenderer(content:view);renderer.scale=1;renderer.proposedSize=ProposedViewSize(width:1080,height:1350)
        guard let png=renderer.uiImage?.pngData() else{throw P.Failure.unavailable}
        let folder=try SpyderCardExport.directory()
        do{
            let receipt=try SpyderCardExport.write(bytes,name:"spyder-signature.json",in:folder)
            let seal=try SpyderCardExport.write(png,name:"spyder-signature-seal.png",in:folder)
            return SpyderCardExport(directory:folder,files:[receipt,seal])
        }catch{try? FileManager.default.removeItem(at:folder);throw error}
    }
}
#endif
