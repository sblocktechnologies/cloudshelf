package com.sblock.cloudshelf.data

import com.sblock.cloudshelf.core.model.PackageProvenance
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class PackageRecordParsingTest {
    private fun record(provenance: String) = """{"editionIdentity":"books:abc","format":"BOUND_BOOK","widthMm":139.7,
        "heightMm":215.9,"depthMm":12,"material":"PAPER","provenance":"$provenance","version":1}"""

    @Test fun importToolEstimatesKeepTheirDimensions() {
        val parsed = parsePackageRecord(record("ESTIMATED_FORMAT"))!!

        assertEquals(PackageProvenance.ESTIMATED, parsed.provenance)
        assertEquals(12f, parsed.depthMm)
        assertEquals(215.9f, parsed.heightMm)
    }

    @Test fun knownProvenanceIsKeptAndBrokenRecordsAreDropped() {
        assertEquals(PackageProvenance.VERIFIED_FORMAT, parsePackageRecord(record("verified-format"))!!.provenance)
        assertNull(parsePackageRecord("""{"format":"BOUND_BOOK"}"""))
    }
}
