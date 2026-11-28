package com.sblock.cloudshelf.feature.sync

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.data.local.CloudShelfDatabase
import com.sblock.cloudshelf.feature.comics.reader.ReaderCheckpoint
import com.sblock.cloudshelf.feature.comics.reader.ReaderMode
import com.sblock.cloudshelf.feature.comics.reader.data.ReaderProgressStore
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.util.UUID

@RunWith(AndroidJUnit4::class)
class ReaderProgressSyncAdapterTest {
    @Test fun adapterReceivesBackwardPageAndOriginalStoreRestoresIt() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val preferences = context.getSharedPreferences("reader-fixture-${UUID.randomUUID()}", Context.MODE_PRIVATE)
        val db = Room.inMemoryDatabaseBuilder(context, CloudShelfDatabase::class.java).build()
        try {
            val writes = mutableListOf<ReaderCheckpoint>()
            val store = ReaderProgressStore(db.readerProgressDao(), preferences, onSave = { writes.add(it) })
            val hash = "a".repeat(64)
            store.save(ReaderCheckpoint("item", hash, 1, 9, 0.0, ReaderMode.PAGE, null, 10))
            store.save(ReaderCheckpoint("item", hash, 1, 2, 0.25, ReaderMode.PAGE, null, 11))
            val restored = store.restore("item", hash, 20, 1, "ltr")
            assertEquals(listOf(9, 2), writes.map { it.pageIndex })
            assertEquals(2, restored.pageIndex)
            assertEquals(2, db.readerProgressDao().progress("item", hash)!!.pageIndex)
        } finally { db.close(); preferences.edit().clear().commit() }
    }
}
