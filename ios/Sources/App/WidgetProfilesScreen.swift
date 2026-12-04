import SwiftUI
import WidgetKit

struct WidgetProfilesScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.eekr) private var palette
    @State private var styles = WidgetStyle.saved
    @State private var title = ""
    @State private var accent = ""
    @State private var opacity = 1.0
    @State private var compact = false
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
                    EekrCard(glass: true) {
                        EekrCaption("Сегодня", tone: accent.isEmpty ? palette.accent : Color(eekrHex: accent))
                        Text("№2 · Информатика")
                        if !compact { EekrCaption("10:05–11:25 · 212") }
                    }.opacity(opacity)
                    Button("Сохранить профиль") {
                        styles.append(WidgetStyle(id: UUID().uuidString, title: String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)),
                                                  accent: accent, opacity: opacity, compact: compact))
                        commit()
                        title = ""
                    }.buttonStyle(EekrButtonStyle(emphasized: true))
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || styles.count >= 30)
                    ForEach(styles) { style in
                        EekrCard {
                            Text(style.title)
                            Button("Удалить профиль", role: .destructive) { styles.removeAll { $0.id == style.id }; commit() }.buttonStyle(EekrButtonStyle(destructive: true))
                        }
                    }
                }
            }.navigationTitle("eekr Widgets").toolbar { Button("Готово") { dismiss() } }
        }
    }
    private func commit() {
        WidgetStyle.save(styles)
        WidgetCenter.shared.reloadAllTimelines()
    }
}
