import SwiftUI
import UIKit

struct GradeCarousel: View {
    @ObservedObject var store: DnevnikStore
    @Environment(\.eekr) private var palette
    @State private var selected: Grade?
    @State private var journal = false
    private struct CardEntry: Identifiable {
        let grade: Grade
        let final: Bool
        var id: String { (final ? "final-" : "grade-") + grade.id }
    }
    private var entries: [CardEntry] {
        let today = store.clock.day(Date())
        let period = store.data.reportingPeriods?.last { $0.start <= today && today <= $0.end }
        let final = store.prefs.showFinalInCarousel != false ? period.flatMap { store.data.analytics?[$0.id]?.final } ?? [] : []
        var seen = Set<String>()
        return (store.data.grades.map { CardEntry(grade: $0, final: false) } + final.map { CardEntry(grade: $0, final: true) })
            .filter { seen.insert($0.id).inserted }.sorted { $0.grade.date > $1.grade.date }
    }
    private var cardWidth: CGFloat {
        switch store.prefs.carouselSize {
        case "Компактный": return 126
        case "Крупный": return 208
        default: return 164
        }
    }
    var body: some View {
        EekrCard {
            HStack {
                Text("Успеваемость").font(EekrType.brand(14))
                Spacer()
                Button("Все оценки") { journal = true }.buttonStyle(EekrButtonStyle())
            }
            if entries.isEmpty { EekrCaption("Нет оценок в кэше") }
            else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(Array(entries.prefix(max(1, min(100, store.prefs.carouselLimit ?? 12))))) { entry in
                            let grade = entry.grade
                            Button {
                                if store.prefs.haptics && store.prefs.carouselHaptics != false { UISelectionFeedbackGenerator().selectionChanged() }
                                selected = grade
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    if store.prefs.carouselDateGroups == true && entries.first(where: { $0.grade.date.prefix(10) == grade.date.prefix(10) })?.id == entry.id {
                                        EekrCaption(grade.date.isEmpty ? "Без даты" : String(grade.date.prefix(10)), tone: palette.accent)
                                    }
                                    HStack {
                                        Text(grade.value).font(EekrType.brand(30, .title))
                                            .foregroundStyle(Color(eekrHex: gradeColorHex(grade.value, custom: store.prefs.gradeColors ?? [:])))
                                        Spacer()
                                        if let event = store.data.events?.first(where: { $0.category == .grades && $0.objectId == grade.id && !$0.read }) {
                                            Image(systemName: event.before == nil ? "circle.fill" : "arrow.triangle.2.circlepath")
                                                .foregroundStyle(palette.accent).accessibilityLabel(event.title)
                                        }
                                    }
                                    Text(grade.subject).font(EekrType.body(14)).lineLimit(2)
                                    if entry.final { EekrCaption("Итоговая", tone: palette.accent) }
                                    if store.prefs.showGradeWork != false, let type = grade.workType { EekrCaption(type) }
                                    if store.prefs.showGradeDate != false, let lessonDate = grade.lessonDate { EekrCaption("Работа · " + lessonDate) }
                                    if store.prefs.showGradeDate != false {
                                        let prefix = store.prefs.carouselDateGroups == true ? "Дата · " : "Выставлена · "
                                        EekrCaption(grade.date.isEmpty ? "Дата не указана" : prefix + String(grade.date.prefix(10)))
                                    }
                                    if store.prefs.showGradeWeight != false, let weight = grade.weight { EekrCaption("Вес · " + formattedAverage(weight)) }
                                }
                                .padding(12).frame(width: cardWidth, alignment: .leading)
                                .background(palette.raised, in: RoundedRectangle(cornerRadius: 16))
                                .overlay(RoundedRectangle(cornerRadius: 16).stroke(palette.border))
                            }.buttonStyle(.plain)
                        }
                    }.scrollTargetLayout()
                }.scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden)
                if store.prefs.showGradeAverage != false, let average = average(store.data.grades) { EekrCaption("Средний по кэшу (расчётный) · " + formattedAverage(average)) }
                let today = store.clock.day(Date())
                if let period = store.data.reportingPeriods?.last(where: { $0.start <= today && today <= $0.end }),
                   let report = store.data.analytics?[period.id] {
                    if store.prefs.showGradeAttendance != false, let attendance = report.attendance {
                        EekrCaption("Посещаемость · " + attendance.keys.sorted().map { $0 + ": " + String(attendance[$0] ?? 0) }.joined(separator: " · "))
                    }
                    if store.prefs.showGradeRank == true {
                        ForEach(Array((report.ranks ?? []).prefix(3))) { rank in EekrCaption(rank.subject + " · " + String(rank.position) + " из " + String(rank.participants)) }
                    }
                }
            }
        }
        .sheet(item: $selected) { GradeDetails(store: store, grade: $0) }
        .sheet(isPresented: $journal) { JournalScreen(store: store) }
    }
}

struct GradeDetails: View {
    @ObservedObject var store: DnevnikStore
    let grade: Grade
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScreenPages {
                EekrCard {
                    Text(grade.value).font(EekrType.brand(40, .largeTitle))
                        .foregroundStyle(Color(eekrHex: gradeColorHex(grade.value, custom: store.prefs.gradeColors ?? [:])))
                    Text(grade.subject).font(EekrType.brand(16))
                    EekrCaption("Выставлена · " + (grade.date.isEmpty ? "не указано" : grade.date))
                    if let date = grade.lessonDate { EekrCaption("Дата занятия · " + date) }
                    if let name = grade.teacher { EekrCaption("Преподаватель · " + name) }
                    if let work = grade.workType { EekrCaption("Тип работы · " + work) }
                    if let type = grade.gradingType { EekrCaption("Система оценок · " + type) }
                    if let value = grade.localizedValue, value != grade.value { EekrCaption("Представление · " + value) }
                    if let weight = grade.weight { EekrCaption("Вес · " + formattedAverage(weight)) }
                    if !grade.included { EekrCaption("Не учитывается в среднем") }
                    if let score = average(store.data.grades.filter { $0.subject == grade.subject }) {
                        EekrCaption("Средний по кэшу · " + formattedAverage(score))
                    }
                    ForEach((store.data.events ?? []).filter { $0.category == .grades && $0.objectId == grade.id }) { event in
                        Divider()
                        Text(event.title)
                        EekrCaption(event.detail)
                    }
                }
            }.navigationTitle("Оценка").toolbar { Button("Готово") { dismiss() } }
        }
    }
}

struct EventPreview: View {
    @ObservedObject var store: DnevnikStore
    let open: () -> Void
    var body: some View {
        EekrCard {
            Text("События").font(EekrType.brand(14))
            let selected = store.prefs.eventPreviewCategories ?? EventCategory.allCases
            let rows = (store.data.events ?? []).filter { !$0.archived && (store.prefs.eventPreviewUnreadOnly != true || !$0.read) && selected.contains($0.category) }
                .prefix(max(1,min(20,store.prefs.eventPreviewLimit ?? 3)))
            if rows.isEmpty { EekrCaption("Новые события появятся после синхронизации") }
            ForEach(Array(rows)) { event in
                Text(event.title)
                EekrCaption(event.detail)
            }
            Button("Все события", action: open).buttonStyle(EekrButtonStyle())
        }
    }
}

struct EventsScreen: View {
    @ObservedObject var store: DnevnikStore
    var initialEvent: String? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var category: EventCategory?
    @State private var filter = "Все"
    @State private var selected: AcademicEvent?
    @State private var confirmClear = false
    @State private var sourceGrade: Grade?
    @State private var sourceLesson: Lesson?
    private var visible: [AcademicEvent] {
        (store.data.events ?? []).filter { event in
            (category == nil || category == event.category) &&
            (filter == "Архив" ? event.archived : !event.archived) &&
            (filter != "Непрочитанные" || !event.read) &&
            (filter != "Закреплённые" || event.pinned) &&
            (filter != "Избранное" || event.favorite == true) && (filter != "Важные" || event.important) &&
            (query.isEmpty || (event.title + " " + event.detail).localizedCaseInsensitiveContains(query))
        }.sorted { first, second in
            if first.pinned != second.pinned { return first.pinned }
            if store.prefs.eventGroupMode == "category", first.category != second.category { return first.category.label < second.category.label }
            return store.prefs.eventOldestFirst == true ? first.detected < second.detected : first.detected > second.detected
        }
    }
    private func grade(for event: AcademicEvent) -> Grade? {
        guard event.category == .grades else { return nil }
        let history = (store.data.analytics ?? [:]).values.flatMap { ($0.marks ?? []) + ($0.final ?? []) }
        return (store.data.grades + history).first { $0.id == event.objectId }
    }
    private func group(_ event: AcademicEvent) -> String {
        if event.pinned { return "Закреплённые" }
        if store.prefs.eventGroupMode == "category" { return event.category.label }
        let clock = store.clock
        let day = clock.day(Date(timeIntervalSince1970: Double(event.detected) / 1000))
        let today = clock.day(Date())
        if day == today { return "Сегодня" }
        if day == clock.shift(today, -1) { return "Вчера" }
        if day >= clock.monday(today) { return "На этой неделе" }
        return "Ранее · " + day
    }
    private func modify(_ id: String, _ action: (inout AcademicEvent) -> Void) {
        store.edit { snapshot in
            if var events = snapshot.events, let index = events.firstIndex(where: { $0.id == id }) {
                action(&events[index])
                snapshot.events = events
            }
        }
    }
    var body: some View {
        NavigationStack {
            ScreenPages {
                EekrField(label: "Поиск событий", value: $query)
                EekrMenu("Категория", value: category?.label ?? "Все") {
                    Button("Все") { category = nil }
                    ForEach(EventCategory.allCases, id: \.self) { item in Button(item.label) { category = item } }
                }
                EekrMenu("Показать", value: filter) {
                    ForEach(["Все", "Непрочитанные", "Важные", "Избранное", "Закреплённые", "Архив"], id: \.self) { item in Button(item) { filter = item } }
                }
                Button("Прочитать все") {
                    store.edit { snapshot in snapshot.events = snapshot.events?.map { event in var copy = event; copy.read = true; return copy } }
                }.buttonStyle(EekrButtonStyle())
                if visible.isEmpty { EekrEmpty(title: "Событий нет") }
                ForEach(visible) { event in
                    if store.prefs.eventGroupMode != "none", visible.first(where: { group($0) == group(event) })?.id == event.id {
                        EekrCaption(group(event))
                    }
                    EekrCard {
                        Button {
                            modify(event.id) { $0.read = true }
                            selected = event
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                EekrCaption(event.category.label + (event.read ? "" : " · Новое"))
                                Text(event.title).font(EekrType.brand(13))
                                Text(event.detail)
                                EekrCaption(Date(timeIntervalSince1970: Double(event.detected) / 1000).formatted(.dateTime.day().month().hour().minute().timeZoneFor(store.clock.zone)))
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                        HStack {
                            Button { modify(event.id) { $0.favorite = !($0.favorite ?? false) } } label: { Image(systemName: event.favorite == true ? "star.fill" : "star") }.accessibilityLabel(event.favorite == true ? "Убрать из избранного" : "В избранное")
                            Button(event.pinned ? "Открепить" : "Закрепить") { modify(event.id) { $0.pinned.toggle() } }
                            Spacer()
                            Button(event.archived ? "Вернуть" : "Архив") { modify(event.id) { $0.archived.toggle() } }
                            Button("Удалить", role: .destructive) { store.edit { $0.events?.removeAll { $0.id == event.id } } }
                        }.font(.caption)
                    }
                }
                Button("Очистить историю", role: .destructive) { confirmClear = true }.buttonStyle(EekrButtonStyle(destructive: true))
            }
            .navigationTitle("Учебные события").toolbar { Button("Готово") { dismiss() } }
        }
        .confirmationDialog("Удалить историю событий этого аккаунта и группы?", isPresented: $confirmClear) {
            Button("Очистить", role: .destructive) { store.edit { $0.events = [] } }
        }
        .sheet(item: $selected) { event in
            NavigationStack {
                ScreenPages {
                    EekrCard {
                        Text(event.title).font(EekrType.brand(16))
                        Text(event.detail)
                        if let before = event.before { EekrCaption("Было · " + before) }
                        if let after = event.after { EekrCaption("Стало · " + after) }
                        if let mark = grade(for: event) {
                            Button("Открыть оценку") { sourceGrade = mark }.buttonStyle(EekrButtonStyle())
                        }
                        if event.category == .schedule, let lesson = store.data.lessons.first(where: { $0.id == event.objectId }) {
                            Button("Открыть занятие") { sourceLesson = lesson }.buttonStyle(EekrButtonStyle())
                        }
                        if event.category == .homework, let task = store.data.tasks.first(where: { $0.id == event.objectId }) {
                            Divider()
                            Text(task.subject).font(EekrType.brand(13))
                            Text(task.text)
                            EekrCaption("Срок · " + task.date)
                            Toggle("Выполнено (локально)", isOn: Binding(get: { store.data.done.contains(task.id) }, set: { value in store.edit { data in if value { data.done.insert(task.id) } else { data.done.remove(task.id) } } }))
                            ForEach(task.attachments.indices, id: \.self) { index in
                                let attachment = task.attachments[index]
                                let owner = store.account?.id ?? (store.manual ? "manual" : "demo")
                                StudyAttachmentRow(file: attachment, owner: owner, downloads: store.downloads, subject: task.subject) {
                                    try await store.reloadAttachment(task.id, attachment, owner: owner)
                                }
                            }
                        }
                        Button("Перейти к разделу") { store.route = event.category == .grades ? "grades" : event.category == .schedule ? "schedule" : event.category == .homework ? "homework" : "settings"; selected = nil; dismiss() }.buttonStyle(EekrButtonStyle())
                    }
                }.navigationTitle("Событие")
                    .sheet(item: $sourceGrade) { GradeDetails(store: store, grade: $0) }
                    .sheet(item: $sourceLesson) { LessonDetails(lesson: $0, store: store) }
            }
        }
        .task(id: initialEvent) {
            if let initialEvent, let event = store.data.events?.first(where: { $0.id == initialEvent }) {
                modify(event.id) { $0.read = true }
                selected = event
            }
        }
    }
}

struct SyncSettings: View {
    @ObservedObject var store: DnevnikStore
    @Environment(\.eekr) private var palette
    @State private var message = ""
    var body: some View {
        EekrCard {
            Text("Синхронизация").font(EekrType.brand(14))
            EekrMenu("Режим", value: (store.prefs.syncMode ?? .automatic).label) {
                ForEach(SyncMode.allCases, id: \.self) { mode in Button(mode.label) { store.configure { $0.syncMode = mode }; BackgroundSync.plan() } }
            }
            EekrMenu("Офлайн · недель расписания", value: String(store.prefs.offlineWeeks ?? 2)) {
                ForEach(1...5, id: \.self) { count in Button(String(count)) { store.configure { $0.offlineWeeks = count } } }
            }
            Button("Предзагрузить учебные данные") { Task { await store.refresh(force: true, horizon: (store.prefs.offlineWeeks ?? 2) - 1) } }.buttonStyle(EekrButtonStyle()).disabled(store.busy || store.account == nil)
            EekrCaption("При открытом приложении проверка примерно раз в минуту (кроме ручного и энергосберегающего режимов). В фоне iOS сама выбирает время; без push новые данные появляются при синхронизации.")
            ForEach(SyncSection.allCases, id: \.self) { section in
                let state = store.data.section(section)
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(section.label)
                        EekrCaption(state.status.map { $0 == 206 ? "Частично" : (200...299).contains($0) ? "Получено" : "Ошибка · HTTP \($0)" } ?? "Нет попыток")
                        if state.attempted > 0 { EekrCaption("Попытка · " + Date(timeIntervalSince1970: Double(state.attempted) / 1000).formatted(.dateTime.day().month().hour().minute())) }
                        if state.succeeded > 0 { EekrCaption("Успех · " + Date(timeIntervalSince1970: Double(state.succeeded) / 1000).formatted(.dateTime.day().month().hour().minute())) }
                        else { EekrCaption("Подтверждённого кэша нет") }
                        if state.available == false { EekrCaption("Недоступно текущему аккаунту") }
                    }
                    Spacer()
                    Button { Task { message = ""; do { try await store.refreshSection(section) } catch { message = error.localizedDescription } } } label: {
                        Image(systemName: "arrow.clockwise")
                    }.buttonStyle(EekrIconButtonStyle()).disabled(store.busy || store.account == nil).accessibilityLabel("Обновить " + section.label)
                }
            }
            if !message.isEmpty { EekrCaption(message, tone: palette.warning) }
        }
    }
}

struct AcademicSettings: View {
    @ObservedObject var store: DnevnikStore
    @State private var colorValue = ""
    @State private var selectedColor = "5"
    @State private var showEvents = false
    @State private var customLead = ""
    @Environment(\.scenePhase) private var scenePhase
    @State private var noticePermission = ""
    @State private var noticeMessage = ""
    @State private var requestingNotices = false
    var body: some View {
        gradeSettings
        eventSettings
        notificationSettings
    }
    private var gradeSettings: some View {
        EekrCard {
            Text("Успеваемость").font(EekrType.brand(14))
            EekrMenu("Карточек на главной", value: "\(store.prefs.carouselLimit ?? 12)") {
                ForEach([6, 12, 24, 48], id: \.self) { count in Button(String(count)) { store.configure { $0.carouselLimit = count } } }
            }
            Toggle("Итоговые оценки", isOn: Binding(get: { store.prefs.showFinalInCarousel != false }, set: { v in store.configure { $0.showFinalInCarousel = v } }))
            Toggle("Дата оценки", isOn: Binding(get: { store.prefs.showGradeDate != false }, set: { v in store.configure { $0.showGradeDate = v } }))
            Toggle("Вес оценки", isOn: Binding(get: { store.prefs.showGradeWeight != false }, set: { v in store.configure { $0.showGradeWeight = v } }))
            Toggle("Карусель на главной", isOn: Binding(get: { store.prefs.dashboard.contains("grades") }, set: { value in
                store.configure { p in if value && !p.dashboard.contains("grades") { p.dashboard.append("grades") }; if !value { p.dashboard.removeAll { $0 == "grades" } } }
            }))
            EekrMenu("Размер карточек", value: store.prefs.carouselSize ?? "Стандартный") {
                ForEach(["Компактный", "Стандартный", "Крупный"], id: \.self) { size in Button(size) { store.configure { $0.carouselSize = size } } }
            }
            EekrMenu("Вид журнала по умолчанию", value: store.prefs.journalMode ?? "Таблица") {
                ForEach(journalModes, id: \.self) { mode in Button(mode) { store.configure { $0.journalMode = mode } } }
            }
            Toggle("Группировать по дате", isOn: Binding(get: { store.prefs.carouselDateGroups == true }, set: { v in store.configure { $0.carouselDateGroups = v } }))
            Toggle("Тип работы", isOn: Binding(get: { store.prefs.showGradeWork != false }, set: { v in store.configure { $0.showGradeWork = v } }))
            Toggle("Средний балл", isOn: Binding(get: { store.prefs.showGradeAverage != false }, set: { v in store.configure { $0.showGradeAverage = v } }))
            Toggle("Посещаемость", isOn: Binding(get: { store.prefs.showGradeAttendance != false }, set: { v in store.configure { $0.showGradeAttendance = v } }))
            Toggle("Рейтинг", isOn: Binding(get: { store.prefs.showGradeRank == true }, set: { v in store.configure { $0.showGradeRank = v } }))
            Toggle("Отклик карточек", isOn: Binding(get: { store.prefs.carouselHaptics != false }, set: { v in store.configure { $0.carouselHaptics = v } }))
            Button("Сбросить параметры успеваемости") {
                store.configure { p in
                    p.carouselLimit = nil; p.carouselSize = nil; p.carouselDateGroups = nil; p.journalMode = nil
                    p.showFinalInCarousel = nil; p.showGradeDate = nil; p.showGradeWeight = nil; p.showGradeWork = nil
                    p.showGradeAverage = nil; p.showGradeAttendance = nil; p.showGradeRank = nil; p.carouselHaptics = nil; p.gradeColors = nil
                }
            }.buttonStyle(EekrButtonStyle())
            EekrMenu("Цвет оценки", value: selectedColor) {
                ForEach(["5","4","3","2","1","other"], id: \.self) { key in Button(key == "other" ? "Другие" : key) { selectedColor = key; colorValue = gradeColorHex(key, custom: store.prefs.gradeColors ?? [:]) } }
            }
            EekrField(label: "HEX RRGGBB", value: $colorValue)
            Button("Сохранить цвет") {
                store.configure { var colors = $0.gradeColors ?? [:]; colors[selectedColor] = colorValue.uppercased(); $0.gradeColors = colors }
            }.buttonStyle(EekrButtonStyle()).disabled(colorValue.count != 6 || UInt32(colorValue, radix: 16) == nil)
            Button("Сбросить цвета") { store.configure { $0.gradeColors = nil } }.buttonStyle(EekrButtonStyle())
        }
    }
    private var eventSettings: some View {
        EekrCard {
            Text("События").font(EekrType.brand(14))
            Toggle("Блок событий на главной", isOn: Binding(get: { store.prefs.dashboard.contains("events") }, set: { value in
                store.configure { p in if value && !p.dashboard.contains("events") { p.dashboard.append("events") }; if !value { p.dashboard.removeAll { $0 == "events" } } }
            }))
            EekrMenu("Событий на главной", value: String(store.prefs.eventPreviewLimit ?? 3)) {
                ForEach([1,3,5,10,20], id: \.self) { value in Button(String(value)) { store.configure { $0.eventPreviewLimit = value } } }
            }
            Toggle("Главная · только непрочитанные", isOn: Binding(get: { store.prefs.eventPreviewUnreadOnly == true }, set: { v in store.configure { $0.eventPreviewUnreadOnly = v } }))
            DisclosureGroup("Категории на главной") {
                ForEach(EventCategory.allCases, id: \.self) { category in
                    Toggle(category.label, isOn: Binding(get: { (store.prefs.eventPreviewCategories ?? EventCategory.allCases).contains(category) }, set: { enabled in
                        store.configure { p in var values = p.eventPreviewCategories ?? EventCategory.allCases; values.removeAll { $0 == category }; if enabled { values.append(category) }; p.eventPreviewCategories = values }
                    }))
                }
            }
            let groups = ["date": "По дням", "category": "По категориям", "none": "Без группировки"]
            EekrMenu("Группировка", value: groups[store.prefs.eventGroupMode ?? "date"]) {
                ForEach(["date","category","none"], id: \.self) { value in Button(groups[value]!) { store.configure { $0.eventGroupMode = value } } }
            }
            Toggle("Сначала старые события", isOn: Binding(get: { store.prefs.eventOldestFirst == true }, set: { v in store.configure { $0.eventOldestFirst = v } }))
            EekrMenu("Хранить историю", value: "\(store.prefs.historyDays ?? 90) дней") {
                ForEach([7, 30, 90, 180, 365], id: \.self) { days in Button("\(days) дней") { store.configure { $0.historyDays = days } } }
            }
            Button("Управление историей и архивом") { showEvents = true }.buttonStyle(EekrButtonStyle())
            Button("Сбросить параметры событий") {
                store.configure { p in p.eventPreviewLimit = nil; p.eventPreviewCategories = nil; p.eventPreviewUnreadOnly = nil; p.eventGroupMode = nil; p.eventOldestFirst = nil; p.historyDays = nil }
            }.buttonStyle(EekrButtonStyle())
        }.sheet(isPresented: $showEvents) { EventsScreen(store: store) }
    }
    private var notificationSettings: some View {
        EekrCard {
            Text("Уведомления · категории и доставка").font(EekrType.brand(14))
            Toggle("Уведомления", isOn: Binding(get: { store.prefs.notifications }, set: { enabled in
                store.configure { $0.notifications = enabled }
                if enabled { requestNotices() }
            }))
            EekrMenu("Профиль уведомлений", value: store.prefs.noticeProfile.label) {
                ForEach(NoticeProfile.allCases.filter { $0 != .custom }, id: \.self) { profile in
                    Button {
                        store.configure { prefs in profile.apply(to: &prefs) }
                        requestNotices()
                    } label: {
                        if store.prefs.noticeProfile == profile { Label(profile.label, systemImage: "checkmark") }
                        else { Text(profile.label) }
                    }
                }
            }
            EekrCaption("Изменение категорий и отдельных типов вручную создаёт пользовательский профиль.")
            EekrCaption("Разрешение iOS: " + noticePermission)
            if !noticeMessage.isEmpty { EekrCaption(noticeMessage) }
            Button("Запросить разрешение iOS") { requestNotices() }
                .buttonStyle(EekrButtonStyle()).disabled(requestingNotices)
            NotificationTestPanel()
            Toggle("Тихие часы", isOn: Binding(get: { store.prefs.quietStart != nil && store.prefs.quietEnd != nil }, set: { active in
                store.configure { $0.quietStart = active ? 22 : nil; $0.quietEnd = active ? 7 : nil }
            }))
            if let start = store.prefs.quietStart, let end = store.prefs.quietEnd {
                EekrMenu("С", value: String(format: "%02d:00", start)) {
                    ForEach(0..<24, id: \.self) { hour in Button(String(format: "%02d:00", hour)) { store.configure { $0.quietStart = hour } } }
                }
                EekrMenu("До", value: String(format: "%02d:00", end)) {
                    ForEach(0..<24, id: \.self) { hour in Button(String(format: "%02d:00", hour)) { store.configure { $0.quietEnd = hour } } }
                }
            }
            Toggle("Ежедневная сводка", isOn: Binding(get: { store.prefs.dailySummary == true }, set: { v in store.configure { $0.dailySummary = v } }))
            Toggle("Еженедельная сводка (воскресенье)", isOn: Binding(get: { store.prefs.weeklySummary == true }, set: { v in store.configure { $0.weeklySummary = v } }))
            EekrMenu("Время сводки", value: String(format: "%02d:00", store.prefs.summaryHour ?? 18)) {
                ForEach(0..<24, id: \.self) { hour in Button(String(format: "%02d:00", hour)) { store.configure { $0.summaryHour = hour } } }
            }
            EekrMenu("Задания · напоминать до конца дня", value: "\(store.prefs.homeworkLead ?? 60) мин") {
                ForEach([15, 30, 60, 180, 1440], id: \.self) { value in Button("\(value) мин") { store.configure { $0.homeworkLead = value } } }
            }
            EekrField(label: "Свой интервал задания (1–1440 мин)", value: $customLead).keyboardType(.numberPad)
            Button("Применить интервал") {
                if let value = Int(customLead), (1...1440).contains(value) { store.configure { $0.homeworkLead = value } }
            }.buttonStyle(EekrButtonStyle()).disabled(!(Int(customLead).map { (1...1440).contains($0) } ?? false))
            DisclosureGroup("Дни доставки уведомлений") {
                ForEach(1...7, id: \.self) { day in
                    Toggle(["Пн","Вт","Ср","Чт","Пт","Сб","Вс"][day-1], isOn: Binding(get: { (store.prefs.notificationDays ?? Array(1...7)).contains(day) }, set: { value in
                        store.configure { p in var days = p.notificationDays ?? Array(1...7); days.removeAll { $0 == day }; if value { days.append(day) }; p.notificationDays = days }
                    }))
                }
            }
            Toggle("Звук уведомлений", isOn: Binding(get: { store.prefs.noticeSound != false }, set: { v in store.configure { $0.noticeSound = v } }))
            Toggle("Объединять новые оценки", isOn: Binding(get: { store.prefs.groupGradeNotifications == true }, set: { v in store.configure { $0.groupGradeNotifications = v } }))
            ForEach(EventCategory.allCases, id: \.self) { category in
                Toggle("Уведомлять · " + category.label, isOn: Binding(get: { (store.prefs.enabledEvents ?? EventCategory.allCases).contains(category) }, set: { enabled in
                    store.configure { prefs in
                        var categories = prefs.enabledEvents ?? EventCategory.allCases
                        categories.removeAll { $0 == category }
                        if enabled { categories.append(category) }
                        prefs.enabledEvents = categories
                    }
                }))
            }
            DisclosureGroup("Отдельные типы уведомлений") {
                ForEach(EventCategory.allCases, id: \.self) { category in
                    Text(category.label).font(.caption.bold())
                    ForEach(noticeTypes.filter { $0.category == category }) { type in
                        Toggle(type.label, isOn: Binding(get: { !(store.prefs.disabledNoticeTypes ?? []).contains(type.id) }, set: { enabled in
                            store.configure { prefs in
                                var disabled = prefs.disabledNoticeTypes ?? []
                                disabled.removeAll { $0 == type.id }
                                if !enabled { disabled.append(type.id) }
                                prefs.disabledNoticeTypes = disabled
                            }
                        })).disabled(!(store.prefs.enabledEvents ?? EventCategory.allCases).contains(category))
                    }
                }
            }
            Toggle("Скрывать детали уведомлений", isOn: Binding(get: { store.prefs.hideEventDetails != false }, set: { value in store.configure { $0.hideEventDetails = value } }))
            Toggle("Скрывать оценки", isOn: Binding(get: { store.prefs.hideGradeDetails != false }, set: { v in store.configure { $0.hideGradeDetails = v } }))
            Toggle("Скрывать задания", isOn: Binding(get: { store.prefs.hideHomeworkDetails != false }, set: { v in store.configure { $0.hideHomeworkDetails = v } }))
            Toggle("Скрывать другие личные данные", isOn: Binding(get: { store.prefs.hidePersonalDetails != false }, set: { v in store.configure { $0.hidePersonalDetails = v } }))

        }
        .task(id: scenePhase) {
            if scenePhase == .active { noticePermission = await StudyNotifications.permissionDescription() }
        }
    }
    private func requestNotices() {
        guard !requestingNotices else { return }
        requestingNotices = true
        Task {
            let granted = await StudyNotifications.request()
            noticePermission = await StudyNotifications.permissionDescription()
            noticeMessage = granted ? "Уведомления разрешены iOS." : "Разреши уведомления в системных настройках iOS."
            if granted { await store.replanNotifications() }
            requestingNotices = false
        }
    }
}

private struct NotificationTestPanel: View {
    @Environment(\.scenePhase) private var phase
    @State private var report = ""
    @State private var message = ""
    @State private var receipt = ""
    @State private var running = false
    @State private var pollID = UUID()
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("Тестовое уведомление сейчас") { start(0) }
                .buttonStyle(EekrButtonStyle()).disabled(running)
            Button("Тест через 10 секунд (сверни приложение)") { start(10) }
                .buttonStyle(EekrButtonStyle()).disabled(running)
            if !message.isEmpty { EekrCaption(message) }
            if !receipt.isEmpty { EekrCaption(receipt) }
            DisclosureGroup("Диагностика доставки") {
                EekrCaption(report.isEmpty ? "Проверяем разрешения…" : report)
                Button("Обновить диагностику") { pollID = UUID() }.buttonStyle(EekrButtonStyle())
                if !report.isEmpty {
                    Button("Скопировать диагностику") {
                        UIPasteboard.general.string = [message, receipt, report].filter { !$0.isEmpty }.joined(separator: "\n")
                    }.buttonStyle(EekrButtonStyle())
                }
            }
            Button("Системные настройки уведомлений") {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
            }.buttonStyle(EekrButtonStyle())
            EekrCaption("В LiveContainer: удерживай карточку eekrDnevnik → Settings → Fixes → Fix Local Notification; разреши уведомления контейнеру в iOS. Системный баннер зависит от способа установки.")
        }
        .task(id: pollID) { await inspect() }
        .task(id: phase) { if phase == .active { pollID = UUID() } }
    }
    private func start(_ delay: TimeInterval) {
        guard !running else { return }
        running = true
        receipt = ""
        message = "Проверяем разрешение iOS…"
        Task {
            message = await StudyNotifications.test(delay: delay)
            running = false
            pollID = UUID()
        }
    }
    private func inspect() async {
        guard phase == .active else { return }
        for _ in 0..<20 {
            guard !Task.isCancelled else { return }
            let result = await StudyNotifications.testReceipt()
            receipt = result?.1 ?? ""
            report = await StudyNotifications.diagnostics()
            guard let state = result?.0, state == .pending || state == .submitting else { return }
            do { try await Task.sleep(for: .seconds(1)) }
            catch { return }
        }
    }
}

struct ExtraDashboardBlock: View {
    @ObservedObject var store: DnevnikStore
    let key: String
    @Environment(\.eekr) private var palette
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timer in
            let data = store.data
            let clock = store.clock
            let today = clock.day(timer.date)
            let day = dayState(data.lessons, timer.date, clock)
            let known = store.account == nil || data.weeks[clock.monday(today)] != nil
            let period = data.reportingPeriods?.last { $0.start <= today && today <= $0.end }
            let analytics = period.flatMap { data.analytics?[$0.id] }
            EekrCard {
                Text(dashboardBlockLabels[key] ?? key).font(EekrType.brand(14))
                switch key {
                case "current", "next", "nextDay":
                    let focus = key == "current" ? day.current : key == "next" ? (day.next ?? day.nextDay) : day.nextDay
                    if let focus {
                        Text(focus.name).font(EekrType.brand(18))
                        EekrCaption(focus.date + " · №\(focus.number) · " + focus.details)
                    } else { EekrCaption(known ? "Нет подходящего занятия в кэше" : "Расписание не загружено") }
                case "startTimer", "endTimer":
                    let end = key == "startTimer" ? (day.next ?? day.nextDay)?.startAt(clock) : day.current?.endAt(clock)
                    if let end, end > timer.date {
                        Text(timerInterval: timer.date...end, countsDown: true).font(EekrType.brand(30)).monospacedDigit()
                    } else { EekrCaption("Нет занятия с известным временем") }
                case "break":
                    if let minutes = day.breakMinutes { Text("\(minutes) мин").font(EekrType.brand(22)); EekrCaption(day.state) }
                    else { EekrCaption("Длительность не определена") }
                case "lessonProgress", "dayProgress":
                    if known { EekrProgress(value: key == "lessonProgress" ? day.progress : day.dayProgress) }
                    else { EekrCaption("Расписание не загружено") }
                case "remaining":
                    Text(known ? String(day.remaining) : "—").font(EekrType.brand(24))
                case "today", "tomorrow":
                    let date = key == "today" ? today : clock.shift(today, 1)
                    let rows = data.lessons.filter { $0.date == date }
                    if rows.isEmpty { EekrCaption(data.weeks[clock.monday(date)] == nil && store.account != nil ? "Расписание не загружено" : "Нет занятий") }
                    ForEach(rows) { lesson in
                        EekrCaption("№\(lesson.number) · " + lesson.name + " · " + lesson.start + (lesson.cancelled ? " · Отм." : ""), tone: lesson.cancelled ? palette.error : nil)
                    }
                    Button("Расписание") { store.route = "schedule" }.buttonStyle(EekrButtonStyle())
                case "average":
                    Text(average(analytics?.marks ?? data.grades).map(formattedAverage) ?? "—").font(EekrType.brand(28))
                    EekrCaption("Расчёт по сохранённым данным")
                case "final":
                    if let rows = analytics?.final, !rows.isEmpty { ForEach(rows) { EekrCaption($0.subject + " · " + $0.value) } }
                    else { EekrCaption("Нет доступных итогов в кэше") }
                case "rank":
                    if let rows = analytics?.ranks, !rows.isEmpty { ForEach(rows) { EekrCaption($0.subject + " · \($0.position) из \($0.participants)") } }
                    else { EekrCaption("Рейтинг недоступен или не загружен") }
                case "attendance":
                    if let counts = analytics?.attendance, !counts.isEmpty {
                        ForEach(counts.keys.sorted(), id: \.self) { status in EekrCaption(status + " · \(counts[status] ?? 0)") }
                    } else { EekrCaption("Нет подтверждённых данных") }
                case "goals":
                    if let goals = data.study?.goals, !goals.isEmpty {
                        ForEach(goals) { goal in EekrCaption(goal.title + " · \(goal.count)/\(goal.target)") }
                    } else { EekrCaption("Учебные цели пока не созданы") }
                    Button("Учебные инструменты") { store.route = "homework" }.buttonStyle(EekrButtonStyle())
                default: EmptyView()
                }
            }
        }
    }
}
