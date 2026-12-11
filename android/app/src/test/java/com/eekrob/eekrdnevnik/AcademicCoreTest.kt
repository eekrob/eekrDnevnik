package com.eekrob.eekrdnevnik

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import org.junit.Assert.*
import org.junit.Test
import java.time.LocalDateTime
import java.time.ZoneId

class AcademicCoreTest {
    @Serializable data class Fixture(val from: String, val to: String, val before: List<Grade>, val after: List<Grade>)
    private fun fixture() = Json.decodeFromString<Fixture>(javaClass.getResource("/academic-events.json")!!.readText())
    @Test fun firstLoadPartialAndComparableComplete() {
        val f = fixture()
        assertTrue(EventEngine.grades(emptyList(), f.after, SectionSync(), 2000, f.from, f.to).isEmpty())
        val baseline = SectionSync(1000, 1000, 200, f.from, f.to)
        val partial = EventEngine.grades(f.before, f.after, baseline, 2000, f.from, f.to)
        assertEquals(listOf("Оценка изменена", "Новая оценка"), partial.map { it.title })
        assertEquals("3", partial.first().before)
        assertEquals("4/5", partial.last().after)
        assertEquals(3, EventEngine.grades(f.before, f.after, baseline, 2000, f.from, f.to, true).size)
        assertEquals(3, mergeGrades(f.before, f.after).size)
        assertTrue(EventEngine.grades(mergeGrades(f.before, f.after), f.after, baseline, 3000, f.from, f.to).isEmpty())
    }
    @Test fun independentSyncAndMigration() {
        val data = Snapshot().record(SyncSection.GRADES, 1000, 200)
            .record(SyncSection.HOMEWORK, 2000, 503).record(SyncSection.GRADES, 3000, 429)
        assertEquals(1000L, data.section(SyncSection.GRADES).succeeded)
        assertEquals(429, data.section(SyncSection.GRADES).status)
        assertEquals(0L, data.section(SyncSection.HOMEWORK).succeeded)
        assertEquals(0L, data.section(SyncSection.SCHEDULE).attempted)
        assertEquals(0L, Json.decodeFromString<Snapshot>("{}").section(SyncSection.GRADES).succeeded)
    }
    @Test fun midnightAndEventDedup() {
        val zone = ZoneId.of("Asia/Omsk")
        val lesson = Lesson("1", "2026-09-07", 1, "Практикум", "23:30", "00:30")
        val now = LocalDateTime.parse("2026-09-08T00:05").atZone(zone).toInstant()
        assertEquals("1", dayState(listOf(lesson), now, zone).current?.id)
        val event = AcademicEvent("x", EventCategory.GRADES, "1", "Новая оценка", "5", 1000)
        assertEquals(1, Snapshot().appendEvents(listOf(event, event), 1000, 90).events.size)
        assertEquals(defaultGradeColors["other"], gradeColorHex("4/5"))
    }
    @Test fun glassApiAndPowerFallback() {
        assertEquals(GlassLevel.STATIC, glassLevel(26, true, "automatic", "Automatic", false))
        assertEquals(GlassLevel.BLUR, glassLevel(31, true, "automatic", "Automatic", false))
        assertEquals(GlassLevel.REFRACTION, glassLevel(33, true, "automatic", "Automatic", false))
        assertEquals(GlassLevel.STATIC, glassLevel(35, true, "automatic", "Automatic", true))
        assertEquals(GlassLevel.CLASSIC, glassLevel(35, false, "automatic", "Automatic", false))
    }
    @Test fun quietHoursOverMidnight() {
        val zone = ZoneId.of("Asia/Omsk")
        fun at(text: String) = LocalDateTime.parse(text).atZone(zone).toInstant()
        assertEquals(at("2026-09-08T07:00"), NotificationEngine.quietEnd(at("2026-09-07T23:45"), zone, 22, 7))
        assertNull(NotificationEngine.quietEnd(at("2026-09-08T12:00"), zone, 22, 7))
    }
    @Test fun notificationTypesAndLessonBoundaries() {
        val zone = ZoneId.of("Asia/Omsk")
        val lessons = listOf(Lesson("1", "2026-09-07", 1, "A", "08:30", "10:00"),
            Lesson("2", "2026-09-07", 2, "B", "10:15", "11:45"),
            Lesson("3", "2026-09-07", 3, "C", "12:00", "13:30", cancelled = true))
        val notices = lessonNotices(lessons, zone, 15)
        assertEquals(10, notices.size)
        assertEquals(LocalDateTime.parse("2026-09-07T10:00").atZone(zone).toInstant(),
            notices.first { it.kind == "break-start" }.at)
        assertFalse(notices.any { it.id == "3" })
        val prefs = Preferences(disabledNoticeTypes = listOf("cancel"))
        assertFalse(prefs.allowsNotice(AcademicEvent("1", EventCategory.SCHEDULE, "1", "Отмена", "", 0)))
        assertTrue(prefs.allowsNotice("room", EventCategory.SCHEDULE))
        assertFalse(prefs.copy(enabledEvents = listOf(EventCategory.GRADES)).allowsNotice("start", EventCategory.SCHEDULE))
    }
    @Test fun journalCompleteRangeDoesNotKeepConfirmedDeletedMark() {
        val mark = Grade("42","Физика","4","2026-09-07")
        val old = PeriodAnalytics(marks = listOf(mark), marksFrom = "2026-09-01", marksTo = "2026-09-30", marksComplete = true)
        val partial = PeriodAnalytics(marks = emptyList(), marksFrom = "2026-09-01", marksTo = "2026-09-30", marksComplete = false)
        assertEquals(1, old.merge(partial).marks?.size)
        assertEquals(0, old.merge(partial.copy(marksComplete = true)).marks?.size)
        val period = ReportingPeriod("p","Семестр","2026-09-01","2026-09-30")
        assertEquals(listOf("Оценка удалена"), analyticsEvents(old, partial.copy(marksComplete=true), period, 2000, "2026-10-01").map(AcademicEvent::title))
        assertTrue(analyticsEvents(old, partial.copy(marksComplete=true), period, 2000, "2026-09-01").isEmpty())
        assertEquals(1, old.merge(partial.copy(marksComplete = true, marksTo = "2026-10-01")).marks?.size)
    }
    @Test fun noticePrivacyAndWeekdays() {
        val zone = ZoneId.of("Asia/Omsk")
        val prefs = Preferences(notificationDays = (1..5).toList(), hideEventDetails = false, hideHomeworkDetails = false)
        assertTrue(prefs.allowsDay(LocalDateTime.parse("2026-09-07T08:00").atZone(zone).toInstant(),zone))
        assertFalse(prefs.allowsDay(LocalDateTime.parse("2026-09-06T08:00").atZone(zone).toInstant(),zone))
        assertTrue(prefs.redact(EventCategory.GRADES)); assertFalse(prefs.redact(EventCategory.HOMEWORK))
        assertTrue(prefs.copy(biometric = true).redact(EventCategory.HOMEWORK))
    }
    @Test fun resumeRangeMustMatchExpectedObject() {
        assertEquals(DownloadRange(200,999,1000), parseDownloadRange("bytes 200-999/1000",200,1000))
        assertNull(parseDownloadRange("bytes 201-999/1000",200,1000))
        assertNull(parseDownloadRange("bytes 200-999/1200",200,1000))
        assertNull(parseDownloadRange("bytes 200-1000/1000",200,1000))
        assertNull(parseDownloadRange("bytes 200-999/*",200,1000))
    }
    @Test fun dayBoundaryAndDeadlineBaseline() {
        val zone = ZoneId.of("Asia/Omsk")
        val a = Lesson("1", "2026-09-07", 1, "A", "08:30", "10:00")
        val b = Lesson("2", "2026-09-07", 2, "B", "10:15", "11:45")
        assertEquals(listOf("Изменилось начало учебного дня"), dayBoundaryEvents(listOf(a,b), listOf(a.copy(cancelled = true),b), zone, 1000).map(AcademicEvent::title))
        assertTrue(dayBoundaryEvents(listOf(a,b), listOf(b), zone, 1000).isEmpty())
        val snapshot = Snapshot(localTasks = listOf(Homework("local-1","A","Задание","2026-09-07")))
        fun at(date: String) = LocalDateTime.parse(date).atZone(zone).toInstant().toEpochMilli()
        val before = at("2026-09-07T22:00")
        val initial = deadlineEvents(snapshot, zone, before, 60)
        assertTrue(initial.events.isEmpty())
        val previous = snapshot.copy(deadlineWatch = initial.watch, deadlineChecked = before)
        val after = at("2026-09-08T00:10")
        assertEquals(listOf("Срок задания прошёл"), deadlineEvents(previous, zone, after, 60).events.map(AcademicEvent::title))
        assertTrue(deadlineEvents(previous.copy(done = setOf("local-1")), zone, after, 60).events.isEmpty())
    }
    @Test fun portableFilesAndTraversalProtection() {
        val fixture = javaClass.getResource("/study-backup-v2.json")!!.readText()
        val opened = StudyBackup.open(fixture, "fixture-demo-passphrase")
        assertEquals(2, opened.version)
        assertEquals("пример.txt", opened.files?.first()?.name)
        assertEquals("Учебный файл", opened.files?.first()?.bytes()?.toString(Charsets.UTF_8))
        assertTrue(runCatching { StudyBackup.validate(listOf(PortableFile("../bad", ""))) }.isFailure)
        val big = java.util.Base64.getEncoder().encodeToString(ByteArray(StudyBackup.FILE_LIMIT + 1))
        assertTrue(runCatching { StudyBackup.validate(listOf(PortableFile("big", big))) }.isFailure)
    }
    @Test fun portableEncryptedBackup() {
        val fixture = javaClass.getResource("/study-backup.json")!!.readText()
        val password = "fixture-demo-passphrase"
        val opened = StudyBackup.open(fixture, password)
        assertEquals("Тестовый конспект", opened.notes["fixture-id"])
        val restored = opened.merge(Snapshot())
        val roundtrip = StudyBackup.open(StudyBackup.seal(PortableStudy(restored), password), password)
        assertEquals(opened.notes, roundtrip.notes)
        assertTrue(runCatching { StudyBackup.open(fixture, "incorrect-demo-password") }.isFailure)
    }
}
