package com.sblock.cloudshelf.feature.comics.reader.data

import android.content.Context
import android.graphics.pdf.PdfDocument as PlatformPdfDocument
import android.net.Uri
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.data.local.CloudShelfDatabase
import com.sblock.cloudshelf.data.local.LibraryEntity
import com.sblock.cloudshelf.data.local.MediaFileEntity
import com.sblock.cloudshelf.data.local.MediaItemEntity
import com.sblock.cloudshelf.feature.comics.reader.document.CbzDocument
import com.sblock.cloudshelf.feature.comics.reader.document.ComicDocumentException
import com.sblock.cloudshelf.feature.comics.reader.document.PdfDocument
import com.sblock.cloudshelf.feature.comics.reader.render.PreviewRenderer
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

@RunWith(AndroidJUnit4::class)
class ComicSourceResolverTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private lateinit var database: CloudShelfDatabase
    private val itemId = "legacy-native-test"

    @Before fun setUp() {
        database = Room.inMemoryDatabaseBuilder(context, CloudShelfDatabase::class.java).allowMainThreadQueries().build()
        context.filesDir.resolve("books/$itemId.cbz").delete()
        context.filesDir.resolve("books/$itemId.sha256").delete()
    }

    @After fun tearDown() {
        database.close()
        context.filesDir.resolve("books/$itemId.cbz").delete()
        context.filesDir.resolve("books/$itemId.sha256").delete()
    }

    @Test fun validLegacyArchiveIsOpenedInPlaceAndRecordedInRoom() = runBlocking {
        val books = context.filesDir.resolve("books").also { it.mkdirs() }
        val archive = books.resolve("$itemId.cbz")
        ZipOutputStream(FileOutputStream(archive)).use { output ->
            output.putNextEntry(ZipEntry("page.png")); output.write(byteArrayOf(1, 2, 3)); output.closeEntry()
        }
        val sha = MessageDigest.getInstance("SHA-256").digest(archive.readBytes()).joinToString("") { "%02x".format(it.toInt() and 0xff) }
        books.resolve("$itemId.sha256").writeText(sha)
        seed("application/vnd.comicbook+zip", archive.length(), sha, "comic.cbz")

        val document = resolver().open(itemId)

        assertTrue(document is CbzDocument)
        assertEquals(archive.canonicalPath, File(Uri.parse(database.catalogDao().files(itemId).single().localUri!!).path!!).canonicalPath)
        assertEquals("CACHED", database.catalogDao().item(itemId)!!.item.downloadState)
        document.close()
    }

    @Test fun verifiedLocalPdfOpensWhileWrongHashReturnsDownloadGate() = runBlocking {
        val pdf = context.cacheDir.resolve("resolver-${System.nanoTime()}.pdf")
        val platform = PlatformPdfDocument()
        try {
            val page = platform.startPage(PlatformPdfDocument.PageInfo.Builder(200, 300, 1).create())
            platform.finishPage(page)
            FileOutputStream(pdf).use(platform::writeTo)
        } finally { platform.close() }
        val sha = MessageDigest.getInstance("SHA-256").digest(pdf.readBytes()).joinToString("") { "%02x".format(it.toInt() and 0xff) }
        seed("application/pdf", pdf.length(), sha, "comic.pdf")
        database.catalogDao().setLocalUri("legacy-file", Uri.fromFile(pdf).toString())
        val document = resolver().open(itemId)
        assertTrue(document is PdfDocument)
        document.close()

        seed("application/pdf", pdf.length(), "0".repeat(64), "comic.pdf")
        database.catalogDao().setLocalUri("legacy-file", Uri.fromFile(pdf).toString())
        try {
            resolver().open(itemId)
            throw AssertionError("Expected unverified PDF download gate")
        } catch (_: ComicDocumentException.DownloadRequired) {
            Unit
        }
        pdf.delete()
        Unit
    }

    @Test fun remotePdfRequiresVerifiedDownloadWithoutCallingCbzEndpoint() = runBlocking {
        seed("application/pdf", 100, "a".repeat(64), "comic.pdf")
        try {
            resolver().open(itemId)
            throw AssertionError("Expected PDF download gate")
        } catch (error: ComicDocumentException.DownloadRequired) {
            assertTrue(error.message!!.contains("Download required"))
            assertTrue(error.fileName.endsWith(".pdf"))
        }
    }

    private suspend fun seed(mediaType: String, size: Long, sha: String, name: String) {
        val dao = database.catalogDao()
        dao.putLibraries(listOf(LibraryEntity("comics", "Comics", "comic")))
        dao.putItems(listOf(MediaItemEntity(itemId, "comics", "comic", "Comic", "Comic", null, null, null, null)))
        dao.putFiles(listOf(MediaFileEntity("legacy-file", itemId, "primary", 0, name, name, mediaType, size, sha, "http://127.0.0.1/unreachable")))
    }

    private fun resolver() = ComicSourceResolver(
        context,
        database.catalogDao(),
        PreviewRenderer(4L * 1024 * 1024),
        "http://127.0.0.1:1",
        { null },
    )
}
