import SwiftUI
import WidgetKit

struct WidgetProfilesScreen: View {
    @ObservedObject var store: DnevnikStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.eekr) private var palette
    @State private var styles = WidgetStyle.saved
    @State private var title = ""
    @State private var accent = ""
    @State private var opacity = 1.0
    @State private var compact = false
    @State private var size = 1
    @State private var editing: String?

    private var preview: some View {
        let clock = store.prefs.clock
        let date = clock.day(Date())
        let lessons = store.data.lessons.filter { $0.date == date }
        let capacity = [1, 3, 6][size]
        return EekrCard(glass: true) {
            EekrCaption(lessons.isEmpty ? "Сегодня · Пример" : "Сегодня",
                        tone: accent.isEmpty ? palette.accent : Color(eekrHex: accent))
            if lessons.isEmpty {
                Text("№2 · Информатика")
                if !compact { EekrCaption("10:05–11:25 · 212") }
            } else {
                ForEach(lessons.prefix(capacity)) { lesson in
                    Text("№\(lesson.number) · \(lesson.name)").lineLimit(2)
                    if !compact { EekrCaption(lesson.details).lineLimit(1) }
                }
            }
            if lessons.count > capacity { EekrCaption("\(pageCount(lessons.count, capacity)) стр.") }
        }.opacity(opacity)
    }
    var body: some View {
        NavigationStack {
            ScreenPages {
                if WidgetSnapshot.url == nil {
                    EekrEmpty(title: "App Group недоступна", detail: "Профили виджетов требуют корректной подписи iOS.")
                } else {
                    EekrCaption("Выбери разные профили в редакторе виджетов, чтобы их страницы листались независимо.")
                    EekrField(label: "Название профиля", value: $title)
                    EekrMenu("Цвет акцента", value: ["": "Фирменный", "B4CE96": "Зелёный", "FF8886": "Красный", "9DBBFF": "Синий"][accent] ?? "Пользовательский") {
                        Button("Фирменный") { accent = "" }
                        Button("Зелёный") { accent = "B4CE96" }
                        Button("Красный") { accent = "FF8886" }
                        Button("Синий") { accent = "9DBBFF" }
                    }
                    EekrCaption("Непрозрачность")
                    Slider(value: $opacity, in: 0.45...1)
                    Toggle("Компактный список", isOn: $compact)
                    EekrMenu("Размер предпросмотра", value: ["Маленький", "Средний", "Большой"][size]) {
                        Button("Маленький") { size = 0 }
                        Button("Средний") { size = 1 }
                        Button("Большой") { size = 2 }
                    }
                    preview
                    Button(editing == nil ? "Сохранить профиль" : "Сохранить изменения") {
                        let style = WidgetStyle(id: editing ?? UUID().uuidString,
                                                title: String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)),
                                                accent: accent, opacity: opacity, compact: compact)
                        if let index = styles.firstIndex(where: { $0.id == style.id }) { styles[index] = style }
                        else { styles.append(style) }
                        commit()
                        editing = nil
                        title = ""
                    }.buttonStyle(EekrButtonStyle(emphasized: true))
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (editing == nil && styles.count >= 30))
                    if editing != nil {
                        Button("Отменить редактирование") { reset() }.buttonStyle(EekrButtonStyle())
                    }
                    ForEach(styles) { style in
                        EekrCard {
                            Text(style.title)
                            Button("Изменить профиль") {
                                editing = style.id
                                title = style.title
                                accent = style.accent
                                opacity = style.opacity
                                compact = style.compact
                            }.buttonStyle(EekrButtonStyle())
                            Button("Удалить профиль", role: .destructive) { styles.removeAll { $0.id == style.id }; if editing == style.id { reset() }; commit() }.buttonStyle(EekrButtonStyle(destructive: true))
                        }
                    }
                }
            }.navigationTitle("eekr Widgets").toolbar { Button("Готово") { dismiss() } }
        }
    }
    private func reset() {
        editing = nil
        title = ""
        accent = ""
        opacity = 1
        compact = false
    }

    private func commit() {
        WidgetStyle.save(styles)
        WidgetCenter.shared.reloadAllTimelines()
    }
}
