package com.sblock.cloudshelf.data.local

import androidx.room.testing.MigrationTestHelper
import androidx.sqlite.db.framework.FrameworkSQLiteOpenHelperFactory
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class CloudShelfDatabaseMigrationTest {
    @get:Rule
    val helper = MigrationTestHelper(
        InstrumentationRegistry.getInstrumentation(),
        CloudShelfDatabase::class.java,
        emptyList(),
        FrameworkSQLiteOpenHelperFactory(),
    )

    @Test fun migration1To2To3To4To5PreservesCatalogGameAndLegacyArchiveUri() {
        helper.createDatabase(DB_NAME, 1).apply {
            execSQL("INSERT INTO libraries (id,name,type) VALUES ('games','Games','game')")
            execSQL("INSERT INTO media_items (id,libraryId,type,title,sortTitle,summary,description,series,number,downloadState,downloadProgress,downloadError) VALUES ('game','games','game','Game','Game',NULL,NULL,NULL,NULL,'CACHED',1.0,NULL)")
            execSQL("INSERT INTO media_files (id,itemId,role,ordinal,relativePath,name,mediaType,size,sha256,contentUrl,localUri) VALUES ('disc','game','primary',0,'game.bin','game.bin','application/octet-stream',42,'abc','https://example.test/game','file:///legacy/game.bin')")
            execSQL("INSERT INTO game_details (itemId,platformId,platformName,launchType,contentFileId,suggestedCore) VALUES ('game','psx','PlayStation','retroarch','disc','core')")
            close()
        }

        helper.runMigrationsAndValidate(
            DB_NAME,
            5,
            true,
            CloudShelfDatabase.MIGRATION_1_2,
            CloudShelfDatabase.MIGRATION_2_3,
            CloudShelfDatabase.MIGRATION_3_4,
            CloudShelfDatabase.MIGRATION_4_5,
        ).apply {
            query("SELECT downloadState FROM media_items WHERE id='game'").use {
                it.moveToFirst()
                assertEquals("CACHED", it.getString(0))
            }
            query("SELECT localUri FROM media_files WHERE id='disc'").use {
                it.moveToFirst()
                assertEquals("file:///legacy/game.bin", it.getString(0))
            }
            query("SELECT contentFileId FROM game_details WHERE itemId='game'").use {
                it.moveToFirst()
                assertEquals("disc", it.getString(0))
            }
            close()
        }
    }

    @Test fun migration2To5CreatesProgressWithoutCatalogForeignKey() {
        helper.createDatabase(DB_NAME, 2).close()

        helper.runMigrationsAndValidate(DB_NAME, 5, true, CloudShelfDatabase.MIGRATION_2_3, CloudShelfDatabase.MIGRATION_3_4, CloudShelfDatabase.MIGRATION_4_5).apply {
            execSQL("INSERT INTO reader_progress (itemId,fileSha256,manifestVersion,pageIndex,withinPageFraction,mode,directionOverride,updatedAt) VALUES ('missing-item','sha',1,4,0.25,'MANGA','RTL',123)")
            query("SELECT pageIndex, mode FROM reader_progress WHERE itemId='missing-item'").use {
                it.moveToFirst()
                assertEquals(4, it.getInt(0))
                assertEquals("MANGA", it.getString(1))
            }
            query("PRAGMA foreign_key_list('reader_progress')").use { assertFalse(it.moveToFirst()) }
            close()
        }
    }

    @Test fun migration3To4AddsContentLanguageMetadata() {
        helper.createDatabase(DB_NAME, 3).close()

        helper.runMigrationsAndValidate(DB_NAME, 4, true, CloudShelfDatabase.MIGRATION_3_4).apply {
            query("PRAGMA table_info('game_details')").use { rows ->
                val names = buildSet { while (rows.moveToNext()) add(rows.getString(1)) }
                assertTrue(names.contains("language"))
            }
            query("PRAGMA table_info('comic_details')").use { rows ->
                val names = buildSet { while (rows.moveToNext()) add(rows.getString(1)) }
                assertTrue(names.contains("language"))
            }
            close()
        }
    }

    @Test fun migration4To5AddsNotebookCatalogAndDraftTables() {
        helper.createDatabase(DB_NAME, 4).apply {
            execSQL("INSERT INTO libraries (id,name,type) VALUES ('notes','Notes','notebook')")
            execSQL("INSERT INTO media_items (id,libraryId,type,title,sortTitle,summary,description,series,number,downloadState,downloadProgress,downloadError) VALUES ('note','notes','notebook','Field Notes','Field Notes',NULL,NULL,NULL,NULL,'REMOTE',0.0,NULL)")
            close()
        }
        helper.runMigrationsAndValidate(DB_NAME, 5, true, CloudShelfDatabase.MIGRATION_4_5).apply {
            execSQL("INSERT INTO notebook_details (itemId,description,coverColor,coverStyle,bindingStyle,pageWidthMm,pageHeightMm,paperStyle,lineSpacingMm,pageCount,revision,updatedAt) VALUES ('note','Ideas','#31546f','linen','spiral',148,210,'grid',7,2,1,'now')")
            execSQL("INSERT INTO notebook_page_drafts (notebookId,pageIndex,pageJson,serverRevision,serverEtag,dirty,updatedAt) VALUES ('note',0,'{\"strokes\":[]}',1,'etag',1,123)")
            query("SELECT coverColor, pageCount FROM notebook_details WHERE itemId='note'").use {
                it.moveToFirst(); assertEquals("#31546f", it.getString(0)); assertEquals(2, it.getInt(1))
            }
            query("SELECT dirty FROM notebook_page_drafts WHERE notebookId='note' AND pageIndex=0").use {
                it.moveToFirst(); assertEquals(1, it.getInt(0))
            }
            close()
        }
    }

    @Test fun migration5To6AddsDedicatedMusicMetadata() {
        helper.createDatabase(DB_NAME, 5).apply {
            execSQL("INSERT INTO libraries (id,name,type) VALUES ('music','Music','music')")
            execSQL("INSERT INTO media_items (id,libraryId,type,title,sortTitle,summary,description,series,number,downloadState,downloadProgress,downloadError) VALUES ('track','music','music','Track','Track',NULL,NULL,NULL,NULL,'REMOTE',0.0,NULL)")
            close()
        }
        helper.runMigrationsAndValidate(DB_NAME, 6, true, CloudShelfDatabase.MIGRATION_5_6).apply {
            execSQL("INSERT INTO music_details (itemId,artist,artistSort,artistId,album,albumSort,albumId,albumArtist,trackNumber,trackTotal,discNumber,discTotal,year,date,genres,durationSeconds,codec) VALUES ('track','Artist',NULL,'artist-id','Album',NULL,'album-id','Artist',3,12,NULL,NULL,2024,'2024','Rock',187.5,'mp3')")
            query("SELECT artistId, albumId, durationSeconds FROM music_details WHERE itemId='track'").use {
                it.moveToFirst()
                assertEquals("artist-id", it.getString(0))
                assertEquals("album-id", it.getString(1))
                assertEquals(187.5, it.getDouble(2), 0.001)
            }
            close()
        }
    }

    @Test fun migration6To7AddsServerBackedMusicStateWithoutDroppingCatalog() {
        helper.createDatabase(DB_NAME, 6).apply {
            execSQL("INSERT INTO libraries (id,name,type) VALUES ('music','Music','music')")
            execSQL("INSERT INTO media_items (id,libraryId,type,title,sortTitle,summary,description,series,number,downloadState,downloadProgress,downloadError) VALUES ('track','music','music','Track','Track',NULL,NULL,NULL,NULL,'CACHED',1.0,NULL)")
            close()
        }
        helper.runMigrationsAndValidate(DB_NAME, 7, true, CloudShelfDatabase.MIGRATION_6_7).apply {
            execSQL("INSERT INTO music_favorites (trackId) VALUES ('track')")
            execSQL("INSERT INTO music_playlists (id,name,createdAt,updatedAt) VALUES ('playlist','Saved','now','now')")
            execSQL("INSERT INTO music_playlist_tracks (playlistId,trackId,position) VALUES ('playlist','track',0)")
            execSQL("INSERT INTO music_play_history (id,trackId,playedAt) VALUES (1,'track','now')")
            query("SELECT count(*) FROM music_playlist_tracks").use { it.moveToFirst(); assertEquals(1, it.getInt(0)) }
            query("SELECT downloadState FROM media_items WHERE id='track'").use { it.moveToFirst(); assertEquals("CACHED", it.getString(0)) }
            close()
        }
    }

    @Test fun migration7To8AddsVideoMetadataAndWatchStateWithoutDroppingCatalog() {
        helper.createDatabase(DB_NAME, 7).apply {
            execSQL("INSERT INTO libraries (id,name,type) VALUES ('anime','Anime','anime')")
            execSQL("INSERT INTO media_items (id,libraryId,type,title,sortTitle,summary,description,series,number,downloadState,downloadProgress,downloadError) VALUES ('episode','anime','anime','Episode 1','Series 1',NULL,NULL,'Series',1,'REMOTE',0.0,NULL)")
            close()
        }
        helper.runMigrationsAndValidate(DB_NAME, 8, true, CloudShelfDatabase.MIGRATION_7_8).apply {
            execSQL("INSERT INTO anime_details (itemId,kind,series,seriesId,season,seasonId,episode,episodeEnd,episodeTitle,year,durationSeconds,container,videoCodec,audioLanguages,subtitleLanguages) VALUES ('episode','episode','Series','series-id',1,'season-id',1,NULL,'Pilot',2024,1400.0,'matroska','hevc','jpn','eng')")
            execSQL("INSERT INTO video_watch_state (itemId,fileSha256,positionSeconds,durationSeconds,completed,revision,updatedAt,dirty) VALUES ('episode','sha',120.0,1400.0,0,1,'now',1)")
            query("SELECT seriesId, episode FROM anime_details WHERE itemId='episode'").use { it.moveToFirst(); assertEquals("series-id", it.getString(0)); assertEquals(1, it.getInt(1)) }
            query("SELECT positionSeconds, dirty FROM video_watch_state WHERE itemId='episode'").use { it.moveToFirst(); assertEquals(120.0, it.getDouble(0), .001); assertEquals(1, it.getInt(1)) }
            close()
        }
    }

    @Test fun migration9To10AddsActivityWithoutCatalogForeignKey() {
        helper.createDatabase(DB_NAME, 9).close()
        helper.runMigrationsAndValidate(DB_NAME, 10, true, CloudShelfDatabase.MIGRATION_9_10).apply {
            execSQL("INSERT INTO activity_sessions (id,itemId,itemTitle,itemCoverUrl,kind,startedAt,endedAt,timezoneOffsetMinutes,activeSeconds,source,deviceId,note,createdAt,updatedAt,deletedAt,revision,dirty) VALUES ('session','removed-item','Old title',NULL,'read',1000,61000,0,60,'manual','device','',1000,61000,NULL,0,1)")
            query("SELECT itemTitle,activeSeconds,dirty FROM activity_sessions WHERE id='session'").use {
                it.moveToFirst(); assertEquals("Old title", it.getString(0)); assertEquals(60, it.getLong(1)); assertEquals(1, it.getInt(2))
            }
            query("PRAGMA foreign_key_list('activity_sessions')").use { assertFalse(it.moveToFirst()) }
            close()
        }
    }

    @Test fun migration10To11AddsBookPageCountAndKeepsBookDetails() {
        helper.createDatabase(DB_NAME, 10).apply {
            execSQL("INSERT INTO libraries (id,name,type) VALUES ('books','Books','book')")
            execSQL("INSERT INTO media_items (id,libraryId,type,title,sortTitle,summary,description,series,number,downloadState,downloadProgress,downloadError) VALUES ('book','books','book','Book','Book',NULL,NULL,NULL,NULL,'REMOTE',0.0,NULL)")
            execSQL("INSERT INTO book_details (itemId,author,series,number,publisher,published,language,isbn,genres) VALUES ('book','Author',NULL,NULL,NULL,NULL,'en',NULL,'')")
            close()
        }
        helper.runMigrationsAndValidate(DB_NAME, 11, true, CloudShelfDatabase.MIGRATION_10_11).apply {
            query("SELECT author, pageCount FROM book_details WHERE itemId='book'").use {
                it.moveToFirst(); assertEquals("Author", it.getString(0)); assertTrue(it.isNull(1))
            }
            execSQL("UPDATE book_details SET pageCount=412 WHERE itemId='book'")
            query("SELECT pageCount FROM book_details WHERE itemId='book'").use { it.moveToFirst(); assertEquals(412, it.getInt(0)) }
            close()
        }
    }

    @Test fun migration11To12AddsPlaylistMutationsAndKeepsPlaylists() {
        helper.createDatabase(DB_NAME, 11).apply {
            execSQL("INSERT INTO music_playlists (id,name,createdAt,updatedAt) VALUES ('p1','Drive','2026-10-01T00:00:00Z','2026-10-01T00:00:00Z')")
            close()
        }
        helper.runMigrationsAndValidate(DB_NAME, 12, true, CloudShelfDatabase.MIGRATION_11_12).apply {
            query("SELECT name FROM music_playlists WHERE id='p1'").use { it.moveToFirst(); assertEquals("Drive", it.getString(0)) }
            execSQL("INSERT INTO music_playlist_mutations (kind,playlistId,name,trackIdsJson,createdAt) VALUES ('rename','p1','Road',NULL,5)")
            query("SELECT kind, playlistId, name FROM music_playlist_mutations").use {
                it.moveToFirst(); assertEquals("rename", it.getString(0)); assertEquals("p1", it.getString(1)); assertEquals("Road", it.getString(2))
            }
            close()
        }
    }

    @Test fun migration12To13AddsItemAddedAtAndKeepsCatalog() {
        helper.createDatabase(DB_NAME, 12).apply {
            execSQL("INSERT INTO libraries (id,name,type) VALUES ('books','Books','book')")
            execSQL("INSERT INTO media_items (id,libraryId,type,title,sortTitle,summary,description,series,number,downloadState,downloadProgress,downloadError,packageJson) VALUES ('book','books','book','Book','Book',NULL,NULL,NULL,NULL,'CACHED',1.0,NULL,NULL)")
            close()
        }
        helper.runMigrationsAndValidate(DB_NAME, 13, true, CloudShelfDatabase.MIGRATION_12_13).apply {
            query("SELECT title, downloadState, addedAt FROM media_items WHERE id='book'").use {
                it.moveToFirst(); assertEquals("Book", it.getString(0)); assertEquals("CACHED", it.getString(1)); assertTrue(it.isNull(2))
            }
            execSQL("UPDATE media_items SET addedAt=1761200000000 WHERE id='book'")
            query("SELECT addedAt FROM media_items WHERE id='book'").use { it.moveToFirst(); assertEquals(1761200000000, it.getLong(0)) }
            close()
        }
    }

    companion object { private const val DB_NAME = "migration-test" }
}
