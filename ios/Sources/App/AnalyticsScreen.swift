import Charts
import SwiftUI

struct AnalyticsScreen: View {
    @ObservedObject var store: DnevnikStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.eekr) private var palette
    @State private var selected = ""
    @State private var comparing = ""
    @State private var busy = false
    @State private var message = ""

    private var periods: [ReportingPeriod] { store.data.reportingPeriods ?? [] }
    private var period: ReportingPeriod? { periods.first { $0.id == selected } }

    var body: some View {
        NavigationStack {
            ScreenPages {
                if store.account == nil {
                    EekrEmpty(title: "Подключи аккаунт Дневник.ру", detail: "Для истории используются отчётные периоды учебной группы.")
                } else {
                    Button("Обновить учебные периоды") { Task { await loadPeriods(force: true) } }
                        .buttonStyle(EekrButtonStyle()).disabled(busy)
                    if !periods.isEmpty {
                        EekrMenu("Учебный период", value: period?.name) {
                            ForEach(periods.reversed()) { row in Button(row.name) { selected = row.id; comparing = "" } }
                        }
                    }
                    if busy { ProgressView() }
                    if !message.isEmpty { EekrCaption(message, tone: palette.warning) }
                    if let period {
                        EekrCaption("\(period.start) — \(period.end)")
                        Button("Загрузить отчёт") { Task { await load(period) } }
                            .buttonStyle(EekrButtonStyle(emphasized: true)).disabled(busy)
                        if let report = store.data.analytics?[period.id] { reportCards(report, period) }
                    }
                }
            }
            .navigationTitle("eekr Analytics")
            .toolbar { Button("Готово") { dismiss() } }
        }
        .task(id: store.account?.cacheKey) { await loadPeriods(force: false) }
    }

    @ViewBuilder private func reportCards(_ report: PeriodAnalytics, _ period: ReportingPeriod) -> some View {
        EekrCard {
            Text("Оценки и динамика").font(EekrType.brand(14))
            if let marks = report.marks {
                if let score = average(marks) { EekrCaption("Средний балл · " + formattedAverage(score)) }
                let months = Dictionary(grouping: marks.filter { $0.date.count >= 10 }, by: { String($0.date.prefix(7)) })
                let points = months.keys.sorted().compactMap { month in average(months[month] ?? []).map { Trend(month: month, score: $0) } }
                if !points.isEmpty {
                    Chart(points) { point in
                        LineMark(x: .value("Месяц", point.month), y: .value("Средний балл", point.score))
                            .foregroundStyle(palette.accent)
                        PointMark(x: .value("Месяц", point.month), y: .value("Средний балл", point.score))
                            .foregroundStyle(palette.accent)
                    }.chartYScale(domain: 1.0...5.0).frame(height: 130)
                }
                if marks.isEmpty { EekrCaption("Оценок за этот период пока нет") }
                ForEach(marks) { mark in Text("\(mark.value) · \(mark.subject) · \(mark.date.prefix(10))") }
            } else { EekrCaption("История недоступна для этого аккаунта") }
        }
        EekrCard {
            Text("Итоговые оценки Дневник.ру").font(EekrType.brand(14))
            if let final = report.final {
                if final.isEmpty { EekrCaption("В отчёте за этот период итоговых оценок нет") }
                ForEach(Array(final.enumerated()), id: \.offset) { _, mark in Text("\(mark.subject) · \(mark.value)") }
            } else { EekrCaption("Итоговые оценки недоступны") }
        }
        EekrCard {
            Text("Отметки о посещаемости").font(EekrType.brand(14))
            if let attendance = report.attendance {
                if attendance.isEmpty { EekrCaption("Нет отметок для выбранной группы и периода") }
                ForEach(attendance.keys.sorted(), id: \.self) { status in Text("\(status) · \(attendance[status, default: 0])") }
            } else { EekrCaption("Посещаемость недоступна") }
        }
        EekrCard {
            Text("Место в группе по предметам").font(EekrType.brand(14))
            if let ranks = report.ranks {
                if ranks.isEmpty { EekrCaption("Данных для расчёта места нет") }
                ForEach(ranks) { rank in Text("\(rank.subject) · \(rank.position) из \(rank.participants)") }
            } else { EekrCaption("Дневник.ру не предоставил данные для рейтинга") }
        }
        if periods.count > 1 {
            EekrCard {
                Text("Сравнение учебных периодов").font(EekrType.brand(14))
                EekrMenu("Второй период", value: periods.first { $0.id == comparing }?.name) {
                    ForEach(periods.filter { $0.id != period.id }.reversed()) { row in
                        Button(row.name) {
                            comparing = row.id
                            if store.data.analytics?[row.id] == nil { Task { await load(row) } }
                        }
                    }
                }.disabled(busy)
                if let left = report.marks.flatMap(average), let right = store.data.analytics?[comparing]?.marks.flatMap(average) {
                    EekrCaption("\(formattedAverage(left)) / \(formattedAverage(right)) · разница \(formattedAverage(left - right))")
                } else if !comparing.isEmpty && !busy { EekrCaption("Для сравнения нужны оценки в обоих периодах") }
            }
        }
    }

    private func loadPeriods(force: Bool) async {
        guard store.account != nil, !busy else { return }
        busy = true
        message = ""
        defer { busy = false }
        do {
            if force || periods.isEmpty { try await store.loadPeriods() }
            let today = store.prefs.clock.day(Date())
            if period == nil {
                selected = (periods.filter { $0.start <= today && today <= $0.end }.last ?? periods.last)?.id ?? ""
            }
            if periods.isEmpty { message = "Дневник.ру не вернул учебные периоды этой группы" }
        } catch is CancellationError {} catch { message = error.localizedDescription }
    }

    private func load(_ period: ReportingPeriod) async {
        guard !busy else { return }
        busy = true
        message = ""
        defer { busy = false }
        do { try await store.loadAnalytics(period) }
        catch is CancellationError {} catch { message = error.localizedDescription }
    }

    private struct Trend: Identifiable {
        let month: String
        let score: Double
        var id: String { month }
    }
}
