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
    @State private var compact = false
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

    var body: some View {
        let report = period.flatMap { store.data.analytics?[$0.id] }
        let marks = store.account == nil ? store.data.grades : report?.marks
        let subjects = store.data.lessons.filter { lesson in period.map { $0.start <= lesson.date && lesson.date <= $0.end } ?? true }.map(\.name)
        let official = report?.officialAverages ?? [:]
        let rows = journalRows(marks ?? [], report?.final ?? [], subjects: subjects + (report?.subjects ?? [])).filter { query.isEmpty || $0.subject.localizedCaseInsensitiveContains(query) }.sorted { a, b in
            if sorting == "По среднему" { return (official[a.subject] ?? average(a.marks) ?? 0) > (official[b.subject] ?? average(b.marks) ?? 0) }
            if sorting == "По количеству" { return a.marks.count > b.marks.count }
            return a.subject < b.subject
        }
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
                    if rows.isEmpty { Text("Оценок за этот период пока нет") }
                    else {
                        EekrField(label: "Поиск предмета", value: $query)
                        EekrMenu("Сортировка", value: sorting) {
                            ForEach(["По алфавиту", "По среднему", "По количеству"], id: \.self) { key in Button(key) { sorting = key } }
                        }
                        Toggle("Компактный журнал", isOn: $compact)
                        EekrMenu("Экспорт", value: "PNG / PDF / CSV") {
                            ForEach(["PNG", "PDF", "CSV"], id: \.self) { kind in Button(kind) { prepare(rows, official: official, kind: kind) } }
                        }
                        if let export { ShareLink(item: export) { Label("Поделиться " + export.pathExtension.uppercased(), systemImage: "square.and.arrow.up") }.buttonStyle(EekrButtonStyle()) }
                        if !exportError.isEmpty { EekrCaption(exportError, tone: palette.warning) }
                        EekrCaption("Среднее: официальное при наличии (✓), иначе расчётное (~)")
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
                                        ForEach(rows) { row in journalRow(row, official: official[row.subject]) }
                                    }
                                }.frame(height: min(460, max(110, CGFloat(rows.count) * 90)))
                            }.fixedSize(horizontal: true, vertical: false)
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
    }

    private func journalRow(_ row: JournalRow, official: Double?) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(row.subject).font(EekrType.brand(12)).frame(width: 112, alignment: .leading)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 35 : 42), spacing: 4)], spacing: 4) {
                ForEach(row.marks) { grade in
                    let tone = Color(eekrHex: gradeColorHex(grade.value, custom: store.prefs.gradeColors ?? [:]))
                    Button { mark = grade } label: {
                        Text(grade.value).font(.caption.monospacedDigit().bold())
                            .foregroundStyle(tone).frame(maxWidth: .infinity, minHeight: 36)
                            .background(tone.opacity(0.13), in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain).accessibilityLabel(detail(grade))
                }
            }.frame(width: compact ? 144 : 190)
            Text(official.map { "✓ " + formattedAverage($0) } ?? average(row.marks).map { "~ " + formattedAverage($0) } ?? "—").font(.caption).frame(width: 68)
            VStack(spacing: 4) {
                ForEach(row.finalMarks) { grade in
                    Button { mark = grade } label: { Text(grade.value).font(.caption.bold()).foregroundStyle(palette.accent) }.buttonStyle(.plain)
                }
            }.frame(width: 62)
        }.padding(8).background(palette.surface, in: RoundedRectangle(cornerRadius: 9))
    }
    @MainActor private func prepare(_ rows: [JournalRow], official: [String: Double], kind: String) {
        export = nil
        exportError = ""
        if kind == "CSV" {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("eekr-\(UUID().uuidString).csv")
            do { try Data(journalCSV(rows, official: official).utf8).write(to: file, options: [.atomic, .completeFileProtection]); export = file }
            catch { exportError = "Не удалось сохранить CSV" }
        } else {
            let lines = rows.map { row in
                row.subject + " · Средний: " + (official[row.subject].map { formattedAverage($0) + " (официальный)" } ?? average(row.marks).map { formattedAverage($0) + " (расчётный)" } ?? "—") +
                " · Итог: " + row.finalMarks.map(\.value).joined(separator: ", ") + "\n" + row.marks.map(\.value).joined(separator: " ")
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
