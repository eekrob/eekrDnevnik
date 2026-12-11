package com.eekrob.eekrdnevnik

import android.app.Application
import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.room.Dao
import androidx.room.Database
import androidx.room.Entity
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.PrimaryKey
import androidx.room.Query
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.withTransaction
import androidx.sqlite.db.SupportSQLiteDatabase
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.withContext
import kotlinx.coroutines.supervisorScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.Json
import org.json.JSONArray
import java.security.KeyStore
import java.time.LocalDate
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

@Entity(tableName = "accounts") data class AccountRow(@PrimaryKey val id: String, val json: String)
@Entity(tableName = "snapshots") data class SnapshotRow(@PrimaryKey val key: String, val owner: String, val json: String)
@Entity(tableName = "bells") data class BellRow(@PrimaryKey val key: String, val owner: String, val at: Long, val json: String)

@Dao interface DnevnikDao {
    @Query("SELECT * FROM accounts ORDER BY id") suspend fun accounts(): List<AccountRow>
    @Insert(onConflict = OnConflictStrategy.REPLACE) suspend fun put(row: AccountRow)
    @Insert(onConflict = OnConflictStrategy.REPLACE) suspend fun put(row: SnapshotRow)
    @Insert(onConflict = OnConflictStrategy.REPLACE) suspend fun put(row: BellRow)
    @Query("SELECT * FROM snapshots WHERE `key` = :key") suspend fun snapshot(key: String): SnapshotRow?
    @Query("SELECT * FROM bells WHERE `key` = :key") suspend fun bells(key: String): BellRow?
    @Query("DELETE FROM accounts WHERE id = :id") suspend fun deleteAccount(id: String)
    @Query("DELETE FROM snapshots WHERE owner = :id") suspend fun deleteSnapshots(id: String)
    @Query("DELETE FROM bells WHERE owner = :id") suspend fun deleteBells(id: String)
}
@Database(entities = [AccountRow::class, SnapshotRow::class, BellRow::class], version = 1, exportSchema = false)
abstract class DnevnikDb : RoomDatabase() { abstract fun dao(): DnevnikDao }

class Vault(context: Context) {
    private val preferences = context.getSharedPreferences("vault", Context.MODE_PRIVATE)
    private val keys = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    private val alias = "eekrdnevnik.token.v1"

    @Synchronized private fun key(): SecretKey {
        (keys.getKey(alias, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        }.generateKey()
    }

    fun put(id: String, value: String) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        cipher.updateAAD(id.toByteArray(Charsets.UTF_8))
        val encrypted = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        check(preferences.edit().putString(id, Base64.encodeToString(cipher.iv + encrypted, Base64.NO_WRAP)).commit())
    }

    fun get(id: String): String? = runCatching {
        val raw = Base64.decode(preferences.getString(id, null) ?: return null, Base64.NO_WRAP)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, raw.copyOfRange(0, 12)))
        cipher.updateAAD(id.toByteArray(Charsets.UTF_8))
        cipher.doFinal(raw, 12, raw.size - 12).toString(Charsets.UTF_8)
    }.getOrNull()

    fun remove(id: String) { check(preferences.edit().remove(id).commit()) }
}

data class AppState(
    val ready: Boolean = false, val account: Account? = null, val accounts: List<Account> = emptyList(),
    val demo: Boolean = false, val manual: Boolean = false, val data: Snapshot = Snapshot(), val prefs: Preferences = Preferences(),
    val busy: Boolean = false, val status: String = "", val diagnostic: List<Diagnostic> = emptyList(),
    val offline: Boolean = false
) {
    val linked get() = account != null || demo || manual
    val schoolOffsetSeconds get() = account?.let { current ->
        current.schools.firstOrNull { it.id == current.schoolId }?.offsetSeconds
    }
    fun zoneId() = prefs.zoneId(schoolOffsetSeconds)
}

class DnevnikApp : Application() {
    val store by lazy { DnevnikStore(this) }
    override fun onCreate() {
        super.onCreate()
        Notifications.prepare(this)
    }
}
val Context.dnevnik get() = (applicationContext as DnevnikApp).store

class DnevnikStore(private val context: Context) {
    val downloads = StudyDownloads(context.applicationContext)
    private val prefsFile = context.getSharedPreferences("dnevnik", Context.MODE_PRIVATE)
    private val vault = Vault(context)
    private val database = Room.databaseBuilder(context, DnevnikDb::class.java, "eekrdnevnik.db")
        .addCallback(object : RoomDatabase.Callback() {
            override fun onOpen(db: SupportSQLiteDatabase) {
                 db.query("PRAGMA secure_delete = ON").use { cursor -> cursor.moveToFirst() }
             }
        }).build()
    private val db = database.dao()
    private val api = DnevnikApi()
    private val json = Json { ignoreUnknownKeys = true }
    private val lock = Mutex()
    private val schoolZoneAttempts = mutableMapOf<Pair<String, String>, Long>()
    private val mutable = MutableStateFlow(AppState(prefs = decode(prefsFile.getString("prefs", null)) ?: Preferences()))
    val state = mutable.asStateFlow()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    init {
        downloads.eventScope = { owner ->
            val current = state.value
            if (current.account?.id == owner) current.account?.cacheKey else if (current.manual && owner == "manual") "manual" else null
        }
        downloads.onResult = { key, name, succeeded ->
            scope.launch {
                val current = state.value
                val activeKey = current.account?.cacheKey ?: if (current.manual) "manual" else null
                if (key == null || key != activeKey || current.demo) return@launch
                val now = System.currentTimeMillis()
                val event = AcademicEvent("file-" + UUID.randomUUID(), EventCategory.SYSTEM, "files",
                    if (succeeded) "Файл загружен" else "Ошибка загрузки файла", name, now)
                editData(key) { data -> data.appendEvents(listOf(event), now, current.prefs.historyDays) }
                val active = state.value
                if (key == (active.account?.cacheKey ?: if (active.manual) "manual" else null)) Notifications.events(context, listOf(event), active)
            }
        }
        scope.launch {
            lock.withLock { restoreLocked(prefsFile.getString("active", "none").orEmpty()) }
        }
    }

    private inline fun <reified T> decode(text: String?): T? =
        text?.let { runCatching { json.decodeFromString<T>(it) }.getOrNull() }

    private suspend fun restoreLocked(id: String) {
        val accounts = db.accounts().mapNotNull { decode<Account>(it.json) }
        val account = accounts.firstOrNull { it.id == id }
        val demo = id == "demo"
        val manual = id == "manual"
        val data = when {
            demo -> sample(LocalDate.now(mutable.value.prefs.zoneId()))
            manual -> decode(db.snapshot("manual")?.json) ?: Snapshot()
            account != null -> decode<Snapshot>(db.snapshot(account.cacheKey)?.json)?.withoutDemoData() ?: Snapshot()
            else -> Snapshot()
        }
        (account?.id ?: if (manual) "manual" else null)?.let { downloads.restore(it) }
        mutable.value = mutable.value.copy(ready = true, account = account, accounts = accounts, demo = demo, manual = manual,
            data = data, busy = false, status = if (account?.groupId?.isBlank() == true) "Дневник.ру не вернул доступную учебную группу" else "",
            diagnostic = api.diagnostics(), offline = false)
        Notifications.schedulePeriodic(context, mutable.value)
    }

    suspend fun activate(id: String) = lock.withLock {
        Notifications.stopLive(context)
        Notifications.clear(context)
        api.clearDiagnostics()
        prefsFile.edit().putString("active", id).apply()
        restoreLocked(id)
        DnevnikWidget().updateAllSafely(context)
    }

    suspend fun connect(token: String): Boolean = lock.withLock {
        mutable.value = mutable.value.copy(busy = true, status = "")
        try {
            val previous = mutable.value.accounts
            val discovered = api.account(token)
            val old = previous.firstOrNull { it.id == discovered.id }
            val group = discovered.groups.firstOrNull { it.id == old?.groupId }
            val school = group?.schoolId?.ifBlank {
                discovered.schools.firstOrNull { it.id == old?.schoolId }?.id.orEmpty()
            }.orEmpty()
            val account = if (group != null) discovered.copy(groupId = group.id, schoolId = school) else discovered
            runInterruptible(Dispatchers.IO) { vault.put(account.id, token) }
            db.put(AccountRow(account.id, json.encodeToString(account)))
            Notifications.stopLive(context)
            Notifications.clear(context)
            prefsFile.edit().putString("active", account.id).apply()
            restoreLocked(account.id)
            DnevnikWidget().updateAllSafely(context)
            true
        } catch (e: CancellationException) { throw e }
        catch (e: ApiFailure) { fail(e); false }
        catch (_: Exception) { mutable.value = mutable.value.copy(status = "Не удалось сохранить подключение", busy = false); false }
        finally { mutable.value = mutable.value.copy(busy = false) }
    }

    suspend fun signOut(id: String) = lock.withLock {
        runInterruptible(Dispatchers.IO) { vault.remove(id) }
        database.withTransaction {
            db.deleteSnapshots(id)
            db.deleteBells(id)
            db.deleteAccount(id)
        }
        context.cacheDir.resolve("schedule").deleteRecursively()
        downloads.clear(id)
        withContext(Dispatchers.IO) { StudyFiles.folder(context, id).deleteRecursively() }
        val active = if (mutable.value.account?.id == id) "none" else prefsFile.getString("active", "none").orEmpty()
        Notifications.stopLive(context)
        Notifications.clear(context)
        api.clearDiagnostics()
        prefsFile.edit().putString("active", active).apply()
        restoreLocked(active)
        DnevnikWidget().updateAllSafely(context)
    }

    suspend fun select(groupId: String, schoolId: String? = null) = lock.withLock {
        val account = mutable.value.account ?: return@withLock
        val group = account.groups.firstOrNull { it.id == groupId } ?: return@withLock
        val school = group.schoolId.ifBlank { schoolId?.takeIf { id -> account.schools.any { it.id == id } }
            ?: account.schools.singleOrNull()?.id.orEmpty() }
        val next = account.copy(groupId = group.id, schoolId = school)
        if (next == account) return@withLock
        Notifications.stopLive(context)
        Notifications.clear(context)
        db.put(AccountRow(next.id, json.encodeToString(next)))
        restoreLocked(next.id)
        DnevnikWidget().updateAllSafely(context)
    }

    private suspend fun restoreSchoolZone(state: AppState, account: Account, force: Boolean) {
        if (state.prefs.zone.isNotBlank() || state.schoolOffsetSeconds != null || account.schoolId.isBlank()) return
        val key = account.id to account.schoolId
        val now = System.currentTimeMillis()
        if (!force && schoolZoneAttempts[key]?.let { now - it < 1_800_000 } == true) return
        val token = runInterruptible(Dispatchers.IO) { vault.get(account.id) } ?: return
        schoolZoneAttempts[key] = now
        val offset = try { api.schoolOffset(account.schoolId, token) } catch (_: ApiFailure) { null } ?: return
        val schools = account.schools.map { if (it.id == account.schoolId) it.copy(offsetSeconds = offset) else it }
        val next = account.copy(schools = if (schools.any { it.id == account.schoolId }) schools else
            schools + Institution(account.schoolId, "Учебное заведение", offset))
        db.put(AccountRow(next.id, json.encodeToString(next)))
        mutable.value = state.copy(account = next, accounts = state.accounts.map { if (it.id == next.id) next else it })
    }

    suspend fun refresh(date: LocalDate? = null, force: Boolean = false, horizon: Int = 1, section: SyncSection? = null, background: Boolean = false) = lock.withLock {
        val beforeRefresh = mutable.value
        val syncMode = beforeRefresh.prefs.syncMode
        if (!force && date == null && (syncMode == "manual" || background && syncMode == "foreground")) return@withLock
        if (!force && syncMode == "wifi" && !NetworkStatus.wifi(context)) return@withLock
        val interval = if (syncMode == "economy") 3_600_000L else 1_200_000L
        val selected = beforeRefresh.account ?: return@withLock
        if (selected.groupId.isBlank()) return@withLock
        if (date == null) {
            try { restoreSchoolZone(beforeRefresh, selected, force) }
            catch (e: CancellationException) { throw e }
            catch (_: Exception) { mutable.value = mutable.value.copy(status = "Не удалось сохранить часовой пояс") }
        }
        val initial = mutable.value
        val account = initial.account ?: return@withLock
        val zone = initial.zoneId()
        val zoneChanged = beforeRefresh.zoneId() != zone
        val today = LocalDate.now(zone)
        val selectedDate = date ?: today
        val first = monday(selectedDate)
        val weeksAhead = if (date == null) maxOf(horizon, initial.prefs.offlineWeeks - 1) else horizon
        val requested = (0..weeksAhead.coerceIn(0, 4)).map { first.plusWeeks(it.toLong()) }
        val now = System.currentTimeMillis()
        val weeks = requested.filter { (section == null || section == SyncSection.SCHEDULE || section == SyncSection.BELLS) && (force || now - (initial.data.weeks[it.toString()]?.fetched ?: 0) > (if (syncMode == "economy") 3_600_000L else 600_000L)) }
        val fetchGrades = date == null && (section == null || section == SyncSection.GRADES) && (force || initial.data.section(SyncSection.GRADES).due(now, interval))
        val fetchHomework = date == null && (section == null || section == SyncSection.HOMEWORK || section == SyncSection.ATTACHMENTS) && (force || initial.data.section(SyncSection.HOMEWORK).due(now, interval))
        val extras = fetchGrades || fetchHomework
        val fetchPeriods = date == null && section == null && (force || initial.data.section(SyncSection.PERIODS).due(now, 21_600_000))
        val fetchAnalytics = date == null && section == null && (force || initial.data.section(SyncSection.ANALYTICS).due(now, if (syncMode == "economy") 43_200_000 else 3_600_000))
        if (weeks.isEmpty() && !extras && !fetchPeriods && !fetchAnalytics) {
            if (zoneChanged) {
                Notifications.plan(context, initial)
                Notifications.updateLive(context, initial)
                DnevnikWidget().updateAllSafely(context)
            }
            return@withLock
        }
        val token = runInterruptible(Dispatchers.IO) { vault.get(account.id) }
        if (token == null) {
            fail(ApiFailure(401, "Профиль"))
            return@withLock
        }
        mutable.value = initial.copy(busy = true, status = "")
        var data = initial.data
        val errors = mutableListOf<ApiFailure>()
        var observed = false
        var home: List<Homework>? = null
        val events = mutableListOf<AcademicEvent>()
        var attempted = false
        val oldHistory = data.changes
        val addedChanges = mutableListOf<Change>()
        try {
            val row = db.bells(account.cacheKey)?.takeIf { now - it.at < 21_600_000 }
            var bells = row?.let { JSONArray(it.json).rows() }
            var refreshBells = force
            for (week in weeks) {
                try {
                    attempted = true
                    val reply = api.schedule(account, week, token, if (section == SyncSection.BELLS) null else bells, refreshBells)
                    data = data.record(SyncSection.SCHEDULE, now, 200, week.toString(), week.plusDays(6).toString())
                    reply.bellStatus?.let { status ->
                        data = data.record(SyncSection.BELLS, now, status)
                        if (status != 200) errors += ApiFailure(status, "Звонки")
                    }
                    if (reply.bells.isNotEmpty()) {
                        refreshBells = false
                        if (reply.bells != bells) {
                            bells = reply.bells
                            db.put(BellRow(account.cacheKey, account.id, now, JSONArray(reply.bells).toString()))
                        }
                    }
                    if (week == monday(today)) home = reply.homework
                    val before = data.weeks[week.toString()]?.takeIf { it.source == reply.week.source }
                    val nextWeek = if (before == null) reply.week else reply.week.copy(rows = retainLessonMetadata(before.rows, reply.week.rows))
                    if (before != null) {
                        addedChanges += differences(before.rows, nextWeek.rows, now).filter { it.after != null }
                        events += dayBoundaryEvents(before.rows, nextWeek.rows, initial.zoneId(), now)
                    }
                    val retained = (data.weeks + (week.toString() to nextWeek)).entries
                        .sortedByDescending { it.value.fetched }.take(45).associate { it.toPair() }
                    data = data.copy(weeks = retained)
                    observed = true
                } catch (e: ApiFailure) {
                    data = data.record(SyncSection.SCHEDULE, now, e.status)
                    errors += e
                    if (e.status == 401 || e.status == 0 || e.status == 429) break
                }
            }
            if (extras && errors.none { it.status in listOf(0, 401, 429) }) {
                if (fetchGrades) {
                    attempted = true
                    try {
                        val from = today.minusDays(29).toString()
                        val reply = api.gradesSnapshot(account, from, today.toString(), data.lessons, token)
                        val baseline = data.section(SyncSection.GRADES)
                        val changes = EventEngine.grades(data.grades, reply.grades, baseline, now, from, today.toString(), reply.complete && baseline.complete == true)
                        events += changes
                        val removed = changes.filter { it.title == "Оценка удалена" }.map(AcademicEvent::objectId).toSet()
                        data = data.copy(grades = mergeGrades(data.grades.filterNot { it.id in removed }, reply.grades))
                            .record(SyncSection.GRADES, now, 200, from, today.toString(), reply.complete)
                        observed = true
                    } catch (e: ApiFailure) {
                        data = data.record(SyncSection.GRADES, now, e.status)
                        errors += e
                    }
                }
                if (fetchHomework && errors.none { it.status in listOf(0, 401, 429) }) {
                    attempted = true
                    try {
                        val reply = api.homeworkSnapshot(account, today, token, home)
                        val found = reply.tasks
                        if (found != null) {
                            if (reply.status == 200) events += EventEngine.homework(data.homework, found, data.section(SyncSection.HOMEWORK), now)
                            data = data.copy(homework = mergeHomework(found, data.homework).orEmpty())
                                .record(SyncSection.HOMEWORK, now, reply.status, today.toString(), today.plusDays(6).toString())
                                .record(SyncSection.ATTACHMENTS, now, if (found.any(Homework::hasUnresolvedFiles)) 206 else 200)
                            observed = true
                        } else data = data.record(SyncSection.HOMEWORK, now, 404)
                    } catch (e: ApiFailure) {
                        data = data.record(SyncSection.HOMEWORK, now, e.status)
                        errors += e
                    }
                }
            }
            if (fetchPeriods && errors.none { it.status in listOf(0, 401, 429) }) {
                attempted = true
                try {
                    data = data.copy(reportingPeriods = api.periods(account, token)).record(SyncSection.PERIODS, now, 200)
                    observed = true
                } catch (e: ApiFailure) {
                    data = data.record(SyncSection.PERIODS, now, e.status)
                    errors += e
                }
            }
            val period = data.reportingPeriods.lastOrNull { today.toString() in it.start..it.end }
            if (fetchAnalytics && period != null && errors.none { it.status in listOf(0, 401, 429) }) {
                attempted = true
                try {
                    val report = api.analytics(account, period, today.toString(), data.lessons, token)
                    val old = data.analytics[period.id]
                    events += analyticsEvents(old, report, period, now, today.minusDays(29).toString())
                    data = data.copy(analytics = data.analytics + (period.id to (old ?: PeriodAnalytics()).merge(report)))
                        .record(SyncSection.ANALYTICS, now, if (report.marks != null && report.final != null && report.attendance != null && report.ranks != null) 200 else 206)
                        .record(SyncSection.FINAL, now, if (report.final != null) 200 else 206)
                        .record(SyncSection.ATTENDANCE, now, if (report.attendance != null) 200 else 206)
                    observed = true
                } catch (e: ApiFailure) {
                    data = data.record(SyncSection.ANALYTICS, now, e.status)
                    errors += e
                }
            }
            if (observed || attempted) {
                events += EventEngine.schedule(addedChanges)
                events += systemEvents(initial.data, data, now)
                data = data.copy(lastSync = if (observed) now else data.lastSync,
                    changes = (addedChanges.asReversed() + oldHistory).take(200)).appendEvents(events, now, initial.prefs.historyDays)
                db.put(SnapshotRow(account.cacheKey, account.id, json.encodeToString(data)))
            }
            val failure = errors.firstOrNull { it.status == 401 } ?: errors.firstOrNull()
            mutable.value = mutable.value.copy(data = data, status = failure?.message.orEmpty(), diagnostic = api.diagnostics(),
                offline = errors.any { it.status in listOf(0, 429) || it.status >= 500 })
            if (observed || zoneChanged) {
                val state = mutable.value
                Notifications.plan(context, state)
                Notifications.events(context, events, state)
                DnevnikWidget().updateAllSafely(context)
                Notifications.updateLive(context, mutable.value)
            }
        } catch (e: CancellationException) { throw e }
        catch (_: Exception) { mutable.value = mutable.value.copy(status = "Не удалось сохранить синхронизацию") }
        finally { mutable.value = mutable.value.copy(busy = false) }
    }

    private fun fail(e: ApiFailure) {
        mutable.value = mutable.value.copy(busy = false, status = e.message.orEmpty(), diagnostic = api.diagnostics(),
            offline = e.status == 0 || e.status >= 500 || e.status == 429)
    }

    suspend fun updatePrefs(update: (Preferences) -> Preferences) = lock.withLock {
        val current = mutable.value
        val next = update(current.prefs)
        prefsFile.edit().putString("prefs", json.encodeToString(next)).apply()
        val newState = current.copy(prefs = next)
        mutable.value = newState
        if (next.biometric) Notifications.stopLive(context)
        else if (current.zoneId() != newState.zoneId()) Notifications.updateLive(context, newState)
        fun notificationKey(value: Preferences) = listOf(value.notifications, value.quiet, value.biometric, value.zone, value.leadMinutes,
            value.enabledEvents, value.hideEventDetails, value.quietStart, value.quietEnd, value.groupGradeNotifications,
            value.dailySummary, value.weeklySummary, value.summaryHour, value.homeworkLead, value.disabledNoticeTypes, value.notificationDays, value.noticeSound, value.hideGradeDetails, value.hideHomeworkDetails, value.hidePersonalDetails)
        if (notificationKey(current.prefs) != notificationKey(next)) Notifications.plan(context, newState)
        if (current.prefs.syncMode != next.syncMode) Notifications.schedulePeriodic(context, newState)
        fun widgetKey(value: Preferences) = listOf(value.theme, value.accent, value.opacity, value.compact, value.biometric, value.zone)
        if (widgetKey(current.prefs) != widgetKey(next)) DnevnikWidget().updateAllSafely(context)
    }

    suspend fun refreshSection(section: SyncSection) {
        if (section in listOf(SyncSection.SCHEDULE, SyncSection.BELLS, SyncSection.GRADES, SyncSection.HOMEWORK, SyncSection.ATTACHMENTS)) {
            refresh(force = true, section = section)
            return
        }
        val owner = state.value.account?.cacheKey ?: return
        try {
            if (section == SyncSection.PERIODS) { loadPeriods(); return }
            if (state.value.data.reportingPeriods.isEmpty()) loadPeriods()
            if (state.value.account?.cacheKey != owner) return
            val today = LocalDate.now(state.value.zoneId()).toString()
            val periods = state.value.data.reportingPeriods
            val period = periods.lastOrNull { today in it.start..it.end } ?: periods.lastOrNull { it.start <= today }
                ?: throw ApiFailure(404, section.label)
            if (section == SyncSection.FINAL) loadJournal(period) else loadAnalytics(period)
        } catch (e: ApiFailure) {
            editData(owner) { it.record(section, System.currentTimeMillis(), e.status) }
            throw e
        }
    }

    suspend fun loadDirectory() {
        val account = mutable.value.account?.takeIf { it.groupId.isNotBlank() } ?: return
        val token = runInterruptible(Dispatchers.IO) { vault.get(account.id) } ?: return
        val teachers = api.teachers(account, token)
        editData(account.cacheKey) { it.copy(directory = teachers) }
    }

    suspend fun loadTopic(lesson: Lesson): String? {
        val account = mutable.value.account ?: return null
        val token = runInterruptible(Dispatchers.IO) { vault.get(account.id) } ?: return null
        val topic = api.topic(lesson, token) ?: return null
        editData(account.cacheKey) { data ->
            val key = monday(LocalDate.parse(lesson.date)).toString()
            val week = data.weeks[key]
            if (week == null) data else data.copy(weeks = data.weeks + (key to week.copy(rows =
                week.rows.map { if (it.id == lesson.id) it.copy(topic = topic) else it })))
        }
        return topic
    }

    suspend fun reloadAttachment(task: String, file: Attachment, owner: String): Attachment? {
        val account = mutable.value.account?.takeIf { it.id == owner } ?: return null
        val token = runInterruptible(Dispatchers.IO) { vault.get(owner) } ?: return null
        val rows = api.homeworkByIds(listOf(task), token)
        if (mutable.value.account?.cacheKey != account.cacheKey) throw CancellationException()
        return rows?.firstOrNull()?.attachments?.firstOrNull {
            if (file.id != null) it.id == file.id else it.url == file.url || it.name == file.name
        }
    }

    suspend fun loadPeriods() {
        val account = mutable.value.account?.takeIf { it.groupId.isNotBlank() } ?: return
        val token = runInterruptible(Dispatchers.IO) { vault.get(account.id) } ?: return
        val periods = api.periods(account, token)
        editData(account.cacheKey) { it.copy(reportingPeriods = periods).record(SyncSection.PERIODS, System.currentTimeMillis(), 200) }
    }

    suspend fun loadJournal(period: ReportingPeriod) {
        val current = mutable.value
        val account = current.account?.takeIf { it.groupId.isNotBlank() && it.person.isNotBlank() }
            ?: throw ApiFailure(404, "Журнал оценок")
        val token = runInterruptible(Dispatchers.IO) { vault.get(account.id) } ?: throw ApiFailure(401, "Журнал оценок")
        val report = api.journal(account, period, LocalDate.now(current.zoneId()).toString(), current.data.lessons, token)
        editData(account.cacheKey, detect = { before, now -> analyticsEvents(before.analytics[period.id], report, period, now, LocalDate.now(current.zoneId()).minusDays(29).toString()) }) {
            val previous = it.analytics[period.id] ?: PeriodAnalytics()
            it.copy(analytics = it.analytics + (period.id to previous.merge(report)))
                .record(SyncSection.FINAL, System.currentTimeMillis(), if (report.final != null) 200 else 206)
                .record(SyncSection.ATTENDANCE, System.currentTimeMillis(), if (report.attendance != null) 200 else 206)
        }
    }

    suspend fun loadAnalytics(period: ReportingPeriod) {
        val current = mutable.value
        val account = current.account?.takeIf { it.groupId.isNotBlank() && it.person.isNotBlank() } ?: return
        val token = runInterruptible(Dispatchers.IO) { vault.get(account.id) } ?: return
        val analytics = api.analytics(account, period, LocalDate.now(current.zoneId()).toString(), current.data.lessons, token)
        editData(account.cacheKey, detect = { before, now -> analyticsEvents(before.analytics[period.id], analytics, period, now, LocalDate.now(current.zoneId()).minusDays(29).toString()) }) {
            val previous = it.analytics[period.id] ?: PeriodAnalytics()
            it.copy(analytics = it.analytics + (period.id to previous.merge(analytics)))
                .record(SyncSection.ANALYTICS, System.currentTimeMillis(), if (listOf(analytics.marks, analytics.final, analytics.attendance, analytics.ranks).all { it != null }) 200 else 206)
                .record(SyncSection.FINAL, System.currentTimeMillis(), if (analytics.final != null) 200 else 206)
                .record(SyncSection.ATTENDANCE, System.currentTimeMillis(), if (analytics.attendance != null) 200 else 206)
        }
    }

    suspend fun checkDeadlines() {
        val current = state.value
        val owner = current.account?.cacheKey ?: if (current.manual) "manual" else return
        val now = System.currentTimeMillis()
        val checked = deadlineEvents(current.data, current.zoneId(), now, current.prefs.homeworkLead)
        if (checked.events.isEmpty() && checked.watch == current.data.deadlineWatch && now - current.data.deadlineChecked < 300_000) return
        editData(owner, detect = { before, _ -> deadlineEvents(before, current.zoneId(), now, current.prefs.homeworkLead).events }) { data ->
            val next = deadlineEvents(data, current.zoneId(), now, current.prefs.homeworkLead)
            data.copy(deadlineWatch = next.watch, deadlineChecked = now)
        }
    }
    suspend fun recordRelease(tag: String) {
        val current = state.value
        val owner = current.account?.cacheKey ?: if (current.manual) "manual" else return
        editData(owner, detect = { before, now ->
            if (before.lastKnownReleaseTag == tag) emptyList()
            else listOf(AcademicEvent("release-$tag", EventCategory.SYSTEM, "release", "Доступно обновление", tag, now))
        }) { data -> data.copy(lastKnownReleaseTag = tag) }
    }
    suspend fun editData(expectedAccount: String? = null, detect: ((Snapshot, Long) -> List<AcademicEvent>)? = null, update: (Snapshot) -> Snapshot) = lock.withLock {
        if (expectedAccount != null && (mutable.value.account?.cacheKey ?: if (mutable.value.manual) "manual" else null) != expectedAccount) return@withLock
        val current = mutable.value
        if (!current.linked) return@withLock
        var data = update(current.data)
        val now = System.currentTimeMillis()
        val newEvents = if (current.demo) emptyList() else goalEvents(current.data, data, now) + detect?.invoke(current.data, now).orEmpty()
        if (newEvents.isNotEmpty()) data = data.appendEvents(newEvents, now, current.prefs.historyDays)
        val key = current.account?.cacheKey ?: if (current.manual) "manual" else "demo"
        if (!current.demo) db.put(SnapshotRow(key, current.account?.id ?: key, json.encodeToString(data)))
        mutable.value = current.copy(data = data)
        Notifications.updateLive(context, mutable.value)
        Notifications.events(context, newEvents, mutable.value)
        Notifications.plan(context, mutable.value)
        DnevnikWidget().updateAllSafely(context)
    }

    fun preferencesJson() = json.encodeToString(state.value.prefs.copy(biometric = false))
    fun diagnosticsJson(background: String? = null): String {
        val state = state.value
        val sync = JSONArray()
        SyncSection.entries.forEach { section ->
            val info = state.data.section(section)
            sync.put(org.json.JSONObject().put("section", section.key).put("status", info.status ?: -1)
                .put("attempted", info.attempted).put("succeeded", info.succeeded))
        }
        return org.json.JSONObject().put("version", BuildConfig.VERSION_NAME).put("build", BuildConfig.VERSION_CODE)
            .put("os", android.os.Build.VERSION.SDK_INT).put("authorized", state.account != null)
            .put("notificationsAllowed", androidx.core.app.NotificationManagerCompat.from(context).areNotificationsEnabled())
            .put("glass", glassLevel(android.os.Build.VERSION.SDK_INT, state.prefs.glassEnabled, state.prefs.glassQuality,
                state.prefs.glassProfile, context.getSystemService(android.os.PowerManager::class.java).isPowerSaveMode).name)
            .put("cacheBytes", context.getDatabasePath("eekrdnevnik.db").length() + context.getDatabasePath("eekrdnevnik.db-wal").length())
            .put("fileBytes", StudyFiles.list(context, state.account?.id ?: if (state.manual) "manual" else "demo").sumOf { it.length() })
            .put("syncMode", state.prefs.syncMode).put("background", background ?: "unknown")
            .put("widgetSupport", true)
            .put("sync", sync).put("api", JSONArray(json.encodeToString(state.diagnostic))).toString(2)
    }

    suspend fun importPreferences(text: String): Boolean {
        val value = decode<Preferences>(text) ?: return false
        if (value.theme !in EekrThemes.names(context) ||
            value.leadMinutes !in 1..60 || value.opacity !in 0.45f..1f ||
            (value.zone.isNotBlank() && value.zone !in java.time.ZoneId.getAvailableZoneIds()) ||
            (value.accent.isNotBlank() && !value.accent.matches(Regex("[0-9a-fA-F]{6}")))) return false
        updatePrefs { value.copy(biometric = it.biometric, dashboard = value.dashboard.distinct().filter { key ->
            key in dashboardBlockLabels
        }) }
        return true
    }
}

fun sample(date: LocalDate): Snapshot {
    val lexicon = listOf("Математика", "Информатика", "Иностранный язык", "История", "Физика", "География")
    val rows = (0..6).flatMap { day ->
        val whenDate = date.plusDays(day.toLong())
        if (day > 0 && whenDate.dayOfWeek.value >= 6) return@flatMap emptyList()
        (1..if (day == 0) 6 else 3).map { index ->
            val time = java.time.LocalTime.of(8, 30).plusMinutes(95L * (index - 1))
            Lesson("demo-$day-$index", whenDate.toString(), index, lexicon[index - 1], time.toString(),
                time.plusMinutes(80).toString(), (210 + index).toString(), listOf("А. А. Соколова", "Н. В. Морозов")[index % 2],
                day == 0 && index == 1)
        }
    }
    val weeks = rows.groupBy { monday(LocalDate.parse(it.date)).toString() }.mapValues { Week("demo", it.value, 0) }
    return Snapshot(weeks, listOf(Grade("demo-5", "Информатика", "5", date.toString()),
        Grade("demo-4", "Математика", "4", date.minusDays(1).toString())),
        listOf(Homework("demo-task", "Информатика", "Подготовить вывод по лабораторной работе.", date.plusDays(1).toString())),
        rows.firstOrNull()?.let { listOf(Change(0, listOf("Отмена"), it.copy(cancelled = false), it)) }.orEmpty())
}
fun manualId() = "local-" + UUID.randomUUID()
