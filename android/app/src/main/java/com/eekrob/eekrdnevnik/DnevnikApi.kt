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

class ApiFailure(val status: Int, val endpoint: String) : IOException(messageFor(status)) {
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
                ApiReply(code, body, connection.getHeaderField("Retry-After")?.toLongOrNull())
            } finally { connection.disconnect() }
        }
    },
    private val retryDelay: suspend (Long) -> Unit = { delay(it) }
) {
    private val log = CopyOnWriteArrayList<Diagnostic>()
    fun diagnostics() = log.toList().takeLast(60)
    fun clearDiagnostics() = log.clear()

    private suspend fun fetch(label: String, path: String, token: String): Any {
        repeat(3) { attempt ->
            val start = System.nanoTime()
            val reply = try { transport.get(path, token) }
                        catch (e: IOException) { ApiReply(0, "") }
            log.add(Diagnostic(label, reply.status, (System.nanoTime() - start) / 1_000_000))
            if (log.size > 90) synchronized(log) { while (log.size > 60) log.removeAt(0) }
            if (reply.status in 200..299) {
                return try { JSONTokener(reply.body).nextValue() }
                catch (_: org.json.JSONException) { throw ApiFailure(422, label) }
            }
            val retryable = reply.status == 0 || reply.status == 429 || reply.status in 500..599
            if (!retryable || attempt == 2 || (reply.retryAfter ?: 0) > 8) throw ApiFailure(reply.status, label)
            retryDelay(maxOf(reply.retryAfter?.coerceAtLeast(0)?.times(1000) ?: 0, 350L shl attempt))
        }
        error("Retry exhausted")
    }

    private suspend fun optional(label: String, path: String, token: String): Any? =
        try { fetch(label, path, token) }
        catch (e: ApiFailure) { if (e.status in listOf(403, 404)) null else throw e }

    suspend fun account(token: String): Account = coroutineScope {
        val profile = fetch("Профиль", "users/me", token) as? JSONObject ?: throw ApiFailure(422, "Профиль")
        val id = profile.id().ifBlank { throw ApiFailure(422, "Профиль") }
        val person = profile.identifier("personId_str", "personId", "person")
        val schoolJob = async { optional("Учебные заведения", "users/me/schools", token) }
        val groupJob = async { optional("Учебные группы", "users/me/edu-groups", token) }
        val direct = groupJob.await()?.rows("eduGroups", "groups").orEmpty()
        val groups = if (direct.any { it.id().isNotBlank() }) direct.map(::group) else
            optional("Членство в учебных группах", "users/me/school-memberships", token)
                ?.rows("schools").orEmpty().flatMap { membership ->
                    membership.array("eduGroupMemberships").mapNotNull {
                        it.optJSONObject("eduGroup")?.let { item ->
                            group(item).let { g -> g.copy(schoolId = g.schoolId.ifBlank { membership.identifier("school") }) }
                        }
                    }
                }
        val schools = schoolJob.await()?.rows("schools").orEmpty()
            .mapNotNull { school -> school.id().takeIf(String::isNotBlank)?.let { Institution(it, school.text("fullName", "name")) } }
        val available = groups.filter { it.id.isNotBlank() }.distinctBy(Group::id)
        val first = available.firstOrNull()
        val knownSchools = (schools + available.mapNotNull {
            it.schoolId.takeIf(String::isNotBlank)?.let { sid -> Institution(sid, "Учебное заведение группы ${it.name}") }
        }).distinctBy(Institution::id)
        val name = profile.text("shortName").ifBlank { profile.text("firstName", "username", "login").ifBlank { "Дневник.ру" } }
        Account(id, person, name, available, knownSchools, first?.schoolId?.ifBlank { knownSchools.singleOrNull()?.id.orEmpty() }
            ?: knownSchools.singleOrNull()?.id.orEmpty(), first?.id.orEmpty())
    }

    private fun group(obj: JSONObject) = Group(obj.id(), obj.text("fullName", "name").ifBlank { "Учебная группа" },
        obj.identifier("schoolId_str", "schoolID", "schoolId", "school"))

    data class Schedule(val week: Week, val homework: List<Homework>?, val bells: List<JSONObject>)

    suspend fun schedule(account: Account, start: LocalDate, token: String, cachedBells: List<JSONObject>? = null): Schedule {
        val end = start.plusDays(6)
        val range = "startDate=$start&endDate=${end}T23:59:59"
        val raw = account.person.takeIf(String::isNotBlank)?.let {
            optional("Личное расписание", "persons/$it/groups/${account.groupId}/schedules?$range", token)
        }
        val days = raw?.rows("days")
        val records = days?.flatMap { day -> day.rows("lessons").map { it to day } }
            ?: fetch("Расписание группы", "edu-groups/${account.groupId}/lessons/$start/${end}T23:59:59", token)
                .rows("lessons").map { it to JSONObject() }
        val bells = if (records.any { normalizeLesson(it.first, it.second).let { l -> l.start.isBlank() || l.end.isBlank() } })
            cachedBells ?: optional("Расписание звонков", "edu-groups/${account.groupId}/timetables", token)?.let { table ->
                if (table is JSONObject && table.has("Items")) table.array("Items")
                else if (table is JSONArray) table.rows().flatMap { it.array("Items") }
                else emptyList()
            }.orEmpty() else cachedBells.orEmpty()
        val rows = records.map { normalizeLesson(it.first, it.second, bells) }
            .filter { it.date in start.toString()..end.toString() }.distinctBy(Lesson::id).sortedWith(lessonOrder)
        val home = days?.takeIf { it.isNotEmpty() && it.all { d -> d.optJSONArray("homeworks") != null } }
            ?.flatMap { day -> day.array("homeworks").map { normalizeHomework(it, day) } }
        return Schedule(Week(if (days == null) "group" else "person", rows, System.currentTimeMillis()), home, bells)
    }

    suspend fun grades(account: Account, date: LocalDate, lessons: List<Lesson>, token: String): List<Grade> {
        if (account.person.isBlank()) return emptyList()
        val start = date.minusDays(29)
        val raw = fetch("Оценки", "persons/${account.person}/edu-groups/${account.groupId}/marks/$start/${date}T23:59:59", token)
            .rows("marks")
        val known = lessons.associate { it.id to it.name }.toMutableMap()
        if (raw.any { it.optJSONObject("subject")?.text("name").isNullOrBlank() && it.identifier("lesson_str", "lesson") !in known }) {
            optional("Предметы для оценок", "edu-groups/${account.groupId}/lessons/$start/${date}T23:59:59", token)
                ?.rows("lessons")?.forEach { lesson ->
                    lesson.optJSONObject("subject")?.text("name")?.takeIf(String::isNotBlank)?.let { known[lesson.id()] = it }
                }
        }
        return raw.mapNotNull { mark ->
            val value = mark.text("value", "textValue")
            if (value.isBlank()) null else Grade(mark.id().ifBlank { "${mark.identifier("lesson_str", "lesson")}-${mark.text("date")}-$value" },
                mark.optJSONObject("subject")?.text("name")?.takeIf(String::isNotBlank)
                    ?: known[mark.identifier("lesson_str", "lesson")] ?: "Предмет не указан", value, mark.text("date"),
                mark.optDouble("weight").takeIf { it.isFinite() && it > 0 }, mark.opt("use_avg_calc") != false)
        }.distinctBy(Grade::id).sortedByDescending(Grade::date)
    }

    suspend fun homework(account: Account, date: LocalDate, token: String): List<Homework>? {
        if (account.schoolId.isBlank()) return null
        val reply = fetch("Домашние задания", "users/me/school/${account.schoolId}/homeworks?startDate=$date&endDate=${date.plusDays(6)}T23:59:59", token)
        return reply.rows("works").map { normalizeHomework(it, reply as? JSONObject ?: JSONObject()) }.distinctBy(Homework::id)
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
internal fun JSONObject.array(key: String): List<JSONObject> = optJSONArray(key)?.rows().orEmpty()
internal fun Any.rows(vararg keys: String): List<JSONObject> {
    val array = when (this) { is JSONArray -> this; is JSONObject -> keys.firstNotNullOfOrNull(::optJSONArray); else -> null }
    return array?.let { (0 until it.length()).map { index -> it.optJSONObject(index) ?: throw ApiFailure(422, "Формат ответа") } }
        ?: throw ApiFailure(422, "Формат ответа")
}
private fun JSONArray.strings(): List<String> = (0 until length()).mapNotNull {
    when (val value = opt(it)) { is JSONObject -> value.id(); is String, is Number -> value.toString(); else -> null }
}.filter(String::isNotBlank)

private val clockPattern = Regex("(?<![0-9])([01]?[0-9]|2[0-3]):([0-5][0-9])(?![0-9])")
private fun clocks(text: String) = clockPattern.findAll(text).map { it.groupValues[1].padStart(2, '0') + ":" + it.groupValues[2] }.toList()
internal fun normalizeLesson(row: JSONObject, day: JSONObject, bells: List<JSONObject> = emptyList()): Lesson {
    val id = row.id()
    val date = row.text("date").ifBlank { day.text("date") }.take(10)
    val parsed = runCatching { LocalDate.parse(date) }.getOrNull()
    if (id.isBlank() || parsed == null) throw ApiFailure(422, "Расписание")
    val number = row.optInt("number")
    val fallback = bells.filter { bell ->
        val days = bell.optJSONArray("DaysOfWeek")?.strings().orEmpty()
        bell.optInt("LessonNumber") == number && (days.isEmpty() ||
            days.any { it.equals(parsed.dayOfWeek.name, true) || it == (parsed.dayOfWeek.value % 7).toString() })
    }.map { clocks(it.text("Start")).firstOrNull() to clocks(it.text("Finish")).firstOrNull() }.distinct().singleOrNull()
    val hours = clocks(row.text("hours"))
    val subject = day.array("subjects").firstOrNull { it.id() == row.identifier("subjectId", "subject") }
    val teacherIds = (row.optJSONArray("teachers_str") ?: row.optJSONArray("teachers"))?.strings().orEmpty().sorted()
    val teachers = day.array("teachers").associateBy { it.id() }
    return Lesson(id, date, number,
        row.optJSONObject("subject")?.text("name")?.takeIf(String::isNotBlank) ?: subject?.text("name")
            ?: row.text("subjectName", "title").ifBlank { "Предмет не указан" },
        clocks(row.text("startTime", "start")).firstOrNull() ?: hours.getOrNull(0) ?: fallback?.first.orEmpty(),
        clocks(row.text("endTime", "finish")).firstOrNull() ?: hours.getOrNull(1) ?: fallback?.second.orEmpty(),
        row.text("place", "room").ifBlank { row.optJSONObject("classroom")?.text("name").orEmpty() },
        teacherIds.joinToString { teachers[it]?.let { t ->
            t.text("shortName").ifBlank { listOf(t.text("lastName"), t.text("firstName"), t.text("middleName")).filter(String::isNotBlank).joinToString(" ") }
        }?.takeIf(String::isNotBlank) ?: "" }.trim(' ', ',').ifBlank { row.text("teacherName") },
        row.text("status").lowercase() in setOf("cancelled", "canceled") ||
            row.optBoolean("isCancelled") || row.optBoolean("isCanceled"), teacherIds.takeIf(List<String>::isNotEmpty)?.joinToString(","))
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
    val files = row.array("files").mapNotNull {
        val url = it.text("downloadUrl", "pageUrl")
        if (runCatching { URI(url).let { u -> u.scheme == "https" && u.host != null && u.userInfo == null } }.getOrDefault(false))
            Attachment(it.text("name").ifBlank { "Вложение" }, url) else null
    }
    return Homework(id, subject?.text("name") ?: lesson?.optJSONObject("subject")?.text("name") ?: "Домашнее задание",
        text, date, files, if (row.optBoolean("isImportant")) 1 else 0)
}
