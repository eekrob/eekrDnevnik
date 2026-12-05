import SwiftUI

struct ScheduleOptionsScreen: View {
    @ObservedObject var store: DnevnikStore
    let day: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.eekr) private var palette
    @State private var subject = ""
    @State private var message = ""
    @State private var loading = false
    private var options: ScheduleAppearance { store.data.scheduleAppearance ?? ScheduleAppearance() }
    private var subjects: [String] { Set(store.data.lessons.map(\.name)).sorted() }
    private var teachers: [String] {
        let local = store.data.lessons.flatMap { $0.teacher.components(separatedBy: ", ") }.filter { !$0.isEmpty }
        return Set(local + (store.data.directory ?? [])).sorted()
    }

    var body: some View {
        NavigationStack {
            ScreenPages {
                EekrCard {
                    Text("Чётность недель").font(EekrType.brand(14))
                    EekrCaption(options.anchor.isEmpty ? "Выбери чётность недели, в которую попадает \(day)" : "Точка отсчёта · \(options.anchor)")
                    Button("Неделя \(day) чётная") { change { $0.anchor = day; $0.odd = false } }.buttonStyle(EekrButtonStyle())
                    Button("Неделя \(day) нечётная") { change { $0.anchor = day; $0.odd = true } }.buttonStyle(EekrButtonStyle())
                    if !options.anchor.isEmpty { Button("Сбросить чётность") { change { $0.anchor = "" } }.buttonStyle(EekrButtonStyle()) }
                }
                EekrCard {
                    Text("Цвета предметов").font(EekrType.brand(14))
                    if subjects.isEmpty { EekrCaption("В расписании пока нет предметов") }
                    else {
                        EekrMenu("Предмет", value: subject.isEmpty ? subjects.first : subject) {
                            ForEach(subjects, id: \.self) { name in Button(name) { subject = name } }
                        }
                        if let name = subject.isEmpty ? subjects.first : subject {
                            let colors = [("Тема", ""), ("Синий", "5E9EF7"), ("Зелёный", "54B985"), ("Оранжевый", "F19656"),
                                          ("Сиреневый", "B88BEF"), ("Розовый", "E879AD"), ("Красный", "E9716D")]
                            EekrMenu("Цвет", value: colors.first { $0.1 == options.colors[name, default: ""] }?.0) {
                                ForEach(colors.indices, id: \.self) { index in
                                    Button(colors[index].0) { change { $0.colors[name] = colors[index].1.isEmpty ? nil : colors[index].1 } }
                                }
                            }
                        }
                    }
                }
                EekrCard {
                    Text("Преподаватели").font(EekrType.brand(14))
                    if store.account != nil {
                        Button("Обновить справочник") {
                            Task {
                                loading = true
                                defer { loading = false }
                                do { try await store.loadDirectory(); message = "" }
                                catch is CancellationError {} catch { message = error.localizedDescription }
                            }
                        }.buttonStyle(EekrButtonStyle()).disabled(loading)
                    }
                    if !message.isEmpty { EekrCaption(message, tone: palette.warning) }
                    if teachers.isEmpty { EekrCaption("Нет сохранённых имён преподавателей") }
                    ForEach(teachers, id: \.self) { teacher in
                        Text(teacher)
                        let subjects = Set(store.data.lessons.filter { $0.teacher.components(separatedBy: ", ").contains(teacher) }.map(\.name))
                        if !subjects.isEmpty { EekrCaption(subjects.sorted().joined(separator: ", ")) }
                    }
                }
            }.navigationTitle("eekr Schedule").toolbar { Button("Готово") { dismiss() } }
        }
    }

    private func change(_ update: (inout ScheduleAppearance) -> Void) {
        store.edit {
            var value = $0.scheduleAppearance ?? ScheduleAppearance()
            update(&value)
            $0.scheduleAppearance = value
        }
    }
}
