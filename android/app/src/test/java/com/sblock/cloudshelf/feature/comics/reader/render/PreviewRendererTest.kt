package com.sblock.cloudshelf.feature.comics.reader.render

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class PreviewRendererTest {
    @Test fun `preview stays within one point five viewport target`() {
        val sample = PreviewRenderer.previewSampleSize(8000, 12000, 1080, 1920)
        assertEquals(8, sample)
        assertTrue(8000 / sample <= 1080 * 1.5)
        assertTrue(12000 / sample <= 1920 * 1.5)
    }

    @Test fun `byte budget increases sampling for huge viewport`() {
        val budget = 32L * 1024 * 1024
        val sample = PreviewRenderer.previewSampleSize(20_000, 20_000, 8_000, 8_000, budget)
        val decodedBytes = 20_000L / sample * (20_000L / sample) * 4
        assertTrue(decodedBytes <= budget)
    }

    @Test fun `small source is not upscaled or unnecessarily sampled`() {
        assertEquals(1, PreviewRenderer.previewSampleSize(800, 1200, 1080, 1920))
    }
}
