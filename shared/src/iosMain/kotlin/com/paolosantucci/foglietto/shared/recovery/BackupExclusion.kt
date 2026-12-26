package com.paolosantucci.foglietto.shared.recovery

import kotlinx.cinterop.ExperimentalForeignApi
import okio.Path
import platform.Foundation.NSNumber
import platform.Foundation.NSURL
import platform.Foundation.NSURLIsExcludedFromBackupKey
import platform.Foundation.numberWithBool

/**
 * Asks iOS to leave [directory], and so everything in it, out of iCloud and computer backups.
 *
 * Set on the directory because a value set on a file is lost when the file is replaced.
 * Apple notes that file operations can reset the value, so callers repeat this on every save.
 *
 * Best effort: a failure is ignored, because losing the user's text would be worse than
 * backing it up.
 */
@OptIn(ExperimentalForeignApi::class)
internal fun excludeFromBackup(directory: Path) {
    NSURL.fileURLWithPath(directory.toString(), isDirectory = true).setResourceValue(
        value = NSNumber.numberWithBool(true),
        forKey = NSURLIsExcludedFromBackupKey,
        error = null,
    )
}
