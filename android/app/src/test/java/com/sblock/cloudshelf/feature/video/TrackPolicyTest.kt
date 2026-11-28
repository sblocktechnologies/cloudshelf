package com.sblock.cloudshelf.feature.video

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class TrackPolicyTest {
    private fun text(id: String, title: String, lang: String? = "fra", forced: Boolean = false, default: Boolean = false) = VideoTrack(id, "text", title, lang, "ass", forced = forced, default = default)
    private val french = PlaybackLanguages(subtitles = listOf("fr"), understood = listOf("fr"))
    private val audio = VideoTrack("a", "audio", "Original", "jpn", "aac", default = true)
    @Test fun aliasesPreserveScriptRegionAndUnknown() {
        for (alias in listOf("fre", "fra", "fr")) assertEquals("fr", normalizeLanguage(alias))
        assertEquals("de", normalizeLanguage("ger")); assertEquals("zh-hant-tw", normalizeLanguage("chi-Hant-TW"))
        for (unknown in listOf(null, "", "und", "zxx", "mul")) assertNull(normalizeLanguage(unknown))
        assertTrue(languageMatches("zh", "zh-hant-tw")); assertFalse(languageMatches("zh-Hans", "zh-hant"))
        assertTrue(languageMatches("en-US", "en")); assertTrue(languageMatches("fr-CA", "fr"))
        assertFalse(languageMatches("pt-BR", "pt-pt"))
    }
    @Test fun dialogueNeverFallsBackToForcedSignsOrAnotherLanguage() {
        val full = text("full", "Release A Full Subtitles")
        val signs = text("signs", "Signs/Songs", forced = true, default = true)
        assertEquals(full, TrackPolicy.subtitles(listOf(signs, full), audio, french).track)
        assertEquals(full, TrackPolicy.subtitles(listOf(signs, full), audio, french.copy(subtitles = listOf("fr-CA"))).track)
        assertNull(TrackPolicy.subtitles(listOf(signs, text("other", "Full Subtitles", "deu")), audio, french).track)
        assertTrue(TrackPolicy.subtitles(emptyList(), audio, french).notice.contains("No matching dialogue"))
        assertNull(TrackPolicy.subtitles(listOf(text("unknown", "Italian Subs", null)), audio, french).track)
    }
    @Test fun understoodAudioUsesOnlySuitableForcedUnlessAlwaysOrCaptions() {
        val general = text("g", "General")
        val signs = text("s", "Signs", forced = true)
        val understood = audio.copy(rawLanguage = "fre")
        assertEquals(signs, TrackPolicy.subtitles(listOf(general, signs), understood, french).track)
        assertNull(TrackPolicy.subtitles(listOf(signs), understood, french.copy(automaticForced = false)).track)
        assertEquals(general, TrackPolicy.subtitles(listOf(general, signs), understood, french.copy(always = true)).track)
        assertEquals(general, TrackPolicy.subtitles(listOf(general, signs), understood, french.copy(captions = true)).track)
    }
    @Test fun accessibilityAndCommentaryRemainDistinct() {
        val general = text("g", "Release A")
        val sdh = general.copy(id = "sdh", title = "Release A SDH", dispositions = mapOf("hearing_impaired" to 1))
        val commentary = general.copy(id = "comment", dispositions = mapOf("comment" to 1), default = true)
        assertEquals(sdh, TrackPolicy.subtitles(listOf(commentary, general, sdh), audio, french.copy(captions = true)).track)
        assertEquals(general, TrackPolicy.subtitles(listOf(commentary, general, sdh), audio, french).track)
        assertNull(TrackPolicy.manual(sdh.semantic, listOf(general, commentary)))
        assertNull(TrackPolicy.audio(listOf(audio.copy(dispositions = mapOf("comment" to 1))), french).track)
        val description = audio.copy(id = "ad", dispositions = mapOf("visual_impaired" to 1))
        assertEquals(audio, TrackPolicy.audio(listOf(description, audio), french).track)
        assertEquals(description, TrackPolicy.audio(listOf(audio, description), french.copy(audioDescription = true)).track)
    }
    @Test fun manualUsesSemanticsNotIndicesAndKeepsDubAfterCodecChange() {
        val chosen = audio.copy(title = "Dub B", rawLanguage = "eng", codec = "eac3", channels = 6)
        val next = chosen.copy(id = "77", codec = "ac3", sourceIndex = 77)
        assertEquals(next, TrackPolicy.manual(chosen.semantic, listOf(next, chosen.copy(id = "4", title = "Dub A"))))
        assertNull(TrackPolicy.manual(chosen.semantic, listOf(next, next.copy(id = "88"))))
        assertNull(TrackPolicy.manual(chosen.semantic, listOf(next.copy(rawLanguage = null))))
        assertNull(TrackPolicy.manual(chosen.semantic, listOf(next.copy(title = "Dub C"))))
        assertNull(TrackPolicy.manual(chosen.copy(title = "").semantic, listOf(next.copy(title = ""))))
    }
    @Test fun runtimeMappingIsBidirectionallyUniqueAndSourceMissingTagWins() {
        val source = text("text:14", "Italian Subs", null)
        val runtime = source.copy(id = "127", rawLanguage = "eng")
        assertEquals(source, matchRuntimeTrack(runtime, listOf(source), listOf(runtime)))
        assertNull(matchRuntimeTrack(runtime, listOf(source, source.copy(id = "text:15")), listOf(runtime)))
        assertNull(matchRuntimeTrack(runtime, listOf(source), listOf(runtime, runtime.copy(id = "128"))))
        assertNull(matchRuntimeTrack(runtime.copy(title = "Another translation"), listOf(source), listOf(runtime)))
    }
    @Test fun all26ActualInventoriesKeepEveryVariantAndTwoUnknownTags() {
        val episodes = JSONArray(javaClass.getResource("/inventory.json")!!.readText())
        var audioCount = 0; var textCount = 0; var unknownCount = 0
        val languages = mutableSetOf<String>()
        val tracksByEpisode = (0 until episodes.length()).map { episode ->
            val e = episodes.getJSONObject(episode)
            val streams = e.getJSONArray("streams")
            val descriptor = JSONObject().put("fileSha256", e.getString("revision"))
            val audios = JSONArray(); val texts = JSONArray()
            for (i in 0 until streams.length()) {
                val s = streams.getJSONObject(i); val tags = s.optJSONObject("tags") ?: JSONObject(); val flags = s.getJSONObject("disposition")
                val value = JSONObject().put("index", s.getInt("index")).put("codec", s.getString("codec_name"))
                    .put("title", tags.optString("title")).put("rawLanguage", tags.opt("language")).put("languageKnown", true)
                    .put("dispositions", flags).put("default", flags.optInt("default") != 0).put("forced", flags.optInt("forced") != 0)
                    .put("channels", s.optInt("channels")).put("channelLayout", s.optString("channel_layout"))
                if (s.getString("codec_type") == "audio") audios.put(value) else texts.put(value)
            }
            val tracks = TrackJson.inventory(descriptor.put("audioStreams", audios).put("subtitleStreams", texts))
            audioCount += tracks.count { it.kind == "audio" }; textCount += tracks.count { it.kind == "text" }
            unknownCount += tracks.count { it.language == null }; languages += tracks.filter { it.kind == "text" }.mapNotNull { it.language }
            assertEquals(4, tracks.count { it.kind == "audio" })
            assertEquals(if (episode + 1 in setOf(6, 21, 24)) 13 else 14, tracks.count { it.kind == "text" })
            assertEquals(tracks.size, tracks.map { it.id }.distinct().size)
            assertEquals(1, tracks.count { it.forced }); assertEquals(1, tracks.count { it.codec == "hdmv_pgs_subtitle" })
            tracks
        }
        assertEquals(104, audioCount); assertEquals(361, textCount); assertEquals(2, unknownCount); assertEquals(10, languages.size)
        val first = tracksByEpisode.first()
        val netflix = first.single { it.title.contains("Netflix") }
        for (next in tracksByEpisode.drop(1)) assertEquals("English (Netflix Dub)", TrackPolicy.manual(netflix.semantic, next)?.title)
        val full = first.single { it.title == "[Sephirotic] Full Subtitles" }
        for (next in tracksByEpisode) assertEquals(full.title, TrackPolicy.manual(full.semantic, next)?.title)
        val italian = first.single { it.language == "it" }
        assertNull(TrackPolicy.manual(italian.semantic, tracksByEpisode[19]))
    }
    @Test fun legacyConvertedEmbeddedCopiesAreNotNewTracks() {
        val data = JSONObject("""{"fileSha256":"r","subtitleStreams":[{"index":5,"codec":"ass","language":"eng","title":"A"}],"textTracks":[{"fileId":"stream-5","name":"A","url":"https://example.invalid/a.vtt"}]}""")
        val tracks = TrackJson.inventory(data)
        assertEquals(1, tracks.size); assertEquals("ass", tracks.single().codec); assertEquals("", tracks.single().url)
        val absent = TrackJson.inventory(JSONObject("""{"subtitleStreams":[{"index":14,"codec":"ass","title":"Italian Subs"}]}""")).single()
        assertNull(absent.language); assertFalse(absent.languageKnown)
    }
}
