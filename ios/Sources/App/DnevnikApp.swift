import SwiftUI
import UIKit
import UserNotifications

@main @MainActor struct DnevnikApp: App {
    @UIApplicationDelegateAdaptor(NotificationDelegate.self) private var notificationDelegate
    @StateObject private var store = DnevnikStore.shared
    @StateObject private var login = LoginBrowser()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootScreen(store: store)
                .environmentObject(login)
                .onOpenURL { url in
                    if url.scheme == "eekrdnevnik", url.host == "oauth", url.path == "/callback" {
                        login.finish(url, store: store)
                        return
                    }
                    guard url.scheme == "eekrdnevnik", url.host == "open" else { return }
                    let route = url.lastPathComponent
                    if route == "refresh" { Task { await store.refresh(force: true) } }
                    else if AppTab.allCases.map(\.rawValue).contains(route) || route == "changes" { store.route = route }
                }
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    NotificationPresenter.install()
                    #if DEBUG && targetEnvironment(simulator)
                    if UserDefaults.standard.bool(forKey: "preview.noticeTest") {
                        await StudyNotifications.simulatorSmoke()
                        return
                    }
                    #endif
                    await store.replanNotifications()
                    while !Task.isCancelled {
                        await store.refresh()
                        guard !Task.isCancelled else { return }
                        store.checkDeadlines()
                        await store.flushNotifications()
                        #if EEKR_LIVE_ACTIVITIES
                        await store.updateLiveActivity()
                        #endif
                        await store.checkReleaseIfNeeded()
                        do { try await Task.sleep(for: .seconds(60)) }
                        catch { return }
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { BackgroundSync.plan() }
                }
        }
        .backgroundTask(.appRefresh(BackgroundSync.identifier)) {
            await BackgroundSync.plan()
            await store.refresh(background: true)
            await store.checkDeadlines()
            await store.flushNotifications()
        }
    }
}

enum AppTab: String, CaseIterable {
    case home, schedule, grades, homework, settings
    var label: String {
        switch self {
        case .home: "Главная"
        case .schedule: "Расписание"
        case .grades: "Оценки"
        case .homework: "Задания"
        case .settings: "Настройки"
        }
    }
    var icon: String {
        switch self {
        case .home: "house"
        case .schedule: "calendar"
        case .grades: "chart.bar"
        case .homework: "checklist"
        case .settings: "gearshape"
        }
    }
}

struct RootScreen: View {
    @ObservedObject var store: DnevnikStore
    @Environment(\.colorScheme) private var systemTheme
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var unlocked = false
    @State private var asking = false
    @State private var searching = false
    @State private var showEvents = false

    private var scheme: ColorScheme? {
        guard store.prefs.theme != "System" else { return nil }
        return EekrPalette.usesLightAppearance(store.prefs.theme) ? .light : .dark
    }
    private var palette: EekrPalette { EekrPalette(store.prefs, light: (scheme ?? systemTheme) == .light) }

    var body: some View {
        Group {
            if store.prefs.biometric && !unlocked {
                VStack(spacing: 20) {
                    Image(systemName: "lock.shield").font(.title).foregroundStyle(palette.accent)
                    Text("eekrDnevnik").font(EekrType.brand(22))
                    Button("Разблокировать") {
                        guard !asking else { return }
                        asking = true
                        Task { unlocked = await DeviceProtection.unlock(); asking = false }
                    }
                    .buttonStyle(EekrButtonStyle(emphasized: true))
                    .disabled(asking)
                }
            } else if !store.linked {
                WelcomeScreen(store: store)
            } else {
                NavigationStack {
                    VStack(spacing: 0) {
                        HStack {
                            Text("eekrDnevnik").font(EekrType.brand(17))
                            Spacer(minLength: 6)
                            Button { searching = true } label: { Image(systemName: "magnifyingglass") }
                                .buttonStyle(EekrIconButtonStyle()).accessibilityLabel("Поиск")
                            Button { store.focusedEvent = nil; showEvents = true } label: {
                                let unread = (store.data.events ?? []).filter { !$0.read && !$0.archived }.count
                                Label(unread > 0 ? String(unread) : "", systemImage: "bell").labelStyle(.titleAndIcon)
                            }.buttonStyle(EekrIconButtonStyle()).accessibilityLabel("Учебные события")
                            if store.demo || store.manual {
                                EekrCaption(store.demo ? "Демонстрация" : "Ручной режим", tone: palette.accent)
                            } else {
                                Button { Task { await store.refresh(force: true) } } label: {
                                    Image(systemName: "arrow.clockwise")
                                }
                                .buttonStyle(EekrIconButtonStyle())
                                .accessibilityLabel("Обновить")
                                .disabled(store.busy)
                            }
                        }
                        .padding(.horizontal, palette.inset)
                        .frame(minHeight: 52)
                        if store.busy { ProgressView().tint(palette.accent) }
                        if !store.status.isEmpty {
                            EekrCaption(store.status, tone: store.offline ? palette.warning : palette.error)
                                .padding(.horizontal, palette.inset).padding(.vertical, 4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if #available(iOS 26.0, *) {
                            liquidGlassTabs
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            legacyPage
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            Divider().overlay(palette.border)
                            tabs
                        }
                    }
                    .background(palette.background)
                }
                .id(store.account?.cacheKey ?? store.mode)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(palette.text)
        .font(EekrType.body())
        .background(palette.background.ignoresSafeArea())
        .environment(\.eekr, palette)
        .tint(palette.accent)
        .preferredColorScheme(scheme)
        .sheet(isPresented: $searching) { GlobalSearchScreen(store: store) }
        .sheet(isPresented: $showEvents, onDismiss: { store.focusedEvent = nil }) { EventsScreen(store: store, initialEvent: store.focusedEvent) }
        .onChange(of: store.focusedEvent, initial: true) { _, value in
            if value != nil && (!store.prefs.biometric || unlocked) { showEvents = true }
        }
        .onChange(of: unlocked) { _, value in if value && store.focusedEvent != nil { showEvents = true } }
        .overlay {
            if phase != .active && store.prefs.biometric {
                palette.background.ignoresSafeArea().overlay(Image(systemName: "lock.shield").font(.largeTitle))
            }
        }
        .onChange(of: phase) { _, value in if value == .background { unlocked = false; if store.prefs.biometric { showEvents = false; searching = false } } }
    }

    @ViewBuilder
    private var legacyPage: some View {
        switch store.route {
        case "schedule": ScheduleScreen(store: store)
        case "grades": GradesScreen(store: store)
        case "homework": HomeworkScreen(store: store)
        case "settings": SettingsScreen(store: store, unlocked: $unlocked)
        case "changes": ChangesScreen(changes: store.data.changes)
        default: Dashboard(store: store).environment(\.eekr, EekrPalette(store.prefs, light: (scheme ?? systemTheme) == .light, dashboard: true))
        }
    }

    private var nativeSelection: Binding<String> {
        Binding(
            get: { AppTab(rawValue: store.route)?.rawValue ?? AppTab.home.rawValue },
            set: { value in
                guard AppTab(rawValue: value) != nil, store.route != value else { return }
                if store.prefs.haptics { UISelectionFeedbackGenerator().selectionChanged() }
                store.route = value
            }
        )
    }

    @available(iOS 26.0, *)
    private var liquidGlassTabs: some View {
        TabView(selection: nativeSelection) {
            Tab(AppTab.home.label, systemImage: AppTab.home.icon, value: AppTab.home.rawValue) {
                if store.route == "changes" {
                    VStack(spacing: 0) {
                        Button {
                            store.route = AppTab.home.rawValue
                        } label: {
                            Label("Главная", systemImage: "chevron.left")
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(EekrButtonStyle())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, palette.inset)
                        ChangesScreen(changes: store.data.changes)
                    }
                } else {
                    Dashboard(store: store).environment(\.eekr, EekrPalette(store.prefs, light: (scheme ?? systemTheme) == .light, dashboard: true))
                }
            }
            Tab(AppTab.schedule.label, systemImage: AppTab.schedule.icon, value: AppTab.schedule.rawValue) {
                ScheduleScreen(store: store)
            }
            Tab(AppTab.grades.label, systemImage: AppTab.grades.icon, value: AppTab.grades.rawValue) {
                GradesScreen(store: store)
            }
            Tab(AppTab.homework.label, systemImage: AppTab.homework.icon, value: AppTab.homework.rawValue) {
                HomeworkScreen(store: store)
            }
            Tab(AppTab.settings.label, systemImage: AppTab.settings.icon, value: AppTab.settings.rawValue) {
                SettingsScreen(store: store, unlocked: $unlocked)
            }
        }
        .tabViewStyle(.tabBarOnly)
        .tabBarMinimizeBehavior(.never)
        .tint(palette.accent)
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.rawValue) { tab in
                let selected = store.route == tab.rawValue
                Button {
                    if store.prefs.haptics { UISelectionFeedbackGenerator().selectionChanged() }
                    withAnimation(reduceMotion || !store.prefs.motion ? nil : .spring(duration: 0.25)) { store.route = tab.rawValue }
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: tab.icon).font(.system(size: 17, weight: selected ? .semibold : .regular))
                        Text(tab.label).font(EekrType.body(10, .caption2)).lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity, minHeight: 47)
                    .contentShape(Rectangle())
                    .foregroundStyle(selected ? palette.accent : palette.muted)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 5)
        .background(palette.surface)
    }
}

struct ScreenPages<Content: View>: View {
    @Environment(\.eekr) private var palette
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: palette.spacing) { content }
                .padding(.horizontal, palette.inset)
                .padding(.vertical, palette.spacing)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(palette.background)
        .safeAreaPadding(.bottom, 12)
    }
}

struct WelcomeScreen: View {
    @ObservedObject var store: DnevnikStore
    var body: some View {
        ScreenPages {
            Text("eekrDnevnik").font(EekrType.brand(27, .title)).padding(.top, 26)
            EekrCard(glass: true) {
                Text("Твой учебный день").font(EekrType.brand(21))
                Text("Расписание, отмены, оценки и задания. Неофициальный клиент Дневник.ру.")
                Text("Команды Siri работают с локальными данными. Часовой пояс и уведомления можно настроить после входа.")
            }
            ConnectCard(store: store)
            ForEach(store.accounts) { account in
                Button(account.name) { store.choose(account.id); Task { await store.refresh() } }.buttonStyle(EekrButtonStyle())
            }
            Button("Демонстрация") { store.choose("demo"); store.route = "home" }.buttonStyle(EekrButtonStyle())
            Button("Ручное расписание") { store.choose("manual"); store.route = "schedule" }.buttonStyle(EekrButtonStyle())
        }
    }
}

struct ConnectCard: View {
    @ObservedObject var store: DnevnikStore
    @EnvironmentObject private var browser: LoginBrowser
    @Environment(\.eekr) private var palette
    @State private var input = ""
    @State private var client = OAuth.clientID
    @State private var access = OAuth.Access.provider
    @State private var manual = false
    @State private var error = ""

    var body: some View {
        EekrCard {
            Button("Войти через Дневник.ру") {
                error = ""
                browser.start(client, access: access, store: store)
            }
            .buttonStyle(EekrButtonStyle(emphasized: true))
            .disabled(store.busy || browser.active)
            DisclosureGroup("Ручной вход", isExpanded: $manual) {
                EekrField(label: "Client ID", value: $client)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                Picker("Права доступа", selection: $access) {
                    ForEach(OAuth.Access.allCases, id: \.self) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                EekrCaption("Если Дневник.ру отклоняет права, попробуй «Только профиль». Расписание и оценки могут быть недоступны.")
                if let url = OAuth.authorizationURL(client: client, access: access) {
                    Link("Открыть получение токена", destination: url).buttonStyle(EekrButtonStyle())
                }
                EekrCaption("После выдачи доступа скопируй полный адрес из браузера и вставь сюда.")
                EekrField(label: "Ссылка с токеном или токен", value: $input, secure: true)
                Button("Проверить и войти") {
                    guard let token = OAuth.token(input) else { error = "Проверь формат ссылки или токена"; return }
                    error = ""
                    Task { await browser.submit(token, store: store) }
                }
                .buttonStyle(EekrButtonStyle())
                .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.busy)
            }
            if store.busy { ProgressView("Проверяем доступ") }
            let message = error.isEmpty ? (browser.message.isEmpty ? store.status : browser.message) : error
            if !message.isEmpty { EekrCaption(message, tone: palette.error) }
        }
    }
}

struct Dashboard: View {
    @ObservedObject var store: DnevnikStore
    @Environment(\.eekr) private var palette
    @State private var showEvents = false
    var body: some View {
        let snapshot = store.data
        let clock = store.clock
        ScreenPages {
            EekrCaption(Date().formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "ru_RU")).timeZoneFor(clock.zone)))
            Text("Главная").font(EekrType.brand(24, .title))
            ForEach(store.prefs.dashboard, id: \.self) { block in
                switch block {
                case "live": live(snapshot, clock)
                case "schedule":
                    TimelineView(.periodic(from: Date(), by: 15)) { timeline in
                        let day = dayState(snapshot.lessons, timeline.date, clock)
                        EekrCard {
                            Text("Учебный день").font(EekrType.brand(14))
                            Text("Осталось \(day.remaining) · Отменено \(day.cancelled)")
                            if let end = day.active.map(\.end).filter({ !$0.isEmpty }).max() { EekrCaption("Окончание · \(end)") }
                            EekrProgress(value: day.dayProgress)
                            Button("Открыть расписание") { store.route = "schedule" }.buttonStyle(EekrButtonStyle())
                            if day.nextDay == nil && store.account != nil {
                                Button("Найти ближайший учебный день") { Task { await store.refresh(clock.day(Date()), horizon: 4) } }
                                    .buttonStyle(EekrButtonStyle()).disabled(store.busy)
                            }
                        }
                    }
                case "changes":
                    if let change = snapshot.changes.first {
                        EekrCard {
                            Text("Изменения").font(EekrType.brand(14))
                            EekrCaption(change.kinds.joined(separator: " · ") + " · " + ((change.after ?? change.before)?.name ?? ""), tone: palette.warning)
                            Button("История изменений") { store.route = "changes" }.buttonStyle(EekrButtonStyle())
                        }
                    }
                case "grades": GradeCarousel(store: store)
                case "events": EventPreview(store: store) { showEvents = true }
                case "sync":
                    EekrCard {
                        Text("Синхронизация").font(EekrType.brand(14))
                        ForEach(SyncSection.allCases, id: \.self) { section in
                            EekrCaption(section.label + " · " + (snapshot.section(section).status.map { String($0) } ?? "—"))
                        }
                    }
                case "homework":
                    if !snapshot.tasks.isEmpty {
                        EekrCard {
                            Text("Ближайшие задания").font(EekrType.brand(14))
                            ForEach(Array(snapshot.tasks.filter { !snapshot.done.contains($0.id) }.prefix(3))) { EekrCaption("\($0.subject) · \($0.date)") }
                        }
                    }
                default: ExtraDashboardBlock(store: store, key: block)
                }
            }
            EekrCaption(store.demo ? "Демонстрационные данные" : store.manual ? "Локальное расписание" :
                snapshot.lastSync == 0 ? "Синхронизация ещё не выполнена" :
                (store.offline ? "Кэш · " : "Обновлено · ") + Date(timeIntervalSince1970: Double(snapshot.lastSync) / 1000)
                .formatted(.dateTime.day().month().hour().minute().locale(Locale(identifier: "ru_RU")).timeZoneFor(clock.zone)))
        }.sheet(isPresented: $showEvents) { EventsScreen(store: store) }
    }
    private func live(_ data: Snapshot, _ clock: StudyClock) -> some View {
        TimelineView(.periodic(from: Date(), by: 1)) { timeline in
            let day = dayState(data.lessons, timeline.date, clock)
            let known = store.account == nil || data.weeks[clock.monday(clock.day(timeline.date))] != nil
            let focus = day.current ?? day.next
            EekrCard(glass: true) {
                EekrCaption(known ? day.state : "Расписание не загружено", tone: known ? palette.accent : palette.warning)
                Text(focus?.name ?? day.nextDay.map { "Следующий учебный день · \($0.date)" } ??
                     (!known ? "Ожидаем расписание" : "Свободное время"))
                    .font(EekrType.brand(23, .title2))
                if let focus { EekrCaption("№\(focus.number) · \(focus.details)") }
                if let target = day.target, target > timeline.date {
                    EekrCaption(day.current == nil ? "До начала занятия" : "До конца занятия")
                    Text(timerInterval: timeline.date...target, countsDown: true, showsHours: true)
                        .font(EekrType.brand(32, .largeTitle)).monospacedDigit().foregroundStyle(palette.accent)
                }
                if day.current != nil {
                    EekrProgress(value: day.progress)
                    if let next = day.next { EekrCaption("Следующая · \(next.name) · \(next.start)") }
                }
                if let pause = day.breakMinutes { EekrCaption("Перемена · \(pause) мин") }
            }
        }
    }
}

extension Date.FormatStyle {
    func timeZoneFor(_ zone: TimeZone) -> Self {
        var value = self
        value.timeZone = zone
        return value
    }
}


final class NotificationDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        NotificationPresenter.install()
        return true
    }
}

// UNUserNotificationCenter's delegate is weak; retain a dedicated presenter independently of SwiftUI.
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    @MainActor static let shared = NotificationPresenter()
    @MainActor static func install() {
        UNUserNotificationCenter.current().delegate = shared
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let id = notification.request.identifier
        let options: UNNotificationPresentationOptions = notification.request.content.sound == nil ? [.banner, .list] : [.banner, .list, .sound]
        completionHandler(options)
        Task { @MainActor in StudyNotifications.recordObservation(id) }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.content.userInfo["eventId"] as? String
        let requestID = response.notification.request.identifier
        Task { @MainActor in
            StudyNotifications.recordObservation(requestID)
            if let id { DnevnikStore.shared.focusedEvent = id }
        }
        completionHandler()
    }
}
