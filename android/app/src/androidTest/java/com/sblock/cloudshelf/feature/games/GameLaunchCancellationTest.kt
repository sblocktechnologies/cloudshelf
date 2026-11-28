package com.sblock.cloudshelf.feature.games

import android.os.OperationCanceledException
import androidx.test.ext.junit.runners.AndroidJUnit4
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

@RunWith(AndroidJUnit4::class)
class GameLaunchCancellationTest {
    @Test fun preparationTimeoutCancelsBlockingAndroidOperation() = runBlocking {
        val opened = CountDownLatch(1)
        val cancellationObserved = CountDownLatch(1)

        val result = prepareGameLaunch(timeoutMs = 250) {
            runCancellationAwareAndroidOperation { signal ->
                signal.setOnCancelListener { cancellationObserved.countDown() }
                opened.countDown()
                if (!cancellationObserved.await(5, TimeUnit.SECONDS)) {
                    error("CancellationSignal was not cancelled")
                }
                throw OperationCanceledException()
            }
        }

        assertTrue(opened.await(1, TimeUnit.SECONDS))
        assertTrue(cancellationObserved.await(1, TimeUnit.SECONDS))
        assertEquals(
            "Checking the downloaded game timed out. Confirm the storage folder is available and try again.",
            result.exceptionOrNull()?.message,
        )
    }
}
