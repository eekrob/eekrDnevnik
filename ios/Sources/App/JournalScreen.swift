import SwiftUI

struct JournalScreen: View {
    @ObservedObject var store: DnevnikStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.eekr) private var palette
    @ScaledMetric(relativeTo: .body) private var subjectWidth = 112.0
    @State private var selected = ""
    @State private var retry = 0
    @State private var busy = true
    @State private var message = ""
    @State private var mark: Grade?

    private var periods: [ReportingPeriod] { store.data.reportingPeriods ?? [] }
    private var period: ReportingPeriod? {
        let today = store.prefs.clock.day(Date())
        return periods.first { $0.id == selected }
            ?? periods.last { $0.start <= today && today <= $0.end }
            ?? periods.last { $0.start <= today }
            ?? periods.first
    }

    var body: some View {
        let report = period.flatMap { store.data.analytics?[$0.id] }
        let marks = store.account == nil ? store.data.grades : report?.marks
        let rows = journalRows(marks ?? [], report?.final ?? [])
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
                        EekrCaption("Предмет · оценки по датам")
                        ForEach(rows) { row in journalRow(row) }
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
        .alert("Оценка", isPresented: Binding(get: { mark != nil }, set: { if !$0 { mark = nil } }),
               presenting: mark) { _ in
            Button("Закрыть", role: .cancel) {}
        } message: { grade in
            Text(detail(grade))
        }
    }

    private func journalRow(_ row: JournalRow) -> some View {
        EekrCard {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.subject).font(EekrType.brand(12)).fixedSize(horizontal: false, vertical: true)
                    if let score = average(row.marks) { EekrCaption("Средний \(formattedAverage(score))") }
                    if !row.finalMarks.isEmpty {
                        EekrCaption("Итог " + row.finalMarks.map(\.value).joined(separator: ", "), tone: palette.accent)
                    }
                }
                .frame(width: min(subjectWidth, 144), alignment: .leading)
                if !row.marks.isEmpty {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 4) {
                            ForEach(row.marks) { grade in
                                Button { mark = grade } label: {
                                    Text(grade.value)
                                        .font(.body.monospacedDigit().bold()).fixedSize()
                                        .padding(.horizontal, 8)
                                        .frame(minWidth: 44, minHeight: 44)
                                        .background(palette.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(detail(grade))
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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
