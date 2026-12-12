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
        let today = store.clock.day(Date())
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
                mutate { $0.timerStarted = Date(); $0.timerEnd = end; $0.timerIsBreak = false }
            }.buttonStyle(EekrButtonStyle(emphasized: true))
            EekrCaption("Завершённые учебные таймеры · \((workspace.completedStudySeconds ?? 0) / 60) мин")
            HStack {
                Button("Pomodoro · 25 мин") {
                    mutate { $0.timerStarted = Date(); $0.timerEnd = Date().addingTimeInterval(25 * 60); $0.timerIsBreak = false }
                }.buttonStyle(EekrButtonStyle())
                Button("Перерыв · 5 мин") {
                    mutate { $0.timerStarted = Date(); $0.timerEnd = Date().addingTimeInterval(5 * 60); $0.timerIsBreak = true }
                }.buttonStyle(EekrButtonStyle())
            }
            #if EEKR_LIVE_ACTIVITIES
            if let end = workspace.timerEnd, end > .now, !store.prefs.biometric {
                Button("Показать таймер в Live Activity") {
                    Task {
                        do { try await LiveController.startTimer(workspace, store.clock); liveMessage = "Активность запущена" }
                        catch { liveMessage = error.localizedDescription }
                    }
                }.buttonStyle(EekrButtonStyle())
            }
            if !liveMessage.isEmpty { EekrCaption(liveMessage) }
            #endif
            if workspace.timerEnd != nil {
                Button("Сбросить таймер") { mutate { $0.timerEnd = nil; $0.timerStarted = nil } }.buttonStyle(EekrButtonStyle())
            }
            if !store.prefs.notifications { EekrCaption("Звуковой сигнал доступен при включённых учебных уведомлениях") }
        }.task(id: workspace.timerEnd) {
            guard let end = workspace.timerEnd, workspace.timerStarted != nil else { return }
            if end > .now { try? await Task.sleep(nanoseconds: UInt64(max(0, min(end.timeIntervalSinceNow, 86400)) * 1_000_000_000)) }
            guard !Task.isCancelled, end <= .now else { return }
            mutate { data in
                guard data.timerEnd == end, let start = data.timerStarted else { return }
                if data.timerIsBreak != true { data.completedStudySeconds = (data.completedStudySeconds ?? 0) + max(0, Int(end.timeIntervalSince(start))) }
                data.timerStarted = nil
            }
        }
    }

    private var reminders: some View {
        VStack(alignment: .leading, spacing: 10) {
            EekrField(label: "О чём напомнить", value: $title)
            DatePicker("Когда", selection: $deadline, in: Date.now...).environment(\.timeZone, store.clock.zone)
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
            let due = cards.filter { ($0.deadline ?? .distantPast) <= Date() }
            EekrCaption("К повторению: \(due.count) из \(cards.count)")
            if !due.isEmpty {
                let item = due[min(card, due.count - 1)]
                EekrCard {
                    Text(item.title).font(EekrType.brand(14))
                    if reveal {
                        Text(item.detail)
                        HStack {
                            Button("Повторить позже") { review(item, correct: false) }.buttonStyle(EekrButtonStyle())
                            Button("Помню") { review(item, correct: true) }.buttonStyle(EekrButtonStyle(emphasized: true))
                        }
                    } else { Button("Показать ответ") { reveal = true }.buttonStyle(EekrButtonStyle(emphasized: true)) }
                }
            } else if !cards.isEmpty { EekrCaption("Все карточки на сегодня повторены") }
            collection("Вопрос", "Ответ", cards, \.flashcards)
        }
    }

    private func review(_ item: StudyEntryItem, correct: Bool) {
        let intervals = [1, 3, 7, 14, 30]
        mutate { workspace in
            guard let index = workspace.flashcards.firstIndex(where: { $0.id == item.id }) else { return }
            let level = min(4, max(0, workspace.flashcards[index].count))
            workspace.flashcards[index].count = correct ? min(5, level + 1) : 0
            workspace.flashcards[index].deadline = Date().addingTimeInterval(correct ? TimeInterval(intervals[level] * 86_400) : 600)
        }
        reveal = false
        card = 0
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
                    if section == "Блокнот" { Text(LocalizedStringKey(item.detail)) }
                    if section == "Карточки", let due = item.deadline { EekrCaption("Повторение · " + due.formatted(.dateTime.day().month().hour().minute())) }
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
