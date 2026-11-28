package com.sblock.cloudshelf.feature.comics.reader.text

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TextLayerTest {
    private val sha = "d".repeat(64)
    private val layerJson = """
        {"data":{"version":1,"documentSha256":"${sha.uppercase()}","pageCount":2,"pages":[
          {"index":0,"width":532,"height":744,"boxes":[]},
          {"index":1,"width":532,"height":744,"boxes":[
            {"id":"big","bbox":[400,40,500,300],"vertical":true,"text":"規模が違う",
             "tokens":[
               {"surface":"規模","reading":"きぼ","base":"規模","pos":"名詞","unknown":false,
                "ruby":[{"text":"規模","rt":"きぼ"}],"gloss":{"headword":"規模","reading":"きぼ","glosses":["scale; scope"]}},
               {"surface":"が","reading":"が","base":"が","pos":"助詞","unknown":false,"ruby":[{"text":"が"}],"gloss":null},
               {"surface":"違う","reading":"ちがう","base":"違う","pos":"動詞","unknown":false,
                "ruby":[{"text":"違","rt":"ちが"},{"text":"う"}],"gloss":{"headword":"違う","glosses":["to differ"]}}]},
            {"id":"small","bbox":[420,60,470,120],"vertical":true,"text":"ピカ",
             "tokens":[{"surface":"ピカ","reading":"ぴか","base":"ピカ","pos":"名詞","unknown":true,"ruby":[{"text":"ピカ"}],"gloss":null}]}
          ]}]}}
    """.trimIndent()

    @Test fun `parses pages boxes tokens ruby and glosses`() {
        val layer = TextLayer.parse(JSONObject(layerJson))
        assertEquals(sha, layer.documentSha256)
        assertEquals(2, layer.pages.size)
        val page = layer.page(1)!!
        val box = page.boxes.first { it.id == "big" }
        assertTrue(box.vertical)
        assertEquals(listOf("規模", "が", "違う"), box.tokens.map { it.surface })
        assertEquals(listOf(RubySegment("違", "ちが"), RubySegment("う", null)), box.tokens[2].ruby)
        assertEquals("scale; scope", box.tokens[0].gloss?.glosses?.single())
        assertNull(box.tokens[1].gloss)
        assertFalse(box.tokens[1].isContent)
        assertTrue(page.boxes.first { it.id == "small" }.tokens.single().unknown)
    }

    @Test fun `hit test prefers the smallest box under the finger and forgives a margin`() {
        val page = TextLayer.parse(JSONObject(layerJson)).page(1)!!
        assertEquals("small", page.hitTest(445f / 532, 90f / 744)?.id)
        assertEquals("big", page.hitTest(410f / 532, 250f / 744)?.id)
        assertEquals("big", page.hitTest(504f / 532, 250f / 744)?.id) // 4 px outside, inside the margin
        assertNull(page.hitTest(100f / 532, 600f / 744))
        assertNull(TextLayer.parse(JSONObject(layerJson)).page(0)!!.hitTest(.5f, .5f))
    }

    @Test fun `fit hit test undoes zoom about the view centre and pan before mapping`() {
        // Zoomed 2x about the centre of a 1000x1000 view: the page centre stays put, and a tap 100 px right of
        // centre is 50 px right of centre at fit scale, i.e. 50/715 of the drawn width past the middle.
        val centre = FitHitTest.pageFractions(500f, 500f, 1000f, 1000f, 532f, 744f, zoom = 2f)!!
        assertEquals(.5f, centre.first, 1e-3f)
        val right = FitHitTest.pageFractions(600f, 500f, 1000f, 1000f, 532f, 744f, zoom = 2f)!!
        assertEquals(.5f + 50f / 715f, right.first, 1e-3f)
        // Panned fully right (fraction 1) at 2x the content shifts by (2-1)*1000/2 = 500 px, so the view centre
        // now shows what was 250 px left of centre at fit scale.
        val panned = FitHitTest.pageFractions(500f, 500f, 1000f, 1000f, 532f, 744f, zoom = 2f, panXFraction = 1f)!!
        assertEquals(.5f - 250f / 715f, panned.first, 1e-3f)
        // The round trip through viewRect lands the box where the tap hit it.
        val page = TextLayer.parse(JSONObject(layerJson)).page(1)!!
        val box = page.boxes.first { it.id == "small" }
        val rect = FitHitTest.viewRect(box, page, 1000f, 1000f, 532f, 744f, zoom = 2f, panXFraction = 1f, panYFraction = -.5f)!!
        val back = FitHitTest.pageFractions(rect.left, rect.top, 1000f, 1000f, 532f, 744f, zoom = 2f, panXFraction = 1f, panYFraction = -.5f)!!
        assertEquals(box.left / 532f, back.first, 1e-3f)
        assertEquals(box.top / 744f, back.second, 1e-3f)
    }

    @Test fun `reading order runs columns right to left and boxes top to bottom within a column`() {
        fun box(id: String, left: Int, top: Int, right: Int, bottom: Int) =
            TextBox(id, left, top, right, bottom, true, id, listOf(TextToken(id, null, id, "名詞", false, listOf(RubySegment(id, null)), null)))
        val page = TextLayerPage(
            0, 1000, 1000,
            listOf(
                box("leftBottom", 100, 600, 200, 800),
                box("rightTop", 800, 100, 900, 300),
                box("rightBottomShifted", 780, 400, 880, 600), // a little left of the box above, same column
                box("middle", 450, 150, 560, 500),
                box("leftTop", 90, 100, 210, 400),
            ),
        )
        assertEquals(listOf("rightTop", "rightBottomShifted", "middle", "leftTop", "leftBottom"), page.readingOrder.map { page.boxes[it].id })
        assertEquals(3, page.step(page.boxes.indexOfFirst { it.id == "rightBottomShifted" }, 1))
        assertNull(page.step(page.boxes.indexOfFirst { it.id == "leftBottom" }, 1))
        assertNull(page.step(page.boxes.indexOfFirst { it.id == "rightTop" }, -1))
    }

    @Test fun `fit hit test maps view taps through the letterbox to page fractions`() {
        // A 532x744 page fit into a 1000x1000 view is drawn 715 wide, centred with 142.5 px bars.
        val centre = FitHitTest.pageFractions(500f, 500f, 1000f, 1000f, 532f, 744f)!!
        assertEquals(.5f, centre.first, 1e-3f)
        assertEquals(.5f, centre.second, 1e-3f)
        val corner = FitHitTest.pageFractions(142.5f, 0f, 1000f, 1000f, 532f, 744f)!!
        assertEquals(0f, corner.first, 1e-3f)
        assertNull(FitHitTest.pageFractions(50f, 500f, 1000f, 1000f, 532f, 744f))
        assertNull(FitHitTest.pageFractions(10f, 10f, 0f, 1000f, 532f, 744f))
    }
}
