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
    @Test fun pageCoverage() {
        for (size in 0..16) for (capacity in 1..10) {
            val data = (0 until size).toList()
            assertEquals(data, (0 until pageCount(size, capacity)).flatMap { pageOf(data, it, capacity) })
        }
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
