#if SPYDER_MESSENGER_V2
import SwiftUI

@MainActor struct SpyderSignatureHome:View{
    let ticket:SpyderIdentitySessionTicket
    @EnvironmentObject private var access:WalletAccess
    @Environment(\.scenePhase) private var phase
    private var bound:Bool{access.isCurrentIdentity(ticket,active:true)}
    var body:some View{
        ScrollView{
            VStack(alignment:.leading,spacing:20){
                if bound{
                    VStack(alignment:.leading,spacing:12){
                        SpyderSignatureView().frame(maxWidth:280).frame(maxWidth:.infinity).clipShape(RoundedRectangle(cornerRadius:28))
                        Text("Spyder Signature").font(.largeTitle.bold())
                        Text(sidText("Подписывай документы отдельным доказательством. Проверяй, изменился ли оригинал.","Sign documents with detached evidence. Check whether an original has changed.","Hujjatlarni alohida dalil bilan imzolang. Asl fayl o‘zgarganini tekshiring.")).foregroundStyle(WalletTheme.secondary)
                    }.padding(20).background(WalletTheme.surface,in:RoundedRectangle(cornerRadius:34))
                    WalletCard{
                        VStack(spacing:0){
                            NavigationLink {SpyderSignatureLocalPage(ticket:ticket)}label:{SpyderIdentityRow(symbol:"signature",title:sidText("Подписать на устройстве","Sign on device","Qurilmada imzolash"),detail:sidText("Локальная подпись и история","Local signature and history","Mahalliy imzo va tarix"))}.buttonStyle(.plain)
                            Divider()
                            NavigationLink{SpyderSignatureVerifyPage(ticket:ticket)}label:{SpyderIdentityRow(symbol:"checkmark.shield",title:sidText("Проверить документ","Verify document","Hujjatni tekshirish"),detail:sidText("QR, ссылка или файл доказательства","QR, link or evidence file","QR, havola yoki dalil fayli"))}.buttonStyle(.plain)
                            Divider()
                            if SpyderSignatureService.enabled{
                                NavigationLink{SpyderSignatureNetworkPage(ticket:ticket)}label:{SpyderIdentityRow(symbol:"building.2",title:sidText("Личные и бизнес-печати","Personal and business seals","Shaxsiy va biznes muhrlari"),detail:sidText("Выпуск, запросы и отзыв","Issue, request and revoke","Chiqarish, so‘rov va bekor qilish"))}.buttonStyle(.plain)
                            }else{
                                SpyderIdentityRow(symbol:"building.2",title:sidText("Сетевые печати","Network seals","Tarmoq muhrlari"),detail:sidText("Шлюз ещё не включён в этой сборке","Gateway not enabled in this build","Shlyuz bu yig‘ilmada yoqilmagan")).foregroundStyle(WalletTheme.secondary)
                            }
                        }
                    }
                    Text(sidText("Фирменный знак — не доказательство. Не изменяй исходный документ вставкой печати: сохраняй JSON, изображение и оригинал отдельно.","The mark is not evidence. Keep the JSON, image and original separate; inserting a seal changes the file.","Belgi dalil emas. JSON, rasm va asl faylni alohida saqlang; muhr qo‘shish faylni o‘zgartiradi.")).font(.footnote).foregroundStyle(WalletTheme.secondary)
                }
            }.padding(WalletTheme.pageInset).frame(maxWidth:620).frame(maxWidth:.infinity)
        }.background(WalletTheme.canvas).foregroundStyle(WalletTheme.ink).navigationTitle("Signature").navigationBarTitleDisplayMode(.inline)
        .privacySensitive().modifier(SIDPrivacyShield()).overlay{if phase != .active{WalletTheme.canvas.ignoresSafeArea()}}
    }
}
#endif
