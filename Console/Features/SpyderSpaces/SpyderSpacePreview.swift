#if SPYDER_MESSENGER_V2
import SwiftUI
import UIKit

typealias SpaceP = SpyderSpacePolicy
func spaceColor(_ hex: String) -> Color {
    let value = UInt32(hex.dropFirst(),radix:16) ?? 0
    return Color(red:Double((value >> 16) & 255)/255,green:Double((value >> 8) & 255)/255,blue:Double(value & 255)/255)
}
func spaceHex(_ color: Color) -> String {
    let ui = UIColor(color)
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    guard ui.getRed(&r,green:&g,blue:&b,alpha:&a) else { return "#111111" }
    func channel(_ value:CGFloat)->Int { Int((min(1,max(0,value))*255).rounded()) }
    return String(format:"#%02X%02X%02X",channel(r),channel(g),channel(b))
}

func spaceVisibilityTitle(_ value:SpaceP.Visibility) -> String {
    switch value {
    case .private: return sidText("Закрытое", "Private", "Yopiq")
    case .unlisted: return sidText("По ссылке", "Unlisted", "Havola orqali")
    case .public: return sidText("Публичное", "Public", "Ochiq")
    }
}
func spaceKindTitle(_ value:SpaceP.Kind?) -> String {
    value == .business ? sidText("Бизнес", "Business", "Biznes") : sidText("Личное", "Personal", "Shaxsiy")
}
func spaceSectionTitle(_ kind:SpaceP.SectionKind) -> String {
    switch kind {
    case .text: return sidText("Текст", "Text", "Matn")
    case .link: return sidText("Ссылка", "Link", "Havola")
    case .person: return sidText("Сотрудник", "Person", "Xodim")
    case .photo: return sidText("Фотография", "Photo", "Rasm")
    case .contact: return sidText("Контакт", "Contact", "Kontakt")
    }
}
func spaceNotice(_ error:Error) -> String {
    switch error as? SpaceP.Failure {
    case .conflict?: return sidText("Версия изменилась или адрес уже занят. Обнови список; несохранённый ввод не отправлен повторно.", "Version changed or slug is taken. Refresh the list; changes were not automatically retried.", "Versiya o‘zgardi yoki manzil band. Ro‘yxatni yangilang; qayta yuborilmadi.")
    case .invalid?: return sidText("Проверь поля и изображения.", "Check fields and images.", "Maydonlar va rasmlarni tekshiring.")
    case .limit?: return sidText("Достигнут лимит размера или количества.", "A size or count limit was reached.", "Hajm yoki son chegarasiga yetildi.")
    case .corrupt?: return sidText("Локальные данные не прочитаны; они не заменены.", "Local data could not be read; it was not replaced.", "Mahalliy ma’lumot o‘qilmadi; almashtirilmadi.")
    case .denied?: return sidText("Нет действующего доступа. Проверь сеанс и разрешения.", "No current access. Check session and permissions.", "Kirish mavjud emas. Seans va ruxsatlarni tekshiring.")
    default: return sidText("Не удалось подтвердить операцию. Перед повтором обнови состояние.", "Operation could not be confirmed. Refresh before retrying.", "Operatsiya tasdiqlanmadi. Qayta urinishdan oldin yangilang.")
    }
}

private struct SpaceSitePalette {
    let background: Color
    let panel: Color
    let ink: Color
    let muted: Color
    let accent: Color
    let onAccent: Color
    init(content:SpaceP.Content, scheme:ColorScheme) {
        let design = content.design ?? .init(), studio = content.studio ?? .init()
        let defaults: (String,String,String,String,String)
        switch content.template {
        case .obsidian: defaults = ("#101114","#202125","#F6F6F6","#B9BAC0","#E2E5EA")
        case .atmosphere: defaults = ("#EAE5F5","#FAF7FF","#282239","#605573","#6545A6")
        case .corporate: defaults = ("#EFF3F9","#FFFFFF","#142741","#536278","#234F8F")
        case .pure: defaults = ("#FAF9F7","#FFFFFF","#222222","#64605B","#2C2B2A")
        case .creator: defaults = ("#FFF1E9","#FFFAF7","#2B2024","#6D5159","#A62B4D")
        case .executive: defaults = ("#101012","#1D1D20","#FAF9FA","#BBBCC2","#D92D2B")
        }
        let dark = design.profileTheme == .dark || (design.profileTheme == .system && scheme == .dark)
        let light = design.profileTheme == .light || (design.profileTheme == .system && scheme == .light)
        var bg = dark ? "#111215" : light ? "#F4F4F5" : defaults.0
        var p = dark ? "#202125" : light ? "#FFFFFF" : defaults.1
        var i = dark ? "#FAFAFA" : light ? "#17171A" : defaults.2
        var m = dark ? "#BDBEC5" : light ? "#56575D" : defaults.3
        if let primary = studio.primaryColor, SpaceP.color(primary) {
            bg = primary
            let isDark = Self.luminance(primary) < 0.179
            p = isDark ? "#202125" : "#FFFFFF"
            i = isDark ? "#FFFFFF" : "#17171A"
            m = isDark ? "#DFDFDF" : "#444444"
        }
        var a = content.template == .obsidian && light ? "#30323A" : defaults.4
        switch design.accent {
        case .template: break
        case .red: a = "#C3292A"
        case .blue: a = "#275FBD"
        case .violet: a = "#7050B7"
        case .green: a = "#176C52"
        case .gold: a = "#EAC480"
        case .mono: a = "#35363A"
        }
        if let custom = studio.accentColor,SpaceP.color(custom) { a = custom }
        background = spaceColor(bg); panel = spaceColor(p); ink = spaceColor(i); muted = spaceColor(m); accent = spaceColor(a)
        onAccent = Self.luminance(a) < 0.179 ? .white : .black
    }
    static func luminance(_ hex:String) -> Double {
        let n = UInt32(hex.dropFirst(),radix:16) ?? 0
        func channel(_ x:UInt32)->Double { let c = Double(x)/255; return c <= 0.04045 ? c/12.92 : pow((c+0.055)/1.055,2.4) }
        return 0.2126*channel((n>>16)&255) + 0.7152*channel((n>>8)&255) + 0.0722*channel(n&255)
    }
}

/// Native approximation of the responsive website, using only the real draft
/// projection. No HTML execution, link prefetch, tracking or network calls.
@MainActor struct SpyderSpacePreview: View {
    let content: SpaceP.Content
    let images: [String:UIImage]
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var projected: SpaceP.Content { content.publicProjection }
    private var design: SpaceP.Design { projected.design ?? .init() }
    private var studio: SpaceP.Studio { projected.studio ?? .init() }
    private var palette: SpaceSitePalette { .init(content:projected,scheme:scheme) }
    private var radius: CGFloat { design.corners == .square ? 5 : 24 }
    private var centered: Bool { projected.template == .obsidian || projected.template == .pure }
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            if design.cover != .none { cover }
            VStack(alignment:centered ? .center : .leading,spacing:16) {
                if centered {
                    VStack(spacing:12) { avatar; heading; description }
                        .frame(maxWidth:.infinity)
                } else if projected.template == .corporate || projected.template == .executive {
                    ViewThatFits(in:.horizontal) {
                        HStack(alignment:.top,spacing:14) { avatar; heading }
                        VStack(alignment:.leading,spacing:12) { avatar; heading }
                    }
                    description
                } else { avatar; heading; description }
                if let phone = projected.phone { contact("phone",phone) }
                if let email = projected.email { contact("envelope",email) }
                ForEach(studio.sections.indices,id:\.self) { index in
                    section(studio.sections[index])
                }
            }.padding(18)
        }.frame(maxWidth:.infinity,alignment:.leading)
            .background {
                GeometryReader { proxy in
                    ZStack {
                        palette.background
                        if let key = studio.backgroundImage, let image = images[key] {
                            Image(uiImage:image).resizable().scaledToFill()
                                .frame(width:proxy.size.width,height:proxy.size.height)
                                .blur(radius:CGFloat(studio.blur)).clipped()
                            palette.background.opacity(reduceTransparency ? 0.95 : 0.75)
                        }
                    }
                }
            }
            .foregroundStyle(palette.ink)
            .clipShape(RoundedRectangle(cornerRadius:radius,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:radius,style:.continuous).strokeBorder(WalletTheme.divider,lineWidth:1))
    }
    private var cover: some View {
        GeometryReader { proxy in
            ZStack {
                if let key = studio.coverImage, let image = images[key] {
                    Image(uiImage:image).resizable().scaledToFill()
                        .frame(width:proxy.size.width,height:proxy.size.height).clipped()
                } else if design.cover == .soft {
                    LinearGradient(colors:[palette.panel,palette.accent],startPoint:.topLeading,endPoint:.bottomTrailing)
                } else {
                    // Original abstract geometry; native preview, not a remote image.
                    palette.accent
                    Circle().fill(palette.onAccent.opacity(0.13)).frame(width:proxy.size.width*0.65).offset(x:proxy.size.width*0.28,y:-70)
                    RoundedRectangle(cornerRadius:36).stroke(palette.onAccent.opacity(0.23),lineWidth:2)
                        .frame(width:proxy.size.width*0.65,height:120).rotationEffect(.degrees(-24)).offset(x:-proxy.size.width*0.28,y:30)
                }
            }
        }.frame(height:projected.template == .atmosphere ? 166 : 124).clipped().accessibilityHidden(true)
    }
    private var avatar: some View {
        Group {
            if let key = studio.avatar, let image = images[key] { Image(uiImage:image).resizable().scaledToFill() }
            else {
                Text(String(projected.title.prefix(1)).uppercased()).font(.largeTitle.bold()).frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }.frame(width:78,height:78).background(palette.panel).clipShape(Circle())
            .overlay(Circle().strokeBorder(palette.accent,lineWidth:2)).accessibilityHidden(true)
    }
    private var heading: some View {
        VStack(alignment:centered ? .center : .leading,spacing:7) {
            Text(projected.title.isEmpty ? sidText("Название", "Title", "Nomi") : projected.title)
                .font(.title.bold()).fixedSize(horizontal:false,vertical:true)
            if let role = projected.role { Text(role).font(.subheadline.weight(.medium)).foregroundStyle(palette.muted) }
        }.frame(maxWidth:.infinity,alignment:centered ? .center : .leading)
    }
    @ViewBuilder private var description: some View {
        if let bio = projected.bio,!bio.isEmpty { Text(bio).font(.body).fixedSize(horizontal:false,vertical:true) }
    }
    private func contact(_ symbol:String,_ value:String) -> some View {
        Label(value,systemImage:symbol).font(.subheadline)
            .padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .background(palette.panel,in:RoundedRectangle(cornerRadius:radius,style:.continuous))
            .fixedSize(horizontal:false,vertical:true)
    }
    private func section(_ section:SpaceP.Section) -> some View {
        VStack(alignment:.leading,spacing:9) {
            if let key = section.image,let image = images[key] {
                if section.kind == .person { Image(uiImage:image).resizable().scaledToFill().frame(width:62,height:62).clipShape(Circle()).accessibilityHidden(true) }
                else { Image(uiImage:image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius:radius,style:.continuous)).accessibilityHidden(true) }
            }
            Text(section.title).font(.headline).fixedSize(horizontal:false,vertical:true)
            if let role = section.role,!role.isEmpty { Text(role).font(.subheadline.weight(.medium)).foregroundStyle(palette.muted) }
            if let description = section.description,!description.isEmpty { Text(description).font(.subheadline).fixedSize(horizontal:false,vertical:true) }
            if let phone = section.phone,!phone.isEmpty { Label(phone,systemImage:"phone").font(.footnote) }
            if let email = section.email,!email.isEmpty { Label(email,systemImage:"envelope").font(.footnote) }
            if section.kind == .link, let url = section.url {
                Label(url,systemImage:"link").font(.footnote).padding(10)
                    .foregroundStyle(palette.onAccent).background(palette.accent,in:RoundedRectangle(cornerRadius:radius))
            }
        }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
            .background {
                if design.surface == .glass && !reduceTransparency {
                    RoundedRectangle(cornerRadius:radius,style:.continuous).fill(palette.panel.opacity(0.88))
                } else { RoundedRectangle(cornerRadius:radius,style:.continuous).fill(palette.panel) }
            }
    }
}
#endif
