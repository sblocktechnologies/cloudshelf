package com.sblock.cloudshelf.data.api

import com.sblock.cloudshelf.feature.notebooks.InkDocument
import com.sblock.cloudshelf.feature.notebooks.InkPoint
import com.sblock.cloudshelf.feature.notebooks.InkStroke
import okhttp3.mockwebserver.MockResponse
import org.json.JSONObject
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class CloudShelfApiNotebookTest {
    @Test fun catalogParsesCanonicalNotebookMetadata() {
        val server = MockWebServer()
        server.start()
        try {
            server.enqueue(MockResponse().setResponseCode(200).setBody("""{"apiVersion":"cloudshelf/v1","data":{"library":{"id":"notes","name":"Notes","type":"notebook"},"revision":"r1","items":[{"id":"abc","libraryId":"notes","type":"notebook","title":"Field Notes","sortTitle":"Field Notes","description":"Ideas","assets":{},"files":[],"media":{"notebook":{"description":"Ideas","coverColor":"#31546f","coverStyle":"linen","bindingStyle":"spiral","pageWidthMm":148,"pageHeightMm":210,"paperStyle":"grid","lineSpacingMm":7,"pageCount":2,"revision":1,"updatedAt":"now"}}}]}}"""))
            val library = com.sblock.cloudshelf.data.local.LibraryEntity("notes", "Notes", "notebook")
            val catalog = CloudShelfApi(server.url("/").toString()).catalog(library)
            assertEquals("#31546f", catalog.notebooks.single().coverColor)
            assertEquals("spiral", catalog.notebooks.single().bindingStyle)
            assertTrue(catalog.files.isEmpty())
        } finally {
            server.shutdown()
        }
    }

    @Test fun pageReadAndSaveUseBearerJsonAndEtags() {
        val server = MockWebServer()
        server.start()
        try {
            val response = """{"apiVersion":"cloudshelf/v1","data":{"notebookId":"abc","pageIndex":0,"revision":2,"updatedAt":"now","ink":{"strokes":[]}}}"""
            server.enqueue(MockResponse().setResponseCode(200).setHeader("ETag", "\"page-r2\"").setBody(response))
            server.enqueue(MockResponse().setResponseCode(200).setHeader("ETag", "\"page-r3\"").setBody(response.replace("\"revision\":2", "\"revision\":3")))
            val api = CloudShelfApi(server.url("/").toString(), token = { "secret" })
            val loaded = api.notebookPage("abc", 0) as NotebookApiResult.Success
            assertEquals("\"page-r2\"", loaded.value.etag)
            assertEquals("Bearer secret", server.takeRequest().getHeader("Authorization"))

            val ink = InkDocument(listOf(InkStroke(id = "stroke", width = 1.5f, points = listOf(InkPoint(12.4f, 31.8f, .65f)))))
            val saved = api.saveNotebookPage("abc", 0, loaded.value.etag, ink) as NotebookApiResult.Success
            assertEquals(3, saved.value.revision)
            server.takeRequest().also { request ->
                assertEquals("PUT", request.method)
                assertEquals("\"page-r2\"", request.getHeader("If-Match"))
                assertEquals("application/json", request.getHeader("Content-Type"))
                val point = JSONObject(request.body.readUtf8()).getJSONArray("strokes").getJSONObject(0).getJSONArray("points").getJSONObject(0)
                assertEquals(.65, point.getDouble("pressure"), .001)
            }
        } finally {
            server.shutdown()
        }
    }

    @Test fun staleSaveReturnsTypedConflict() {
        val server = MockWebServer()
        server.start()
        try {
            server.enqueue(MockResponse().setResponseCode(412).setBody("""{"apiVersion":"cloudshelf/v1","data":{"error":"page revision conflict"}}"""))
            val result = CloudShelfApi(server.url("/").toString()).saveNotebookPage("abc", 0, "\"old\"", InkDocument())
            assertTrue(result is NotebookApiResult.Conflict)
        } finally {
            server.shutdown()
        }
    }
}
