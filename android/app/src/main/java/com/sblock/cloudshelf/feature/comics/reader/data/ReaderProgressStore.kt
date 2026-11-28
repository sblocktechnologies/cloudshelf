package com.sblock.cloudshelf.feature.comics.reader.data

import android.content.SharedPreferences
import com.sblock.cloudshelf.data.local.ReaderProgressDao
import com.sblock.cloudshelf.data.local.ReaderProgressEntity
import com.sblock.cloudshelf.feature.comics.reader.ReaderCheckpoint
import com.sblock.cloudshelf.feature.comics.reader.ReaderMode
import com.sblock.cloudshelf.feature.comics.reader.ReaderReducer
import com.sblock.cloudshelf.feature.comics.reader.ReaderState
import com.sblock.cloudshelf.feature.comics.reader.ReadingDirection
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

class ReaderProgressStore(
    private val dao: ReaderProgressDao,
    private val preferences: SharedPreferences,
    private val onSave: (ReaderCheckpoint) -> Unit = {},
    private val onRestore: (String, String, Int) -> ReaderCheckpoint? = { _, _, _ -> null },
    /** The preference holding the layout a new document opens in. Books and comics keep separate ones. */
    private val defaultModeKey: () -> String = { ReaderLayoutSettings.MODE_KEY },
) {
    suspend fun restore(itemId: String, sha256: String, pageCount: Int, manifestVersion: Int, metadataDirection: String?): ReaderState = withContext(Dispatchers.IO) {
        val exact = onRestore(itemId, sha256, manifestVersion) ?: dao.progress(itemId, sha256)?.toCheckpoint()
        val latest = dao.latest(itemId)?.toCheckpoint()
        val defaultMode = preferences.getString(defaultModeKey(), null)
            .let(ReaderMode::parse) ?: ReaderMode.PAGE
        val direction = if (metadataDirection.equals("rtl", true)) ReadingDirection.RTL else ReadingDirection.LTR
        val state = ReaderReducer.restore(itemId, sha256, pageCount, defaultMode, direction, exact, latest, manifestVersion)
        if (exact == null || exact.manifestVersion != manifestVersion) save(state.checkpoint(System.currentTimeMillis()))
        state
    }

    suspend fun save(checkpoint: ReaderCheckpoint) = withContext(Dispatchers.IO + kotlinx.coroutines.NonCancellable) {
        onSave(checkpoint)
        dao.put(
            ReaderProgressEntity(
                checkpoint.itemId, checkpoint.fileSha256, checkpoint.manifestVersion, checkpoint.pageIndex,
                checkpoint.withinPageFraction, checkpoint.mode.name, checkpoint.directionOverride?.name, checkpoint.updatedAt,
            ),
        )
    }

    private fun ReaderProgressEntity.toCheckpoint(): ReaderCheckpoint? {
        val readerMode = ReaderMode.parse(mode) ?: return null
        val direction = directionOverride?.let { runCatching { ReadingDirection.valueOf(it) }.getOrNull() }
        return ReaderCheckpoint(itemId, fileSha256, manifestVersion, pageIndex, withinPageFraction, readerMode, direction, updatedAt)
    }
}
