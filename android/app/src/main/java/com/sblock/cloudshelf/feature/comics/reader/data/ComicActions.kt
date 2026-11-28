package com.sblock.cloudshelf.feature.comics.reader.data

import android.content.Context
import com.sblock.cloudshelf.data.local.CloudShelfDatabase
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

class ComicActions(private val context: Context) {
    private val dao = CloudShelfDatabase.get(context).catalogDao()
    private val storage = ComicStorage(context)

    suspend fun download(itemId: String) = withContext(Dispatchers.IO) {
        val files = dao.files(itemId)
        val primary = files.sortedBy { it.ordinal }.firstOrNull { it.role == "primary" } ?: files.firstOrNull()
            ?: error("This comic has no downloadable file")
        require(storage.format(primary) != null) { "This comic format is not supported" }
        if (!dao.queueComicDownload(itemId, files)) error("This comic changed before download started")
        storage.cleanupOrphans(dao.allFiles())
        ComicDownloadWorker.enqueue(context, itemId, primary)
    }

    suspend fun remove(itemId: String) = withContext(Dispatchers.IO) {
        val files = dao.files(itemId)
        val primary = files.sortedBy { it.ordinal }.firstOrNull { it.role == "primary" } ?: files.firstOrNull() ?: return@withContext
        ComicDownloadWorker.cancel(context, itemId)
        if (!dao.clearDownloadedComic(itemId, files, primary.id)) return@withContext
        storage.remove(itemId, primary)
    }
}
