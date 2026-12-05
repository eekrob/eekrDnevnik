import AppIntents
import SwiftUI
import WidgetKit

private struct WidgetRow {
    let title: String
    var details: String = ""
    var cancelled: Bool = false
    var compactDetail: String = ""
}

struct StudyWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var rendering
    @Environment(\.colorScheme) private var scheme
    let entry: StudyEntry
    private var canSwitchDay: Bool {
        [.systemMedium, .systemLarge, .systemExtraLarge].contains(family) && (entry.mode == .today || entry.mode == .tomorrow)
    }
    private var switchKey: String { "widget.alternate.\(entry.style.id).\(entry.mode.rawValue).\(family)" }
    private var mode: WidgetMode {
        if canSwitchDay && WidgetSnapshot.defaults?.bool(forKey: switchKey) == true {
            return entry.mode == .today ? .tomorrow : .today
        }
        return entry.mode
    }
    private var preferences: Preferences {
        var prefs = entry.data?.prefs ?? Preferences()
        if !entry.style.accent.isEmpty { prefs.accent = entry.style.accent }
        return prefs
    }
    private var palette: EekrPalette { EekrPalette(preferences, light: preferences.theme == "eekr Light" || (preferences.theme == "System" && scheme == .light)) }
    private var accent: Color { rendering == .fullColor ? palette.accent : .primary }
    private var muted: Color { rendering == .fullColor ? palette.muted : .secondary }

    var body: some View {
        let data = entry.data?.data ?? Snapshot()
        let clock = preferences.clock
        let day = dayState(data.lessons, entry.date, clock)
        Group {
            if [.accessoryCircular, .accessoryInline, .accessoryRectangular].contains(family) { accessory(day, data, clock) }
            else { panel(day, data, clock) }
        }
        .widgetURL(URL(string: "eekrdnevnik://open/" + mode.route))
        .containerBackground(for: .widget) { palette.surface.opacity(entry.style.opacity) }
        .privacySensitive()
    }

    private func panel(_ day: DayState, _ data: Snapshot, _ clock: StudyClock) -> some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            let all = rows(day, data, clock)
            let gradeSummary = mode == .scheduleGrades && !preferences.biometric && entry.data?.linked == true
                ? data.grades.prefix(5).map(\.value).joined(separator: "  ") : ""
            let gradeHeight = gradeSummary.isEmpty ? 0 : 20
            let plan = WidgetListPlan(height: Int(height) - gradeHeight, count: all.count,
                                      header: 24, footer: 26, preferCompact: entry.style.compact || proxy.size.width < 125)
            let capacity = plan.capacity
            let total = pageCount(all.count, capacity)
            let key = "widget.page.\(entry.style.id).\(mode.rawValue).\(family)"
            let stored = WidgetSnapshot.defaults?.integer(forKey: key) ?? 0
            let page = min(max(0, stored), total - 1)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(mode.label).font(EekrType.brand(10, .caption2)).lineLimit(1).minimumScaleFactor(0.72).foregroundStyle(accent)
                    Spacer(minLength: 3)
                    if canSwitchDay && entry.data?.linked == true && !preferences.biometric {
                        Button(intent: ToggleWidgetDay(switchKey)) {
                            Image(systemName: "arrow.left.arrow.right").font(.caption).frame(width: 26, height: 22)
                        }.buttonStyle(.plain)
                            .foregroundStyle(accent)
                            .accessibilityLabel(mode == .today ? "Показать завтра" : "Показать сегодня")
                    }
                    if family != .systemSmall, let url = URL(string: "eekrdnevnik://open/refresh") {
                        Link(destination: url) { Image(systemName: "arrow.clockwise").font(.caption).frame(width: 24, height: 21) }
                            .accessibilityLabel("Открыть и обновить")
                    }
                }.frame(height: 24)
                if preferences.biometric { Text("Открой защищённое приложение").font(EekrType.body(12, .caption)).foregroundStyle(muted) }
                else if entry.data?.linked != true { Text("Открой eekrDnevnik для настройки").font(EekrType.body(12, .caption)).foregroundStyle(muted) }
                else if mode == .timer, let target = day.target, entry.date < target {
                    Text(timerInterval: entry.date...target, countsDown: true).font(EekrType.brand(22, .title2)).minimumScaleFactor(0.45).lineLimit(1)
                    Text(day.state).font(EekrType.body(11, .caption)).foregroundStyle(muted)
                } else if mode == .progress {
                    Text("\(Int(day.dayProgress * 100)) %").font(EekrType.brand(21, .title2)).lineLimit(1)
                    ProgressView(value: day.dayProgress).tint(accent)
                    Text("Осталось · \(day.remaining)").font(EekrType.body(11, .caption)).foregroundStyle(muted)
                } else if all.isEmpty { Text("Данных нет").font(EekrType.body(12, .caption)).foregroundStyle(muted) }
                else {
                    let shown = pageOf(all, page, capacity)
                    ForEach(shown.indices, id: \.self) { index in
                        let row = shown[index]
                        VStack(alignment: .leading, spacing: 1) {
                            let title = (row.cancelled ? "Отм. · " : "") + row.title
                            Text(plan.detailed || row.compactDetail.isEmpty ? title : "\(row.compactDetail)  \(title)")
                                .foregroundStyle(row.cancelled && rendering == .fullColor ? palette.error : .primary)
                                .font(EekrType.body(12, .caption)).lineLimit(1)
                            if plan.detailed && !row.details.isEmpty {
                                Text(row.details).foregroundStyle(muted).font(EekrType.body(10, .caption2)).lineLimit(1)
                            }
                        }.frame(height: CGFloat(plan.rowHeight), alignment: .center)
                    }
                }
                Spacer(minLength: 0)
                if total > 1 && !preferences.biometric {
                    HStack(spacing: 4) {
                        pageButton("chevron.left", "Предыдущая страница", key, (page + total - 1) % total)
                        Spacer(minLength: 0)
                        Text("\(page + 1)/\(total)").font(EekrType.mono(10)).foregroundStyle(muted)
                            .accessibilityLabel("Страница \(page + 1) из \(total)")
                        Spacer(minLength: 0)
                        pageButton("chevron.right", "Следующая страница", key, (page + 1) % total)
                    }.frame(height: 26)
                }
                if !gradeSummary.isEmpty, let url = URL(string: "eekrdnevnik://open/grades") {
                    let label = Text("Оценки · \(gradeSummary)").font(EekrType.body(10, .caption2))
                        .foregroundStyle(accent).lineLimit(1).frame(height: CGFloat(gradeHeight))
                    if family == .systemSmall { label }
                    else { Link(destination: url) { label } }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .foregroundStyle(rendering == .fullColor ? palette.text : .primary)
        .dynamicTypeSize(...DynamicTypeSize.large)
    }
    private func pageButton(_ image: String, _ label: String, _ key: String, _ page: Int) -> some View {
        Button(intent: WidgetPageIntent(key, page)) {
            Image(systemName: image).font(.caption.bold()).frame(minWidth: 26, minHeight: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(accent).accessibilityLabel(label)
    }
    @ViewBuilder private func accessory(_ day: DayState, _ data: Snapshot, _ clock: StudyClock) -> some View {
        let row = rows(day, data, clock).first
        let text = preferences.biometric ? "Учебные данные скрыты" : row.map { ($0.cancelled ? "Отм. · " : "") + $0.title } ?? "eekrDnevnik"
        switch family {
        case .accessoryInline:
            if !preferences.biometric && mode == .scheduleGrades, let mark = data.grades.first {
                Label(row == nil ? "Оценка \(mark.value)" : "\(mark.value) · \(text)", systemImage: "calendar").lineLimit(1)
            } else { Label(text, systemImage: mode == .grades ? "list.number" : "calendar").lineLimit(1) }
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                if !preferences.biometric && mode == .timer, let end = day.target, end > entry.date {
                    Text(timerInterval: entry.date...end, countsDown: true).font(.caption2).minimumScaleFactor(0.45)
                } else if !preferences.biometric && (mode == .grades || mode == .scheduleGrades), let mark = data.grades.first {
                    Text(mark.value).font(.headline).lineLimit(1).minimumScaleFactor(0.55)
                } else if !preferences.biometric && mode == .average, let value = average(data.grades) {
                    Text(formattedAverage(value)).font(.caption.bold())
                } else if !preferences.biometric && mode == .progress {
                    Text("\(Int(day.dayProgress * 100))%").font(.caption2)
                } else if !preferences.biometric, let lesson = mode == .next ? (day.next ?? day.nextDay) : (day.current ?? day.next) {
                    Text("№\(lesson.number)").font(.caption.bold())
                } else { Image(systemName: "calendar").font(.title3) }
            }
        default:
            VStack(alignment: .leading, spacing: 2) {
                Text(mode.label).font(.caption.bold()).widgetAccentable()
                if !preferences.biometric && mode == .timer, let end = day.target, end > entry.date {
                    Text(timerInterval: entry.date...end, countsDown: true).font(.headline.monospacedDigit())
                } else {
                    Text(text).font(.caption).lineLimit(1)
                    if !preferences.biometric && mode == .scheduleGrades && !data.grades.isEmpty {
                        Text("Оценки · " + data.grades.prefix(3).map(\.value).joined(separator: " ")).font(.caption2).lineLimit(1)
                    } else if !preferences.biometric, let row, !row.details.isEmpty { Text(row.details).font(.caption2).lineLimit(1) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func rows(_ day: DayState, _ data: Snapshot, _ clock: StudyClock) -> [WidgetRow] {
        let date = clock.day(entry.date)
        func row(_ lesson: Lesson) -> WidgetRow {
            WidgetRow(title: "№\(lesson.number) \(lesson.name)", details: "\(lesson.date) · " + lesson.details,
                      cancelled: lesson.cancelled, compactDetail: [mode == .week ? String(lesson.date.suffix(5)) : "", lesson.start]
                          .filter { !$0.isEmpty }.joined(separator: " "))
        }
        switch mode {
        case .today, .scheduleGrades: return data.lessons.filter { $0.date == date }.map(row)
        case .tomorrow: return data.lessons.filter { $0.date == clock.shift(date, 1) }.map(row)
        case .week:
            let first = clock.monday(date)
            return data.lessons.filter { (first...clock.shift(first, 6)).contains($0.date) }.map(row)
        case .current: return day.current.map { [row($0)] } ?? []
        case .next: return (day.next ?? day.nextDay).map { [row($0)] } ?? []
        case .timer, .progress: return [WidgetRow(title: day.state, details: "Осталось \(day.remaining)")]
        case .grades: return data.grades.map { WidgetRow(title: "\($0.value) · \($0.subject)", details: String($0.date.prefix(10))) }
        case .average: return average(data.grades).map { [WidgetRow(title: formattedAverage($0), details: "Средний балл")] } ?? []
        case .homework: return data.tasks.filter { !data.done.contains($0.id) }.map { WidgetRow(title: $0.subject, details: "\($0.date) · \($0.text)") }
        case .changes: return data.changes.map { WidgetRow(title: $0.kinds.joined(separator: " · "), details: ($0.after ?? $0.before)?.name ?? "", cancelled: $0.after?.cancelled == true) }
        case .dashboard:
            return [day.current, day.next, day.nextDay].compactMap { $0 }.map(row) +
                (average(data.grades).map { [WidgetRow(title: "Средний балл · " + formattedAverage($0))] } ?? [])
        }
    }
}

struct StudyWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "eekrDnevnik.widget", intent: WidgetSettings.self, provider: StudyWidgetProvider()) {
            StudyWidgetView(entry: $0)
        }
        .configurationDisplayName("eekrDnevnik")
        .description("Расписание, изменения и оценки.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge, .accessoryCircular, .accessoryInline, .accessoryRectangular])
    }
}

@main struct DnevnikWidgets: WidgetBundle {
    var body: some Widget { StudyWidget(); ActivityWidget() }
}
