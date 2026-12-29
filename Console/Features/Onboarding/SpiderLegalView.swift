import SwiftUI

enum SpiderLegalDocument: String, Identifiable {
    case terms, privacy
    var id: String { rawValue }
    var title: String {
        self == .terms ? sidText("Условия использования", "Terms of Use", "Foydalanish shartlari") : sidText("Политика конфиденциальности", "Privacy Policy", "Maxfiylik siyosati")
    }
    var address: URL? {
        SpyderOperator.link(self == .terms ? "SpyderTermsURL" : "SpyderPrivacyURL", language: sidText("ru", "en", "uz"))
    }
    static var supportAddress: URL? {
        SpyderOperator.link("SpyderSupportURL", language: sidText("ru", "en", "uz"))
    }

    private var supportNotice: [String] {
        guard Self.supportAddress?.host == "messenger.spyder.ac" else { return [] }
        return [sidText("На сайте поддержки можно задать вопрос без электронной почты. Вопрос и ответ доступны по секретному номеру 30 дней. По этому же номеру их можно удалить раньше. Cloudflare обрабатывает IP-адрес и технические данные браузера. Обработка может происходить за пределами Узбекистана.",
                        "You can contact support on the website without email. Use your secret number to read the question and reply for 30 days or delete them sooner. Cloudflare processes your IP address and technical browser data. Processing may occur outside Uzbekistan.",
                        "Yordam saytida elektron pochtasiz savol berishingiz mumkin. Maxfiy raqam orqali savol va javobni 30 kun davomida o‘qish yoki oldinroq o‘chirish mumkin. Cloudflare IP manzil va brauzerning texnik ma’lumotlarini qayta ishlaydi. Ma’lumotlar O‘zbekistondan tashqarida qayta ishlanishi mumkin.")]
    }

    var details: [String] {
        switch self {
        case .terms:
            return [sidText("Спам, угрозы, травля, выдача себя за другого человека и распространение материалов без согласия запрещены. В запросе на переписку и профиле собеседника можно пожаловаться и заблокировать переписку на этом устройстве.",
                            "Spam, threats, bullying, impersonation and nonconsensual distribution are prohibited. Report a person or block a conversation on this device from a message request or the person’s profile.",
                            "Spam, tahdid, tazyiq, o‘zini boshqa odam deb ko‘rsatish va roziliksiz tarqatish taqiqlanadi. Xabar so‘rovi yoki suhbatdosh profilidan shikoyat yuboring yoki shu qurilmada suhbatni bloklang.")]
        case .privacy:
            return supportNotice + [
                sidText("Если включить уведомления, служба доставки получит публичный ID и токен устройства. Служба Apple Push Notification service (APNs) обрабатывает токен и данные доставки. Текста чата в уведомлении нет. Отключить подписку можно в настройках Spider ID.",
                        "If you enable notifications, the delivery service receives your public ID and device token. Apple Push Notification service (APNs) processes the token and delivery data. Alerts exclude chat text. Unsubscribe in Spider ID settings.",
                        "Bildirishnomalarni yoqsangiz, yetkazish xizmati ochiq ID va qurilma tokenini oladi. Apple Push Notification service (APNs) token va yetkazish ma’lumotlarini qayta ishlaydi. Bildirishnomada chat matni bo‘lmaydi. Obunani Spider ID sozlamalarida o‘chirishingiz mumkin."),
                sidText("В подключённую службу обращений передаются публичный ID, подпись, номер запроса и время. Жалоба также содержит ID собеседника, причину и сертификат устройства. Текст чатов и файлы не прикладываются. Статус доступен 30 дней после закрытия обращения.",
                        "The configured service receives a public ID, signature, request number and time. A report also includes the other person's ID, reason and device certificate. Chat text and files are excluded. Status remains available for 30 days after closure.",
                        "Ulangan xizmat ochiq ID, imzo, murojaat raqami va vaqtini oladi. Shikoyatda suhbatdosh ID si, sabab va qurilma sertifikati ham bo‘ladi. Chat matni va fayllar qo‘shilmaydi. Holat yopilgandan so‘ng 30 kun ko‘rinadi."),
                sidText("В настройках Spider ID можно удалить аккаунт подключённого сервиса. Способ и срок удаления указаны перед подтверждением. Ключи, история на устройстве, Spider Pass и копии сообщений у собеседников сохраняются.",
                        "In Spider ID settings you can delete a connected service account. Review the process and timing before confirming. Local keys, chat history on your device, Spider Pass and recipients’ copies remain.",
                        "Spider ID sozlamalarida ulangan xizmat akkauntini o‘chirishingiz mumkin. Tasdiqlashdan oldin o‘chirish tartibi va muddati ko‘rsatiladi. Kalitlar, qurilmadagi tarix, Spider Pass va suhbatdoshlardagi nusxalar saqlanadi."),
                sidText("При немедленном удалении сервис сохраняет служебную метку (HMAC), чтобы заблокировать восстановление удалённого аккаунта. Она вычисляется из идентификатора с помощью секретного ключа сервиса. Метка может храниться дольше квитанции. Жалобы других пользователей могут остаться у модераторов.",
                        "For immediate deletion, the service retains a keyed tag (HMAC) to prevent restoration of a deleted account. It is derived from an identifier using a secret service key. The tag may outlast the receipt. Moderators may retain reports filed by other users.",
                        "Darhol o‘chirishda xizmat akkauntning qayta tiklanishiga yo‘l qo‘ymaslik uchun xizmat belgisini (HMAC) saqlaydi. Belgi identifikator va xizmatning maxfiy kaliti yordamida hisoblanadi. Belgi tasdiqnomadan uzoqroq saqlanishi mumkin. Boshqa foydalanuvchilar yuborgan shikoyatlar moderatorlarda qolishi mumkin."),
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
            return [sidText("Spider ID создаётся локально. Секретная фраза и приватные ключи не должны передаваться сетевым узлам. Публичный криптографический ID, сведения о доверенных устройствах и имя .spyder регистрируются в проверяемом реестре. Удаление аккаунта не стирает историю публичного реестра, включая записи имени .spyder.", "Spider ID is created locally. Recovery words and private keys must not be sent to network nodes. Public cryptographic identity, trusted device records and your .spyder name are registered in a verifiable registry. Deleting the account does not erase public registry history, including .spyder name records.", "Spider ID qurilmaning o‘zida yaratiladi. Tiklash so‘zlari va maxfiy kalitlar tarmoq tugunlariga yuborilmasligi kerak. Ochiq kriptografik ID, ishonchli qurilmalar yozuvlari va .spyder nomi tekshiriladigan reyestrda ro‘yxatga olinadi. Akkauntni o‘chirish ochiq reyestr tarixini, jumladan .spyder nomi yozuvlarini o‘chirmaydi."),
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
                                .frame(minHeight: 44)
                        }.accessibilityIdentifier("legal.website")
                    }
                    Text(SpiderGenesisPolicy.legalVersion).font(.footnote).foregroundStyle(WalletTheme.secondary)
                    ForEach(document.paragraphs + document.details, id: \.self) { Text($0).font(.body) }
                    if let url = SpiderLegalDocument.supportAddress {
                        Link(destination: url) {
                            Label(sidText("Связаться с поддержкой", "Contact support", "Yordamga murojaat qilish"),
                                  systemImage: "arrow.up.right.square").frame(minHeight: 44)
                        }.accessibilityIdentifier("legal.support")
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
