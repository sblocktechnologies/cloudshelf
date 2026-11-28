package com.sblock.cloudshelf.feature.sync

import org.json.JSONObject

internal class GameSaveVersion(record: JSONObject) {
    val record = JSONObject(record.toString())
    val identity = RestoreIdentity.parse(this.record)
    val files: List<CapturedFile>
    init {
        require(record.getString("kind") == "game" && record.getInt("version") == 1)
        val refs = record.getJSONArray("files")
        require(refs.length() in 1..256)
        files = (0 until refs.length()).map { index ->
            val f = refs.getJSONObject(index)
            val path = f.getString("mapping"); val hash = f.getString("sha256"); val size = f.getLong("size")
            val role = SaveRole.entries.single { it.wire == f.getString("role") }
            require(safeSaveMapping(path) && hash.matches(Regex("[a-f0-9]{64}")) && size in 0..(64L shl 20))
            val stateHash = f.optString("stateSha256").takeIf(String::isNotEmpty)
            require(role == SaveRole.THUMBNAIL || stateHash == null)
            CapturedFile(SaveMapping(path, record.getString("slot"), role), hash, size, stateHash)
        }
        require(files.map { it.mapping.path.lowercase(java.util.Locale.ROOT) }.distinct().size == files.size && files.sumOf { it.size } <= 256L shl 20)
        files.filter { it.mapping.role == SaveRole.THUMBNAIL }.forEach { preview ->
            require(preview.size <= 8L shl 20 && files.any { it.mapping.role == SaveRole.STATE && it.hash == preview.stateHash })
        }
    }
    fun select(sourcePath: String, target: SaveMapping, includePreview: Boolean): List<CapturedFile> {
        val source = files.single { it.mapping.path == sourcePath }
        require(source.mapping.role != SaveRole.THUMBNAIL && source.mapping.role == target.role)
        if (target.role != SaveRole.STATE) require(source.mapping.path.substringAfterLast('.').equals(target.path.substringAfterLast('.'), true)) { "Battery, card, and RTC formats cannot be renamed or converted by restore." }
        val result = mutableListOf(source.copy(mapping = target))
        if (includePreview && source.mapping.role == SaveRole.STATE) {
            val previews = files.filter { it.mapping.role == SaveRole.THUMBNAIL && it.stateHash == source.hash }
            require(previews.size <= 1) { "Choose a version with an unambiguous associated preview." }
            previews.singleOrNull()?.let { result += it.copy(mapping = SaveMapping(target.path + ".png", target.slot, SaveRole.THUMBNAIL, target.path)) }
        }
        return result
    }
}

/** Battery, memory card and clock files restore from any device's version of the same game
 * package; a save state (and its screenshot) only from the same build or the same core and version. */
internal fun requireCrossDeviceRestorable(source: SaveCompatibility, local: SaveCompatibility, roles: Collection<SaveRole>) {
    if (roles.none { it == SaveRole.STATE || it == SaveRole.THUMBNAIL }) return
    require(source.stateRestorableInto(local)) {
        "This save state was made by ${saveCoreDescription(source)}. States only load in the same core and version, so it can't be restored here. Its in-game save can be."
    }
}

/** A proposed target comes only from a user-approved local basename and an
 * explicit slot choice. A remote filename is never string-substituted. */
internal fun standardRestoreTarget(basename: String, role: SaveRole, slot: String): SaveMapping {
    require(safeSaveMapping(basename) && '/' !in basename)
    val namespace = sha256(basename.toByteArray()).take(16)
    val (suffix, localSlot) = when (role) {
        SaveRole.STATE -> when (slot) {
            "auto" -> ".state.auto" to "auto"
            "manual" -> ".state" to "manual"
            else -> { require(slot.matches(Regex("[0-9]{1,100}"))); ".state$slot" to "number-$slot" }
        }
        SaveRole.BATTERY -> { require(slot in setOf("srm", "sav")); ".$slot" to "battery-$slot" }
        SaveRole.MEMORY_CARD -> {
            require(safeSaveMapping(slot) && '/' !in slot && slot.substringAfterLast('.') in setOf("srm", "sav", "mcr", "mcd", "mc", "mpk", "ps2")) { "Use an explicitly approved card filename and format." }
            ".$slot" to if (slot in setOf("srm", "sav")) "battery-$slot" else "memory-card-${sha256("saves/$basename.$slot".toByteArray()).take(16)}"
        }
        SaveRole.RTC -> { require(slot == "rtc"); ".rtc" to "rtc" }
        SaveRole.THUMBNAIL -> error("Previews must stay paired with their selected state.")
    }
    val prefix = if (role == SaveRole.STATE) "states" else "saves"
    return SaveMapping("$prefix/$basename$suffix", "$namespace-$localSlot", role).also { require(safeSaveMapping(it.path)) }
}
