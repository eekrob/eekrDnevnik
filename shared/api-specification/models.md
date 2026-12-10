# Общие модели

| Модель | Поля |
| --- | --- |
| Account | id, person, name, groups, schools, schoolId, groupId |
| Lesson | id, date, number, name, start, end, room, teacher, teacherIds, cancelled |
| Grade | id, subject, value, date, weight, included |
| Homework | id, subject, text, date, attachments, priority |
| Change | date, kinds, before, after |
| Week | source, rows, fetched |
| Snapshot | weeks, grades, homework, changes, notes, done, localTasks, lastSync, optionalSync (legacy), syncSections, events |

Идентификаторы хранятся строками. Дата занятия и срок используют YYYY-MM-DD. Время занятия HH:mm указывает локальные часы учебного заведения. Время синхронизации хранится в Unix epoch milliseconds. Пустая строка означает, что провайдер не передал значение. Среднее использует вес 1 для оценки, вес которой отсутствует.

SectionSync: attempted/succeeded (epoch ms), status HTTP, from/to (YYYY-MM-DD). AcademicEvent: id, category, objectId, title, detail, detected, date, before, after, read, archived, pinned. При неполном диапазоне удаление не определяется.
