# API Дневник.ру

Маршруты GET по HTTPS сверены со [схемой Partners API 2.0](https://api.dnevnik.ru/swagger/partners_2.0/swagger.json) и Scriptable-виджетом для колледжей. Префикс /v2/, токен в заголовке Access-Token.

| Операция | Маршрут |
| --- | --- |
| Профиль | users/me |
| Группы | users/me/edu-groups |
| Заведения | users/me/schools |
| Резервное получение групп | users/me/school-memberships |
| Личное расписание | persons/{person}/groups/{group}/schedules?startDate=…&endDate=… |
| Расписание группы при 403 или 404 | edu-groups/{group}/lessons/{from}/{to} |
| Звонки при отсутствии времени | edu-groups/{group}/timetables |
| Оценки | persons/{person}/edu-groups/{group}/marks/{from}/{to} |
| Домашние задания | users/me/school/{school}/homeworks?startDate=…&endDate=… |

Идентификаторы представлены строками. Время занятия из личного расписания приоритетнее справочника звонков. Отмена исключает занятие из расчёта таймеров. Если провайдер изменил ID, запись может появиться в истории как добавление и удаление. Оценки и задания загружаются отдельно. При 401 нужен действующий токен, при 403 доступ ограничен на уровне маршрута. Задания могут приходить внутри личного расписания. Отметки выполнения локальные.
