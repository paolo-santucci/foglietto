package com.paolosantucci.foglietto.shared.recovery

import okio.FileSystem
import okio.ForwardingFileSystem
import okio.IOException
import okio.Path
import okio.Path.Companion.toOkioPath
import java.nio.file.Files
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class MoveRecoveryNotesTest {

    private val fs = FileSystem.SYSTEM
    private lateinit var from: Path
    private lateinit var to: Path

    @BeforeTest
    fun setUp() {
        from = Files.createTempDirectory("move_recovery_notes_test_").toOkioPath()
        to = from / "recovery"
    }

    @AfterTest
    fun tearDown() = fs.deleteRecursively(from)

    private fun write(path: Path, text: String) = fs.write(path) { writeUtf8(text) }
    private fun read(path: Path) = fs.read(path) { readUtf8() }

    @Test
    fun movesNotesIncludingCollisionSuffixes_afterTheDirectoryIsReady() {
        write(from / NOTE, "one")
        write(from / NOTE_COLLISION, "two")
        var notesWhenReady = -1

        moveRecoveryNotes(fs, from, to) { notesWhenReady = fs.list(it).size }

        assertEquals(0, notesWhenReady, "the directory must be ready before any note enters it")
        assertEquals("one", read(to / NOTE))
        assertEquals("two", read(to / NOTE_COLLISION))
        assertEquals(listOf(to), fs.list(from))
    }

    @Test
    fun leavesOtherFilesAlone_andCreatesNothing() {
        write(from / "shopping.txt", "mine")
        write(from / NOTE.removeSuffix(".txt"), "no extension")
        fs.createDirectory(from / NOTE)

        moveRecoveryNotes(fs, from, to) { error("nothing to move") }

        assertFalse(fs.exists(to))
        assertEquals("mine", read(from / "shopping.txt"))
        assertEquals(3, fs.list(from).size)
    }

    @Test
    fun neverOverwritesAnExistingNote() {
        fs.createDirectory(to)
        write(to / NOTE, "new")
        write(from / NOTE, "old")

        moveRecoveryNotes(fs, from, to)

        assertEquals("new", read(to / NOTE))
        assertEquals("old", read(from / NOTE))
    }

    @Test
    fun absentSource_isANoOp() {
        moveRecoveryNotes(fs, from / "absent", to)
        assertFalse(fs.exists(to))
    }

    @Test
    fun aFailedMove_keepsTheNoteAndDoesNotStopTheOthers() {
        write(from / NOTE, "one")
        write(from / NOTE_COLLISION, "two")
        val failing = object : ForwardingFileSystem(fs) {
            override fun atomicMove(source: Path, target: Path) {
                if (source.name == NOTE) throw IOException("simulated")
                super.atomicMove(source, target)
            }
        }

        moveRecoveryNotes(failing, from, to)

        assertEquals("one", read(from / NOTE))
        assertEquals("two", read(to / NOTE_COLLISION))
    }

    @Test
    fun save_announcesTheDirectoryBeforeEveryWrite() {
        val filesSeen = mutableListOf<Int>()
        val repo = FileRecoveryRepository(
            fileSystem = fs,
            recoveryDir = to,
            now = { RecoveryInstant(2026, 1, 2, 3, 4, 5, 6) },
            onDirectoryReady = { filesSeen += fs.list(it).size },
        )

        repo.save("one")
        repo.save("two")

        assertEquals(listOf(0, 1), filesSeen)
        assertTrue(fs.exists(to))
    }

    private companion object {
        const val NOTE = "2026-01-02T03-04-05-678Z.txt"
        const val NOTE_COLLISION = "2026-01-02T03-04-05-678Z-1.txt"
    }
}
