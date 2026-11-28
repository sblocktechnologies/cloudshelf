package com.sblock.cloudshelf.data.api

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.sblock.cloudshelf.CloudShelfApplication
import coil.request.ImageRequest
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Test

class AuthenticatedArtworkRequestTest {
    @Test fun coilAddsBearerTokenForConfiguredCloudShelfOrigin() = runBlocking {
        val server = MockWebServer()
        server.start()
        try {
            val app = ApplicationProvider.getApplicationContext<CloudShelfApplication>()
            app.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE)
                .edit()
                .putString("server_url", server.url("/").toString())
                .putString("access_token", "art-secret")
                .commit()
            server.enqueue(MockResponse().setResponseCode(404))

            app.newImageLoader().execute(ImageRequest.Builder(app).data(server.url("/api/v1/notebooks/abc/cover").toString()).build())

            assertEquals("Bearer art-secret", server.takeRequest().getHeader("Authorization"))
        } finally {
            server.shutdown()
        }
    }
}
