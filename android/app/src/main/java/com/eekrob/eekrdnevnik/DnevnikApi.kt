package com.eekrob.eekrdnevnik

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.io.IOException
import java.net.URI
import java.time.LocalDate
import java.util.concurrent.CopyOnWriteArrayList
import javax.net.ssl.HttpsURLConnection

class ApiFailure(val status: Int, val endpoint: String) : IOException(if (status == 422) "${messageFor(status)}: $endpoint" else messageFor(status)) {
    companion object {
        fun messageFor(status: Int): String = when (status) {
            0 -> "Нет связи с Дневник.ру"
            401 -> "Токен недействителен или истёк. Подключи аккаунт заново."
            403 -> "Дневник.ру ограничил доступ к разделу"
            404 -> "Дневник.ру не нашёл запрошенные данные"
            429 -> "Лимит запросов Дневник.ру. Попробуй позже."
            422 -> "Не удалось прочитать ответ Дневник.ру"
            else -> "Дневник.ру вернул HTTP $status"
        }
    }
}

private fun retryAfterSeconds(header: String?): Long? {
    if (header == null) return null
    header.trim().toLongOrNull()?.let { return it.coerceAtLeast(0) }
    return runCatching { java.time.Duration.between(java.time.Instant.now(),
        java.time.ZonedDateTime.parse(header, java.time.format.DateTimeFormatter.RFC_1123_DATE_TIME).toInstant()).seconds.coerceAtLeast(0) }.getOrNull()
}
data class ApiReply(val status: Int, val body: String, val retryAfter: Long? = null)
fun interface Transport { suspend fun get(path: String, token: String): ApiReply }

class DnevnikApi(
    private val transport: Transport = Transport { path, token ->
        withContext(Dispatchers.IO) {
            val connection = URI("https://api.dnevnik.ru/v2/$path").toURL().openConnection() as HttpsURLConnection
            try {
                connection.instanceFollowRedirects = false
                connection.connectTimeout = 8_000
                connection.readTimeout = 10_000
                connection.setRequestProperty("Access-Token", token)
                connection.setRequestProperty("Accept", "application/json")
                val code = connection.responseCode
                val body = if (code in 200..299) connection.inputStream.bufferedReader().use { it.readText() } else ""
                ApiReply(code, body, retryAfterSeconds(connection.getHeaderField("Retry-After")))
            } finally { connection.disconnect() }
        }
    },
    private val retryDelay: suspend (Long) -> Unit = { delay(it) }
) {
    private val log = CopyOnWriteArrayList<Diagnostic>()
    private val blockedUntil = java.util.concurrent.atomic.AtomicLong(0)
    private val workTypeCache = java.util.concurrent.ConcurrentHashMap<String, Pair<Long, List<JSONObject>>>()
    fun diagnostics() = log.toList().takeLast(60)
    fun clearDiagnostics() = log.clear()

    private suspend fun fetch(label: String, path: String, token: String): Any {
        if (blockedUntil.get() > System.currentTimeMillis()) throw ApiFailure(429, label)
        repeat(3) { attempt ->
            val start = System.nanoTime()
            val reply = try { transport.get(path, token) }
                        catch (e: IOException) { ApiReply(0, "") }
            log.add(Diagnostic(label, reply.status, (System.nanoTime() - start) / 1_000_000))
            if (log.size > 90) synchronized(log) { while (log.size > 60) log.removeAt(0) }
            if (reply.status == 206) throw ApiFailure(206, label)
            if (reply.status in 200..299) {
                return try { JSONTokener(reply.body).nextValue() }
                catch (_: org.json.JSONException) { throw ApiFailure(422, label) }
            }
            if (reply.status == 429 && (reply.retryAfter ?: 0) > 8) {
                val until = System.currentTimeMillis() + (reply.retryAfter ?: 0).coerceAtMost(31_536_000L) * 1000
                blockedUntil.accumulateAndGet(until) { previous, next -> maxOf(previous, next) }
            }
            val retryable = reply.status == 0 || reply.status == 429 || reply.status in 500..599
            if (!retryable || attempt == 2 || (reply.retryAfter ?: 0) > 8) throw ApiFailure(reply.status, label)
            retryDelay(maxOf(reply.retryAfter?.coerceIn(0,8)?.times(1000) ?: 0, 350L shl attempt))
        }
        error("Retry exhausted")
    }

    private suspend fun optional(label: String, path: String, token: String): Any? =
        try { fetch(label, path, token) }
        catch (e: ApiFailure) { if (e.status in listOf(403, 404)) null else throw e }

    private fun parseRows(label: String, raw: Any, vararg keys: String): List<JSONObject> = try {
        raw.rows(*keys)
    } catch (e: ApiFailure) {
        log.add(Diagnostic("$label · ${raw.safeShape()}", 422, 0))
        throw ApiFailure(422, label)
    }

    private suspend fun optionalRows(label: String, path: String, token: String, vararg keys: String): List<JSONObject>? =
        try { optional(label, path, token)?.let { parseRows(label, it, *keys) } }
        catch (e: ApiFailure) {
            if (e.status != 422) throw e
            log.add(Diagnostic("$label · формат", 422, 0))
            null
        }

    private suspend fun discoveredRecords(label: String, path: String, token: String, lookup: String, parameter: String,
                                          vararg keys: String): List<JSONObject>? {
        val raw = try { optional(label, path, token) } catch (e: ApiFailure) { if (e.status == 422) null else throw e } ?: return null
        runCatching { raw.rows(*keys) }.getOrNull()?.let { return it }
        val ids = raw.identifierList(*keys) ?: return null
        return ids.distinct().chunked(25).flatMap { batch ->
            val details = optionalRows("$label · профили", "$lookup?" + batch.joinToString("&") { "$parameter=$it" }, token, *keys).orEmpty()
            val byId = details.associateBy { it.id() }
            batch.map { byId[it] ?: JSONObject().put("id_str", it) }
        }
    }

    suspend fun account(token: String): Account = coroutineScope {
        val profile = fetch("Профиль", "users/me", token).responseRecord("user", "profile") ?: throw ApiFailure(422, "Профиль")
        val id = profile.id().ifBlank { throw ApiFailure(422, "Профиль") }
        val person = profile.identifier("personId_str", "personId", "person")
        val schoolJob = async { discoveredRecords("Учебные заведения", "users/me/schools", token, "schools", "schools", "schools", "organizations") }
        val groupJob = async { discoveredRecords("Учебные группы", "users/me/edu-groups", token, "edu-groups", "eduGroups", "eduGroups", "groups") }
        val direct = groupJob.await().orEmpty()
        val groups = if (direct.any { it.id().isNotBlank() }) direct.filter { it.text("type") != "Subgroup" }.map(::group) else
            optionalRows("Членство в учебных группах", "users/me/school-memberships", token, "schools", "schoolMemberships", "memberships").orEmpty().flatMap { membership ->
                    membership.array("eduGroupMemberships").mapNotNull {
                        it.optJSONObject("eduGroup")?.let { item ->
                            group(item).let { g -> g.copy(schoolId = g.schoolId.ifBlank { membership.identifier("schoolId_str", "schoolId", "school") }) }
                        }
                    }
                }
        val schools = schoolJob.await().orEmpty()
            .mapNotNull { school -> school.id().takeIf(String::isNotBlank)?.let { Institution(it, school.text("fullName", "name"), school.schoolOffsetSeconds()) } }
        val available = groups.filter { it.id.isNotBlank() }.distinctBy(Group::id).toMutableList()
        val initial = available.firstOrNull()
        if (initial != null && initial.schoolId.isBlank() && schools.isEmpty()) {
            val details = try { optional("Учебное заведение группы", "edu-groups/${initial.id}", token)?.responseRecord("eduGroup", "group") }
                catch (e: ApiFailure) { if (e.status == 422) null else throw e }
            val schoolId = details?.let(::group)?.schoolId.orEmpty()
            if (schoolId.isNotBlank()) available[0] = initial.copy(schoolId = schoolId)
        }
        val first = available.firstOrNull()
        val knownSchools = (schools + available.mapNotNull {
            it.schoolId.takeIf(String::isNotBlank)?.let { sid -> Institution(sid, "Учебное заведение группы ${it.name}") }
        }).distinctBy(Institution::id)
        val name = profile.text("shortName").ifBlank { profile.text("firstName", "username", "login").ifBlank { "Дневник.ру" } }
        Account(id, person, name, available, knownSchools, first?.schoolId?.ifBlank { knownSchools.singleOrNull()?.id.orEmpty() }
            ?: knownSchools.singleOrNull()?.id.orEmpty(), first?.id.orEmpty())
    }

    suspend fun schoolOffset(schoolId: String, token: String): Int? =
        optional("Часовой пояс учебного заведения", "schools/$schoolId", token)
            ?.responseRecord("school")?.schoolOffsetSeconds()

    private fun group(obj: JSONObject) = Group(obj.id(), obj.text("fullName", "name").ifBlank { "Учебная группа" },
        obj.identifier("schoolId_str", "schoolID", "schoolId", "school"))

    data class Schedule(val week: Week, val homework: List<Homework>?, val bells: List<JSONObject>, val bellStatus: Int? = null)

    suspend fun schedule(account: Account, start: LocalDate, token: String, cachedBells: List<JSONObject>? = null,
                         refreshBells: Boolean = false): Schedule {
        val end = start.plusDays(6)
        val range = "startDate=$start&endDate=${end}T23:59:59"
        var days: List<JSONObject>? = null
        val personal = account.person.takeIf(String::isNotBlank)?.let {
            try {
                val candidate = optionalRows("Личное расписание", "persons/$it/groups/${account.groupId}/schedules?$range", token, "days")
                candidate?.flatMap { day -> day.scheduleLessons().map { lesson -> lesson to day } }?.also { entries ->
                    entries.forEach { normalizeLesson(it.first, it.second) }
                    days = candidate
                }
            } catch (e: ApiFailure) {
                if (e.status != 422) throw e
                log.add(Diagnostic("Личное расписание · формат", 422, 0))
                null
            }
        }
        suspend fun groupLessons(from: LocalDate, to: LocalDate): List<Pair<JSONObject, JSONObject>> {
            val label = "Расписание группы"
            val raw = fetch(label, "edu-groups/${account.groupId}/lessons/$from/${to}T23:59:59", token)
            val pack = raw as? JSONObject ?: JSONObject()
            val entries = parseRows(label, raw, "lessons").flatMap { item ->
                if (item.has("lessons")) item.scheduleLessons().map { it to item }
                else listOf(item to pack)
            }
            entries.forEach { normalizeLesson(it.first, it.second) }
            return entries
        }
        val records = personal ?: try {
            groupLessons(start, end)
        } catch (e: ApiFailure) {
            if (e.status != 422) throw e
            log.add(Diagnostic("Расписание группы · резерв по дням", 422, 0))
            val entries = mutableListOf<Pair<JSONObject, JSONObject>>()
            for (offset in 0L..6L) {
                val day = start.plusDays(offset)
                entries += groupLessons(day, day)
            }
            entries
        }
        val needsBells = records.any { (lesson, day) ->
            val row = normalizeLesson(lesson, day, cachedBells.orEmpty())
            !row.cancelled && (row.start.isBlank() || row.end.isBlank())
        }
        var bellStatus: Int? = null
        val bells = if (needsBells || refreshBells && records.any { (lesson, day) ->
                val row = normalizeLesson(lesson, day)
                !row.cancelled && (row.start.isBlank() || row.end.isBlank())
            }) {
            try {
                fetch("Расписание звонков", "edu-groups/${account.groupId}/timetables", token).let { table ->
                    parseRows("Расписание звонков", table, "Items", "items", "timetables").flatMap {
                        if (it.has("Items") || it.has("items")) it.array("Items").ifEmpty { it.array("items") } else listOf(it)
                    }
                }.let { items ->
                    bellStatus = if (items.isEmpty()) 404 else 200
                    items.ifEmpty { cachedBells.orEmpty() }
                }
            } catch (e: ApiFailure) {
                bellStatus = e.status
                cachedBells.orEmpty()
            }
        } else cachedBells.orEmpty()
        val rows = records.map { normalizeLesson(it.first, it.second, bells) }
            .filter { it.date in start.toString()..end.toString() }.distinctBy(Lesson::id).sortedWith(lessonOrder)
        val home = days?.takeIf { it.isNotEmpty() && it.all { d -> d.optJSONArray("homeworks") != null } }
            ?.flatMap { day -> day.array("homeworks").map { normalizeHomework(it, day) } }
        return Schedule(Week(if (days == null) "group" else "person", rows, System.currentTimeMillis()), home, bells, bellStatus)
    }

    suspend fun grades(account: Account, date: LocalDate, lessons: List<Lesson>, token: String): List<Grade> {
        if (account.person.isBlank()) throw ApiFailure(404, "Оценки")
        return grades(account, date.minusDays(29).toString(), date.toString(), lessons, token)
    }

    private suspend fun grades(account: Account, start: String, date: String, lessons: List<Lesson>, token: String): List<Grade> =
        gradesSnapshot(account, start, date, lessons, token).grades

    data class GradeReply(val grades: List<Grade>, val complete: Boolean)
    suspend fun gradesSnapshot(account: Account, start: String, date: String, lessons: List<Lesson>, token: String): GradeReply {
        if (account.person.isBlank()) throw ApiFailure(404, "Оценки")
        val response = fetch("Оценки", "persons/${account.person}/edu-groups/${account.groupId}/marks/$start/${date}T23:59:59", token)
        val raw = parseRows("Оценки", response, "marks")
        if (raw.any { mark -> mark.text("value", "textValue").isBlank() ||
                    mark.identifier("person_str","person").let { it.isNotBlank() && it != account.person } }) throw ApiFailure(422, "Оценки")
        val known = lessons.associateBy(Lesson::id).toMutableMap()
        if (raw.any { it.identifier("lesson_str","lesson") !in known }) {
            try {
                optionalRows("Предметы для оценок", "edu-groups/${account.groupId}/lessons/$start/${date}T23:59:59", token, "lessons")?.forEach { item ->
                    runCatching { normalizeLesson(item, JSONObject()) }.getOrNull()?.let { known[it.id] = it }
                }
            } catch (e: ApiFailure) { if (e.status == 401) throw e }
        }
        val types = if (account.schoolId.isNotBlank() && raw.any { it.identifier("workType").isNotBlank() }) {
            val now = System.currentTimeMillis()
            val cached = workTypeCache[account.schoolId]?.takeIf { now - it.first < 21_600_000 }
            val rows = cached?.second ?: try {
                optionalRows("Типы работ", "work-types/${account.schoolId}", token, "workTypes").orEmpty().also {
                    workTypeCache[account.schoolId] = now to it
                }
            } catch (e: ApiFailure) { if (e.status == 401) throw e; emptyList() }
            rows.associateBy { it.id() }
        } else emptyMap()
        val result = raw.map { mark ->
            val value = mark.text("value", "textValue")
            val lessonId = mark.identifier("lesson_str", "lesson")
            val lesson = known[lessonId]
            val stamp = mark.text("date")
            val type = types[mark.identifier("workType")]
            val subject = mark.optJSONObject("subject")
            val weight = (mark.text("weight").toDoubleOrNull() ?: type?.text("weight")?.toDoubleOrNull())?.takeIf { it.isFinite() && it > 0 }
            Grade(mark.id().ifBlank { "$lessonId-$stamp-$value" },
                subject?.text("name")?.takeIf(String::isNotBlank) ?: lesson?.name ?: "Предмет не указан",
                value, stamp, weight, mark.opt("use_avg_calc") != false,
                lessonId.takeIf(String::isNotBlank), lesson?.date, subject?.id()?.takeIf(String::isNotBlank) ?: lesson?.subjectId,
                lesson?.teacher?.takeIf(String::isNotBlank), type?.text("title")?.takeIf(String::isNotBlank),
                mark.text("type").takeIf(String::isNotBlank), mark.text("textValue").takeIf(String::isNotBlank), mark.text("number").toIntOrNull())
        }.distinctBy(Grade::id).sortedByDescending(Grade::date)
        val complete = response is JSONArray && raw.size == result.size &&
            raw.all { it.id().isNotBlank() && it.id().all(Char::isDigit) && it.text("date").take(10) in start..date }
        return GradeReply(result, complete)
    }

    suspend fun teachers(account: Account, token: String): List<String> {
        val raw = fetch("Преподаватели", "edu-groups/${account.groupId}/teachers", token)
        return parseRows("Преподаватели", raw, "teachers").map { person ->
            listOf(person.text("lastName"), person.text("firstName"), person.text("middleName")).filter(String::isNotBlank)
                .joinToString(" ").ifBlank { person.text("shortName") }
        }.filter(String::isNotBlank)
    }

    suspend fun topic(lesson: Lesson, token: String): String? {
        if (!lesson.id.matches(Regex("[0-9]+"))) return null
        val raw = fetch("Тема занятия", "lessons/${lesson.id}", token).responseRecord("lesson")
        return raw?.text("topic", "lessonTopic", "title")?.takeIf { it.isNotBlank() && it != lesson.name }
    }

    suspend fun periods(account: Account, token: String): List<ReportingPeriod> {
        val raw = fetch("Учебные периоды", "edu-groups/${account.groupId}/reporting-periods", token)
        return parseRows("Учебные периоды", raw, "reportingPeriods").mapNotNull { item ->
            val start = item.text("start").take(10)
            val end = item.text("finish").take(10)
            if (item.id().isBlank() || start > end ||
                runCatching { LocalDate.parse(start); LocalDate.parse(end) }.isFailure) null
            else ReportingPeriod(item.id(), item.text("name").ifBlank { "$start — $end" }, start, end, item.text("number").toIntOrNull(), item.text("type").takeIf(String::isNotBlank))
        }.distinctBy(ReportingPeriod::id).sortedWith(compareBy(ReportingPeriod::start, ReportingPeriod::end, ReportingPeriod::id))
    }

    suspend fun journal(account: Account, period: ReportingPeriod, date: String, lessons: List<Lesson>, token: String): PeriodAnalytics {
        val end = minOf(date, period.end)
        if (end < period.start) return PeriodAnalytics(marks = emptyList())
        val marks = gradesSnapshot(account, period.start, end, lessons, token)
        val official = journalOptional { finalGrades(account, period, token) }
        val attendance = journalOptional { attendance(account, period.start, end, lessons, token) }
        val ranking = journalOptional { ranks(account, period.id, end, token) }
        val subjects = ranking?.subjects ?: journalOptional { subjectCatalog(account, token).values.sorted() }
        return PeriodAnalytics(marks.grades, official, attendance?.counts, ranking?.ranks, ranking?.averages, subjects, attendance?.records, period.start, end, marks.complete)
    }

    suspend fun analytics(account: Account, period: ReportingPeriod, date: String, lessons: List<Lesson>, token: String): PeriodAnalytics = coroutineScope {
        val end = minOf(date, period.end)
        if (end < period.start) return@coroutineScope PeriodAnalytics()
        val grades = async { limited { gradesSnapshot(account, period.start, end, lessons, token) } }
        val final = async { limited { finalGrades(account, period, token) } }
        val attendance = async { limited { attendance(account, period.start, end, lessons, token) } }
        val ranks = async { limited { ranks(account, period.id, end, token) } }
        val report = attendance.await()
        val rank = ranks.await()
        val marks = grades.await()
        PeriodAnalytics(marks?.grades, final.await(), report?.counts, rank?.ranks, rank?.averages, rank?.subjects, report?.records,
            period.start.takeIf { marks != null }, end.takeIf { marks != null }, marks?.complete)
    }

    private suspend fun <T> journalOptional(operation: suspend () -> T): T? = try { operation() }
        catch (failure: ApiFailure) { if (failure.status == 401) throw failure else null }

    private suspend fun <T> limited(operation: suspend () -> T): T? = try { operation() }
        catch (failure: ApiFailure) { if (failure.status !in listOf(401, 429)) null else throw failure }

    private suspend fun finalGrades(account: Account, period: ReportingPeriod, token: String): List<Grade> {
        val raw = fetch("Итоговые оценки", "persons/${account.person}/edu-groups/${account.groupId}/allfinalmarks", token)
        val pack = (raw as? JSONObject)?.takeIf { it.optJSONArray("marks") != null && it.optJSONArray("works") != null }
            ?: throw ApiFailure(422, "Итоговые оценки")
        val works = pack.array("works").filter { it.id().isNotBlank() }.associateBy { it.id() }
        val names = pack.array("subjects").associate { it.id() to it.text("name") }
        return pack.array("marks").mapNotNull { mark ->
            val value = mark.text("value", "textValue")
            val work = works[mark.identifier("work_str", "work")] ?: return@mapNotNull null
            val date = mark.text("date").take(10)
            val assigned = work.identifier("reportingPeriodId_str", "reportingPeriodId", "reportingPeriod", "periodId")
            val belongs = when {
                assigned.isNotBlank() -> assigned == period.id
                period.number != null && period.type != null && work.text("periodNumber").toIntOrNull() != null && work.text("periodType").isNotBlank() ->
                    period.number == work.text("periodNumber").toIntOrNull() && period.type.equals(work.text("periodType"), true)
                else -> date in period.start..period.end
            }
            if (value.isBlank() || !belongs || mark.id().isBlank()) null else {
                    val subjectId = work.identifier("subjectId_str","subjectId","subject")
                    Grade(mark.id(), names[subjectId] ?: "Предмет не указан", value, date, subjectId = subjectId.takeIf(String::isNotBlank),
                        gradingType = mark.text("type").takeIf(String::isNotBlank), localizedValue = mark.text("textValue").takeIf(String::isNotBlank))
                }
        }
    }

    private data class AttendanceReport(val counts: Map<String,Int>, val records: List<AttendanceRecord>)
    private suspend fun attendance(account: Account, start: String, end: String, lessons: List<Lesson>, token: String): AttendanceReport {
        val raw = fetch("Посещаемость", "persons/${account.person}/lesson-log-entries?startDate=$start&endDate=${end}T23:59:59", token)
        val pack = (raw as? JSONObject)?.takeIf { it.optJSONArray("logEntries") != null } ?: throw ApiFailure(422, "Посещаемость")
        val known = lessons.filter { it.date in start..end }.associateBy(Lesson::id)
        val apiLessons = pack.array("lessons").filter { it.identifier("group_str","group") == account.groupId }.associateBy { it.id() }
        val records = pack.array("logEntries").mapNotNull { row ->
            val id = row.identifier("lesson_str","lesson")
            val person = row.identifier("person_str","person")
            val status = row.text("status")
            if (id.isBlank() || status.isBlank() || person.isNotBlank() && person != account.person || id !in known && id !in apiLessons) null
            else AttendanceRecord(id, status, known[id]?.date ?: apiLessons[id]?.text("date")?.takeIf(String::isNotBlank),
                row.text("createdDate").takeIf(String::isNotBlank), known[id]?.name ?: apiLessons[id]?.optJSONObject("subject")?.text("name")?.takeIf(String::isNotBlank),
                row.text("comment").takeIf(String::isNotBlank))
        }.distinctBy(AttendanceRecord::lessonId)
        return AttendanceReport(records.groupingBy { it.status }.eachCount(), records)
    }
    private suspend fun subjectCatalog(account: Account, token: String): Map<String, String> =
        parseRows("Предметы группы", fetch("Предметы группы", "edu-groups/${account.groupId}/subjects", token), "subjects")
            .filter { it.id().isNotBlank() && it.text("name").isNotBlank() }.associate { it.id() to it.text("name") }
    private data class RankReport(val ranks: List<GroupRank>, val averages: Map<String, Double>, val subjects: List<String>)

    private suspend fun ranks(account: Account, period: String, date: String, token: String): RankReport {
        val raw = fetch("Рейтинг группы", "edu-groups/${account.groupId}/reporting-periods/$period/avg-marks/$date", token)
        val people = parseRows("Рейтинг группы", raw, "averages")
        val names = subjectCatalog(account, token)
        val scores = mutableMapOf<String, MutableMap<String, Double>>()
        for (person in people) {
            val id = person.identifier("person_str", "person")
            if (id.isBlank()) continue
            for (mark in person.array("per-subject-averages")) {
                val subject = mark.identifier("subject_str", "subject")
                val grade = mark.text("avg-mark-value").replace(',', '.').toDoubleOrNull()
                if (subject.isNotBlank() && grade != null && grade.isFinite()) {
                    scores.getOrPut(subject) { mutableMapOf() }[id] = grade
                }
            }
        }
        val ranks = scores.mapNotNull { (subject, group) ->
            val grade = group[account.person] ?: return@mapNotNull null
            if (group.size < 2) null else GroupRank(subject, names[subject] ?: "Предмет не указан",
                group.values.count { it > grade } + 1, group.size)
        }.sortedBy(GroupRank::subject)
        val own = scores.mapNotNull { (id, group) -> names[id]?.let { name -> group[account.person]?.let { name to it } } }.toMap()
        return RankReport(ranks, own, names.values.distinct().sorted())
    }

    suspend fun homework(account: Account, date: LocalDate, token: String, supplemental: List<Homework>? = null): List<Homework>? {
        return homeworkSnapshot(account, date, token, supplemental).tasks
    }

    data class HomeworkReply(val tasks: List<Homework>?, val status: Int)
    suspend fun homeworkSnapshot(account: Account, date: LocalDate, token: String, supplemental: List<Homework>? = null): HomeworkReply {
        val primary = if (account.schoolId.isBlank()) null else {
            try {
                parseHomework(fetch("Домашние задания",
                    "users/me/school/${account.schoolId}/homeworks?startDate=$date&endDate=${date.plusDays(6)}T23:59:59", token))
            } catch (e: ApiFailure) {
                if (supplemental == null || e.status !in listOf(403, 404, 422)) throw e
                null
            }
        }
        var tasks = mergeHomework(primary, supplemental) ?: return HomeworkReply(null, 404)
        val missing = tasks.filter(Homework::hasUnresolvedFiles).map(Homework::id).filter { it.toLongOrNull() != null }
        for (batch in missing.chunked(25)) {
            val extra = try {
                homeworkByIds(batch, token)
            } catch (e: ApiFailure) {
                if (e.status == 401) throw e
                break
            } ?: break
            tasks = mergeHomework(tasks, extra).orEmpty()
        }
        return HomeworkReply(tasks, if (primary == null) 206 else 200)
    }

    suspend fun homeworkByIds(ids: List<String>, token: String): List<Homework>? {
        val known = ids.filter { it.toLongOrNull() != null }
        if (known.isEmpty()) return null
        val query = known.joinToString("&") { "homeworkId=$it" }
        return optional("Вложения заданий", "users/me/school/homeworks?$query", token)
            ?.let(::parseHomework)?.filter { it.id in known }
    }

    private fun parseHomework(reply: Any): List<Homework> {
        val pack = reply.payloadPack("works", "homeworks", "homework") ?: reply as? JSONObject ?: JSONObject()
        return mergeHomework(parseRows("Домашние задания", reply, "works", "homeworks", "homework")
            .map { normalizeHomework(it, pack) }, null).orEmpty()
    }
}

internal fun JSONObject.text(vararg keys: String): String = keys.firstNotNullOfOrNull { key ->
    opt(key)?.takeUnless { it == JSONObject.NULL || it is JSONObject || it is JSONArray }?.toString()?.takeIf(String::isNotBlank)
}.orEmpty()
internal fun JSONObject.id() = identifier("id_str", "id", "Id")
internal fun JSONObject.identifier(vararg keys: String): String = keys.firstNotNullOfOrNull { key ->
    when (val value = opt(key)) {
        is JSONObject -> value.id().takeIf(String::isNotBlank)
        else -> value?.toString()?.takeIf { it.matches(Regex("[0-9]+")) }
    }
}.orEmpty()
internal fun JSONObject.array(key: String): List<JSONObject> {
    val array = optJSONArray(key) ?: return emptyList()
    return (0 until array.length()).mapNotNull { array.optJSONObject(it) }
}
private fun JSONObject.schoolOffsetSeconds(): Int? =
    text("timeZone").toDoubleOrNull()?.takeIf { it in -14.0..14.0 }?.let { kotlin.math.round(it * 3600).toInt() }

private fun JSONObject.scheduleLessons(): List<JSONObject> =
    if (has("lessons") && isNull("lessons")) emptyList() else rows("lessons", "Lessons")
private fun Any.payloadPack(vararg keys: String, depth: Int = 0): JSONObject? {
    if (depth >= 5 || this !is JSONObject) return null
    if (keys.any { opt(it) is JSONArray }) return this
    for (key in listOf("data", "result", "response")) {
        opt(key)?.payloadPack(*keys, depth = depth + 1)?.let { child ->
            return JSONObject(toString()).apply { child.keys().forEach { put(it, child.opt(it)) } }
        }
    }
    return null
}
private fun Any.safeShape(): String {
    val known = listOf("days", "lessons", "works", "homeworks", "items", "Items", "data", "result", "response", "subjects", "teachers")
    return when (this) {
        is JSONObject -> "объект [" + known.filter { has(it) }.joinToString(",") { key ->
            val kind = when (opt(key)) {
                is JSONArray -> "массив"
                is JSONObject -> "объект"
                JSONObject.NULL -> "null"
                else -> "значение"
            }
            "$key:$kind"
        } + "]"
        is JSONArray -> "массив ($lengthSafe)"
        else -> "неожиданный тип"
    }
}
private val JSONArray.lengthSafe get() = length()
internal fun Any.responseRecord(vararg keys: String): JSONObject? = findRecord(keys, 0)
private fun Any.findRecord(keys: Array<out String>, depth: Int): JSONObject? {
    if (depth >= 5 || this !is JSONObject) return null
    if (id().isNotBlank()) return this
    for (key in keys.toList() + listOf("data", "result", "response")) {
        opt(key)?.findRecord(keys, depth + 1)?.let { return it }
    }
    return null
}
private fun Any.identifierList(vararg keys: String, depth: Int = 0): List<String>? {
    if (this is JSONArray) {
        val ids = (0 until length()).map { index ->
            when (val value = opt(index)) { is String, is Number -> value.toString(); else -> return null }
        }
        return ids.takeIf { list -> list.all { it.matches(Regex("[0-9]+")) } }
    }
    if (depth < 5 && this is JSONObject) {
        for (key in keys.toList() + listOf("items","Items","data","result","response")) {
            opt(key)?.identifierList(*keys, depth = depth + 1)?.let { return it }
        }
    }
    return null
}
internal fun Any.rows(vararg keys: String): List<JSONObject> = findRows(keys, 0)
private fun Any.findRows(keys: Array<out String>, depth: Int): List<JSONObject> {
    if (this is JSONArray) return (0 until length()).map { index -> optJSONObject(index) ?: throw ApiFailure(422, "Формат ответа") }
    if (depth < 5 && this is JSONObject) {
        for (key in keys.toList() + listOf("items", "Items", "data", "result", "response")) {
            val child = opt(key) ?: continue
            try { return child.findRows(keys, depth + 1) } catch (e: ApiFailure) { if (e.status != 422) throw e }
        }
    }
    throw ApiFailure(422, keys.firstOrNull() ?: "Формат ответа")
}
private fun JSONArray.strings(): List<String> = (0 until length()).mapNotNull {
    when (val value = opt(it)) { is JSONObject -> value.id(); is String, is Number -> value.toString(); else -> null }
}.filter(String::isNotBlank)

private val clockPattern = Regex("(?<![0-9])([01]?[0-9]|2[0-3]):([0-5][0-9])(?![0-9])")
private fun clocks(text: String) = clockPattern.findAll(text).map { it.groupValues[1].padStart(2, '0') + ":" + it.groupValues[2] }.toList()
internal fun normalizeLesson(row: JSONObject, day: JSONObject, bells: List<JSONObject> = emptyList()): Lesson {
    val id = row.id()
    val date = row.text("date", "lessonDate", "startDate").ifBlank { day.text("date", "day", "lessonDate") }.take(10)
    val parsed = runCatching { LocalDate.parse(date) }.getOrNull()
    if (id.isBlank() || parsed == null) throw ApiFailure(422, "Расписание")
    val number = row.text("number", "lessonNumber", "LessonNumber").toIntOrNull() ?: 0
    val timeSlots = bells.filter { it.optInt("LessonNumber") == number }
    val localSlots = timeSlots.filter { bell ->
        bell.optJSONArray("DaysOfWeek")?.strings().orEmpty().any {
            it.equals(parsed.dayOfWeek.name, true) || it == (parsed.dayOfWeek.value % 7).toString()
        }
    }.ifEmpty {
        timeSlots.filter { it.optJSONArray("DaysOfWeek")?.strings().orEmpty().isEmpty() }
    }
    val fallback = localSlots.mapNotNull { slot ->
        val start = clocks(slot.text("Start")).firstOrNull()
        val end = clocks(slot.text("Finish")).firstOrNull()
        if (start != null && end != null && start < end) start to end else null
    }.distinct().singleOrNull()
    val hours = clocks(row.text("hours"))
    val subject = day.array("subjects").firstOrNull { it.id() == row.identifier("subjectId_str", "subjectId", "subject_str", "subject") }
    val teacherIds = (row.optJSONArray("teachers_str") ?: row.optJSONArray("teachers"))?.strings().orEmpty().sorted()
    val teachers = day.array("teachers").associateBy { it.id() }
    val name = row.optJSONObject("subject")?.text("name")?.takeIf(String::isNotBlank) ?: subject?.text("name")
        ?: row.text("subjectName", "title").ifBlank { "Предмет не указан" }
    return Lesson(id, date, number, name,
        clocks(row.text("startTime", "start")).firstOrNull() ?: hours.getOrNull(0) ?: fallback?.first.orEmpty(),
        clocks(row.text("endTime", "finishTime", "finish", "end")).firstOrNull() ?: hours.getOrNull(1) ?: fallback?.second.orEmpty(),
        row.text("place", "room").ifBlank { row.optJSONObject("classroom")?.text("name").orEmpty() },
        teacherIds.joinToString { teachers[it]?.let { t ->
            t.text("shortName").ifBlank { listOf(t.text("lastName"), t.text("firstName"), t.text("middleName")).filter(String::isNotBlank).joinToString(" ") }
        }?.takeIf(String::isNotBlank) ?: "" }.trim(' ', ',').ifBlank { row.text("teacherName") },
        row.text("status").lowercase() in setOf("cancelled", "canceled") ||
            row.optBoolean("isCancelled") || row.optBoolean("isCanceled"), teacherIds.takeIf(List<String>::isNotEmpty)?.joinToString(","), topic = row.text("topic", "lessonTopic", "title").takeIf { it.isNotBlank() && it != name },
        subjectId = row.optJSONObject("subject")?.id()?.takeIf(String::isNotBlank) ?: subject?.id() ?: row.identifier("subjectId_str","subjectId","subject_str","subject").takeIf(String::isNotBlank),
        statusKnown = row.text("status").isNotBlank() || row.has("isCancelled") || row.has("isCanceled"))
}

internal fun normalizeHomework(row: JSONObject, pack: JSONObject): Homework {
    val lesson = pack.array("lessons").firstOrNull { it.id() == row.identifier("lesson_str", "lesson") }
    val subjectId = row.identifier("subjectId").ifBlank { lesson?.identifier("subjectId", "subject").orEmpty() }
    val subject = pack.array("subjects").firstOrNull { it.id() == subjectId }
    val date = row.text("targetDate").ifBlank { lesson?.text("date").orEmpty() }.ifBlank { pack.text("date") }.take(10)
    val text = row.text("text").ifBlank { "Описание отсутствует" }
    val id = row.id().ifBlank {
        val bytes = java.security.MessageDigest.getInstance("SHA-256").digest("$date\u0000$subjectId\u0000$text".toByteArray())
        bytes.take(10).joinToString("") { "%02x".format(it) }
    }
    val catalog = pack.array("files").filter { it.id().isNotBlank() }.associateBy { it.id() }
    val references = row.optJSONArray("files") ?: JSONArray()
    val fileIds = (0 until references.length()).mapNotNull { index ->
        val reference = references.opt(index)
        when (reference) {
            is JSONObject -> reference.id()
            is String, is Number -> reference.toString()
            else -> ""
        }.takeIf { it.toLongOrNull() != null }
    }.distinct()
    val files = (0 until references.length()).mapNotNull { index ->
        val reference = references.opt(index)
        val file = when (reference) {
            is JSONObject -> {
                val original = catalog[reference.id()]
                if (original == null) reference else JSONObject(original.toString()).apply {
                    reference.keys().forEach { key -> reference.opt(key)?.takeUnless {
                        it == JSONObject.NULL || it is String && it.isBlank()
                    }?.let { put(key, it) } }
                }
            }
            is String, is Number -> catalog[reference.toString()]
            else -> null
        } ?: return@mapNotNull null
        val direct = attachmentUrl(file.text("downloadUrl"))
        val page = attachmentUrl(file.text("pageUrl"))
        val url = direct ?: page ?: return@mapNotNull null
        Attachment(file.text("name").ifBlank { "Вложение" }, url,
            file.id().ifBlank { null }, page, direct != null, file.text("type").ifBlank { null })
    }
    return Homework(id, subject?.text("name") ?: lesson?.optJSONObject("subject")?.text("name") ?: "Домашнее задание",
        text, date, mergeAttachments(files), if (row.optBoolean("isImportant")) 1 else 0, fileIds)
}

private fun attachmentUrl(value: String): String? {
    if (value.isBlank()) return null
    val link = value.trim().replace(" ", "%20")
    val absolute = when {
        link.startsWith("//") -> "https:$link"
        link.startsWith("/") -> "https://dnevnik.ru$link"
        else -> link
    }
    val url = runCatching { URI(absolute) }.getOrNull() ?: return null
    val host = url.host?.lowercase() ?: return null
    if (url.userInfo != null) return null
    return when {
        url.scheme.equals("https", true) -> "https:" + absolute.substringAfter(':')
        url.scheme.equals("http", true) && url.port in listOf(-1, 80) &&
            (host == "dnevnik.ru" || host.endsWith(".dnevnik.ru")) ->
            "https://${url.host}${url.rawPath.orEmpty()}" +
                (url.rawQuery?.let { "?$it" } ?: "") + (url.rawFragment?.let { "#$it" } ?: "")
        else -> null
    }
}

private fun mergeAttachments(files: List<Attachment>): List<Attachment> {
    val result = mutableListOf<Attachment>()
    for (file in files) {
        val index = result.indexOfFirst { it.url == file.url || file.id != null && it.id == file.id }
        if (index < 0) result.add(file)
        else {
            val old = result[index]
            val preferred = if (old.downloadAvailable || !file.downloadAvailable) old else file
            result[index] = preferred.copy(id = preferred.id ?: old.id ?: file.id,
                browserUrl = preferred.browserUrl ?: old.browserUrl ?: file.browserUrl,
                fileType = preferred.fileType ?: old.fileType ?: file.fileType)
        }
    }
    return result
}

internal fun mergeHomework(primary: List<Homework>?, supplemental: List<Homework>?): List<Homework>? {
    if (primary == null && supplemental == null) return null
    return (primary.orEmpty() + supplemental.orEmpty()).groupBy(Homework::id).values.map { items ->
        items.first().copy(attachments = mergeAttachments(items.flatMap(Homework::attachments)),
            fileIds = items.flatMap(Homework::fileIds).distinct())
    }
}
