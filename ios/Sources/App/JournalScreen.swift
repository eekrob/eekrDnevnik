import SwiftUI

struct JournalScreen: View {
    @ObservedObject var store: DnevnikStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.eekr) private var palette
    @State private var selected = ""
    @State private var retry = 0
    @State private var busy = true
    @State private var message = ""
    @State private var mark: Grade?
    @State private var sorting = "По алфавиту"
    @State private var query = ""
    @State private var mode = ""
    @State private var controlsExpanded = false
    @State private var markFilter = "Все"
    @State private var workFilter = "Все"
    @State private var subjectDetails: JournalRow?
    @State private var export: URL?
    @State private var exportError = ""


    private var periods: [ReportingPeriod] { store.data.reportingPeriods ?? [] }
    private var period: ReportingPeriod? {
        let today = store.clock.day(Date())
        return periods.first { $0.id == selected }
            ?? periods.last { $0.start <= today && today <= $0.end }
            ?? periods.last { $0.start <= today }
            ?? periods.first
    }

    private var displayMode: String { mode.isEmpty ? (store.prefs.journalMode ?? "Таблица") : mode }
    private var compact: Bool { displayMode == "Компактная таблица" }
    private var table: Bool { displayMode == "Таблица" || compact }
    private var markFilters: [String] { ["Все", "Обычные", "Составные", "Нечисловые", "Итоговые", "Посещаемость"] }
    private var sorts: [String] { ["По алфавиту", "По среднему", "Сначала низкий средний", "По количеству", "По последней активности"] }
    private func visibleMarks(_ row: JournalRow) -> [Grade] {
        row.marks.filter { mark in
            guard workFilter == "Все" || mark.workType == workFilter else { return false }
            let regular = mark.value.range(of: "^[0-9]+[+-]?$", options: .regularExpression) != nil
            switch markFilter {
            case "Обычные": return regular
            case "Составные": return mark.value.contains("/")
            case "Нечисловые": return !regular && !mark.value.contains("/")
            case "Итоговые", "Посещаемость": return false
            default: return true
            }
        }
    }
    private func visibleFinal(_ row: JournalRow) -> [Grade] { markFilter == "Все" || markFilter == "Итоговые" ? row.finalMarks : [] }

    private var report: PeriodAnalytics? { period.flatMap { store.data.analytics?[$0.id] } }
    private var marks: [Grade]? { store.account == nil ? store.data.grades : report?.marks }
    private var official: [String: Double] { report?.officialAverages ?? [:] }
    private var attendance: [String: [AttendanceRecord]] {
        Dictionary(grouping: report?.attendanceRecords ?? [], by: { $0.subject ?? "Предмет не указан" })
    }
    private var rows: [JournalRow] {
        let selectedPeriod = period
        let subjects = store.data.lessons.filter { lesson in
            selectedPeriod.map { $0.start <= lesson.date && lesson.date <= $0.end } ?? true
        }.map(\.name)
        let catalog = subjects + (report?.subjects ?? []) + Array(attendance.keys)
        let all = journalRows(marks ?? [], report?.final ?? [], subjects: catalog)
        let means = official
        return all.filter { query.isEmpty || $0.subject.localizedCaseInsensitiveContains(query) }.sorted { a, b in
            let left = means[a.subject] ?? average(a.marks)
            let right = means[b.subject] ?? average(b.marks)
            switch sorting {
            case "По среднему": return (left ?? 0) > (right ?? 0)
            case "Сначала низкий средний": return (left ?? 6) < (right ?? 6)
            case "По последней активности": return (a.marks.last?.date ?? "") > (b.marks.last?.date ?? "")
            case "По количеству": return a.marks.count > b.marks.count
            default: return a.subject < b.subject
            }
        }
    }
    var body: some View {
        NavigationStack {
            ScreenPages {
                if store.account == nil {
                    EekrCaption(store.manual ? "Локальные оценки" : "Демонстрационные оценки")
                } else if let period {
                    EekrMenu("Учебный период", value: period.name) {
                        ForEach(periods.reversed()) { row in Button(row.name) { selected = row.id } }
                    }
                    EekrCaption("\(period.start) — \(period.end)")
                }
                if busy { ProgressView() }
                if !message.isEmpty {
                    EekrCaption(message, tone: palette.warning)
                    Button("Повторить") { retry += 1 }.buttonStyle(EekrButtonStyle())
                }
                if marks != nil || !rows.isEmpty {
                    Button(controlsExpanded ? "Скрыть фильтры" : "Фильтры и режим · " + displayMode) { controlsExpanded.toggle() }.buttonStyle(EekrButtonStyle())
                    if controlsExpanded { journalControls }
                    if rows.isEmpty { Text(query.isEmpty ? "Оценок за этот период пока нет" : "Нет совпадений · измени поиск") }
                    else {
                        EekrCaption("✓ официальное среднее · ~ расчётное")
                        if table { journalTable(rows) }
                        else {
                            ForEach(rows) { row in subjectCard(row, official: official[row.subject], attendance: attendance[row.subject] ?? []) }
                        }
                    }
                }
            }
            .navigationTitle("Журнал оценок")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Готово") { dismiss() } }
        }
        .task(id: store.account?.cacheKey) { selected = "" }
        .task(id: LoadKey(account: store.account?.cacheKey, selected: selected, retry: retry)) {
            await load()
        }
        .sheet(item: $mark) { GradeDetails(store: store, grade: $0) }
        .sheet(item: $subjectDetails) { row in JournalSubjectDetails(row: row, official: official[row.subject], attendance: attendance[row.subject] ?? [], store: store) }
    }

    @ViewBuilder private var journalControls: some View {
        EekrField(label: "Поиск предмета", value: $query)
        EekrMenu("Сортировка", value: sorting) {
            ForEach(sorts, id: \.self) { key in Button(key) { sorting = key } }
        }
        EekrMenu("Вид журнала", value: displayMode) {
            ForEach(journalModes, id: \.self) { value in Button(value) { mode = value } }
        }
        EekrMenu("Тип отметки", value: markFilter) {
            ForEach(markFilters, id: \.self) { value in Button(value) { markFilter = value } }
        }
        let workTypes = Set((marks ?? []).compactMap(\.workType)).sorted()
        if !workTypes.isEmpty {
            EekrMenu("Тип работы", value: workFilter) {
                ForEach(["Все"] + workTypes, id: \.self) { value in Button(value) { workFilter = value } }
            }
        }
        if markFilter == "Посещаемость" && report?.attendanceRecords == nil { EekrCaption("Посещаемость не получена или не доступна аккаунту") }
        EekrMenu("Экспорт", value: "PNG / PDF / CSV") {
            ForEach(["PNG", "PDF", "CSV"], id: \.self) { kind in Button(kind) { prepare(rows, official: official, kind: kind) } }
        }
        if let export { ShareLink(item: export) { Label("Поделиться " + export.pathExtension.uppercased(), systemImage: "square.and.arrow.up") }.buttonStyle(EekrButtonStyle()) }
        if !exportError.isEmpty { EekrCaption(exportError, tone: palette.warning) }
        Button("Сбросить фильтры") { query = ""; markFilter = "Все"; workFilter = "Все"; sorting = "По алфавиту" }.buttonStyle(EekrButtonStyle())
    }
    private func journalTable(_ rows: [JournalRow]) -> some View {
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text("Предмет").frame(width: 112, alignment: .leading)
                    Text("Оценки").frame(width: compact ? 144 : 190, alignment: .leading)
                    Text("Средний").frame(width: 68)
                    Text("Итог").frame(width: 62)
                }.font(.caption.bold()).padding(8).background(palette.surface)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(rows) { row in journalRow(row, official: official[row.subject], attendance: attendance[row.subject] ?? []) }
                    }
                }.frame(height: min(460, max(110, CGFloat(rows.count) * 90)))
            }.fixedSize(horizontal: true, vertical: false)
        }
    }

    private func journalRow(_ row: JournalRow, official: Double?, attendance: [AttendanceRecord]) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Button { subjectDetails = row } label: { Text(row.subject).font(EekrType.brand(12)).frame(width: 112, alignment: .leading) }.buttonStyle(.plain)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 35 : 42), spacing: 4)], spacing: 4) {
                ForEach(visibleMarks(row)) { grade in
                    let tone = Color(eekrHex: gradeColorHex(grade.value, custom: store.prefs.gradeColors ?? [:]))
                    Button { mark = grade } label: {
                        Text(grade.value).font(.caption.monospacedDigit().bold())
                            .foregroundStyle(tone).frame(maxWidth: .infinity, minHeight: 36)
                            .background(tone.opacity(0.13), in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain).accessibilityLabel(detail(grade))
                }
                if markFilter == "Все" || markFilter == "Посещаемость" {
                    ForEach(Array(attendance.enumerated()), id: \.offset) { _, record in
                        Button { subjectDetails = row } label: { Text(record.status).font(.caption2).foregroundStyle(Color(eekrHex: "8197AC")).padding(4) }.buttonStyle(.plain)
                    }
                }
            }.frame(width: compact ? 144 : 190)
            Text(official.map { "✓ " + formattedAverage($0) } ?? average(row.marks).map { "~ " + formattedAverage($0) } ?? "—").font(.caption).frame(width: 68)
            VStack(spacing: 4) {
                ForEach(visibleFinal(row)) { grade in
                    Button { mark = grade } label: { Text(grade.value).font(.caption.bold()).foregroundStyle(palette.accent) }.buttonStyle(.plain)
                }
            }.frame(width: 62)
        }.padding(8).background(palette.surface, in: RoundedRectangle(cornerRadius: 9))
    }
    private func subjectCard(_ row: JournalRow, official: Double?, attendance: [AttendanceRecord]) -> some View {
        EekrCard {
            Button { subjectDetails = row } label: { Text(row.subject).font(EekrType.brand(14)) }.buttonStyle(.plain)
            EekrCaption(official.map { "Средний официальный · " + formattedAverage($0) } ?? average(row.marks).map { "Средний расчётный · " + formattedAverage($0) } ?? "Средний недоступен")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))], spacing: 5) {
                ForEach(visibleMarks(row)) { grade in
                    Button { mark = grade } label: { Text(grade.value).foregroundStyle(Color(eekrHex: gradeColorHex(grade.value, custom: store.prefs.gradeColors ?? [:]))).padding(8) }.buttonStyle(.plain)
                }
            }
            if !visibleFinal(row).isEmpty { EekrCaption("Итог · " + visibleFinal(row).map(\.value).joined(separator: " · ")) }
            if (markFilter == "Все" || markFilter == "Посещаемость") && !attendance.isEmpty { EekrCaption("Посещаемость · " + attendance.map(\.status).joined(separator: " · ")) }
            if displayMode == "Расширенная аналитика" {
                EekrCaption("Оценок за период: " + String(row.marks.count))
                ForEach(1...5, id: \.self) { value in
                    let total = row.marks.filter { $0.value == String(value) }.count
                    if total > 0 { EekrCaption("\(value) · \(total)") }
                }
            }
            Button("Аналитика предмета") { subjectDetails = row }.buttonStyle(EekrButtonStyle())
        }
    }
    @MainActor private func prepare(_ rows: [JournalRow], official: [String: Double], kind: String) {
        export = nil
        exportError = ""
        if kind == "CSV" {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("eekr-\(UUID().uuidString).csv")
            do { try Data(journalCSV(rows, official: official).utf8).write(to: file, options: [.atomic, .completeFileProtection]); export = file }
            catch { exportError = "Не удалось сохранить CSV" }
        } else {
            let lines: [String] = rows.map { row in
                let score: String
                if let value = official[row.subject] { score = formattedAverage(value) + " (официальный)" }
                else if let value = average(row.marks) { score = formattedAverage(value) + " (расчётный)" }
                else { score = "—" }
                let finalValues = row.finalMarks.map(\.value).joined(separator: ", ")
                let values = row.marks.map(\.value).joined(separator: " ")
                return "\(row.subject) · Средний: \(score) · Итог: \(finalValues)\n\(values)"
            }
            export = makeStudyExport(title: "Журнал", lines: lines, pdf: kind == "PDF")
            if export == nil { exportError = "Не удалось создать файл. Для большого журнала выбери PDF или CSV." }
        }
    }

    private func detail(_ grade: Grade) -> String {
        [grade.subject, "Оценка \(grade.value)", grade.date.isEmpty ? nil : String(grade.date.prefix(10)),
         grade.weight.map { "Вес \(formattedAverage($0))" },
         grade.included ? nil : "Без учёта в среднем балле"].compactMap { $0 }.joined(separator: " · ")
    }

    private func load() async {
        message = ""
        guard store.account != nil else { busy = false; return }
        busy = true
        defer { if !Task.isCancelled { busy = false } }
        do {
            if periods.isEmpty { try await store.loadPeriods() }
            try Task.checkCancellation()
            guard let period else {
                message = "Дневник.ру не вернул учебные периоды этой группы"
                return
            }
            if store.data.analytics?[period.id]?.marks != nil { busy = false }
            try await store.loadJournal(period)
        } catch is CancellationError {} catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }

    private struct LoadKey: Equatable {
        let account: String?
        let selected: String
        let retry: Int
    }
}


let journalModes = ["Таблица", "Компактная таблица", "Карточки предметов", "Расширенная аналитика"]

private struct JournalSubjectDetails: View {
    let row: JournalRow
    let official: Double?
    let attendance: [AttendanceRecord]
    @ObservedObject var store: DnevnikStore
    @Environment(\.dismiss) private var dismiss
    @State private var grade: Grade?
    @State private var replacing: Grade?
    @State private var predicted = 5
    var body: some View {
        NavigationStack {
            ScreenPages {
                EekrCard {
                    Text(row.subject).font(EekrType.brand(17))
                    EekrCaption(official.map { "Официальный средний · " + formattedAverage($0) } ?? average(row.marks).map { "Расчётный средний · " + formattedAverage($0) } ?? "Средний недоступен")
                    ForEach(row.marks) { item in
                        Button { grade = item } label: { Text(item.value + " · " + String(item.date.prefix(10))) }.buttonStyle(EekrButtonStyle())
                    }
                    ForEach(row.finalMarks) { item in Button("Итог · " + item.value) { grade = item }.buttonStyle(EekrButtonStyle()) }
                    ForEach(Array(attendance.enumerated()), id: \.offset) { _, item in EekrCaption((item.date ?? "") + " · " + item.status) }
                }
                EekrCard {
                    Text("Симуляция исправления").font(EekrType.brand(14))
                    EekrMenu("Оценка", value: replacing.map { $0.value + " · " + String($0.date.prefix(10)) } ?? "Выбрать") {
                        ForEach(row.marks.filter { average([$0]) != nil }) { item in Button(item.value + " · " + String(item.date.prefix(10))) { replacing = item } }
                    }
                    EekrMenu("Новое значение", value: String(predicted)) {
                        ForEach(1...5, id: \.self) { value in Button(String(value)) { predicted = value } }
                    }
                    if let replacing {
                        let simulation = row.marks.map { item in item.id == replacing.id ? Grade(id: item.id, subject: item.subject, value: String(predicted), date: item.date, weight: item.weight, included: item.included, gradingType: item.gradingType) : item }
                        if let score = average(simulation) { EekrCaption("Расчётный средний после исправления · " + formattedAverage(score)) }
                    }
                    EekrCaption("Только симуляция, данные Дневник.ру не изменяются.")
                }
            }.navigationTitle("Аналитика предмета").toolbar { Button("Готово") { dismiss() } }
        }.sheet(item: $grade) { GradeDetails(store: store, grade: $0) }
    }
}
