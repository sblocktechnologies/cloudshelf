package com.sblock.cloudshelf.feature.sync

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import androidx.documentfile.provider.DocumentFile
import android.system.Os
import android.system.OsConstants
import java.security.MessageDigest
import java.io.InputStream

/** The user selects existing core-specific state and battery folders separately.
 * It never moves folders, edits RetroArch settings, or uses ADB/private paths.
 * New files require an explicit mapping. Writes are limited to the system
 * external-storage provider; other providers remain capture-only. */
internal class SafSaveTree(
    private val context: Context,
    private val stateFolder: Uri,
    private val batteryFolder: Uri,
    private val basename: String,
    private val explicitMappings: List<SaveMapping> = emptyList(),
    private val beforeWrite: () -> Unit = { error("A focused restore action must authorize source writes.") },
) : SaveTree {
    // One provider snapshot is reused for all reads in a hash/copy pass. A new
    // list() call refreshes it, so SaveSafety's final relist still detects files
    // added, removed, or renamed during capture without repeating dozens of SAF
    // metadata queries for every tiny file read.
    private var cachedDocuments: Map<String, DocumentFile> = emptyMap()
    private var cachedAllowedPaths: Set<String> = emptySet()
    private var hasSnapshot = false

    private fun grantedTarget(uri: Uri): Pair<Uri, String> {
        check(uri.scheme == "content") { "Select an accessible folder with the Android folder picker." }
        val targetId = documentId(uri)
        val permission = context.contentResolver.persistedUriPermissions.mapNotNull { grant ->
            val rootId = runCatching { DocumentsContract.getTreeDocumentId(grant.uri) }.getOrNull()
            if (grant.uri.authority == uri.authority && rootId != null && (targetId == rootId || targetId.startsWith("$rootId/"))) grant to rootId else null
        }.maxByOrNull { (_, rootId) -> rootId.length }
        check(permission?.first?.isReadPermission == true && permission.first.isWritePermission) { "Save folder access was revoked. Select the RetroArch folder again." }
        return permission.first.uri to targetId
    }
    private fun roots(): Map<String, DocumentFile> = mapOf("states" to stateFolder, "saves" to batteryFolder).mapValues { (_, uri) ->
        val (grant, targetId) = grantedTarget(uri)
        val document = DocumentsContract.buildDocumentUriUsingTree(grant, targetId)
        val root = DocumentFile.fromSingleUri(context, document) ?: error("The selected save folder is unavailable.")
        check(root.isDirectory && root.canRead() && root.canWrite()) { "The save provider does not allow recovery-safe access." }
        root
    }
    private fun documents(): Map<String, DocumentFile> = buildMap {
        mapOf("states" to stateFolder, "saves" to batteryFolder).forEach { (prefix, folder) ->
            val (grant, targetId) = grantedTarget(folder)
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(grant, targetId)
            val projection = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME, DocumentsContract.Document.COLUMN_MIME_TYPE)
            val names = mutableListOf<String>()
            context.contentResolver.query(children, projection, null, null, null)?.use { cursor ->
                while (cursor.moveToNext()) {
                    val id = cursor.getString(0)
                    val name = cursor.getString(1) ?: error("The save provider returned an unnamed document.")
                    names += name
                    if (cursor.getString(2) != DocumentsContract.Document.MIME_TYPE_DIR) {
                        val path = "$prefix/$name"
                        if (safeSaveMapping(path)) {
                            val uri = DocumentsContract.buildDocumentUriUsingTree(grant, id)
                            put(path, DocumentFile.fromSingleUri(context, uri) ?: error("The save document is unavailable."))
                        }
                    }
                }
            } ?: error("The selected save folder is unavailable.")
            check(names.map { it.lowercase(java.util.Locale.ROOT) }.distinct().size == names.size) { "The provider has ambiguous save filenames." }
        }
    }
    override fun list(): List<SaveMapping> {
        val docs = documents()
        val discovered = discoverSaveMappings(docs.keys.toList(), "states", basename).filter { it.role == SaveRole.STATE || it.role == SaveRole.THUMBNAIL } +
            discoverSaveMappings(docs.keys.toList(), "saves", basename).filter { it.role == SaveRole.BATTERY || it.role == SaveRole.RTC }
        validateExplicit()
        val explicit = explicitMappings.filter { it.path in docs }
        val all = discovered.filter { found -> explicit.none { it.path == found.path } } + explicit
        val names = all.map { it.path }.toSet()
        cachedDocuments = docs
        cachedAllowedPaths = names + explicitMappings.map { it.path }
        hasSnapshot = true
        // Do not claim that all saves were captured when an unknown matching
        // memory card or core-specific file was omitted.
        check(docs.keys.none { it.substringAfter('/').startsWith("$basename.") && it !in names }) {
            "This core has an unmapped save file. Add a verified core mapping before capture. No files were changed."
        }
        return all
    }
    private fun validateExplicit() {
        require(explicitMappings.all { safeSaveMapping(it.path) && it.path.substringBefore('/') in setOf("states", "saves") && it.path.count { char -> char == '/' } == 1 })
        require(explicitMappings.map { it.path.lowercase(java.util.Locale.ROOT) }.distinct().size == explicitMappings.size)
    }
    override fun allowedMappings(): List<SaveMapping> { validateExplicit(); return list().filter { found -> explicitMappings.none { it.path == found.path } } + explicitMappings }
    private fun target(path: String): DocumentFile? {
        require(safeSaveMapping(path) && path.count { it == '/' } == 1)
        if (!hasSnapshot) allowedMappings()
        check(path in cachedAllowedPaths) { "This file is not in the opted-in game mapping." }
        return cachedDocuments[path]
    }
    override fun read(path: String): InputStream? = target(path)?.let { context.contentResolver.openInputStream(it.uri) }
    private fun requireWritableProvider(path: String) {
        val uri = if (path.substringBefore('/') == "states") stateFolder else batteryFolder
        check(uri.authority == "com.android.externalstorage.documents") { "This provider is not supported for restore recovery. Source capture is still available." }
    }
    private fun flags(document: DocumentFile): Int = context.contentResolver.query(document.uri, arrayOf(DocumentsContract.Document.COLUMN_FLAGS), null, null, null)?.use {
        check(it.moveToFirst()); it.getInt(0)
    } ?: error("The provider did not report recovery capabilities.")
    override fun replace(path: String, bytes: ByteArray) { error("A last-moment target hash is required.") }
    override fun replaceReviewed(path: String, bytes: ByteArray, expected: String?) = replaceWithCreationEvidence(path, bytes, expected) { }
    override fun replaceWithCreationEvidence(path: String, bytes: ByteArray, expected: String?, created: (org.json.JSONObject) -> Unit) {
        requireWritableProvider(path); beforeWrite()
        val existing = target(path)
        check(existing != null || expected == null) { "Restore target disappeared." }
        check(existing == null || expected != null) { "A new file appeared at the reviewed target." }
        var creationIdentity: Pair<Long, Long>? = null
        val document = existing ?: run {
            check(explicitMappings.any { it.path == path }) { "A new target needs explicit approval." }
            val root = roots().getValue(path.substringBefore('/'))
            check(flags(root) and DocumentsContract.Document.FLAG_DIR_SUPPORTS_CREATE != 0) { "The provider cannot create the reviewed target." }
            val name = path.substringAfter('/')
            beforeWrite()
            val createdUri = DocumentsContract.createDocument(
                context.contentResolver,
                root.uri,
                if (name.endsWith(".png")) "image/png" else "application/octet-stream",
                name,
            ) ?: error("The provider could not create the reviewed target.")
            val document = DocumentFile.fromSingleUri(context, createdUri)
                ?: error("The provider could not open the reviewed target.")
            // Persist provider identity before writing. If creation or this
            // callback loses acknowledgment, recovery must not infer ownership.
            // Every identity read uses "rw" (never truncating): on Android 11+ storage a
            // write descriptor can come from the lower file system with another st_dev,
            // so mixing "r" and "rw" opens would make one file look like two.
            context.contentResolver.openFileDescriptor(document.uri, "rw")?.use { descriptor ->
                val stat = Os.fstat(descriptor.fileDescriptor)
                check(OsConstants.S_ISREG(stat.st_mode) && stat.st_size == 0L)
                creationIdentity = stat.st_dev to stat.st_ino
                created(org.json.JSONObject().put("path", path).put("name", document.name)
                    .put("uri", document.uri.toString()).put("device", stat.st_dev).put("inode", stat.st_ino))
            } ?: error("Creation identity could not be verified. Recovery needs review.")
            check(document.name == name) { "The provider renamed the new target. No restore bytes were written. Recovery needs review." }
            cachedDocuments = cachedDocuments + (path to document)
            cachedAllowedPaths = cachedAllowedPaths + path
            check(flags(document) and DocumentsContract.Document.FLAG_SUPPORTS_DELETE != 0) { "The new target cannot be removed for recovery. No restore bytes were written." }
            document
        }
        check(flags(document) and DocumentsContract.Document.FLAG_SUPPORTS_WRITE != 0) { "The provider cannot replace this target." }
        beforeWrite()
        context.contentResolver.openFileDescriptor(document.uri, "rw")?.use { descriptor ->
            val fd = descriptor.fileDescriptor
            val stat = Os.fstat(fd)
            check(creationIdentity == null || creationIdentity == (stat.st_dev to stat.st_ino)) { "The created object changed before writing. Recovery needs review." }
            check(OsConstants.S_ISREG(stat.st_mode) && stat.st_size in 0..(64L shl 20)) { "The provider must expose a bounded regular file for recovery." }
            val digest = MessageDigest.getInstance("SHA-256"); val buffer = ByteArray(65536); var size = 0L
            Os.lseek(fd, 0, OsConstants.SEEK_SET)
            while (true) {
                beforeWrite()
                val count = Os.read(fd, buffer, 0, buffer.size); if (count == 0) break
                size += count; check(size <= 64L shl 20); digest.update(buffer, 0, count)
            }
            val hash = digest.digest().joinToString("") { "%02x".format(it) }
            check(if (existing == null) size == 0L else hash == expected) { "The open target changed at the write boundary. No bytes were replaced." }
            beforeWrite(); Os.lseek(fd, 0, OsConstants.SEEK_SET); Os.ftruncate(fd, 0)
            var offset = 0
            while (offset < bytes.size) { beforeWrite(); val count = Os.write(fd, bytes, offset, minOf(65536, bytes.size - offset)); check(count > 0); offset += count }
            Os.fsync(fd)
        } ?: error("The provider cannot replace this save safely.")
    }
    override fun removeCreated(path: String, evidence: org.json.JSONObject, expected: String) {
        requireWritableProvider(path); beforeWrite()
        val document = target(path) ?: error("The created target disappeared. Review recovery again.")
        check(evidence.getString("path") == path && evidence.getString("name") == document.name && evidence.getString("uri") == document.uri.toString()) {
            "Creation identity changed. The source was preserved; recovery remains unresolved."
        }
        // "rw" like the creation read, so st_dev comes from the same storage path.
        context.contentResolver.openFileDescriptor(document.uri, "rw")?.use { descriptor ->
            val stat = Os.fstat(descriptor.fileDescriptor)
            check(OsConstants.S_ISREG(stat.st_mode) && stat.st_dev == evidence.getLong("device") && stat.st_ino == evidence.getLong("inode")) {
                "This is not the created file. The source was preserved; recovery remains unresolved."
            }
            check(read(path)?.verifiedBytes(64L shl 20, beforeWrite)?.let(::sha256) == expected) { "The recovery target changed." }
            beforeWrite()
            check(target(path)?.uri == document.uri && document.delete()) { "The provider could not remove the verified created target." }
        } ?: error("Creation identity cannot be checked. The source was preserved.")
    }
    override fun remove(path: String) {
        requireWritableProvider(path); beforeWrite()
        val document = target(path); beforeWrite()
        check(document?.delete() == true) { "The provider could not remove the recovery target." }
    }

    companion object {
        private const val RETROARCH_DOCUMENT_ID = "primary:Android/media/com.retroarch/RetroArch"

        internal fun documentId(uri: Uri): String = runCatching { DocumentsContract.getDocumentId(uri) }
            .getOrElse { DocumentsContract.getTreeDocumentId(uri) }

        /** Call only with the result of an explicit OpenDocumentTree action. */
        fun persistUserSelection(context: Context, uri: Uri) {
            require(uri.scheme == "content")
            context.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        }

        /** Opens the folder picker on the RetroArch folder itself. */
        val retroArchPickerStart: Uri get() = DocumentsContract.buildDocumentUri("com.android.externalstorage.documents", RETROARCH_DOCUMENT_ID)

        /** Call only with the result of an explicit OpenDocumentTree action. */
        fun persistRetroArchRoot(context: Context, uri: Uri) {
            require(runCatching { DocumentsContract.getTreeDocumentId(uri) }.getOrNull() == RETROARCH_DOCUMENT_ID) {
                "Choose the RetroArch folder, not a state or game folder."
            }
            persistUserSelection(context, uri)
        }

        fun rememberedRetroArchRoot(context: Context): Uri? = context.contentResolver.persistedUriPermissions
            .lastOrNull { permission ->
                permission.isReadPermission && permission.isWritePermission && runCatching {
                    DocumentsContract.getTreeDocumentId(permission.uri) == RETROARCH_DOCUMENT_ID
                }.getOrDefault(false)
            }?.uri

        fun coreFolders(context: Context, retroArchRoot: Uri, suggestedCore: String?): Pair<Uri, Uri> {
            require(DocumentsContract.getTreeDocumentId(retroArchRoot) == RETROARCH_DOCUMENT_ID) {
                "Choose the RetroArch folder, not a state or game folder."
            }
            val root = DocumentFile.fromTreeUri(context, retroArchRoot) ?: error("The RetroArch folder is unavailable.")
            fun child(parent: DocumentFile, name: String) = parent.listFiles().singleOrNull { it.isDirectory && it.name.equals(name, true) }
                ?: error("RetroArch has no $name folder.")
            val states = child(root, "states")
            val saves = child(root, "saves")
            val requested = suggestedCore.orEmpty().substringBefore("_libretro").substringBefore('.').filter(Char::isLetterOrDigit).lowercase()
            check(requested.isNotEmpty()) { "This game's RetroArch core is not configured." }
            fun core(parent: DocumentFile): DocumentFile {
                val directories = parent.listFiles().filter(DocumentFile::isDirectory)
                return directories.singleOrNull { it.name.orEmpty().filter(Char::isLetterOrDigit).lowercase() == requested }
                    ?: error("RetroArch has no ${suggestedCore.orEmpty().substringBefore("_libretro")} save folder yet.")
            }
            return core(states).uri to core(saves).uri
        }
    }
}
