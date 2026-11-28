package com.sblock.cloudshelf.widget

import android.widget.FrameLayout
import android.widget.RemoteViews
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.R
import org.junit.Assert.assertNotNull
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class RecentlyOpenedWidgetLayoutTest {
    private val context get() = InstrumentationRegistry.getInstrumentation().targetContext

    @Test fun compactRemoteViewsLayoutInflates() {
        val view = RemoteViews(context.packageName, R.layout.widget_recently_opened)
            .apply(context, FrameLayout(context))

        assertNotNull(view.findViewById<android.view.View>(R.id.open_cloudshelf))
        assertNotNull(view.findViewById<android.view.View>(R.id.recent_item_5))
    }

    @Test fun shelfRemoteViewsLayoutInflates() {
        val view = RemoteViews(context.packageName, R.layout.widget_recently_opened_large)
            .apply(context, FrameLayout(context))

        assertNotNull(view.findViewById<android.view.View>(R.id.large_open_cloudshelf))
        assertNotNull(view.findViewById<android.view.View>(R.id.large_recent_image_5))
    }
}
