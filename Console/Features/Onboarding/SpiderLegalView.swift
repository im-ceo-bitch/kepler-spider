import SwiftUI

enum SpiderLegalDocument: String, Identifiable {
    case terms, privacy
    var id: String { rawValue }
    var title: String {
        self == .terms ? sidText("Условия использования", "Terms of Use", "Foydalanish shartlari") : sidText("Политика конфиденциальности", "Privacy Policy", "Maxfiylik siyosati")
    }
    var address: URL? {
        SpyderOperator.link(self == .terms ? "SpyderTermsURL" : "SpyderPrivacyURL")
    }

    var details: [String] {
        switch self {
        case .terms:
            return [sidText("Спам, угрозы, травля, выдача себя за другого человека и распространение материалов без согласия запрещены. В запросе на переписку и профиле собеседника можно пожаловаться и заблокировать переписку на этом устройстве.",
                            "Spam, threats, bullying, impersonation and nonconsensual distribution are prohibited. Report a person or block a conversation on this device from a message request or the person’s profile.",
                            "Spam, tahdid, tazyiq, o‘zini boshqa odam deb ko‘rsatish va roziliksiz tarqatish taqiqlanadi. Xabar so‘rovi yoki suhbatdosh profilidan shikoyat yuboring yoki shu qurilmada suhbatni bloklang.")]
        case .privacy:
            return [
                sidText("При подключении уведомлений сервис получает публичный ID и токен доставки Apple. В уведомление не включается текст переписки. Управлять подпиской можно в настройках Spider ID.",
                        "When you enable notifications the service receives your public ID and Apple delivery token. The alert excludes message text. Manage your subscription in Spider ID settings.",
                        "Bildirishnomalar yoqilganda xizmat ochiq ID va Apple yetkazish tokenini oladi. Xabar matni bildirishnomaga qo‘shilmaydi. Obunani Spider ID sozlamalarida boshqaring."),
                sidText("В подключённую службу обращений передаются публичный ID, подпись, номер запроса и время. Жалоба также содержит ID собеседника, причину и сертификат устройства. Текст чатов и файлы не прикладываются. Статус доступен 30 дней после закрытия обращения.",
                        "The configured service receives a public ID, signature, request number and time. A report also includes the other person's ID, reason and device certificate. Chat text and files are excluded. Status remains available for 30 days after closure.",
                        "Ulangan xizmat ochiq ID, imzo, murojaat raqami va vaqtini oladi. Shikoyatda suhbatdosh ID si, sabab va qurilma sertifikati ham bo‘ladi. Chat matni va fayllar qo‘shilmaydi. Holat yopilgandan so‘ng 30 kun ko‘rinadi."),
                sidText("Запрос на удаление аккаунта доступен в настройках Spider ID при подключении службы обращений. Локальные ключи, Spider Pass и копии у собеседников сохраняются.",
                        "With the service configured, request account deletion in Spider ID settings. Local keys, Spider Pass and recipients’ copies remain.",
                        "Xizmat ulanganda Spider ID sozlamalarida akkauntni o‘chirishni so‘rashingiz mumkin. Mahalliy kalitlar, Spider Pass va suhbatdoshlardagi nusxalar saqlanadi."),
                sidText("Если подключён ChatGPT, OpenAI обрабатывает данные входа и запросы к модели. Перед отправкой показывается текст. Прошлые запросы добавляются только по твоему выбору. Сохранять записи и искать в сейфе можно локально.",
                        "If you connect ChatGPT, OpenAI processes sign-in data and model requests. Review the text before sending. Earlier prompts are included only if you choose. Vault search and saving are available locally.",
                        "ChatGPT ulansa, OpenAI kirish ma’lumotlari va so‘rovlarni qayta ishlaydi. Yuborishdan oldin matn ko‘rsatiladi. Avvalgi so‘rovlar faqat tanlovingiz bilan qo‘shiladi. Seyfda mahalliy izlash va saqlash mumkin.")
            ]
        }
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
                    Text(document.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader).accessibilityIdentifier("legal." + document.rawValue)
                    if let url = document.address {
                        Link(destination: url) {
                            Label(sidText("Открыть на сайте", "Open on website", "Saytda ochish"), systemImage: "arrow.up.right.square")
                        }.frame(minHeight: 44).accessibilityIdentifier("legal.website")
                    }
                    Text(SpiderGenesisPolicy.legalVersion).font(.footnote).foregroundStyle(WalletTheme.secondary)
                    ForEach(document.paragraphs + document.details, id: \.self) { Text($0).font(.body) }
                    if let url = SpyderOperator.link("SpyderSupportURL") {
                        Link(sidText("Связаться с поддержкой", "Contact support", "Yordamga murojaat qilish"), destination: url)
                            .frame(minHeight: 44)
                    }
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
