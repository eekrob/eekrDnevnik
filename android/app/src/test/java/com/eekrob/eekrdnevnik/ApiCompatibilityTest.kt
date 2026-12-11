package com.eekrob.eekrdnevnik

import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class ApiCompatibilityTest {
    @Test fun collegeDiscoveryWithWrappedResponses() = runBlocking {
        val api = DnevnikApi(Transport { path, _ ->
            val body = when (path) {
                "users/me" -> """{"data":{"user":{"id_str":"123","personId_str":"456"}}}"""
                "users/me/edu-groups", "users/me/schools" -> """{"unexpected":true}"""
                "users/me/school-memberships" -> """{"data":{"schools":[{"eduGroupMemberships":[{"eduGroup":{"id_str":"789","name":"College"}}]}]}}"""
                "edu-groups/789" -> """{"result":{"id_str":"789","schoolId_str":"987"}}"""
                else -> return@Transport ApiReply(404, "")
            }
            ApiReply(200, body)
        }, retryDelay = {})
        val account = api.account("test")
        assertEquals("456", account.person)
        assertEquals("789", account.groupId)
        assertEquals("987", account.schoolId)
    }

    @Test fun wrappedRowsRejectUnknownShape() {
        val input = JSONObject("""{"result":{"days":[{"date":"2026-12-04"}]}}""")
        assertEquals("2026-12-04", input.rows("days").first().text("date"))
        assertThrows(ApiFailure::class.java) { JSONObject("""{"unexpected":true}""").rows("days") }
    }

    @Test fun scheduleFallsBackToDailyRequests() = runBlocking {
        val start = java.time.LocalDate.parse("2026-11-30")
        val account = Account("123", "456", "College", emptyList(), emptyList(), "987", "789")
        val requests = mutableListOf<String>()
        val api = DnevnikApi(Transport { path, _ ->
            requests.add(path)
            val body = when {
                path.contains("/schedules?") -> """{"unexpected":true}"""
                path.contains("/lessons/2026-11-30/2026-12-06") -> """{"unexpected":true}"""
                path.contains("/lessons/2026-11-30/2026-11-30") -> """[{"id_str":"100","date":"2026-11-30","number":1,"subjectName":"Math","startTime":"08:30","endTime":"09:50"}]"""
                path.contains("/lessons/") -> "[]"
                else -> return@Transport ApiReply(404, "")
            }
            ApiReply(200, body)
        }, retryDelay = {})
        val result = api.schedule(account, start, "test")
        assertEquals("Math", result.week.rows.single().name)
        assertEquals(8, requests.count { it.contains("/lessons/") })
    }

    @Test fun malformedOptionalBellsDoNotDiscardLessons() = runBlocking {
        val start = java.time.LocalDate.parse("2026-11-30")
        val account = Account("123", "", "College", emptyList(), emptyList(), "987", "789")
        val api = DnevnikApi(Transport { path, _ ->
            val body = when {
                path.contains("/lessons/") -> """[{"id_str":"100","date":"2026-11-30","number":1,"subjectName":"Math"}]"""
                path.endsWith("/timetables") -> """{"unexpected":true}"""
                else -> return@Transport ApiReply(404, "")
            }
            ApiReply(200, body)
        }, retryDelay = {})
        val result = api.schedule(account, start, "test")
        assertEquals("Math", result.week.rows.single().name)
        assertEquals("", result.week.rows.single().start)
    }

    @Test fun timedLessonUsesWeekdayBellsAndKeepsCachedTimesOnRefreshFailure() = runBlocking {
        val start = java.time.LocalDate.parse("2026-11-30")
        val account = Account("123", "", "College", emptyList(), emptyList(), "987", "789")
        val bells = """{"Items":[
            {"LessonNumber":1,"Start":"08:00","Finish":"09:20","DaysOfWeek":[]},
            {"LessonNumber":1,"Start":"1900-01-01T10:05:00","Finish":"1900-01-01T11:25:00","DaysOfWeek":["Monday"]},
            {"LessonNumber":1,"Start":"11:40","Finish":"13:00","DaysOfWeek":["Tuesday"]}
        ]}"""
        var timetableStatus = 200
        val api = DnevnikApi(Transport { path, _ ->
            when {
                path.contains("/lessons/") -> ApiReply(200, """[
                    {"id_str":"100","date":"2026-11-30T00:00:00","number":1,"subjectName":"Math"},
                    {"id_str":"101","date":"2026-12-01T00:00:00","number":1,"subjectName":"Physics","hours":"12:00–13:20"}
                ]""")
                path.endsWith("/timetables") -> ApiReply(timetableStatus, bells)
                path == "schools/987" -> ApiReply(200, """{"data":{"school":{"id_str":"987","timeZone":5.5}}}""")
                else -> ApiReply(404, "")
            }
        }, retryDelay = {})
        val result = api.schedule(account, start, "test")
        val today = result.week.rows.first()
        assertEquals("10:05", today.start)
        assertEquals("11:25", today.end)
        assertEquals("12:00", result.week.rows.last().start)
        assertEquals(19_800, api.schoolOffset("987", "test"))

        val zone = java.time.ZoneId.of("Asia/Omsk")
        assertEquals(java.time.Instant.parse("2026-11-30T05:25:00Z"),
            dayState(result.week.rows, java.time.Instant.parse("2026-11-30T04:30:00Z"), zone).target)

        timetableStatus = 503
        val refreshed = api.schedule(account, start, "test", result.bells, refreshBells = true)
        assertEquals(result.week.rows, refreshed.week.rows)
    }

    @Test fun attachmentReferencesAndInlineObjects() {
        val source = JSONObject("""{"id_str":"42","text":"Read","files":["100",101,{"id_str":"100"},{"name":"photo.jpg","downloadUrl":"https://example.com/photo.jpg"},"999"]}""")
        val pack = JSONObject("""{"files":[{"id_str":"100","name":"notes.pdf","downloadUrl":"https://example.com/notes.pdf"},{"id_str":"101","name":"exercise.docx","downloadUrl":"https://example.com/exercise.docx"}]}""")
        val task = normalizeHomework(source, pack)
        assertEquals(listOf("notes.pdf", "exercise.docx", "photo.jpg"), task.attachments.map { it.name })
        val plain = normalizeHomework(JSONObject("""{"id_str":"42","text":"Read"}"""), JSONObject())
        assertEquals(3, mergeHomework(listOf(plain), listOf(task))?.first()?.attachments?.size)
        assertEquals(null, mergeHomework(null, null))
    }

    @Test fun homeworkRecoversAttachmentIdsAndKeepsDownloadSeparateFromBrowser() = runBlocking {
        val fixture = javaClass.getResourceAsStream("/homework-attachments.json")!!.bufferedReader().use { JSONObject(it.readText()) }
        val requests = mutableListOf<String>()
        val api = DnevnikApi(Transport { path, _ ->
            requests += path
            when {
                path.startsWith("users/me/school/987/homeworks?") -> ApiReply(200, fixture.getJSONObject("range").toString())
                path == "users/me/school/homeworks?homeworkId=42&homeworkId=44" -> ApiReply(200, fixture.getJSONObject("byId").toString())
                else -> ApiReply(404, "")
            }
        }, retryDelay = {})
        val account = Account("123", "456", "College", emptyList(), emptyList(), "987", "789")
        val rows = api.homework(account, java.time.LocalDate.parse("2026-12-05"), "test").orEmpty()
        val files = rows.first().attachments
        assertEquals(listOf("Рабочий лист.pdf", "Фотография.png", "Описание.txt", "Упражнение.docx"), files.map(Attachment::name))
        assertEquals("https://files.dnevnik.ru/material.pdf?sig=a%2Bb", files.first().url)
        assertEquals("https://dnevnik.ru/file/900", files.first().browserUrl)
        assertEquals(false, rows.first().hasUnresolvedFiles)
        assertEquals(false, rows.last().attachments.single().downloadAvailable)
        assertEquals(true, rows.last().hasUnresolvedFiles)
        assertEquals(2, requests.size)

        val limited = DnevnikApi(Transport { path, _ ->
            if (path == "users/me/school/homeworks?homeworkId=42") ApiReply(200, fixture.getJSONObject("byId").toString())
            else ApiReply(403, "")
        }, retryDelay = {})
        val supplemental = normalizeHomework(JSONObject("""{"id_str":"42","text":"Из расписания","files":[902]}"""), JSONObject())
        val recovered = limited.homework(account, java.time.LocalDate.parse("2026-12-05"), "test", listOf(supplemental))!!.single()
        assertEquals("Из расписания", recovered.text)
        assertEquals("Упражнение.docx", recovered.attachments.single().name)
    }

    @Test fun periodReportFiltersAttendanceAndUsesAuthorizedRank() = runBlocking {
        val fixture = javaClass.getResourceAsStream("/analytics.json")!!.bufferedReader().use { JSONObject(it.readText()) }
        val api = DnevnikApi(Transport { path, _ ->
            fixture.opt(path)?.let { ApiReply(200, it.toString()) } ?: ApiReply(403, "")
        }, retryDelay = {})
        val account = Account("123", "456", "College", emptyList(), emptyList(), "987", "789")
        val period = api.periods(account, "test").single()
        val report = api.analytics(account, period, "2026-12-05", emptyList(), "test")
        assertEquals(2, report.marks?.size)
        assertEquals("Математика", report.final?.single()?.subject)
        assertEquals(mapOf("late" to 1), report.attendance)
        assertEquals(2, report.ranks?.single()?.position)
        assertEquals(3, report.ranks?.single()?.participants)
        val journal = api.journal(account, period, "2026-12-05", emptyList(), "test")
        assertEquals(2, journal.marks?.size)
        assertEquals(report.final, journal.final)
        assertEquals(2, journal.ranks?.single()?.position)
        assertEquals(4.5, journal.officialAverages?.get("Математика"))
        assertEquals(mapOf("late" to 1), journal.attendance)

        val locked = DnevnikApi(Transport { _, _ -> ApiReply(403, "") }, retryDelay = {})
        val denied = locked.analytics(account, period, "2026-12-05", emptyList(), "test")
        assertEquals(null, denied.marks)
        assertEquals(null, denied.attendance)
        assertEquals(null, denied.ranks)
    }

    @Test fun parityAndCalendarExportUseLocalDatesAndKnownTimes() {
        val day = java.time.LocalDate.parse("2026-12-02")
        val rules = ScheduleAppearance(anchor = day.toString(), odd = false)
        assertEquals("Нечётная неделя", rules.weekLabel(day.minusWeeks(1)))
        assertEquals("Чётная неделя", rules.weekLabel(day.plusWeeks(2)))
        assertEquals(null, ScheduleAppearance().weekLabel(day))
        val lesson = Lesson("1", day.toString(), 1, "Математика", "10:00", "11:00",
            room = "Кабинет, 21; второй этаж")
        val zone = java.time.ZoneId.of("Asia/Omsk")
        val calendar = requireNotNull(ScheduleExport.calendarDocument(listOf(lesson, lesson, lesson.copy(id = "2", cancelled = true)), zone))
        assertEquals(1, calendar.lineSequence().count { it == "BEGIN:VEVENT" })
        org.junit.Assert.assertTrue(calendar.contains("DTSTART:20261202T040000Z"))
        org.junit.Assert.assertTrue(calendar.contains("LOCATION:Кабинет\\, 21\\; второй этаж"))
    }
    @Test fun officialIDListsAndMarkMetadata() = runBlocking {
        val fixture = JSONObject(javaClass.getResource("/academic-api.json")!!.readText())
        val api = DnevnikApi(Transport { path, _ ->
            fixture.opt(path)?.let { ApiReply(200, it.toString()) } ?: ApiReply(404, "")
        }, retryDelay = {})
        val account = api.account("test")
        assertEquals("76543210000000001", account.groupId)
        assertEquals("76543210000000002", account.schoolId)
        assertEquals(21600, account.schools.first().offsetSeconds)
        val report = api.gradesSnapshot(account,"2026-09-01","2026-09-07",emptyList(),"test")
        val grade = report.grades.single()
        assertEquals(true,report.complete)
        assertEquals("4+",grade.value)
        assertEquals("2026-09-07T14:30:00",grade.date)
        assertEquals("2026-09-05",grade.lessonDate)
        assertEquals("Практическая работа",grade.workType)
        assertEquals(2.0,grade.weight)
        assertEquals(null,average(listOf(grade)))
        assertEquals(gradeColorHex("4"),gradeColorHex("4+"))
    }
}
