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
}
