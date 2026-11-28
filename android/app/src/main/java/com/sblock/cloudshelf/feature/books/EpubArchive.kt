package com.sblock.cloudshelf.feature.books

import java.io.ByteArrayInputStream
import java.io.Closeable
import java.io.ByteArrayOutputStream
import java.io.StringReader
import org.xml.sax.InputSource
import java.io.File
import java.net.URI
import java.util.zip.ZipFile
import javax.xml.parsers.DocumentBuilderFactory
import org.w3c.dom.Element

/** [named] is true when [title] comes from the publication's table of contents. */
internal data class EpubChapter(val path: String, val title: String, val named: Boolean = false) {
    /** Spine position is not a chapter number: covers and front matter are spine items too. */
    fun label(index: Int): String = if (named) title else "Chapter ${index + 1}"
}

/** Read-only ZIP access: no archive entry is ever extracted into the filesystem. */
internal class EpubArchive(file: File) : Closeable {
    private val zip = ZipFile(file)
    val chapters: List<EpubChapter>
    val layoutHints: EpubLayoutHints
    private val mediaTypes = mutableMapOf<String, String>()

    init {
        try {
            require(zip.size() <= 20_000) { "This EPUB contains too many files" }
            require(zip.getEntry("META-INF/encryption.xml") == null) { "Encrypted EPUBs are not supported" }
            val container = xml(read("META-INF/container.xml", 1_048_576))
            val root = container.getElementsByTagNameNS("*", "rootfile").item(0) as? Element
                ?: error("EPUB package is missing")
            val packagePath = resolveEpubPath("", root.getAttribute("full-path"))
                ?: error("Invalid EPUB package path")
            val pkg = xml(read(packagePath, 2_097_152))
            val manifest = mutableMapOf<String, String>()
            var navPath: String? = null
            val items = pkg.getElementsByTagNameNS("*", "item")
            for (i in 0 until items.length) {
                val item = items.item(i) as Element
                val path = resolveEpubPath(packagePath, item.getAttribute("href")) ?: continue
                manifest[item.getAttribute("id")] = path
                mediaTypes[path] = item.getAttribute("media-type")
                if ("nav" in item.getAttribute("properties").split(' ')) navPath = path
            }
            val labels = mutableMapOf<String, String>()
            navPath?.let { nav ->
                runCatching {
                    val links = xml(read(nav, 2_097_152)).getElementsByTagNameNS("*", "a")
                    for (i in 0 until links.length) {
                        val link = links.item(i) as Element
                        val path = resolveEpubPath(nav, link.getAttribute("href")) ?: continue
                        val title = link.textContent.trim().replace(Regex("\\s+"), " ")
                        if (title.isNotBlank()) labels.putIfAbsent(path, title.take(200))
                    }
                }
            }
            val spine = pkg.getElementsByTagNameNS("*", "spine").item(0) as? Element
                ?: error("EPUB package spine is missing")
            val refs = spine.getElementsByTagNameNS("*", "itemref")
            chapters = (0 until refs.length).mapNotNull { i ->
                val ref = refs.item(i) as Element
                val path = manifest[ref.getAttribute("idref")] ?: return@mapNotNull null
                if (mediaTypes[path] !in listOf("application/xhtml+xml", "text/html")) return@mapNotNull null
                labels[path]?.let { EpubChapter(path, it, named = true) }
                    ?: EpubChapter(path, path.substringAfterLast('/').substringBeforeLast('.').replace('_', ' ').replace('-', ' '))
            }
            require(chapters.isNotEmpty()) { "This EPUB has no readable chapters" }
            val language = pkg.getElementsByTagNameNS("*", "language").item(0)?.textContent
                ?.trim()?.takeIf { it.isNotEmpty() }?.take(100)
            val progression = when (spine.getAttribute("page-progression-direction").lowercase()) {
                "ltr" -> PageProgression.LTR
                "rtl" -> PageProgression.RTL
                else -> null
            }
            val layoutSources = buildList {
                mediaTypes.filterValues { it == "text/css" }.keys.take(64).forEach { path ->
                    runCatching { add(read(path, 1_048_576).toString(Charsets.UTF_8)) }
                }
                chapters.take(64).forEach { chapter ->
                    runCatching { add(read(chapter.path, 2_097_152).toString(Charsets.UTF_8)) }
                }
            }
            val declaredModes = layoutSources.mapNotNull(::declaredWritingMode).toSet()
            layoutHints = EpubLayoutHints(
                language = language,
                writingMode = declaredModes.singleOrNull(),
                pageProgression = progression,
            )
        } catch (error: Throwable) {
            zip.close()
            throw error
        }
    }

    fun mediaType(path: String): String = mediaTypes[path] ?: when (path.substringAfterLast('.').lowercase()) {
        "css" -> "text/css"
        "jpg", "jpeg" -> "image/jpeg"
        "png" -> "image/png"
        "gif" -> "image/gif"
        "svg" -> "image/svg+xml"
        "woff" -> "font/woff"
        "woff2" -> "font/woff2"
        "ttf" -> "font/ttf"
        "otf" -> "font/otf"
        else -> "application/octet-stream"
    }

    @Synchronized fun read(path: String, limit: Int = 16 * 1024 * 1024): ByteArray {
        require(!path.startsWith('/') && '\\' !in path && path.none { it.isISOControl() } && path.split('/').none { it in listOf("", ".", "..") }) { "Invalid EPUB resource path" }
        val entry = zip.getEntry(path) ?: error("Missing EPUB resource")
        require(!entry.isDirectory && entry.size in 0..limit.toLong()) { "EPUB resource is too large" }
        return zip.getInputStream(entry).use { input ->
            val output = ByteArrayOutputStream()
            val buffer = ByteArray(8192)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                require(output.size() + count <= limit) { "EPUB resource is too large" }
                output.write(buffer, 0, count)
            }
            output.toByteArray()
        }
    }

    @Synchronized override fun close() = zip.close()
}

internal fun declaredWritingMode(source: String): EpubWritingMode? {
    val withoutComments = Regex("/\\*.*?\\*/", setOf(RegexOption.DOT_MATCHES_ALL)).replace(source, "")
    val values = Regex(
        "(?:-webkit-|-epub-)?writing-mode\\s*:\\s*(vertical-rl|horizontal-tb)",
        RegexOption.IGNORE_CASE,
    ).findAll(withoutComments).map { it.groupValues[1].lowercase() }.toSet()
    return when (values.singleOrNull()) {
        "vertical-rl" -> EpubWritingMode.VERTICAL_RL
        "horizontal-tb" -> EpubWritingMode.HORIZONTAL_TB
        else -> null
    }
}

/** Resolve internal references, rejecting absolute/network paths and traversal beyond ZIP root. */
internal fun resolveEpubPath(base: String, href: String): String? = runCatching {
    val uri = URI(href)
    require(!uri.isAbsolute && uri.rawAuthority == null && !href.startsWith('/'))
    val decoded = uri.path ?: error("Missing path")
    require('\\' !in decoded && decoded.none { it.isISOControl() })
    val parts = (if (decoded.isEmpty()) base else base.substringBeforeLast('/', "").let { if (it.isEmpty()) decoded else "$it/$decoded" }).split('/')
    val normalized = mutableListOf<String>()
    parts.forEach {
        when (it) {
            "", "." -> Unit
            ".." -> { require(normalized.isNotEmpty()); normalized.removeAt(normalized.lastIndex) }
            else -> normalized.add(it)
        }
    }
    normalized.joinToString("/").also { require(it.isNotEmpty()) }
}.getOrNull()

private val PLAIN_DOCTYPE = Regex(
    "<!DOCTYPE\\s+[A-Za-z][\\w.-]*(\\s+(PUBLIC\\s+(\"[^\"]*\"|'[^']*')|SYSTEM)(\\s+(\"[^\"]*\"|'[^']*'))?)?\\s*>",
    RegexOption.IGNORE_CASE,
)

private fun xml(bytes: ByteArray): org.w3c.dom.Document {
    // Android's XML factory lacks Xerces security features. Reject DTD/entity declarations
    // in decoded UTF-8 before parsing that same String (never re-detect an input encoding).
    // A plain document type with no internal subset (EPUB 3's "<!DOCTYPE html>", or a public
    // XHTML identifier) declares nothing, so drop it rather than rejecting the whole file.
    val text = bytes.toString(Charsets.UTF_8).removePrefix("\uFEFF").replaceFirst(PLAIN_DOCTYPE, "")
    require(!Regex("<!\\s*(DOCTYPE|ENTITY)", RegexOption.IGNORE_CASE).containsMatchIn(text)) { "EPUB XML declarations are not supported" }
    val builder = DocumentBuilderFactory.newInstance().apply {
        isNamespaceAware = true
        isExpandEntityReferences = false
    }.newDocumentBuilder()
    builder.setEntityResolver { _, _ -> InputSource(StringReader("")) }
    return builder.parse(InputSource(StringReader(text)))
}
