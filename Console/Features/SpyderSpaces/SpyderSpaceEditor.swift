#if SPYDER_MESSENGER_V2
import SwiftUI
import PhotosUI
import UIKit

/// Photo selection only stages a canonical JPEG in memory. Saving and server
/// upload are explicit actions handled by the parent editor.
@MainActor private struct SpacePhotoField: View {
    let title: String
    let image: UIImage?
    let hasAsset: Bool
    let allowed: () -> Bool
    let onSelect: (Data) -> Void
    let onRemove: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var selection: PhotosPickerItem?
    @State private var job: Task<Void,Never>?
    @State private var busy = false
    @State private var notice = ""
    @State private var generation = UUID()
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:12) {
                if let image { Image(uiImage:image).resizable().scaledToFill().frame(width:56,height:56).clipShape(RoundedRectangle(cornerRadius:12)).accessibilityHidden(true) }
                else { Image(systemName:"photo").frame(width:56,height:56).background(WalletTheme.surface,in:RoundedRectangle(cornerRadius:12)).accessibilityHidden(true) }
                PhotosPicker(selection:$selection,matching:.images) { Text(title).frame(minHeight:44,alignment:.leading) }
                    .disabled(busy || !allowed())
                Spacer()
                if busy { ProgressView() }
                else if hasAsset {
                    Button(role:.destructive,action:onRemove) { Image(systemName:"trash").frame(width:44,height:44) }
                        .buttonStyle(.borderless).accessibilityLabel(sidText("Убрать фото", "Remove photo", "Rasmni olib tashlash"))
                        .disabled(!allowed())
                }
            }
            if !notice.isEmpty { Text(notice).font(.caption).foregroundStyle(WalletTheme.secondary) }
        }
        .onChange(of:selection) { _, item in if let item,phase == .active { prepare(item) } }
        .onChange(of:phase) { _, next in
            if next == .background { cancel() }
            else if next == .active, let selection,!busy { prepare(selection) }
        }
        .onDisappear { cancel() }
    }
    private func cancel() {
        generation = UUID(); job?.cancel(); job = nil; busy = false; selection = nil; notice = ""
    }
    private func prepare(_ item:PhotosPickerItem) {
        guard allowed(),!busy else { return }
        let attempt = UUID(); generation = attempt; busy = true; notice = ""
        job = Task { @MainActor in
            defer { if generation == attempt { busy = false; selection = nil; job = nil } }
            do {
                guard let source = try await item.loadTransferable(type:Data.self), source.count <= 20*1024*1024 else { throw SpaceP.Failure.limit }
                let result = try await Task.detached(priority:.userInitiated) { try SpyderSpaceImage.prepare(source) }.value
                guard generation == attempt, allowed(), !Task.isCancelled, phase == .active else { return }
                onSelect(result)
            } catch {
                guard generation == attempt,allowed() else { return }
                notice = sidText("Не удалось подготовить изображение.", "Could not prepare the image.", "Rasmni tayyorlab bo‘lmadi.")
            }
        }
    }
}

@MainActor struct SpyderSpaceEditor: View {
    let title: String
    let initial: SpaceP.Draft
    let ticket: SpyderIdentitySessionTicket
    let remote: Bool
    let editable: Bool
    let visibilityEditable: Bool
    let loadAssets: () async throws -> [String:Data]
    let saveDraft: (SpaceP.Draft,[String:Data]) async throws -> Void
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var draft = SpaceP.Draft(content:.init())
    @State private var loaded = false
    @State private var busy = false
    @State private var preview = false
    @State private var notice = ""
    @State private var images: [String:UIImage] = [:]
    @State private var staged: [String:Data] = [:]
    @State private var storedSizes: [String:Int] = [:]
    @State private var job: Task<Void,Never>?
    @State private var generation = UUID()
    @State private var confirmSave = false
    @State private var confirmExit = false
    @State private var segment: SectionRequest?
    private struct SectionRequest: Identifiable {
        let id = UUID()
        let index: Int?
        let original: SpaceP.Section
    }
    private var boundSession: Bool { access.isCurrentIdentity(ticket,active:true) }
    private var current: Bool { boundSession && phase == .active }
    private var allowed: Bool { current && loaded && !busy && editable }
    private var dirty: Bool { loaded && draft != initial }
    private var withinQuota: Bool {
        draft.content.assets.reduce(0) { $0 + (staged[$1]?.count ?? storedSizes[$1] ?? SpaceP.spaceBytes+1) } <= SpaceP.spaceBytes
    }
    private var design: SpaceP.Design { draft.content.design ?? .init() }
    private var studio: SpaceP.Studio { draft.content.studio ?? .init() }
    var body: some View {
        Group {
            if loaded && boundSession {
                VStack(spacing:0) {
                    Picker(sidText("Студия", "Studio", "Studiya"),selection:$preview) {
                        Text(sidText("Редактор", "Editor", "Tahrirlash")).tag(false)
                        Text(sidText("Предпросмотр", "Preview", "Ko‘rib chiqish")).tag(true)
                    }.pickerStyle(.segmented).padding(.horizontal,WalletTheme.pageInset).padding(.vertical,10)
                    if preview {
                        ScrollView {
                            VStack(alignment:.leading,spacing:12) {
                                Text(sidText("Предпросмотр сайта · не публикация", "Site preview · not published", "Sayt ko‘rinishi · e’lon qilinmagan"))
                                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
                                SpyderSpacePreview(content:draft.content,images:images)
                            }.padding(WalletTheme.pageInset).frame(maxWidth:620).frame(maxWidth:.infinity)
                        }
                    } else { editorForm.disabled(!allowed) }
                    if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(WalletTheme.secondary).padding(.horizontal,20).padding(.vertical,6) }
                    if editable {
                        Button {
                            if remote { confirmSave = true } else { save() }
                        } label: {
                            if busy { ProgressView().tint(.white).frame(maxWidth:.infinity,minHeight:52) }
                            else { Text(remote ? sidText("Сохранить на сервере", "Save server draft", "Serverda saqlash") : sidText("Сохранить черновик", "Save draft", "Qoralamani saqlash")).spyderPrimaryButton() }
                        }.buttonStyle(.plain).disabled(!allowed || !dirty || !draft.valid || !withinQuota)
                            .opacity(!allowed || !dirty || !draft.valid || !withinQuota ? 0.45 : 1)
                            .padding(.horizontal,WalletTheme.pageInset).padding(.bottom,8)
                    }
                }
            } else {
                VStack(spacing:14) {
                    if busy { ProgressView(sidText("Загрузка черновика", "Loading draft", "Qoralama yuklanmoqda")) }
                    else {
                        Text(notice.isEmpty ? sidText("Черновик недоступен", "Draft unavailable", "Qoralama mavjud emas") : notice).multilineTextAlignment(.center)
                        Button(sidText("Повторить загрузку", "Reload", "Qayta yuklash")) { load() }.disabled(!current)
                    }
                }.padding(24).frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }.background(WalletTheme.canvas).foregroundStyle(WalletTheme.ink)
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(dirty || busy)
        .toolbar {
            if dirty || busy {
                ToolbarItem(placement:.topBarLeading) {
                    if busy {
                        Button(sidText("Отмена", "Cancel", "Bekor qilish")) { cancelWork() }
                    } else {
                        Button { confirmExit = true } label: {
                            Label(sidText("Назад", "Back", "Orqaga"),systemImage:"chevron.left")
                        }
                    }
                }
            }
        }
        .task { if !loaded && !busy { load() } }
        .onChange(of:phase) { _, next in
            if next == .background { clear() }
            else if next == .active && !loaded && !busy { load() }
        }
        .onChange(of:access.identitySessionEpoch) { _,_ in clear(); dismiss() }
        .onChange(of:access.unlocked) { _,value in if !value { clear(); dismiss() } }
        .onDisappear { clear() }
        .privacySensitive().modifier(SIDPrivacyShield())
        .overlay { if phase != .active { WalletTheme.canvas.ignoresSafeArea() } }
        .confirmationDialog(sidText("Сохранить данные на id.spyder.ac?", "Save data to id.spyder.ac?", "Ma’lumotlar id.spyder.ac saytida saqlansinmi?"), isPresented:$confirmSave,titleVisibility:.visible) {
            Button(sidText("Сохранить черновик", "Save draft", "Qoralamani saqlash")) { save() }
            Button(sidText("Отмена", "Cancel", "Bekor qilish"),role:.cancel) {}
        } message: {
            Text(sidText("На сервер отправятся все поля черновика и новые изображения, включая скрытые поля. Сайт не будет опубликован автоматически.", "All draft fields and new images, including hidden fields, will be sent to the server. The site will not be published automatically.", "Barcha qoralama maydonlari va yangi rasmlar, jumladan yashirilgan maydonlar serverga yuboriladi. Sayt avtomatik e’lon qilinmaydi."))
        }
        .confirmationDialog(sidText("Отменить несохранённые изменения?", "Discard unsaved changes?", "Saqlanmagan o‘zgarishlar bekor qilinsinmi?"),isPresented:$confirmExit,titleVisibility:.visible) {
            Button(sidText("Не сохранять", "Discard", "Saqlamaslik"),role:.destructive) { clear(); dismiss() }
            Button(sidText("Продолжить редактирование", "Keep editing", "Tahrirlashni davom ettirish"),role:.cancel) {}
        }
        .sheet(item:$segment) { request in
            SpaceSectionEditor(initial:request.original,existingImages:images,ticket:ticket) { value, photo in
                guard allowed else { return }
                if let index = request.index {
                    guard studio.sections.indices.contains(index),studio.sections[index] == request.original else { return }
                    updateStudio { $0.sections[index] = value }
                } else {
                    guard studio.sections.count < SpaceP.maxSections else { return }
                    updateStudio { $0.sections.append(value) }
                }
                if let photo { stage(photo) }
                prune()
            }
        }
    }
    private var editorForm: some View {
        Form {
            Section {
                TextField(sidText("Название", "Title", "Nomi"),text:$draft.content.title)
                Picker(sidText("Тип", "Type", "Turi"),selection:Binding(get:{draft.content.kind ?? .personal},set:{draft.content.kind=$0})) {
                    ForEach(SpaceP.Kind.allCases,id:\.self) { Text(spaceKindTitle($0)).tag($0) }
                }
                TextField(sidText("Должность или специализация", "Role or speciality", "Lavozim yoki mutaxassislik"),text:text(\.role))
                TextField(sidText("Описание", "About", "Tavsif"),text:text(\.bio),axis:.vertical).lineLimit(3...6)
                TextField(sidText("Телефон (+код страны)", "Phone (+country code)", "Telefon (+mamlakat kodi)"),text:text(\.phone)).keyboardType(.phonePad)
                TextField("Email",text:text(\.email)).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                Toggle(sidText("Показывать описание", "Show bio", "Tavsifni ko‘rsatish"),isOn:studioValue(\.showBio))
                Toggle(sidText("Показывать основные контакты", "Show main contacts", "Asosiy kontaktlarni ko‘rsatish"),isOn:studioValue(\.showContacts))
                if !draft.content.valid { Text(sidText("Проверь длину текста, телефон, email и секции.", "Check text lengths, phone, email and sections.", "Matn uzunligi, telefon, email va bo‘limlarni tekshiring.")).font(.caption).foregroundStyle(WalletTheme.accentText) }
            } header:{ Text(sidText("Содержание", "Content", "Mazmun")) }
            Section {
                SpacePhotoField(title:sidText("Аватар или логотип", "Avatar or logo", "Avatar yoki logotip"),image:studio.avatar.flatMap{images[$0]},hasAsset:studio.avatar != nil,allowed:{allowed},onSelect:{ select($0,\.avatar) },onRemove:{ updateStudio{$0.avatar=nil}; prune() })
                SpacePhotoField(title:sidText("Обложка", "Cover photo", "Muqova"),image:studio.coverImage.flatMap{images[$0]},hasAsset:studio.coverImage != nil,allowed:{allowed},onSelect:{ select($0,\.coverImage); if design.cover == .none { updateDesign{$0.cover = .art} } },onRemove:{ updateStudio{$0.coverImage=nil}; prune() })
                SpacePhotoField(title:sidText("Обои", "Wallpaper", "Fon rasmi"),image:studio.backgroundImage.flatMap{images[$0]},hasAsset:studio.backgroundImage != nil,allowed:{allowed},onSelect:{ select($0,\.backgroundImage) },onRemove:{ updateStudio{$0.backgroundImage=nil}; prune() })
                if studio.backgroundImage != nil {
                    LabeledContent(sidText("Размытие", "Blur", "Xiralashtirish")) { Text("\(studio.blur)") }
                    Slider(value:Binding(get:{Double(studio.blur)},set:{v in updateStudio{$0.blur=Int(v)}}),in:0...24,step:1)
                        .accessibilityLabel(sidText("Размытие обоев", "Wallpaper blur", "Fon xiraligi"))
                }
                if !withinQuota { Text(sidText("Изображения превышают 16 МБ.", "Images exceed 16 MB.", "Rasmlar 16 MB dan oshdi.")).font(.caption).foregroundStyle(WalletTheme.accentText) }
            } header:{ Text(sidText("Изображения", "Images", "Rasmlar")) }
            Section {
                Picker(sidText("Шаблон", "Template", "Andoza"),selection:$draft.content.template) {
                    ForEach(SpaceP.Template.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                Picker(sidText("Тема", "Theme", "Mavzu"),selection:designValue(\.profileTheme)) {
                    Text(sidText("Из шаблона", "Template", "Andoza")).tag(SpaceP.Theme.template)
                    Text(sidText("Светлая", "Light", "Yorug‘")).tag(SpaceP.Theme.light)
                    Text(sidText("Тёмная", "Dark", "Qorong‘i")).tag(SpaceP.Theme.dark)
                    Text(sidText("Системная", "System", "Tizim")).tag(SpaceP.Theme.system)
                }
                Picker(sidText("Акцент", "Accent", "Urg‘u"),selection:designValue(\.accent)) {
                    Text(sidText("Из шаблона", "Template", "Andoza")).tag(SpaceP.Accent.template)
                    Text(sidText("Красный", "Red", "Qizil")).tag(SpaceP.Accent.red)
                    Text(sidText("Синий", "Blue", "Ko‘k")).tag(SpaceP.Accent.blue)
                    Text(sidText("Фиолетовый", "Violet", "Binafsha")).tag(SpaceP.Accent.violet)
                    Text(sidText("Зелёный", "Green", "Yashil")).tag(SpaceP.Accent.green)
                    Text(sidText("Золотой", "Gold", "Oltin")).tag(SpaceP.Accent.gold)
                    Text(sidText("Монохром", "Mono", "Monoxrom")).tag(SpaceP.Accent.mono)
                }
                customColor(sidText("Основной цвет", "Primary color", "Asosiy rang"),key:\.primaryColor)
                customColor(sidText("Свой акцент", "Custom accent", "Maxsus urg‘u"),key:\.accentColor)
                Picker(sidText("Вид обложки", "Cover style", "Muqova uslubi"),selection:designValue(\.cover)) {
                    Text(sidText("Графика", "Art", "Grafika")).tag(SpaceP.Cover.art)
                    Text(sidText("Мягкий", "Soft", "Yumshoq")).tag(SpaceP.Cover.soft)
                    Text(sidText("Без обложки", "None", "Muqovasiz")).tag(SpaceP.Cover.none)
                }
                Picker(sidText("Углы", "Corners", "Burchaklar"),selection:designValue(\.corners)) {
                    Text(sidText("Скруглённые", "Rounded", "Yumaloq")).tag(SpaceP.Corners.rounded)
                    Text(sidText("Прямые", "Square", "To‘g‘ri")).tag(SpaceP.Corners.square)
                }
                Picker(sidText("Карточки", "Surfaces", "Kartalar"),selection:designValue(\.surface)) {
                    Text(sidText("Плотные", "Solid", "Yaxlit")).tag(SpaceP.Surface.solid)
                    Text(sidText("Полупрозрачные", "Glass", "Shaffof")).tag(SpaceP.Surface.glass)
                }
                Button(sidText("Вернуть оформление шаблона", "Reset template styling", "Andoza uslubini tiklash")) {
                    draft.content.design = .init(); updateStudio{ $0.primaryColor=nil; $0.accentColor=nil }
                }
            } header:{ Text(sidText("Оформление", "Design", "Dizayn")) }
            Section {
                ForEach(studio.sections.indices,id:\.self) { index in
                    HStack {
                        Button { segment = .init(index:index,original:studio.sections[index]) } label: {
                            VStack(alignment:.leading,spacing:3) {
                                Text(studio.sections[index].title).font(.body)
                                Text(spaceSectionTitle(studio.sections[index].kind)).font(.caption).foregroundStyle(WalletTheme.secondary)
                            }.frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                        }.buttonStyle(.plain)
                        Menu {
                            Button(sidText("Выше", "Move up", "Yuqoriga")) { move(index,-1) }.disabled(index == 0)
                            Button(sidText("Ниже", "Move down", "Pastga")) { move(index,1) }.disabled(index+1 == studio.sections.count)
                            Button(sidText("Удалить секцию", "Delete section", "Bo‘limni o‘chirish"),role:.destructive) { updateStudio{$0.sections.remove(at:index)}; prune() }
                        } label: { Image(systemName:"ellipsis.circle").frame(width:44,height:44) }.accessibilityLabel(sidText("Действия секции", "Section actions", "Bo‘lim amallari"))
                    }
                }
                Menu {
                    ForEach(SpaceP.SectionKind.allCases,id:\.self) { kind in
                        Button(spaceSectionTitle(kind)) { segment = .init(index:nil,original:.init(kind:kind)) }
                    }
                } label: { Label(sidText("Добавить секцию", "Add section", "Bo‘lim qo‘shish"),systemImage:"plus").frame(minHeight:44) }
                    .disabled(studio.sections.count >= SpaceP.maxSections)
            } header:{ Text(sidText("Секции", "Sections", "Bo‘limlar") + " · \(studio.sections.count)/16") } footer:{
                Text(sidText("Карточка сотрудника показывает должность и контакты. Она не даёт права на редактирование сайта.", "A person card displays their role and contacts. It does not grant website editing permissions.", "Xodim kartasi lavozim va kontaktlarni ko‘rsatadi. Saytni tahrirlash huquqini bermaydi."))
            }
            Section {
                Picker(sidText("Видимость следующей публикации", "Next publication visibility", "Keyingi e’lon ko‘rinishi"),selection:$draft.visibility) {
                    ForEach(SpaceP.Visibility.allCases,id:\.self) { Text(spaceVisibilityTitle($0)).tag($0) }
                }.disabled(!visibilityEditable)
            } footer: {
                Text(remote ? sidText("Это настройка черновика. Действующая публикация не изменится до отдельного действия.", "This is a draft setting. The live publication changes only after a separate action.", "Bu qoralama sozlamasi. Joriy e’lon alohida amaldan keyin o‘zgaradi.") : sidText("Локальный черновик недоступен посетителям независимо от этой настройки.", "A local draft is not accessible to visitors regardless of this setting.", "Mahalliy qoralama ushbu sozlamadan qat’i nazar tashrifchilarga ko‘rinmaydi."))
            }
        }
    }
    private func customColor(_ label:String,key:WritableKeyPath<SpaceP.Studio,String?>) -> some View {
        HStack {
            ColorPicker(label,selection:Binding(get:{
                let value = studio[keyPath:key] ?? "#111111"
                return spaceColor(value)
            },set:{ value in updateStudio{$0[keyPath:key]=spaceHex(value)} }),supportsOpacity:false)
            if studio[keyPath:key] != nil { Button(sidText("Сброс", "Reset", "Tiklash")) { updateStudio{$0[keyPath:key]=nil} }.buttonStyle(.borderless) }
            else { Text(sidText("Шаблон", "Default", "Andoza")).font(.caption).foregroundStyle(WalletTheme.secondary) }
        }
    }
    private func text(_ key:WritableKeyPath<SpaceP.Content,String?>) -> Binding<String> {
        .init(get:{draft.content[keyPath:key] ?? ""},set:{draft.content[keyPath:key]=SpaceP.optional($0)})
    }
    private func updateStudio(_ update:(inout SpaceP.Studio)->Void) { var value = studio; update(&value); draft.content.studio = value }
    private func updateDesign(_ update:(inout SpaceP.Design)->Void) { var value = design; update(&value); draft.content.design = value }
    private func studioValue<T>(_ key:WritableKeyPath<SpaceP.Studio,T>) -> Binding<T> { .init(get:{studio[keyPath:key]},set:{v in updateStudio{$0[keyPath:key]=v}}) }
    private func designValue<T>(_ key:WritableKeyPath<SpaceP.Design,T>) -> Binding<T> { .init(get:{design[keyPath:key]},set:{v in updateDesign{$0[keyPath:key]=v}}) }
    private func move(_ index:Int,_ offset:Int) {
        guard allowed,studio.sections.indices.contains(index),studio.sections.indices.contains(index+offset) else { return }
        updateStudio{$0.sections.swapAt(index,index+offset)}
    }
    private func stage(_ data:Data) {
        let key = SpyderSpaceImage.token(data)
        staged[key] = data; images[key] = SpyderSpaceImage.preview(data)
    }
    private func select(_ data:Data,_ key:WritableKeyPath<SpaceP.Studio,String?>) {
        guard allowed else { return }
        let token = SpyderSpaceImage.token(data); stage(data)
        updateStudio{$0[keyPath:key]=token}; prune()
    }
    private func prune() { let used = draft.content.assets; staged = staged.filter{used.contains($0.key)}; images = images.filter{used.contains($0.key)} }
    private func cancelWork() {
        generation = UUID(); job?.cancel(); job = nil; busy = false
        notice = remote ? sidText("Запрос отменён. Результат на сервере не подтверждён. Перед повтором проверь версию.", "Request cancelled. Server outcome not confirmed. Check the version before retrying.", "So‘rov bekor qilindi. Server natijasi tasdiqlanmadi. Qayta urinishdan oldin versiyani tekshiring.") : sidText("Операция отменена.", "Operation cancelled.", "Amal bekor qilindi.")
    }
    private func clear() {
        generation = UUID(); job?.cancel(); job = nil; loaded = false; busy = false; images = [:]; staged = [:]; storedSizes = [:]
        draft = .init(content:.init()); confirmSave = false; confirmExit = false; segment = nil; notice = ""
    }
    private func load() {
        guard current,!busy else { return }
        clear(); let attempt = generation; busy = true
        job = Task { @MainActor in
            defer { if generation == attempt { busy = false; job = nil } }
            do {
                let assets = try await loadAssets()
                guard generation == attempt,current,!Task.isCancelled else { return }
                guard Set(assets.keys) == initial.content.assets else { throw SpaceP.Failure.corrupt }
                var decoded:[String:UIImage] = [:]
                for (key,data) in assets {
                    guard let image = SpyderSpaceImage.preview(data) else { throw SpaceP.Failure.corrupt }
                    decoded[key] = image
                }
                images = decoded; storedSizes = assets.mapValues(\.count); draft = initial; loaded = true; preview = !editable
            } catch {
                if generation == attempt,current { notice = spaceNotice(error) }
            }
        }
    }
    private func save() {
        guard allowed,dirty,draft.valid,withinQuota else { return }
        busy = true; notice = ""; let attempt = generation, value = draft, assets = staged
        job = Task { @MainActor in
            defer { if generation == attempt { busy = false; job = nil } }
            do {
                try await saveDraft(value,assets)
                guard generation == attempt,current,!Task.isCancelled else { return }
                clear(); dismiss()
            } catch { if generation == attempt,current { notice = spaceNotice(error) } }
        }
    }
}

@MainActor private struct SpaceSectionEditor: View {
    let initial: SpaceP.Section
    let existingImages: [String:UIImage]
    let ticket: SpyderIdentitySessionTicket
    let saved: (SpaceP.Section,Data?) -> Void
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var section = SpaceP.Section()
    @State private var photo: Data?
    @State private var image: UIImage?
    private var current: Bool { access.isCurrentIdentity(ticket,active:phase == .active) }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(sidText("Название", "Title", "Nomi"),text:$section.title)
                    TextField(sidText("Описание", "Description", "Tavsif"),text:text(\.description),axis:.vertical).lineLimit(2...5)
                    if section.kind == .person { TextField(sidText("Должность", "Role", "Lavozim"),text:text(\.role)) }
                    if section.kind == .link { TextField("https://",text:text(\.url)).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled() }
                    if section.kind == .person || section.kind == .contact {
                        TextField(sidText("Телефон", "Phone", "Telefon"),text:text(\.phone)).keyboardType(.phonePad)
                        TextField("Email",text:text(\.email)).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    if section.kind == .person || section.kind == .photo {
                        SpacePhotoField(title:sidText("Выбрать фото", "Choose photo", "Rasm tanlash"),image:image,hasAsset:section.image != nil,allowed:{current},onSelect:{ data in
                            photo = data; image = SpyderSpaceImage.preview(data); section.image = SpyderSpaceImage.token(data)
                        },onRemove:{ photo=nil; image=nil; section.image=nil })
                    }
                    if !section.valid { Text(sidText("Заполни обязательные поля и проверь формат контактов.", "Fill required fields and check contact formats.", "Majburiy maydonlarni to‘ldiring va kontakt formatlarini tekshiring.")).font(.caption).foregroundStyle(WalletTheme.secondary) }
                }
            }.disabled(!current)
            .navigationTitle(spaceSectionTitle(initial.kind)).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button(sidText("Отмена", "Cancel", "Bekor qilish")) { dismiss() } }
                ToolbarItem(placement:.confirmationAction) { Button(sidText("Готово", "Done", "Tayyor")) { guard current,section.valid else { return }; saved(section,photo); dismiss() }.disabled(!section.valid || !current) }
            }
        }.onAppear { section = initial; if let key = initial.image { image = existingImages[key] } }
            .onChange(of:phase) { _,value in if value == .background { photo=nil; image=nil; section = .init(); dismiss() } }
            .onChange(of:access.identitySessionEpoch) { _,_ in dismiss() }
            .privacySensitive().modifier(SIDPrivacyShield())
    }
    private func text(_ key:WritableKeyPath<SpaceP.Section,String?>)->Binding<String> {
        .init(get:{section[keyPath:key] ?? ""},set:{section[keyPath:key]=SpaceP.optional($0)})
    }
}
#endif
