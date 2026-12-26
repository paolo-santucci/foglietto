package com.paolosantucci.foglietto.shared.recovery

import okio.FileSystem
import okio.IOException
import okio.Path

/**
 * Moves the recovery notes that sit directly in [from] into [to].
 *
 * Only regular files that carry the exact name [FileRecoveryRepository] gives them are
 * moved: [from] may be a folder the user can write to, and their files are not ours to touch.
 *
 * [to] is created, and handed to [onDirectoryReady], only when there is a note to move.
 * An existing file in [to] is never overwritten. I/O errors leave the note where it is, so
 * the next call tries again; they never reach the caller, because this runs at app launch.
 */
internal fun moveRecoveryNotes(
    fileSystem: FileSystem,
    from: Path,
    to: Path,
    onDirectoryReady: (Path) -> Unit = {},
) {
    val notes = fileSystem.listOrNull(from).orEmpty().filter { path ->
        path.name.endsWith(".txt") &&
            RecoveryFilename.parse(path.name) != null &&
            fileSystem.metadataOrNull(path)?.isRegularFile == true
    }
    if (notes.isEmpty()) return

    try {
        fileSystem.createDirectories(to)
    } catch (e: IOException) {
        return
    }
    onDirectoryReady(to)

    for (note in notes) {
        val target = to / note.name
        try {
            if (!fileSystem.exists(target)) fileSystem.atomicMove(note, target)
        } catch (e: IOException) {
            // Left in place: the next launch retries.
        }
    }
}
