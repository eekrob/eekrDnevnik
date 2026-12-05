import SwiftUI
import UIKit

struct ScheduleScreen: View {
    @ObservedObject var store: DnevnikStore
    @Environment(\.eekr) private var palette
    @State private var scope = "Сегодня"
    @State private var date = Date()
    @State private var query = ""
    @State private var filter = "Все"
    @State private var selected: Lesson?
    @State private var calendar = false
    @State private var options = false
    @State private var editor = false
    @State private var export: URL?
    @State private var calendarMessage = ""
    @State private var batchCalendar = false
    private var clock: StudyClock { store.prefs.clock }
    private var start: String {
        let day = clock.day(date)
        switch scope {
        case "Неделя": return clock.monday(day)
        case "Месяц": return clock.firstMonth(day)
        default: return day
        }
    }
    private var finish: String {
        switch scope {
        case "Неделя": clock.shift(start, 6)
        case "Месяц": clock.shift(clock.month(start, 1), -1)
        default: start
        }
    }
    private var rows: [Lesson] {
        let range = start...finish
        return store.data.lessons.filter {
            range.contains($0.date) &&
                (query.isEmpty || [$0.name, $0.teacher, $0.room, $0.topic ?? ""].contains(where: { $0.localizedCaseInsensitiveContains(query) })) &&
                (filter == "Все" || ($0.cancelled == (filter == "Отменённые")))
        }
    }
    var body: some View {
        ScreenPages {
            Text("Расписание").font(EekrType.brand(23, .title))
            Button("eekr Schedule · Настройки и преподаватели") { options = true }.buttonStyle(EekrButtonStyle())
            if let label = store.data.scheduleAppearance?.weekLabel(start, clock) { EekrCaption(label) }
            EekrMenu("Период", value: scope) {
                ForEach(["Сегодня", "Завтра", "Неделя", "Месяц", "Дата"], id: \.self) { option in
                    Button(option) { setScope(option) }
                }
            }
            HStack(spacing: 8) {
                if scope == "Неделя" || scope == "Месяц" {
                    Button { move(-1) } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(EekrIconButtonStyle()).accessibilityLabel("Назад")
                    Button { move(1) } label: { Image(systemName: "chevron.right") }
                        .buttonStyle(EekrIconButtonStyle()).accessibilityLabel("Вперёд")
                }
                EekrCaption(start == finish ? start : "\(start) — \(finish)")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { calendar = true } label: { Image(systemName: "calendar") }.buttonStyle(EekrIconButtonStyle()).accessibilityLabel("Выбрать дату")
                if !rows.isEmpty {
                    Menu {
                        ShareLink(item: rows.map(exportLine).joined(separator: "\n")) { Label("Текстом", systemImage: "text.alignleft") }
                        Button("Подготовить PDF") { export = makeExport(rows, pdf: true) }
                        Button("Подготовить изображение") { export = makeExport(rows, pdf: false) }
                        Button("Добавить показанные занятия в календарь") { batchCalendar = true }
                    } label: { Image(systemName: "square.and.arrow.up").font(.system(size: 17, weight: .medium)).foregroundStyle(palette.accent)
                        .frame(width: 44, height: 44).background(palette.raised, in: .rect(cornerRadius: palette.control))
                        .overlay { RoundedRectangle(cornerRadius: palette.control).strokeBorder(palette.border) } }
                    .buttonStyle(.plain).accessibilityLabel("Поделиться расписанием")
                }
            }
            if !calendarMessage.isEmpty { EekrCaption(calendarMessage) }
            if let export { ShareLink(item: export) { Label(export.pathExtension == "pdf" ? "Поделиться PDF" : "Поделиться изображением", systemImage: "square.and.arrow.up") }.buttonStyle(EekrButtonStyle()) }
            EekrField(label: "Предмет, тема, преподаватель или кабинет", value: $query)
            EekrMenu("Статус занятий", value: filter) {
                ForEach(["Все", "Действующие", "Отменённые"], id: \.self) { option in Button(option) { filter = option } }
            }
            if store.manual { Button("Добавить занятие") { editor = true }.buttonStyle(EekrButtonStyle(emphasized: true)) }
            if rows.isEmpty { EekrEmpty(title: "Занятий не видно", detail: "Проверь дату, фильтры и статус синхронизации.") }
            ForEach(Dictionary(grouping: rows, by: \.date).keys.sorted(), id: \.self) { day in
                EekrCaption(day, tone: palette.accent)
                ForEach(rows.filter { $0.date == day }) { lesson in
                    Button { selected = lesson } label: { LessonCard(lesson: lesson, pairs: store.prefs.pairs, color: store.data.scheduleAppearance?.colors[lesson.name]) }.buttonStyle(.plain)
                }
            }
        }
        .task(id: "\(start)|\(scope)|\(store.account?.cacheKey ?? "")") {
            await store.refresh(start, horizon: scope == "Месяц" ? 4 : 0)
        }
        .confirmationDialog("Добавить занятия в календарь?", isPresented: $batchCalendar, titleVisibility: .visible) {
            Button("Добавить") {
                Task {
                    do { calendarMessage = "Событий добавлено: \(try await CalendarExport.save(rows, clock))" }
                    catch { calendarMessage = error.localizedDescription }
                }
            }
        } message: { Text("Занятия с указанным временем попадут в календарь по умолчанию.") }
        .sheet(item: $selected) { lesson in LessonDetails(lesson: lesson, store: store) }
        .sheet(isPresented: $calendar) {
            NavigationStack {
                DatePicker("Дата", selection: $date, displayedComponents: .date)
                    .datePickerStyle(.graphical).environment(\.timeZone, clock.zone).padding()
                    .navigationTitle("Календарь").toolbar { Button("Готово") { scope = "Дата"; calendar = false } }
            }.presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $options) { ScheduleOptionsScreen(store: store, day: clock.day(date)) }
        .sheet(isPresented: $editor) { LessonEditor(date: clock.day(date), store: store) }
    }
    private func setScope(_ value: String) {
        scope = value
        if value == "Сегодня" { date = Date() }
        if value == "Завтра" { date = clock.at(clock.shift(clock.day(Date()), 1), "12:00") ?? Date() }
        if value == "Дата" { calendar = true }
        export = nil
    }
    private func move(_ by: Int) {
        let new = scope == "Месяц" ? clock.month(start, by) : clock.shift(start, by * 7)
        if let value = clock.at(new, "12:00") { date = value }
        export = nil
    }
    private func exportLine(_ lesson: Lesson) -> String {
        "\(lesson.date) · №\(lesson.number) · \(lesson.name) · \(lesson.details)" + (lesson.cancelled ? " · Отм." : "")
    }
    @MainActor private func makeExport(_ rows: [Lesson], pdf: Bool) -> URL? {
        let lines = rows.map(exportLine)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("eekr-\(UUID().uuidString)." + (pdf ? "pdf" : "png"))
        let font = UIFont.systemFont(ofSize: 16)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.darkText, .paragraphStyle: paragraph]
        let page = CGRect(x: 0, y: 0, width: 680, height: 840)
        let textWidth = page.width - 72
        let entries = lines.map { NSAttributedString(string: $0, attributes: attributes) }
        let heights = entries.map { ceil($0.boundingRect(with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                                                         options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height) + 9 }
        func drawHeader() {
            ("eekrDnevnik · Расписание" as NSString).draw(at: CGPoint(x: 36, y: 26), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 22), .foregroundColor: UIColor.darkText])
        }
        do {
            if pdf {
                let renderer = UIGraphicsPDFRenderer(bounds: page)
                try renderer.writePDF(to: url) { context in
                    context.beginPage()
                    drawHeader()
                    var y: CGFloat = 76
                    for index in entries.indices {
                        let height = heights[index]
                        if y + height > page.height - 32 { context.beginPage(); drawHeader(); y = 76 }
                        entries[index].draw(in: CGRect(x: 36, y: y, width: textWidth, height: height))
                        y += height
                    }
                }
            } else {
                let height = max(160, 100 + heights.reduce(0, +))
                guard height < 14_000 else { return nil }
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                let renderer = UIGraphicsImageRenderer(size: CGSize(width: page.width, height: height), format: format)
                let bytes = renderer.pngData { context in
                    UIColor.white.setFill()
                    context.fill(CGRect(x: 0, y: 0, width: page.width, height: height))
                    drawHeader()
                    var y: CGFloat = 76
                    for index in entries.indices {
                        entries[index].draw(in: CGRect(x: 36, y: y, width: textWidth, height: heights[index]))
                        y += heights[index]
                    }
                }
                try bytes.write(to: url, options: [.atomic, .completeFileProtection])
            }
            return url
        } catch { return nil }
    }
}

struct LessonCard: View {
    @Environment(\.eekr) private var palette
    let lesson: Lesson
    let pairs: Bool
    var color: String? = nil
    var body: some View {
        EekrCard {
            HStack {
                if let color { Circle().fill(Color(eekrHex: color)).frame(width: 9, height: 9).accessibilityHidden(true) }
                EekrCaption("\(pairs ? "Пара" : "Урок") \(lesson.number)", tone: palette.accent)
                if lesson.cancelled { EekrCaption("Отм.", tone: palette.error) }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.muted).accessibilityHidden(true)
            }
            Text(lesson.name).foregroundStyle(lesson.cancelled ? palette.error : palette.text).fixedSize(horizontal: false, vertical: true)
            if !lesson.details.isEmpty { EekrCaption(lesson.details) }
        }
        .contentShape(.rect)
    }
}

struct LessonDetails: View {
    let lesson: Lesson
    @ObservedObject var store: DnevnikStore
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    @State private var message = ""
    @State private var editing = false
    @State private var topic: String?
    var body: some View {
        NavigationStack {
            ScreenPages {
                LessonCard(lesson: lesson, pairs: store.prefs.pairs, color: store.data.scheduleAppearance?.colors[lesson.name])
                if let topic = topic ?? lesson.topic { EekrCaption("Тема занятия"); Text(topic) }
                EekrField(label: "Личная заметка", value: $note, multiline: true)
                Button("Сохранить заметку") {
                    store.edit { data in data.notes[lesson.id] = note.isEmpty ? nil : note }
                    dismiss()
                }.buttonStyle(EekrButtonStyle(emphasized: true))
                if !lesson.cancelled && !lesson.start.isEmpty && !lesson.end.isEmpty {
                    Button("Добавить в календарь") { Task {
                        do { try await CalendarExport.save(lesson, store.prefs.clock); message = "Сохранено в календарь" }
                        catch { message = error.localizedDescription }
                    } }.buttonStyle(EekrButtonStyle())
                }
                if store.manual {
                    Button("Изменить занятие") { editing = true }.buttonStyle(EekrButtonStyle())
                    Button(lesson.cancelled ? "Восстановить" : "Отменить занятие") {
                        var modified = lesson
                        modified.cancelled.toggle()
                        saveLesson(modified, store)
                        dismiss()
                    }.buttonStyle(EekrButtonStyle())
                }
                if !message.isEmpty { EekrCaption(message) }
            }.onAppear { note = store.data.notes[lesson.id] ?? "" }
            .task {
                if lesson.topic == nil { topic = try? await store.loadTopic(lesson) }
            }
            .navigationTitle(lesson.date).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Закрыть") { dismiss() } }
            .sheet(isPresented: $editing, onDismiss: { dismiss() }) {
                LessonEditor(date: lesson.date, store: store, original: lesson)
            }
        }
    }
}

struct LessonEditor: View {
    let date: String
    @ObservedObject var store: DnevnikStore
    @Environment(\.dismiss) private var dismiss
    let original: Lesson?
    @State private var title: String
    @State private var start: String
    @State private var end: String
    @State private var number: String
    @State private var room: String

    init(date: String, store: DnevnikStore, original: Lesson? = nil) {
        self.date = date
        self.store = store
        self.original = original
        _title = State(initialValue: original?.name ?? "")
        _start = State(initialValue: original?.start ?? "08:30")
        _end = State(initialValue: original?.end ?? "09:50")
        _number = State(initialValue: original.map { String($0.number) } ?? "1")
        _room = State(initialValue: original?.room ?? "")
    }
    private var valid: Bool {
        guard let s = store.prefs.clock.at(date, start), let e = store.prefs.clock.at(date, end) else { return false }
        return s < e && start.count == 5 && end.count == 5 && (Int(number) ?? 0) > 0 && !title.trimmingCharacters(in: .whitespaces).isEmpty
    }
    var body: some View {
        NavigationStack {
            ScreenPages {
                EekrField(label: "Предмет", value: $title)
                EekrField(label: "Номер", value: $number).keyboardType(.numberPad)
                EekrField(label: "Начало · ЧЧ:ММ", value: $start)
                EekrField(label: "Окончание · ЧЧ:ММ", value: $end)
                EekrField(label: "Кабинет", value: $room)
                Button("Сохранить") {
                    let lesson = Lesson(id: original?.id ?? ("local-" + UUID().uuidString), date: date, number: Int(number) ?? 1,
                                        name: title, start: start, end: end, room: room, teacher: original?.teacher ?? "",
                                        cancelled: original?.cancelled ?? false)
                    saveLesson(lesson, store)
                    dismiss()
                }.buttonStyle(EekrButtonStyle(emphasized: true)).disabled(!valid)
            }.navigationTitle("Занятие").toolbar { Button("Отмена") { dismiss() } }
        }
    }
}

@MainActor private func saveLesson(_ lesson: Lesson, _ store: DnevnikStore) {
    let key = store.prefs.clock.monday(lesson.date)
    store.edit { data in
        let previous = data.weeks[key]?.rows ?? []
        let rows = (previous.filter { $0.id != lesson.id } + [lesson]).sorted(by: lessonOrder)
        data.weeks[key] = StudyWeek(source: "manual", rows: rows, fetched: 0)
        data.changes = Array((differences(previous, rows, epochMs()) + data.changes).prefix(200))
    }
}

struct ChangesScreen: View {
    let changes: [Change]
    @Environment(\.eekr) private var palette
    var body: some View {
        ScreenPages {
            Text("Изменения расписания").font(EekrType.brand(21, .title2))
            if changes.isEmpty { EekrEmpty(title: "Изменений пока нет", detail: "История сравнивает успешные загрузки одной недели.") }
            ForEach(changes) { change in
                EekrCard {
                    EekrCaption(change.kinds.joined(separator: " · "), tone: palette.warning)
                    if let before = change.before { EekrCaption("Было · \(before.date) · №\(before.number) · \(before.name) · \(before.details)") }
                    if let after = change.after { Text("Стало · \(after.date) · №\(after.number) · \(after.name) · \(after.details)") }
                }
            }
        }
    }
}
