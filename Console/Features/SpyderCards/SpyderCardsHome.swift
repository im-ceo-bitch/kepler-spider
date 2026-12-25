#if SPYDER_MESSENGER_V2
import SwiftUI

@MainActor struct SpyderCardsHome: View {
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.scenePhase) private var phase
    @State private var ticket: SpyderIdentitySessionTicket?
    @State private var rows: [SpaceP.Local] = []
    @State private var notice = ""
    @State private var cloud = false
    private var bound: Bool { ticket.map { access.isCurrentIdentity($0,active:true) } ?? false }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:20) {
                Text(sidText("Твои визитки","Your cards","Tashrif kartalaringiz")).font(.largeTitle.bold())
                Text(sidText("Виртуальная карточка, дизайн для типографии и материалы для соцсетей.","Virtual cards, print designs and social media artwork.","Virtual karta, bosma dizayn va ijtimoiy tarmoq materiallari.")).foregroundStyle(WalletTheme.secondary)
                if bound, let ticket {
                    WalletCard {
                        VStack(alignment:.leading,spacing:12) {
                            Text(sidText("На устройстве","On this device","Qurilmada")).font(.headline)
                            if rows.isEmpty {
                                Text(sidText("Сначала создай пространство в Studio.","Create a space in Studio first.","Avval Studiya orqali makon yarating.")).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                                NavigationLink { SpyderSpacesHome() } label:{Text("Spyder Spaces").spyderPrimaryButton()}.buttonStyle(.plain)
                            }
                            ForEach(rows) { row in
                                NavigationLink { SpyderCardDesigner(source:.local(row.id),ticket:ticket,service:nil) } label:{
                                    SpyderIdentityRow(symbol:"person.crop.rectangle",title:row.draft.content.title,detail:sidText("Локальная · без публичной ссылки","Local · no public link","Mahalliy · ochiq havolasiz"))
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                    WalletCard {
                        VStack(alignment:.leading,spacing:12) {
                            Label(sidText("Сетевые визитки","Network cards","Tarmoq kartalari"),systemImage:"wave.3.right.circle").font(.headline)
                            Text(sidText("QR и NFC ведут на подтверждённую опубликованную страницу. Для управления выбери сайт в сетевом Studio.","QR and NFC open a verified published page. Choose a site in the network Studio to manage its cards.","QR va NFC tasdiqlangan e’lon qilingan sahifani ochadi. Kartalarni tarmoq Studiyasida boshqaring.")).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                            if SpyderSpacesService.cardsEnabled {
                                Button{cloud=true}label:{Text(sidText("Открыть сетевое Studio","Open network Studio","Tarmoq Studiyasini ochish")).spyderPrimaryButton()}.buttonStyle(.plain)
                            } else {
                                Text(sidText("Сетевой шлюз ещё не включён в этой сборке.","The network gateway is not enabled in this build.","Tarmoq shlyuzi bu yig‘ilmada yoqilmagan.")).font(.footnote).foregroundStyle(WalletTheme.secondary)
                            }
                        }
                    }
                }
                if !notice.isEmpty {Text(notice).font(.footnote).foregroundStyle(WalletTheme.secondary)}
            }.padding(WalletTheme.pageInset).frame(maxWidth:620).frame(maxWidth:.infinity)
        }.background(WalletTheme.canvas).foregroundStyle(WalletTheme.ink)
        .navigationTitle("Spyder Card").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented:$cloud){if let ticket,bound{SpyderSpacesCloudWorkspace(ticket:ticket)}}
        .onAppear{load()}
        .onChange(of:phase){_,value in if value == .background{clear()}else if value == .active{load()}}
        .onChange(of:access.identitySessionEpoch){_,_ in clear();load()}
        .onChange(of:access.unlocked){_,value in if !value{clear()}else{load()}}
        .privacySensitive().modifier(SIDPrivacyShield())
        .overlay{if phase != .active{WalletTheme.canvas.ignoresSafeArea()}}
    }
    private func clear(){ticket=nil;rows=[];cloud=false;notice=""}
    private func load(){
        guard phase == .active,let current=access.identityTicket,access.isCurrentIdentity(current,active:true) else{clear();return}
        do { rows=try SpyderSpaceLocalStore(identity:current.identityID).list().filter{!$0.archived};ticket=current;notice="" }
        catch{clear();notice=spaceNotice(error)}
    }
}
#endif
