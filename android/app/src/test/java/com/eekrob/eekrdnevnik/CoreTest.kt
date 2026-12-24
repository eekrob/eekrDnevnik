package com.eekrob.eekrdnevnik

import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant
import java.time.ZoneId

class CoreTest {
    private val zone = ZoneId.of("Asia/Omsk")
    private val date = "2026-09-07"
    private fun fixture(name: String) = javaClass.getResource("/$name.json")!!.readText()
    private fun lessons(): List<Lesson> {
        val day = JSONObject(fixture("schedule")).array("days").first()
        return day.array("lessons").map { normalizeLesson(it, day) }
    }
    @Test fun journalKeepsEveryMarkInDateOrderAndIncludesFinalOnlySubjects() {
        val marks = listOf(Grade("2", "Русский", "5", "2026-09-10", 2.0),
            Grade("1", "Русский", "2", "2026-09-01"))
        val rows = journalRows(marks, listOf(Grade("f", "Математика", "4", "")))
        assertEquals(listOf("Математика", "Русский"), rows.map(JournalRow::subject))
        assertEquals(listOf("4"), rows[0].finalMarks.map(Grade::value))
        assertEquals(listOf("2", "5"), rows[1].marks.map(Grade::value))
        assertEquals(4.0, average(rows[1].marks)!!, 0.0001)
    }

    @Test fun widgetShowsSevenLessonsAndPagesEveryRowOnSmallSizes() {
        val lessons = (1..7).toList()
        val large = widgetListPlan(248, lessons.size, 25, 24, false)
        assertEquals(lessons, pageOf(lessons, 0, large.capacity))
        val small = widgetListPlan(62, lessons.size, 17, 18, true)
        assertTrue(small.capacity < lessons.size)
        assertEquals(lessons, (0 until pageCount(lessons.size, small.capacity)).flatMap { pageOf(lessons, it, small.capacity) })
    }

    @Test fun cancellationAndMove() {
        val plan = lessons()
        assertEquals("76543210000000011", plan[0].id)
        assertEquals("И. И. Иванов", plan[1].teacher)
        val now = Instant.parse("2026-09-07T02:45:00Z")
        assertNull(dayState(plan, now, zone).current)
        assertEquals("10:05", dayState(plan, now, zone).next?.start)
        val changed = plan.toMutableList().apply {
            this[1] = this[1].copy(number = 1, start = "08:30", end = "09:50", name = "Практикум", room = "313")
        }
        assertEquals(changed[1].id, dayState(changed, now, zone).current?.id)
        assertEquals(listOf("Перенос", "Время", "Замена предмета", "Кабинет"), differences(plan, changed, 10).single().kinds)
        assertEquals(3, dayState(plan.map { it.copy(cancelled = true) }, now, zone).cancelled)
    }
    @Test fun breakUsesTheEndOfTheCurrentLesson() {
        val plan = lessons()
        assertEquals(15L, dayState(plan, Instant.parse("2026-09-07T04:15:00Z"), zone).breakMinutes ?: -1L)
        assertEquals(15L, dayState(plan, Instant.parse("2026-09-07T05:30:00Z"), zone).breakMinutes ?: -1L)
        assertEquals("Перемена", dayState(plan, Instant.parse("2026-09-07T05:30:00Z"), zone).state)
    }
    @Test fun untimedTodayStaysAheadOfTomorrow() {
        val today = Lesson("today", date, 1, "Информатика")
        val tomorrow = Lesson("tomorrow", "2026-09-08", 1, "Физика", "08:30", "09:50")
        val now = Instant.parse("2026-09-07T04:30:00Z")
        val unresolved = dayState(listOf(today, tomorrow), now, zone)
        assertEquals(today, unresolved.focus)
        assertEquals(today, unresolved.upcoming)
        assertEquals("Время сегодняшних занятий не указано", unresolved.state)
        assertNull(unresolved.target)

        val timed = today.copy(start = "10:05", end = "11:25")
        val ongoing = dayState(listOf(timed, tomorrow), now, zone)
        assertEquals(timed, ongoing.current)
        assertEquals(Instant.parse("2026-09-07T05:25:00Z"), ongoing.target)
        val finished = dayState(listOf(timed.copy(start = "", end = "10:25"), tomorrow), now, zone)
        assertNull(finished.focus)
        assertEquals(tomorrow, finished.upcoming)

        val missingEnd = today.copy(start = "10:45")
        val before = dayState(listOf(missingEnd, tomorrow), now, zone)
        assertEquals(missingEnd, before.next)
        assertEquals(Instant.parse("2026-09-07T04:45:00Z"), before.target)
        val after = dayState(listOf(missingEnd, tomorrow), Instant.parse("2026-09-07T04:45:00Z"), zone)
        assertEquals(missingEnd, after.focus)
        assertNull(after.target)
    }

    @Test fun schoolClockUsesSelectedSchoolAndKeepsExplicitOverride() {
        val school = Institution("987", "Колледж", 6 * 3600)
        val other = Institution("986", "Другое заведение", 3 * 3600)
        val account = Account("123", "456", "College", emptyList(), listOf(other, school), school.id, "789")
        val current = AppState(account = account)
        val now = Instant.parse("2026-09-07T04:30:00Z")
        val lesson = Lesson("today", date, 1, "Информатика", "10:05", "11:25")
        assertEquals("+06:00", current.zoneId().id)
        assertEquals(lesson, dayState(listOf(lesson), now, current.zoneId()).current)
        val overridden = current.copy(prefs = Preferences(zone = "Europe/Moscow"))
        assertEquals("Europe/Moscow", overridden.zoneId().id)
        assertNull(dayState(listOf(lesson), now, overridden.zoneId()).current)
    }

    @Test fun pageCoverage() {
        for (size in 0..16) for (capacity in 1..10) {
            val data = (0 until size).toList()
            assertEquals(data, (0 until pageCount(size, capacity)).flatMap { pageOf(data, it, capacity) })
        }
    }
    @Test fun builtInLoginAndManualFallbackUseTheSameClient() {
        val automatic = OAuth.authorizationUrl(state = "nonce")!!
        val manual = OAuth.authorizationUrl()!!
        assertTrue(automatic.contains("client_id=${OAuth.CLIENT_ID}"))
        assertTrue(manual.contains("client_id=${OAuth.CLIENT_ID}"))
        assertTrue(automatic.contains("redirect_uri=eekrdnevnik%3A%2F%2Foauth%2Fcallback"))
        assertTrue(automatic.endsWith("state=nonce"))
        assertFalse(manual.contains("redirect_uri"))
        assertFalse(automatic.contains("scope="))
        assertFalse(manual.contains("scope="))
        val profile = OAuth.authorizationUrl("custom123", "nonce", OAuth.Access.PROFILE)!!
        assertTrue(profile.contains("client_id=custom123&scope=CommonInfo&redirect_uri="))
        assertTrue(profile.endsWith("state=nonce"))
        val study = OAuth.authorizationUrl(access = OAuth.Access.STUDY)!!
        assertTrue(study.contains("scope=CommonInfo%2CEducationalInfo"))
        assertFalse(study.contains("state="))
        assertNull(OAuth.authorizationUrl("x&y"))
    }

    @Test fun homeworkDownloadRejectsPlaceholdersAndRestoresExtension() {
        val file = Attachment("Рабочий лист", "https://files.dnevnik.ru/download/5", fileType = "Pdf")
        assertEquals("Рабочий лист.pdf", homeworkDownloadName(file, null, null, null))
        assertEquals("ДЗ+1.pdf", homeworkDownloadName(file, "attachment; filename*=UTF-8''%D0%94%D0%97%2B1.pdf", null, null))
        assertFalse(isHomeworkPayload(byteArrayOf(), file, null))
        assertFalse(isHomeworkPayload(file.name.toByteArray(), file, "application/octet-stream"))
        assertFalse(isHomeworkPayload("<html>404</html>".toByteArray(), file, null))
        assertTrue(isHomeworkPayload("%PDF-1.6".toByteArray(), file, "application/pdf"))
    }

    @Test fun realAccountSnapshotDropsDemoRowsAndKeepsRealMarks() {
        val demo = Grade("demo-5", "Информатика", "5", date)
        val real = Grade("32", "Русский", "4", date)
        val snapshot = Snapshot(weeks = mapOf(date to Week("demo", lessons(), 0)),
            grades = listOf(demo, real), done = setOf("demo-task", "20"))
        val clean = snapshot.withoutDemoData()
        assertTrue(clean.weeks.isEmpty())
        assertEquals(listOf(real), clean.grades)
        assertEquals(setOf("20"), clean.done)
    }

    @Test fun oauthValidatesCallback() {
        assertEquals("abcde1234", OAuth.token("https://example.invalid/#access_token=abcde1234"))
        assertEquals("abcde1234", OAuth.token("eekrdnevnik://oauth/callback#access_token=abcde1234&state=nonce", "nonce"))
        assertNull(OAuth.token("eekrdnevnik://oauth/callback#access_token=abcde1234&state=wrong", "nonce"))
        assertNull(OAuth.token("eekrdnevnik://other/callback#access_token=abcde1234&state=nonce", "nonce"))
        assertNull(OAuth.token("eekrdnevnik://oauth/callback?access_token=abcde1234#access_token=another1234"))
    }
    @Test fun collegeGroupsAndPersonalSchedule() = runBlocking {
        val api = DnevnikApi(Transport { path, _ -> when {
            path == "users/me" -> ApiReply(200, fixture("profile"))
            path == "users/me/edu-groups" || path == "users/me/schools" -> ApiReply(403, "")
            path == "users/me/school-memberships" -> ApiReply(200, fixture("memberships"))
            "/schedules?" in path -> ApiReply(200, fixture("schedule"))
            else -> ApiReply(404, "")
        } })
        val selected = api.account("test-token")
        assertEquals("76543210000000033", selected.schoolId)
        assertEquals("76543210000000034", selected.groupId)
        val week = api.schedule(selected, java.time.LocalDate.parse(date), "test-token")
        assertEquals(3, week.week.rows.size)
        assertEquals("Информатика и вычислительная техника", week.homework?.first()?.subject)
    }
    @Test fun retriesAndPrivateDiagnostics() = runBlocking {
        for (status in listOf(0, 401, 403, 404, 429, 500)) {
            val api = DnevnikApi(Transport { _, _ -> ApiReply(status, "") }, retryDelay = {})
            try { api.account("test-token"); fail("Expected HTTP failure") }
            catch (e: ApiFailure) { assertEquals(status, e.status) }
            assertEquals(if (status in listOf(0, 429, 500)) 3 else 1, api.diagnostics().size)
            assertEquals(setOf("Профиль"), api.diagnostics().map { it.method }.toSet())
        }
    }
    @Test fun weightsClockAndSnapshot() {
        val marks = listOf(Grade("1", "А", "5", "", weight = 2.0), Grade("2", "Б", "2", ""),
            Grade("3", "В", "1", "", included = false))
        assertEquals(4.0, average(marks)!!, 0.0001)
        assertEquals(Instant.parse("2026-09-07T02:30:00Z"), lessons().first().startAt(zone))
        val cached = Snapshot(weeks = mapOf(date to Week("person", lessons(), 3)), done = setOf("local-1"))
        val restored = Json.decodeFromString<Snapshot>(Json.encodeToString(cached))
        assertEquals(cached.lessons, restored.lessons)
        assertEquals(cached.done, restored.done)
    }
}
