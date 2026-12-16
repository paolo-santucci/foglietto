package com.paolosantucci.foglietto.res

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/**
 * Tier A string-resource inventory — plain JVM XML parse, no Robolectric (FR-36, NFR-06, OQ-21).
 *
 * Pins the 19-key copy contract for the English default file and every `values-<qualifier>`
 * translation:
 *  - the translated locales are *exactly* the ones of the iOS String Catalog, so a language added
 *    to one app and forgotten in the other fails here;
 *  - every locale declares *exactly* the 19 keys enumerated in the plan (0 missing, 0 extra), so
 *    an accidentally re-added dropped key (hide-keyboard, find) or an `app_name` sneaking in is
 *    caught here rather than in review;
 *  - no value is empty or whitespace-only — an empty translation renders as a blank button;
 *  - every value keeps the positional placeholders of the default one (`restore_note_label`
 *    passes preview + saved-at subtitle through them).
 *
 * `copy` and `paste` are the bottom bar's two accessible names (Copy/Paste), so the count is
 * what changes when that bar gains or loses an icon-only control.
 *
 * The working directory of this test is the `androidApp/` module, but the repo root is also
 * accepted so the test survives a different Gradle invocation layout.
 */
class StringInventoryTest {

    private val resDirectory: File by lazy { locate("androidApp/src/main/res") }

    /** Every `values*` directory that carries a strings file, keyed by directory name. */
    private val locales: Map<String, Map<String, String>> by lazy {
        resDirectory.listFiles().orEmpty()
            .filter { it.name.startsWith("values") && File(it, "strings.xml").isFile }
            .associate { it.name to readStrings(File(it, "strings.xml")) }
    }

    @Test
    fun `the translated locales are exactly those of the iOS catalog`() {
        val catalog = locate("iosApp/iosApp/Localizable.xcstrings").readText()
        val expected = CATALOG_LOCALE.findAll(catalog)
            .map { valuesDirectoryFor(it.groupValues[1]) }
            .toSortedSet()

        assertEquals(expected, locales.keys.toSortedSet())
    }

    @Test
    fun `every locale declares exactly the pinned 19 keys`() {
        for ((directory, values) in locales) {
            assertEquals("$directory/strings.xml", PINNED_KEYS, values.keys)
        }
    }

    @Test
    fun `no value is empty and every placeholder is kept`() {
        val defaults = locales.getValue("values")
        for ((directory, values) in locales) {
            values.forEach { (key, value) ->
                assertTrue("`$key` in $directory is empty.", value.trim().isNotEmpty())
                assertEquals(
                    "`$key` in $directory must keep the default placeholders: \"$value\"",
                    placeholders(defaults.getValue(key)),
                    placeholders(value),
                )
            }
        }
    }

    private fun placeholders(value: String): List<String> =
        PLACEHOLDER.findAll(value).map { it.value }.sorted().toList()

    /** Android resource directory for an iOS catalog language tag. */
    private fun valuesDirectoryFor(tag: String): String {
        if (tag == "en") return "values"
        val parts = tag.split("-")
        val language = LEGACY_LANGUAGE_CODES[parts[0]] ?: parts[0]
        val subtag = parts.getOrNull(1) ?: return "values-$language"
        val isScript = subtag.length == 4
        return if (isScript) "values-b+$language+$subtag" else "values-$language-r$subtag"
    }

    private fun locate(path: String): File =
        listOf(File(path), File("..", path)).firstOrNull { it.exists() }
            ?: error("$path not found from ${File(".").absolutePath}")

    private fun readStrings(file: File): Map<String, String> {
        val document = DocumentBuilderFactory.newInstance()
            .apply { isNamespaceAware = false }
            .newDocumentBuilder()
            .parse(file)

        val nodes = document.getElementsByTagName("string")
        return buildMap {
            for (index in 0 until nodes.length) {
                val element = nodes.item(index) as Element
                put(element.getAttribute("name"), element.textContent)
            }
        }
    }

    private companion object {
        /** A language entry of the catalog: its tag directly wraps a `stringUnit`. */
        val CATALOG_LOCALE = Regex(""""([A-Za-z-]+)"\s*:\s*\{\s*"stringUnit"""")
        val PLACEHOLDER = Regex("""%\d+\$[sd]""")

        /** Android resource qualifiers keep the pre-ISO-639 codes for these languages. */
        val LEGACY_LANGUAGE_CODES = mapOf("he" to "iw", "id" to "in")

        /** OQ-21, pinned literally: 17 retained iOS keys + the two Android-only keys. */
        val PINNED_KEYS: Set<String> = setOf(
            "clear_editor",
            "about",
            "undo",
            "redo",
            "indent",
            "outdent",
            "menu",
            "open_menu",
            "copy",
            "paste",
            "recent_notes",
            "no_recent_notes",
            "restore_note_label",
            "restore_this_note",
            "share",
            "share_text",
            "report_an_issue",
            "website",
            "editor_cleared",
        )
    }
}
