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
}
