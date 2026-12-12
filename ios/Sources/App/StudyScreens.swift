import AppIntents
import Charts
import SwiftUI
import UIKit

struct GradesScreen: View {
    @ObservedObject var store: DnevnikStore
    @Environment(\.eekr) private var palette
    @State private var subject = "Все предметы"
    @State private var span = 30
    @State private var target = "4,5"
    @State private var forecastGrade = 5
    @State private var forecastWeight = "1"
    @State private var showAnalytics = false
    @State private var showJournal = false
    private var rows: [Grade] {
        let clock = store.clock
        let from = clock.shift(clock.day(Date()), 1 - span)
        return store.data.grades.filter { (subject == "Все предметы" || $0.subject == subject) &&
            ($0.date.isEmpty ? span == 30 : String($0.date.prefix(10)) >= from) }
    }
    var body: some View {
        let grades = rows
        let subjects = ["Все предметы"] + Set(store.data.grades.map(\.subject)).sorted()
        let grouped = Dictionary(grouping: grades, by: \.subject)
        ScreenPages {
            Text("Оценки").font(EekrType.brand(23, .title))
            Button("Журнал за весь период") { showJournal = true }.buttonStyle(EekrButtonStyle(emphasized: true))
            Button("eekr Analytics · Учебные периоды") { showAnalytics = true }.buttonStyle(EekrButtonStyle())
            HStack {
                EekrMenu("Предмет", value: subject) { ForEach(subjects, id: \.self) { name in Button(name) { subject = name } } }
                EekrMenu("Период", value: "\(span) дней") { ForEach([7, 14, 30], id: \.self) { days in Button("\(days) дней") { span = days } } }
            }
            if grades.isEmpty { EekrEmpty(title: "Оценок за период нет", detail: "Проверь выбранный предмет и доступ к разделу.") }
            else {
                EekrCard(glass: true) {
                    EekrCaption("Средний балл · расчёт по кэшу")
                    Text(average(grades).map(formattedAverage) ?? "—")
                        .font(EekrType.brand(32, .largeTitle)).foregroundStyle(palette.accent)
                    Chart((1...5).map { value in Distribution(value: value, count: grades.filter { $0.value == String(value) }.count) }) { data in
                        BarMark(x: .value("Оценка", String(data.value)), y: .value("Количество", data.count))
                            .foregroundStyle(palette.accent)
                    }.frame(height: 110)
                }
                ForEach(grouped.keys.sorted(), id: \.self) { name in
                    EekrCard {
                        Text(name).font(EekrType.brand(14))
                        if let score = average(grouped[name] ?? []) { EekrCaption("Средний балл · \(formattedAverage(score))") }
                        ForEach(grouped[name] ?? []) { mark in
                            Text("\(mark.value) · \(mark.date.prefix(10))" + (mark.weight.map { " · вес \(formattedAverage($0))" } ?? ""))
                        }
                    }
                }
                EekrCard {
                    Text("Калькулятор оценок").font(EekrType.brand(14))
                    if let estimate = average(grades) {
                        EekrCaption("Оценка при округлении текущего среднего: \(Int(estimate.rounded()))")
                    }
                    EekrField(label: "Желаемый средний балл", value: $target).keyboardType(.decimalPad)
                    EekrMenu("Будущая оценка", value: String(forecastGrade)) {
                        ForEach(1...5, id: \.self) { mark in Button(String(mark)) { forecastGrade = mark } }
                    }
                    EekrField(label: "Вес будущей оценки", value: $forecastWeight).keyboardType(.decimalPad)
                    let weight = Double(forecastWeight.replacingOccurrences(of: ",", with: "."))
                    let goal = Double(target.replacingOccurrences(of: ",", with: "."))
                    if let goal, (1...5).contains(goal), let weight, (0.01...100).contains(weight), let count = (0...100).first(where: { count in
                        let later = (0..<count).map { Grade(id: "forecast-\($0)", subject: subject, value: String(forecastGrade), date: "", weight: weight) }
                        return (average(grades + later) ?? 0) >= goal
                    }) { EekrCaption("Для целевого среднего нужно оценок: \(count)") }
                    else { EekrCaption("Проверь средний балл, вес и выбранную оценку") }
                }
            }
        }
        .sheet(isPresented: $showAnalytics) { AnalyticsScreen(store: store) }
        .sheet(isPresented: $showJournal) { JournalScreen(store: store) }
        #if DEBUG
        .onAppear { if store.demo && UserDefaults.standard.string(forKey: "preview.route") == "journal" { showJournal = true } }
        #endif
    }
    private struct Distribution: Identifiable {
        let value: Int
        let count: Int
        var id: Int { value }
    }
}

struct HomeworkScreen: View {
    @ObservedObject var store: DnevnikStore
    @Environment(\.eekr) private var palette
    @State private var filter = "Все"
    @State private var grouping = "По сроку"
    @State private var query = ""
    @State private var showingEditor = false
    @State private var showingFiles = false
    @State private var showingStudy = false
    private var fileOwner: String { store.account?.id ?? (store.manual ? "manual" : "demo") }
    var body: some View {
        let owner = fileOwner
        let tasks = store.data.tasks
        let completed = store.data.done
        let visible = tasks.filter { task in
            (query.isEmpty || task.subject.localizedCaseInsensitiveContains(query) || task.text.localizedCaseInsensitiveContains(query)) &&
                (filter == "Все" || completed.contains(task.id) == (filter == "Выполненные"))
        }
        let groups = Dictionary(grouping: visible) { task in grouping == "По предмету" ? task.subject : task.date.isEmpty ? "Без срока" : task.date }
        ScreenPages {
            Text("Задания").font(EekrType.brand(23, .title))
            EekrCaption("Выполнено \(tasks.filter { completed.contains($0.id) }.count) из \(tasks.count) · отметки хранятся на устройстве")
            Button("eekr Study · План и материалы для учёбы") { showingStudy = true }.buttonStyle(EekrButtonStyle())
            EekrField(label: "Поиск", value: $query)
            HStack(spacing: 8) {
                EekrMenu("Статус", value: filter) { ForEach(["Все", "В работе", "Выполненные"], id: \.self) { option in Button(option) { filter = option } } }
                EekrMenu("Группировка", value: grouping) { ForEach(["По сроку", "По предмету"], id: \.self) { option in Button(option) { grouping = option } } }
            }
            Button("Добавить своё задание") { showingEditor = true }.buttonStyle(EekrButtonStyle(emphasized: true))
            Button { showingFiles = true } label: { Label("eekr Files · Учебные материалы", systemImage: "folder") }.buttonStyle(EekrButtonStyle())
            if groups.isEmpty { EekrEmpty(title: "Заданий нет") }
            ForEach(groups.keys.sorted(), id: \.self) { title in
                EekrCaption(title, tone: palette.accent)
                ForEach(groups[title] ?? []) { task in
                    EekrCard {
                        Toggle(task.subject, isOn: Binding(get: { completed.contains(task.id) }, set: { checked in
                            store.edit { data in if checked { data.done.insert(task.id) } else { data.done.remove(task.id) } }
                        })).tint(palette.success)
                        Text(task.text)
                        if task.priority > 0 { EekrCaption("Приоритет", tone: palette.warning) }
                        EekrCaption(task.date + (task.id.hasPrefix("local-") ? " · Личное" : ""))
                        ForEach(task.attachments.indices, id: \.self) { index in
                            let attachment = task.attachments[index]
                            StudyAttachmentRow(file: attachment, owner: owner, downloads: store.downloads, subject: task.subject) {
                                try await store.reloadAttachment(task.id, attachment, owner: owner)
                            }
                        }
                        if task.hasUnresolvedFiles && task.attachments.allSatisfy(\.downloadAvailable) {
                            EekrCaption("Дневник.ру пока не предоставил ссылку на вложение", tone: palette.warning)
                            Button("Обновить вложения") { Task { await store.refresh(force: true) } }
                                .buttonStyle(EekrButtonStyle()).disabled(store.busy)
                        }
                        if task.id.hasPrefix("local-") {
                            Button("Удалить", role: .destructive) {
                                store.edit { $0.localTasks.removeAll { $0.id == task.id }; $0.done.remove(task.id) }
                            }.buttonStyle(EekrButtonStyle(destructive: true))
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showingStudy) { StudyWorkspaceScreen(store: store) }
        .sheet(isPresented: $showingFiles) { StudyFilesScreen(owner: fileOwner, downloads: store.downloads) }
        .sheet(isPresented: $showingEditor) {
            HomeworkEditor(store: store, date: store.clock.day(Date()))
        }
    }
}

struct HomeworkEditor: View {
    @ObservedObject var store: DnevnikStore
    @Environment(\.dismiss) private var dismiss
    @State private var subject = ""
    @State private var text = ""
    @State private var due: String
    @State private var priority = false
    init(store: DnevnikStore, date: String) { self.store = store; _due = State(initialValue: date) }
    var body: some View {
        NavigationStack {
            ScreenPages {
                EekrField(label: "Предмет или название", value: $subject)
                EekrField(label: "Подробности", value: $text, multiline: true)
                EekrField(label: "Срок (ГГГГ-ММ-ДД)", value: $due)
                Toggle("Высокий приоритет", isOn: $priority)
                Button("Сохранить") {
                    let task = Homework(id: "local-" + UUID().uuidString, subject: subject, text: text, date: due, priority: priority ? 1 : 0)
                    store.edit { $0.localTasks.append(task) }
                    dismiss()
                }.buttonStyle(EekrButtonStyle(emphasized: true))
                .disabled(subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.clock.at(due, "12:00") == nil)
            }
            .navigationTitle("Личное задание").toolbar { Button("Закрыть") { dismiss() } }
        }
    }
}

struct SettingsScreen: View {
    @ObservedObject var store: DnevnikStore
    @Binding var unlocked: Bool
    @Environment(\.eekr) private var palette
    @State private var linking = false
    @State private var signingOut = false
    @State private var zone = ""
    @State private var message = ""
    @State private var diagnostics = false
    @State private var order = false
    @State private var importing = false
    @State private var vault = false
    @State private var settingsInput = ""
    @State private var showSiriTip = true
    @State private var updates = false
    @State private var whatsNew = false
    @State private var customAccent = ""

    var body: some View {
        ScreenPages {
            Text("Настройки").font(EekrType.brand(23, .title))
            accounts
            if linking { ConnectCard(store: store) }
            appearance
            AcademicSettings(store: store)
            SyncSettings(store: store)
            system
            #if EEKR_LIVE_ACTIVITIES
            liveActivities
            #endif
            links
        }
        .onAppear { zone = store.prefs.zone; customAccent = store.prefs.accent }
        .onChange(of: store.prefs.zone) { _, value in zone = value }
        .onChange(of: store.prefs.accent) { _, value in customAccent = value }
        .confirmationDialog("Удалить аккаунт с устройства?", isPresented: $signingOut, titleVisibility: .visible) {
            Button("Удалить аккаунт", role: .destructive) { store.signOut() }
            Button("Отмена", role: .cancel) {}
        } message: { Text("Будут удалены токен, кэш, история и локальные заметки аккаунта.") }
        .sheet(isPresented: $importing) {
            NavigationStack {
                ScreenPages {
                    EekrField(label: "JSON настроек", value: $settingsInput, multiline: true)
                    Button("Импортировать") {
                        if store.importSettings(settingsInput) { importing = false; settingsInput = ""; message = "" }
                        else { message = "Формат настроек не поддерживается" }
                    }.buttonStyle(EekrButtonStyle(emphasized: true))
                    if !message.isEmpty { EekrCaption(message, tone: palette.error) }
                }.navigationTitle("Импорт").toolbar { Button("Закрыть") { importing = false } }
            }
        }
        .sheet(isPresented: $vault) { VaultScreen(store: store) }
        .sheet(isPresented: $updates) { ReleaseScreen() }
        .sheet(isPresented: $whatsNew) { WhatsNewScreen() }
    }
    private var accounts: some View {
        EekrCard {
            Text("Аккаунты").font(EekrType.brand(14))
            if let account = store.account {
                Label(account.name, systemImage: "person.crop.circle").font(EekrType.body(16))
                EekrMenu("Учебная группа", value: account.groups.first { $0.id == account.groupId }?.name ?? "Не выбрана") {
                    ForEach(account.groups) { group in Button(group.name) { store.select(group: group.id) } }
                }.disabled(account.groups.isEmpty)
                EekrMenu("Учебное заведение", value: account.schools.first { $0.id == account.schoolId }?.name ?? "Не выбрано") {
                    ForEach(account.schools) { school in
                        Button(school.name) {
                            store.select(group: account.groups.first { $0.schoolId == school.id }?.id ?? account.groupId, school: school.id)
                        }
                    }
                }.disabled(account.schools.isEmpty)
                Button("Повторная авторизация") { linking.toggle() }.buttonStyle(EekrButtonStyle())
                Button("Удалить аккаунт с устройства", role: .destructive) { signingOut = true }.buttonStyle(EekrButtonStyle(destructive: true))
            }
            ForEach(store.accounts.filter { $0.id != store.account?.id }) { account in
                Button(account.name) { store.choose(account.id); Task { await store.refresh() } }.buttonStyle(EekrButtonStyle())
            }
            if store.account == nil {
                Button(linking ? "Свернуть вход" : "Подключить аккаунт") { linking.toggle() }.buttonStyle(EekrButtonStyle())
                HStack {
                    Button("Демо") { store.choose("demo"); store.route = "home" }
                    Button("Ручной режим") { store.choose("manual"); store.route = "schedule" }
                }.buttonStyle(EekrButtonStyle())
            }
        }
    }
    private var appearance: some View {
        EekrCard {
            Text("Оформление и время").font(EekrType.brand(14))
            EekrMenu("Тема оформления", value: store.prefs.theme == "System" ? "Системная" : store.prefs.theme) {
                ForEach(EekrPalette.names, id: \.self) { theme in
                    Button(theme == "System" ? "Системная" : theme) { store.configure { $0.theme = theme } }
                }
            }
            AlternateAppIconMenu()
            let options = [("Цвет темы", ""), ("Зелёный", "B4CE96"), ("Красный", "FF8886"), ("Синий", "9DBBFF")]
            EekrMenu("Цвет акцента", value: options.first { $0.1 == store.prefs.accent }?.0 ?? "Пользовательский") {
                ForEach(options.indices, id: \.self) { i in
                    Button { store.configure { $0.accent = options[i].1 } } label: {
                        if options[i].1 == store.prefs.accent { Label(options[i].0, systemImage: "checkmark") }
                        else { Text(options[i].0) }
                    }
                }
            }
            ColorPicker("Свой цвет", selection: Binding(get: { palette.accent }, set: { color in
                let ui = UIColor(color)
                var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
                if ui.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
                    let hex = String(format: "%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
                    store.configure { $0.accent = hex }
                    customAccent = hex
                }
            }), supportsOpacity: false)
            EekrField(label: "HEX · RRGGBB", value: $customAccent).textInputAutocapitalization(.characters).autocorrectionDisabled()
            Button("Применить цвет") {
                let hex = customAccent.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                if hex.count == 6, UInt32(hex, radix: 16) != nil { store.configure { $0.accent = hex } }
            }.buttonStyle(EekrButtonStyle()).disabled(customAccent.count != 6 || UInt32(customAccent, radix: 16) == nil)
            EekrCard {
                EekrCaption("Предпросмотр палитры")
                Text("Твой учебный день").font(EekrType.brand(16))
                Text("Акцентный цвет").foregroundStyle(palette.accent)
                Text("Основное действие").font(EekrType.body(14)).foregroundStyle(palette.onAccent)
                    .padding(12).background(palette.accent, in: .rect(cornerRadius: palette.control))
            }
            HStack { EekrCaption("Непрозрачность панелей"); Spacer(); EekrCaption("\(Int(store.prefs.opacity * 100))%") }
            Slider(value: binding(\.opacity), in: 0.45...1, step: 0.05)
            Toggle("Компактный интерфейс", isOn: binding(\.compact))
            Toggle("Анимации", isOn: binding(\.motion))
            Toggle("Тактильный отклик", isOn: binding(\.haptics))
            Toggle("Называть занятия парами", isOn: binding(\.pairs))
            EekrField(label: "Часовой пояс · Asia/Omsk", value: $zone).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Применить часовой пояс") {
                guard zone.isEmpty || TimeZone(identifier: zone) != nil else { message = "Проверь название пояса"; return }
                store.configure { $0.zone = zone }
                message = ""
                Task { await store.refresh() }
            }.buttonStyle(EekrButtonStyle())
            if !message.isEmpty { EekrCaption(message, tone: palette.warning) }
            Button { order.toggle() } label: { Label("Блоки главной", systemImage: order ? "chevron.up" : "chevron.down") }.buttonStyle(EekrButtonStyle())
            if order { dashboardOrder }
        }
    }
    private var system: some View {
        EekrCard {
            Text("Уведомления и защита").font(EekrType.brand(14))
            Toggle("Напоминания об учёбе", isOn: Binding(get: { store.prefs.notifications }, set: { enabled in
                Task {
                    if !enabled { store.configure { $0.notifications = false }; return }
                    let granted = await StudyNotifications.request()
                    store.configure { $0.notifications = true }
                    if granted { await store.replanNotifications() }
                    if !granted { message = "Разреши уведомления в настройках iOS" }
                }
            }))
            Toggle("Тихий режим", isOn: binding(\.quiet))
            EekrMenu("Напоминать заранее", value: "За \(store.prefs.leadMinutes) мин") {
                ForEach([1, 5, 10, 15, 30, 60], id: \.self) { value in Button("\(value) мин") { store.configure { $0.leadMinutes = value } } }
            }
            if DeviceProtection.available() {
                Toggle("Face ID, Touch ID или код", isOn: Binding(get: { store.prefs.biometric }, set: { enabled in
                    Task {
                        guard await DeviceProtection.unlock() else { return }
                        unlocked = true
                        store.configure { $0.biometric = enabled }
                    }
                }))
            }

        }
    }
    #if EEKR_LIVE_ACTIVITIES
    @State private var liveMessage = ""
    private var liveActivities: some View {
        EekrCard {
            Text("eekr Live · Live Activities").font(EekrType.brand(14))
            EekrCaption("Таймер на экране блокировки и Dynamic Island. Расписание обновляется при синхронизации; фоновое обновление зависит от iOS.")
            EekrCaption(LiveController.enabled ? "Live Activities разрешены системой" : "Live Activities отключены в iOS")
            if store.prefs.biometric {
                EekrCaption("Отключено для защиты учебных данных.")
            } else {
                Button("Запустить eekr Live") {
                    Task {
                        do { try await LiveController.start(store.data, store.clock); liveMessage = "Активность запущена" }
                        catch { liveMessage = error.localizedDescription }
                    }
                }.buttonStyle(EekrButtonStyle(emphasized: true))
            }
            Button("Остановить eekr Live") {
                Task { await LiveController.stop(); liveMessage = "Активность остановлена" }
            }.buttonStyle(EekrButtonStyle())
            if !liveMessage.isEmpty { EekrCaption(liveMessage) }
            Button("Системные настройки") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }.buttonStyle(EekrButtonStyle())
        }
    }
    #endif
    private var links: some View {
        EekrCard {
            Text("Система").font(EekrType.brand(14))
            SiriTipView(intent: ReadStudyIntent(.next), isVisible: $showSiriTip)
                .siriTipViewStyle(.automatic)
            ShortcutsLink()
                .shortcutsLinkStyle(.automaticOutline)
            Button("Центр изменений") { store.route = "changes" }.buttonStyle(EekrButtonStyle())
            Button("Диагностика") { diagnostics.toggle() }.buttonStyle(EekrButtonStyle())
            if diagnostics {
                DiagnosticsDetails(store: store)
                Text("API v2 · Кэш \(store.cacheSize / 1024) КБ").font(EekrType.mono())
                ForEach(Array(store.diagnostics.suffix(12).enumerated()), id: \.offset) { _, entry in
                    EekrCaption("\(entry.method) · \(entry.status) · \(entry.durationMs) мс")
                }
                ShareLink(item: store.exportDiagnostics()) { Label("Экспорт отчёта", systemImage: "square.and.arrow.up") }.buttonStyle(EekrButtonStyle())
            }
            Button("eekr Vault · Резервная копия") { vault = true }.buttonStyle(EekrButtonStyle())
            ShareLink(item: store.exportSettings()) { Label("Экспорт настроек", systemImage: "square.and.arrow.up") }.buttonStyle(EekrButtonStyle())
            Button { importing = true } label: { Label("Импорт настроек", systemImage: "square.and.arrow.down") }.buttonStyle(EekrButtonStyle())
            Button("Что нового") { whatsNew = true }.buttonStyle(EekrButtonStyle())
            Button("Обновления") { updates = true }.buttonStyle(EekrButtonStyle())
            EekrCaption("eekrDnevnik \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0") · Неофициальный клиент")
        }
    }
    private var dashboardOrder: some View {
        let labels = dashboardBlockLabels
        let items = store.prefs.dashboard
        let displayed = items + labels.keys.filter { !items.contains($0) }.sorted()
        return VStack {
            ForEach(displayed, id: \.self) { key in
                HStack {
                    Image(systemName: "line.3.horizontal").foregroundStyle(palette.muted).draggable(key)
                    Toggle(labels[key] ?? key, isOn: Binding(get: { store.prefs.dashboard.contains(key) }, set: { enabled in
                        store.configure { if enabled { $0.dashboard.append(key) } else { $0.dashboard.removeAll { $0 == key } } }
                    }))
                    if let index = items.firstIndex(of: key), index < items.count - 1 {
                        Button { store.configure { $0.dashboard.swapAt(index, index + 1) } } label: { Image(systemName: "chevron.down") }
                            .buttonStyle(EekrIconButtonStyle()).accessibilityLabel("Опустить блок")
                    }
                    if let index = items.firstIndex(of: key), index > 0 {
                        Button { store.configure { $0.dashboard.swapAt(index, index - 1) } } label: {
                            Image(systemName: "chevron.up")
                        }.buttonStyle(EekrIconButtonStyle()).accessibilityLabel("Поднять блок")
                    }
                }.dropDestination(for: String.self) { keys, _ in
                    guard let source = keys.first, let from = items.firstIndex(of: source), let to = items.firstIndex(of: key) else { return false }
                    store.configure { prefs in
                        let item = prefs.dashboard.remove(at: from)
                        prefs.dashboard.insert(item, at: to)
                    }
                    return true
                }
            }
            let densities = [("system","Как в интерфейсе"), ("compact","Компактный"), ("standard","Стандартный"), ("expanded","Расширенный")]
            EekrMenu("Плотность главной", value: densities.first { $0.0 == (store.prefs.dashboardDensity ?? "system") }?.1 ?? "Стандартный") {
                ForEach(densities.indices, id: \.self) { i in Button(densities[i].1) { store.configure { $0.dashboardDensity = densities[i].0 } } }
            }
            Button("Предпросмотр на главной") { store.route = "home" }.buttonStyle(EekrButtonStyle())
            Button("Стандартное расположение") { store.configure { $0.dashboard = standardDashboard } }.buttonStyle(EekrButtonStyle())
        }
    }
    private func binding<T>(_ path: WritableKeyPath<Preferences, T>) -> Binding<T> {
        Binding(get: { store.prefs[keyPath: path] }, set: { value in store.configure { $0[keyPath: path] = value } })
    }
}
