package com.sblock.cloudshelf.widget

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class RecentlyOpenedWidgetUpdateDeviceTest {
    @Test
    fun refreshesEveryInstalledRecentlyOpenedWidget() {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        val manager = AppWidgetManager.getInstance(context)
        val compact = manager.getAppWidgetIds(ComponentName(context, RecentlyOpenedWidgetProvider::class.java))
        val large = manager.getAppWidgetIds(ComponentName(context, RecentlyOpenedLargeWidgetProvider::class.java))
        assumeTrue("No Recently opened widget is installed", compact.isNotEmpty() || large.isNotEmpty())

        RecentlyOpenedWidgetProvider.requestUpdate(context)
        Thread.sleep(10_000)
    }
}
