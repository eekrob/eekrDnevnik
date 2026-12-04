import SwiftUI
import QuickLook

struct GlobalSearchScreen: View {
    @ObservedObject var store: DnevnikStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.eekr) private var palette
    @State private var query = ""
    @State private var preview: URL?
    private var owner: String { store.account?.id ?? (store.manual ? "manual" : "demo") }
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func matches(_ values: String...) -> Bool { !term.isEmpty && values.contains { $0.localizedCaseInsensitiveContains(term) } }
    var body: some View {
        NavigationStack {
            ScreenPages {
                EekrField(label: "Предмет, задание, оценка или файл", value: $query)
                if term.isEmpty { EekrCaption("Поиск по локальным учебным данным. Интернет не требуется.") }
                else {
                    let lessons = store.data.lessons.filter { matches($0.name, $0.teacher, $0.room, $0.date) }
                    let tasks = store.data.tasks.filter { matches($0.subject, $0.text, $0.date) }
                    let marks = store.data.grades.filter { matches($0.subject, $0.value, $0.date) }
                    let files = StudyFiles.list(owner).filter { matches($0.lastPathComponent) }
                    if lessons.isEmpty && tasks.isEmpty && marks.isEmpty && files.isEmpty { EekrEmpty(title: "Ничего не найдено") }
                    if !lessons.isEmpty {
                        EekrCaption("Расписание · \(lessons.count)", tone: palette.accent)
                        ForEach(lessons.prefix(30)) { lesson in
                            EekrCard { Text(lesson.name); EekrCaption("\(lesson.date) · \(lesson.details)") }
                        }
                        Button("Открыть расписание") { store.route = "schedule"; dismiss() }.buttonStyle(EekrButtonStyle())
                    }
                    if !tasks.isEmpty {
                        EekrCaption("Задания · \(tasks.count)", tone: palette.accent)
                        ForEach(tasks.prefix(30)) { task in EekrCard { Text(task.subject); Text(task.text); EekrCaption(task.date) } }
                        Button("Открыть задания") { store.route = "homework"; dismiss() }.buttonStyle(EekrButtonStyle())
                    }
                    if !marks.isEmpty {
                        EekrCaption("Оценки · \(marks.count)", tone: palette.accent)
                        ForEach(marks.prefix(30)) { mark in EekrCard { Text("\(mark.subject) · \(mark.value)"); EekrCaption(mark.date) } }
                        Button("Открыть оценки") { store.route = "grades"; dismiss() }.buttonStyle(EekrButtonStyle())
                    }
                    if !files.isEmpty {
                        EekrCaption("Файлы · \(files.count)", tone: palette.accent)
                        ForEach(files.prefix(30), id: \.self) { file in
                            Button { preview = file } label: { Label(file.lastPathComponent, systemImage: "doc") }.buttonStyle(EekrButtonStyle())
                        }
                    }
                }
            }.navigationTitle("Поиск").toolbar { Button("Закрыть") { dismiss() } }
            .quickLookPreview($preview)
        }
    }
}

struct WhatsNewScreen: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScreenPages {
                Text("Что нового").font(EekrType.brand(22))
                EekrCaption("Изменения этой сборки")
                EekrCard {
                    Label("eekr Design", systemImage: "paintpalette").font(EekrType.brand(14))
                    Text("Глобальный поиск по учебным данным, собственный акцентный цвет, улучшенные кнопки и настройка порядка главной.")
                }
                EekrCard {
                    Label("eekr Files", systemImage: "folder").font(EekrType.brand(14))
                    Text("Импорт документов, локальная библиотека и загрузка доступных вложений.")
                }
            }.navigationTitle("eekrDnevnik").toolbar { Button("Готово") { dismiss() } }
        }
    }
}
