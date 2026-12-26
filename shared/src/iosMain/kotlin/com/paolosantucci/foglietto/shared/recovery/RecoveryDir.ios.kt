package com.paolosantucci.foglietto.shared.recovery

import okio.Path
import okio.Path.Companion.toPath
import platform.Foundation.NSFileManager
import platform.Foundation.NSDocumentDirectory
import platform.Foundation.NSUserDomainMask

/**
 * iOS `actual` for [recoveryBaseDir].
 *
 * Returns `Documents/recovery` as an `okio.Path`. Files placed here
 * are exposed to the iOS Files app via `UIFileSharingEnabled` and
 * `LSSupportsOpeningDocumentsInPlace` (both set in the `iosApp/` Info.plist by TASK-08).
 *
 * A dedicated subdirectory, not Documents itself, because the notes must stay out of
 * iCloud and computer backups: the exclusion is set on the directory that holds them
 * (see [excludeFromBackup]) and must not cover files the user puts in Documents.
 *
 * ## Runtime
 *
 * Uses Kotlin/Native `platform.Foundation` interop (available only in `iosMain` /
 * Apple targets). This file is compiled exclusively on a macOS host — the Apple targets
 * are host-guarded in `shared/build.gradle.kts` via `HostManager.hostIsMac`, so this
 * file is NEVER compiled on the Linux CI host.
 *
 * ## Implementation notes
 *
 * - `NSFileManager.defaultManager.URLsForDirectory` returns an `NSArray<NSURL>`;
 *   the first element's `path` property gives the absolute POSIX path string.
 * - `.toPath()` converts the POSIX string to an `okio.Path` via
 *   `okio.Path.Companion.toPath()`.
 * - The Documents directory always exists on a real iOS device. `recovery` is created by
 *   the first save, or by the move of notes that older builds wrote straight to Documents.
 *
 * Spec refs: §5.1.1; LP §5.3 (UIFileSharingEnabled); assessment R-A3.
 */
actual fun recoveryBaseDir(): Path = documentsDir() / "recovery"

/** The application's Documents directory, where older builds wrote the notes directly. */
internal fun documentsDir(): Path {
    val urls = NSFileManager.defaultManager.URLsForDirectory(
        NSDocumentDirectory,
        NSUserDomainMask
    )
    val documentsUrl = urls.first() as platform.Foundation.NSURL
    return requireNotNull(documentsUrl.path) {
        "NSFileManager Documents directory returned a null path"
    }.toPath()
}
