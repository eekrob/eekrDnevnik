import SwiftUI

struct StudyWorkspaceScreen: View {
    @ObservedObject var store: DnevnikStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.eekr) private var palette
    @State private var section = "План"
    @State private var title = ""
    @State private var detail = ""
    @State private var editing: StudyEntryItem?
    @State private var taskID = ""
    @State private var minutes = 25
    @State private var amount = "5"
    @State private var deadline = Date().addingTimeInterval(3600)
    @State private var card = 0
    @State private var reveal = false
    @State private var reminderNotice = ""
    @State private var liveMessage = ""
    private let sections = ["План", "Блокнот", "Чек-листы", "Таймер", "Напоминания", "Цели", "Карточки"]
    private var workspace: StudyWorkspace { store.data.study ?? StudyWorkspace() }
    private var tasks: [Homework] { store.data.tasks }
    private var activeTask: Homework? { tasks.first { $0.id == taskID } ?? tasks.first }
    private var input: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScreenPages {
                EekrMenu("Раздел", value: section) {
                    ForEach(sections, id: \.self) { value in Button(value) { section = value; reset() } }
                }
                switch section {
                case "Блокнот": collection("Новая заметка", "Текст заметки", workspace.notebook, \.notebook)
                case "Чек-листы": checklist
                case "Таймер": timer
                case "Напоминания": reminders
                case "Цели": goals
                case "Карточки": flashcards
                default: planner
                }
            }.navigationTitle("eekr Study").toolbar { Button("Готово") { dismiss() } }
        }
    }

    private var planner: some View {
        let today = store.prefs.clock.day(Date())
        let visible = tasks.filter { !store.data.done.contains($0.id) }
            .sorted { ($0.date.isEmpty ? 1 : 0, $0.date, $0.id) < ($1.date.isEmpty ? 1 : 0, $1.date, $1.id) }
        return VStack(alignment: .leading, spacing: 10) {
            if visible.isEmpty { EekrEmpty(title: "Нет незавершённых заданий") }
            ForEach(visible) { task in
                EekrCard {
                    Text(task.subject).font(EekrType.brand(14))
                    Text(task.text)
                    EekrCaption(task.date.isEmpty ? "Без срока" : task.date + (task.date < today ? " · Просрочено" : ""),
                                tone: !task.date.isEmpty && task.date < today ? palette.warning : palette.muted)
                    Button("Отметить выполненным") { store.edit { $0.done.insert(task.id) } }.buttonStyle(EekrButtonStyle())
                }
            }
        }
    }

    private var checklist: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let task = activeTask {
                EekrMenu("Задание", value: task.subject) {
                    ForEach(tasks) { row in Button("\(row.subject) · \(row.date)") { taskID = row.id; reset() } }
                }
                EekrField(label: "Шаг задания", value: $title)
                Button("Добавить шаг") {
                    let step = StudyEntryItem(title: input)
                    mutate { $0.checklists[task.id, default: []].append(step) }
                    reset()
                }.buttonStyle(EekrButtonStyle()).disabled(input.isEmpty)
                ForEach(workspace.checklists[task.id] ?? []) { step in
                    EekrCard {
                        Toggle(step.title, isOn: Binding(get: { step.done }, set: { done in
                            mutate { data in
                                if let index = data.checklists[task.id]?.firstIndex(where: { $0.id == step.id }) {
                                    data.checklists[task.id]?[index].done = done
                                }
                            }
                        }))
                        Button("Удалить шаг") { mutate { $0.checklists[task.id]?.removeAll { $0.id == step.id } } }
                            .buttonStyle(EekrButtonStyle(destructive: true))
                    }
                }
            } else { EekrEmpty(title: "Сначала добавь задание") }
        }
    }

    private var timer: some View {
        EekrCard {
            EekrMenu("Длительность", value: "\(minutes) мин") {
                ForEach([5, 10, 15, 25, 30, 45, 60], id: \.self) { value in Button("\(value) мин") { minutes = value } }
            }
            if let end = workspace.timerEnd {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let seconds = max(0, Int(ceil(end.timeIntervalSince(context.date))))
                    Text(seconds > 0 ? String(format: "%02d:%02d", seconds / 60, seconds % 60) : "Время вышло").font(EekrType.brand(24))
                }
            }
            Button("Запустить таймер") {
                let end = Date().addingTimeInterval(TimeInterval(minutes * 60))
                mutate { $0.timerEnd = end }
            }.buttonStyle(EekrButtonStyle(emphasized: true))
            if let end = workspace.timerEnd, end > .now, !store.prefs.biometric {
                Button("Показать таймер в Live Activity") {
                    Task {
                        do { try await LiveController.startTimer(end, store.prefs.clock); liveMessage = "" }
                        catch { liveMessage = error.localizedDescription }
                    }
                }.buttonStyle(EekrButtonStyle())
            }
            if !liveMessage.isEmpty { EekrCaption(liveMessage, tone: palette.warning) }
            if workspace.timerEnd != nil {
                Button("Сбросить таймер") { mutate { $0.timerEnd = nil } }.buttonStyle(EekrButtonStyle())
            }
            if !store.prefs.notifications { EekrCaption("Звуковой сигнал доступен при включённых учебных уведомлениях") }
        }
    }

    private var reminders: some View {
        VStack(alignment: .leading, spacing: 10) {
            EekrField(label: "О чём напомнить", value: $title)
            DatePicker("Когда", selection: $deadline, in: Date.now...).environment(\.timeZone, store.prefs.clock.zone)
            Button("Добавить напоминание") {
                let reminder = StudyEntryItem(title: input, deadline: deadline)
                mutate { $0.reminders.append(reminder) }
                reset()
            }.buttonStyle(EekrButtonStyle(emphasized: true)).disabled(input.isEmpty || deadline <= .now)
            if !store.prefs.notifications {
                Button("Включить уведомления") {
                    Task {
                        let allowed = await StudyNotifications.request()
                        store.configure { $0.notifications = allowed }
                        reminderNotice = allowed ? "" : "Разреши уведомления в настройках iOS"
                    }
                }.buttonStyle(EekrButtonStyle())
            }
            if !reminderNotice.isEmpty { EekrCaption(reminderNotice, tone: palette.warning) }
            ForEach(workspace.reminders.sorted { ($0.deadline ?? .distantFuture) < ($1.deadline ?? .distantFuture) }) { item in
                row(item, at: \.reminders) {
                    if let date = item.deadline { EekrCaption(date.formatted(date: .abbreviated, time: .shortened)) }
                }
            }
        }
    }

    private var goals: some View {
        VStack(alignment: .leading, spacing: 10) {
            EekrField(label: "Цель", value: $title)
            EekrField(label: "Сколько шагов", value: $amount).keyboardType(.numberPad)
            Button("Добавить цель") {
                guard let target = Int(amount), (1...999).contains(target) else { return }
                let goal = StudyEntryItem(title: input, target: target)
                mutate { $0.goals.append(goal) }
                reset()
            }.buttonStyle(EekrButtonStyle(emphasized: true))
                .disabled(input.isEmpty || !(1...999).contains(Int(amount) ?? 0))
            ForEach(workspace.goals) { item in
                row(item, at: \.goals) {
                    EekrProgress(value: Double(item.count) / Double(max(1, item.target)))
                    EekrCaption("\(item.count) из \(item.target)")
                    HStack {
                        Button("−1") { updateCount(item, delta: -1) }.buttonStyle(EekrButtonStyle()).disabled(item.count == 0)
                        Button("+1") { updateCount(item, delta: 1) }.buttonStyle(EekrButtonStyle()).disabled(item.count >= item.target)
                    }
                }
            }
        }
    }

    private var flashcards: some View {
        VStack(alignment: .leading, spacing: 10) {
            let cards = workspace.flashcards
            if !cards.isEmpty {
                let item = cards[min(card, cards.count - 1)]
                EekrCard {
                    EekrCaption("Карточка \(min(card + 1, cards.count)) из \(cards.count)")
                    Text(item.title).font(EekrType.brand(14))
                    if reveal { Text(item.detail) }
                    Button(reveal ? "Следующая карточка" : "Показать ответ") {
                        if reveal { card = (card + 1) % cards.count }
                        reveal.toggle()
                    }.buttonStyle(EekrButtonStyle(emphasized: true))
                }
            }
            collection("Вопрос", "Ответ", cards, \.flashcards)
        }
    }

    private func collection(_ label: String, _ detailLabel: String, _ items: [StudyEntryItem],
                            _ path: WritableKeyPath<StudyWorkspace, [StudyEntryItem]>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            EekrField(label: label, value: $title)
            EekrField(label: detailLabel, value: $detail, multiline: true)
            Button(editing == nil ? "Добавить" : "Сохранить") {
                var item = editing ?? StudyEntryItem(title: input)
                item.title = input
                item.detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
                mutate {
                    if let index = $0[keyPath: path].firstIndex(where: { $0.id == item.id }) { $0[keyPath: path][index] = item }
                    else { $0[keyPath: path].append(item) }
                }
                reset()
            }.buttonStyle(EekrButtonStyle(emphasized: true)).disabled(input.isEmpty || (section == "Карточки" && detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            if editing != nil { Button("Отменить редактирование") { reset() }.buttonStyle(EekrButtonStyle()) }
            ForEach(items) { item in
                row(item, at: path) {
                    if section == "Блокнот" { Text(item.detail) }
                    Button("Изменить") { editing = item; title = item.title; detail = item.detail }.buttonStyle(EekrButtonStyle())
                }
            }
        }
    }

    private func row<Content: View>(_ item: StudyEntryItem, at path: WritableKeyPath<StudyWorkspace, [StudyEntryItem]>,
                                     @ViewBuilder content: () -> Content) -> some View {
        EekrCard {
            Text(item.title).font(EekrType.brand(14))
            content()
            Button("Удалить", role: .destructive) {
                mutate { $0[keyPath: path].removeAll { $0.id == item.id } }
                if editing?.id == item.id { reset() }
                reveal = false
            }.buttonStyle(EekrButtonStyle(destructive: true))
        }
    }

    private func updateCount(_ goal: StudyEntryItem, delta: Int) {
        mutate { data in
            if let index = data.goals.firstIndex(where: { $0.id == goal.id }) {
                data.goals[index].count = min(goal.target, max(0, data.goals[index].count + delta))
            }
        }
    }

    private func mutate(_ operation: (inout StudyWorkspace) -> Void) {
        store.edit {
            var data = $0.study ?? StudyWorkspace()
            operation(&data)
            $0.study = data
        }
    }

    private func reset() { title = ""; detail = ""; editing = nil }
}
