package com.eekrob.eekrdnevnik

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

@Serializable data class PortableTask(val id: String, val subject: String, val text: String, val date: String, val priority: Int) {
    constructor(task: Homework) : this(task.id, task.subject, task.text, task.date, task.priority)
    fun item() = Homework(id, subject, text, date, priority = priority)
}
@Serializable data class PortableFile(val name: String, val data: String) {
    fun bytes(): ByteArray = Base64.getDecoder().decode(data)
    fun valid(): Boolean = name.isNotBlank() && name !in listOf(".", "..") && name.toByteArray().size <= 240 &&
        name.none { it in "/\\:" || it.isISOControl() }
}
@Serializable data class PortableStudy(val version: Int, val notes: Map<String, String>, val localTasks: List<PortableTask>,
    val done: List<String>, val notebook: List<StudyEntryItem>, val checklists: Map<String, List<StudyEntryItem>>,
    val reminders: List<StudyEntryItem>, val goals: List<StudyEntryItem>, val flashcards: List<StudyEntryItem>, val files: List<PortableFile>? = null) {
    constructor(data: Snapshot, files: List<PortableFile>? = null) : this(if (files == null) 1 else 2, data.notes, data.localTasks.map(::PortableTask),
        data.done.intersect(data.localTasks.map(Homework::id).toSet()).toList(), data.study.notebook, data.study.checklists,
        data.study.reminders, data.study.goals, data.study.flashcards, files)
    fun merge(data: Snapshot): Snapshot {
        fun unique(old: List<StudyEntryItem>, incoming: List<StudyEntryItem>) = (old + incoming).filter { it.id.isNotEmpty() }.distinctBy { it.id }
        val tasks = (data.localTasks + localTasks.filter { it.id.startsWith("local-") }.map { it.item() }).distinctBy { it.id }
        val checks = (data.study.checklists.keys + checklists.keys).associateWith { id ->
            unique(data.study.checklists[id].orEmpty(), checklists[id].orEmpty())
        }
        return data.copy(notes = notes + data.notes, localTasks = tasks, done = data.done + done.filter { id -> tasks.any { it.id == id } },
            study = data.study.copy(notebook = unique(data.study.notebook, notebook), reminders = unique(data.study.reminders, reminders),
                goals = unique(data.study.goals, goals), flashcards = unique(data.study.flashcards, flashcards), checklists = checks))
    }
}
object StudyBackup {
    @Serializable private data class Envelope(val version: Int, val salt: String, val combined: String)
    private val json = Json { encodeDefaults = true; ignoreUnknownKeys = false }
    private val random = SecureRandom()
    private val aad = "eekrDnevnik.backup.v1".toByteArray()
    private const val MAX = 16 * 1024 * 1024
    const val FILE_LIMIT = 8 * 1024 * 1024
    fun validate(files: List<PortableFile>?) {
        if (files == null) return
        require(files.size <= 200)
        var total = 0
        files.forEach { file ->
            require(file.valid() && file.data.length <= (FILE_LIMIT - total + 2L) / 3 * 4)
            val bytes = file.bytes()
            require(bytes.size <= FILE_LIMIT - total)
            total += bytes.size
        }
    }
    private fun key(password: String, salt: ByteArray): SecretKeySpec {
        require(password.toByteArray().size in 12..1024 && salt.size == 16)
        val spec = PBEKeySpec(password.toCharArray(), salt, 600_000, 256)
        return try {
            val bytes = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
            try { SecretKeySpec(bytes, "AES") } finally { bytes.fill(0) }
        } finally { spec.clearPassword() }
    }
    fun seal(payload: PortableStudy, password: String): String {
        validate(payload.files)
        val bytes = json.encodeToString(payload).toByteArray()
        require(bytes.size <= MAX)
        val salt = ByteArray(16).also(random::nextBytes)
        val nonce = ByteArray(12).also(random::nextBytes)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key(password, salt), GCMParameterSpec(128, nonce))
        cipher.updateAAD(aad)
        return json.encodeToString(Envelope(1, Base64.getEncoder().encodeToString(salt), Base64.getEncoder().encodeToString(nonce + cipher.doFinal(bytes))))
    }
    fun open(encoded: String, password: String): PortableStudy {
        require(encoded.length <= MAX * 2)
        val envelope = json.decodeFromString<Envelope>(encoded)
        require(envelope.version == 1)
        val salt = Base64.getDecoder().decode(envelope.salt)
        val combined = Base64.getDecoder().decode(envelope.combined)
        require(combined.size in 28..MAX + 28)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(password, salt), GCMParameterSpec(128, combined.copyOfRange(0, 12)))
        cipher.updateAAD(aad)
        val bytes = cipher.doFinal(combined, 12, combined.size - 12)
        return json.decodeFromString<PortableStudy>(bytes.toString(Charsets.UTF_8)).also { require(it.version in listOf(1,2) && (it.version == 2 || it.files == null)); validate(it.files) }
    }
}
