import SwiftUI

enum SpiderLegalDocument: String, Identifiable {
    case terms, privacy
    var id: String { rawValue }
    var title: String {
        self == .terms ? sidText("Условия использования", "Terms of Use") : sidText("Политика конфиденциальности", "Privacy Policy")
    }
    var paragraphs: [String] {
        switch self {
        case .terms:
            return [sidText("Это условия внутреннего тестирования Spider Messenger, версия \(SpiderGenesisPolicy.legalVersion). Приложение и сеть находятся на этапе испытаний; доставка, сохранность и доступность не гарантированы. Не используй тестовую сеть для критичных сообщений или единственной копии важных данных.", "These are the internal testing terms for Spider Messenger, version \(SpiderGenesisPolicy.legalVersion). The app and network are under test; delivery, data retention and availability are not guaranteed. Do not use this test network for critical messages or the only copy of important data.", "Bu Spider Messenger ichki sinovdan foydalanish shartlari, versiya \(SpiderGenesisPolicy.legalVersion). Ilova va tarmoq sinov bosqichida; yetkazib berish, ma’lumotlarning saqlanishi va xizmatning mavjudligi kafolatlanmaydi. Sinov tarmog‘idan muhim xabarlar yoki muhim ma’lumotlarning yagona nusxasi uchun foydalanmang."),
                    sidText("Создание Spider ID и общение не требуют оплаты, токенов или финансового кошелька. Не используй приложение для спама, угроз, преследования или незаконного контента. Уважай права собеседников.", "Creating a Spider ID and communicating require no fees, tokens or financial wallet. Do not use the app for spam, threats, harassment or unlawful content. Respect other people's rights.", "Spider ID yaratish va muloqot uchun to‘lov, token yoki moliyaviy hamyon talab qilinmaydi. Ilovadan spam, tahdid, ta’qib yoki noqonuniy kontent uchun foydalanmang. Boshqa odamlarning huquqlarini hurmat qiling."),
                    sidText("Ты отвечаешь за сохранение фразы восстановления. Без неё или другого доступного доверенного устройства восстановление может оказаться невозможным. Восстановление идентичности не восстанавливает автоматически историю сообщений.", "You are responsible for keeping your recovery phrase safe. Without it or another available trusted device, recovery may be impossible. Identity recovery does not automatically restore message history.", "Tiklash iborasini xavfsiz saqlash uchun siz javobgarsiz. U yoki mavjud ishonchli qurilma bo‘lmasa, kirishni tiklash imkonsiz bo‘lishi mumkin. ID tiklanishi xabarlar tarixini avtomatik tiklamaydi.")]
        case .privacy:
            return [sidText("Spider ID создаётся локально. Секретная фраза и приватные ключи не должны передаваться сетевым узлам. Публичный криптографический ID, сведения о доверенных устройствах и имя .spyder регистрируются в проверяемом реестре. Исторические записи блокчейна нельзя гарантированно удалить.", "Spider ID is created locally. Recovery words and private keys must not be sent to network nodes. Public cryptographic identity, trusted device records and your .spyder name are registered in a verifiable registry. Historical blockchain records cannot be guaranteed to be erased.", "Spider ID qurilmaning o‘zida yaratiladi. Tiklash so‘zlari va maxfiy kalitlar tarmoq tugunlariga yuborilmasligi kerak. Ochiq kriptografik ID, ishonchli qurilmalar yozuvlari va .spyder nomi tekshiriladigan reyestrda ro‘yxatga olinadi. Blokcheynning tarixiy yozuvlari o‘chirilishi kafolatlanmaydi."),
                    sidText("Коммуникационные узлы могут обрабатывать зашифрованные пакеты и технические данные маршрутизации, включая IP-адреса. Прямое соединение может раскрывать IP собеседнику. Приложение не обещает абсолютной анонимности. При использовании системных уведомлений Apple обрабатывает данные доставки уведомлений.", "Communication nodes may process encrypted packets and routing metadata, including IP addresses. Direct connections may disclose IP addresses to peers. The app does not promise absolute anonymity. When system notifications are used, Apple processes notification delivery data.", "Aloqa tugunlari shifrlangan paketlar va marshrutlashning texnik ma’lumotlarini, jumladan IP manzillarini qayta ishlashi mumkin. Bevosita ulanish suhbatdoshga IP manzilni oshkor qilishi mumkin. Ilova mutlaq anonimlikni va’da qilmaydi. Tizim bildirishnomalari ishlatilganda, Apple ularni yetkazish ma’lumotlarini qayta ishlaydi."),
                    sidText("История и личные данные хранятся на устройстве согласно текущей реализации. Настройки профиля в этой версии локальны, кроме публичного имени реестра. Резервное копирование требует отдельной настройки. Документ описывает внутренний пилот, а не окончательную политику публичного сервиса.", "History and personal data are stored on the device according to the current implementation. Profile settings in this version are local except for the public registry name. Backups require separate setup. This document describes the internal pilot, not a final public service policy.", "Tarix va shaxsiy ma’lumotlar joriy amalga oshirishga muvofiq qurilmada saqlanadi. Bu versiyada reyestrdagi ochiq nomdan tashqari profil sozlamalari mahalliydir. Zaxira nusxalash alohida sozlashni talab qiladi. Bu hujjat yakuniy ommaviy xizmat siyosati emas, ichki sinov versiyasi tavsifidir.")]
        }
    }
}

struct SpiderLegalView: View {
    let document: SpiderLegalDocument
    var body: some View {
        ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(document.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text(SpiderGenesisPolicy.legalVersion).font(.footnote).foregroundStyle(WalletTheme.secondary)
                    ForEach(document.paragraphs, id: \.self) { Text($0).font(.body) }
                }.frame(maxWidth: 620, alignment: .leading).padding(WalletTheme.pageInset).frame(maxWidth: .infinity)
        }.background(WalletTheme.canvas)
    }
}

struct SpiderLanguageMenu: View {
    @Binding var language: String
    var body: some View {
        Menu {
            Button { language = "ru" } label: { Label("Русский", systemImage: language == "ru" ? "checkmark" : "globe") }
            Button { language = "en" } label: { Label("English", systemImage: language == "en" ? "checkmark" : "globe") }
            Button { language = "uz" } label: { Label("O‘zbekcha", systemImage: language == "uz" ? "checkmark" : "globe") }
        } label: {
            Label(language.uppercased(), systemImage: "globe").font(.subheadline.weight(.medium)).frame(minHeight: 44)
        }.accessibilityLabel(sidText("Язык приложения", "App language"))
    }
}
