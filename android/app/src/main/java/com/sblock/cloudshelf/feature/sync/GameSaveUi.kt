package com.sblock.cloudshelf.feature.sync

import android.content.Context
import android.text.format.DateUtils
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import org.json.JSONObject
import java.time.Instant

/** What a saved version means to the player, in the order the old panel checked it. */
internal enum class SaveStatus(val label: String) {
    NEEDS_CHOICE("Needs a choice"),
    ON_SERVER("On server"),
    BACKED_UP("Backed up"),
    ON_PHONE("On this phone"),
    WAITING("Waiting to upload"),
}

/** One row of [GameSaveCoordinator.versions], parsed once for display. */
internal class SaveVersionRow(val json: JSONObject, syncEnabled: Boolean) {
    val record: JSONObject = json.getJSONObject("record")
    val operation: String = record.getString("operation")
    val slot: String = record.getString("slot")
    val ack: JSONObject? = json.optJSONObject("ack")
    val needsAttention = json.optBoolean("needsAttention")
    val status = when {
        needsAttention -> SaveStatus.NEEDS_CHOICE
        !json.optBoolean("local") -> SaveStatus.ON_SERVER
        ack != null -> SaveStatus.BACKED_UP
        !syncEnabled -> SaveStatus.ON_PHONE
        else -> SaveStatus.WAITING
    }
    val revision: Long? = ack?.optLong("revision")?.takeIf { it > 0 } ?: json.optLong("revision").takeIf { it > 0 }
    /** Server time when known, else when this phone queued it. */
    val timeMs: Long? = (ack?.optString("created") ?: json.optString("created")).takeIf { !it.isNullOrEmpty() }
        ?.let { runCatching { Instant.parse(it).toEpochMilli() }.getOrNull() }
        ?: json.optLong("queuedAt").takeIf { it > 0 }
    private val refs = record.getJSONArray("files")
    val roles: List<String> = (0 until refs.length()).map { refs.getJSONObject(it).getString("role") }
    val fileName: String? = (0 until refs.length()).map { refs.getJSONObject(it) }
        .firstOrNull { it.getString("role") != SaveRole.THUMBNAIL.wire }?.getString("mapping")?.substringAfterLast('/')
    val slotTitle = saveSlotLabel(slot, roles)
}

internal fun org.json.JSONArray?.strings(): List<String> = if (this == null) emptyList() else (0 until length()).map(::getString)

/** Friendly slot names. Captured slots carry a per-basename prefix, which is not shown. */
internal fun saveSlotLabel(slot: String, roles: List<String> = emptyList()): String {
    if (SaveRole.MEMORY_CARD.wire in roles) return "Memory card"
    val local = slot.replaceFirst(Regex("^[a-f0-9]{16}-"), "")
    return when {
        local == "auto" -> "Auto save state"
        local == "manual" -> "Save state"
        local.startsWith("number-") -> "Save state ${local.removePrefix("number-")}"
        local.startsWith("battery-") -> "In-game save"
        local == "rtc" -> "Clock data"
        local.startsWith("memory-card-") -> "Memory card"
        else -> local
    }
}

internal fun saveRoleLabel(role: SaveRole): String = when (role) {
    SaveRole.STATE -> "Save state"
    SaveRole.BATTERY -> "In-game save"
    SaveRole.MEMORY_CARD -> "Memory card"
    SaveRole.RTC -> "Clock data"
    SaveRole.THUMBNAIL -> "Screenshot"
}

/** Where a version came from, from its record's device ID. Mac app device IDs start with `mac-`. */
internal fun saveDeviceLabel(device: String, ownDevice: String?): String = when {
    device == ownDevice -> "this phone"
    device.startsWith("mac-") -> "a Mac"
    else -> "another device"
}

/** "mgba version 0.11-212-7a12d6d", or "unknown version" when the record has no label. */
internal fun saveCoreDescription(compatibility: SaveCompatibility): String =
    "${compatibility.coreName ?: "an unknown core"} " +
        (compatibility.versionLabel?.removePrefix(LIBRETRO_VERSION_PREFIX)?.let { "version $it" } ?: "of an unknown version")

internal fun formatSaveSize(bytes: Long): String = when {
    bytes < 1024 -> "$bytes B"
    bytes < 1024 * 1024 -> "${(bytes + 512) / 1024} KB"
    else -> "%.1f MB".format(bytes / (1024.0 * 1024.0))
}

internal fun formatSaveTime(context: Context, timeMs: Long?): String =
    timeMs?.let { DateUtils.getRelativeDateTimeString(context, it, DateUtils.MINUTE_IN_MILLIS, DateUtils.WEEK_IN_MILLIS, DateUtils.FORMAT_ABBREV_ALL).toString() }
        ?: "Time unknown"

/** Color roles for status surfaces, so every state reads the same everywhere. */
internal enum class SaveTone { GOOD, ACTIVE, WARN, NEUTRAL }

@Composable
internal fun SaveTone.container(): Color = when (this) {
    SaveTone.GOOD -> MaterialTheme.colorScheme.tertiaryContainer
    SaveTone.ACTIVE -> MaterialTheme.colorScheme.primaryContainer
    SaveTone.WARN -> MaterialTheme.colorScheme.errorContainer
    SaveTone.NEUTRAL -> MaterialTheme.colorScheme.surfaceContainerHighest
}

@Composable
internal fun SaveTone.content(): Color = when (this) {
    SaveTone.GOOD -> MaterialTheme.colorScheme.onTertiaryContainer
    SaveTone.ACTIVE -> MaterialTheme.colorScheme.onPrimaryContainer
    SaveTone.WARN -> MaterialTheme.colorScheme.onErrorContainer
    SaveTone.NEUTRAL -> MaterialTheme.colorScheme.onSurfaceVariant
}

internal val SaveStatus.tone: SaveTone get() = when (this) {
    SaveStatus.NEEDS_CHOICE -> SaveTone.WARN
    SaveStatus.BACKED_UP -> SaveTone.GOOD
    SaveStatus.ON_SERVER -> SaveTone.ACTIVE
    SaveStatus.ON_PHONE, SaveStatus.WAITING -> SaveTone.NEUTRAL
}

@Composable
internal fun SaveIconBadge(icon: ImageVector, tone: SaveTone, size: Int = 44) {
    Box(Modifier.size(size.dp).clip(CircleShape).background(tone.container()), contentAlignment = Alignment.Center) {
        Icon(icon, null, tint = tone.content(), modifier = Modifier.size((size * 0.52f).dp))
    }
}

@Composable
internal fun SaveStatusPill(status: SaveStatus) {
    Surface(color = status.tone.container(), contentColor = status.tone.content(), shape = CircleShape) {
        Text(status.label, style = MaterialTheme.typography.labelMedium, modifier = Modifier.padding(horizontal = 10.dp, vertical = 3.dp))
    }
}

/** A grouped block on the saves screen. */
@Composable
internal fun SaveSection(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Surface(modifier.fillMaxWidth(), shape = RoundedCornerShape(20.dp), color = MaterialTheme.colorScheme.surfaceContainer) {
        Column(Modifier.padding(16.dp).animateContentSize(), verticalArrangement = Arrangement.spacedBy(12.dp), content = content)
    }
}

@Composable
internal fun SaveSectionTitle(text: String, modifier: Modifier = Modifier) {
    Text(text, style = MaterialTheme.typography.titleMedium, modifier = modifier.semantics { heading() })
}

/** A collapsed block for detail most players never need. */
@Composable
internal fun SaveExpandable(title: String, subtitle: String? = null, icon: ImageVector, initiallyOpen: Boolean = false, content: @Composable ColumnScope.() -> Unit) {
    var open by rememberSaveable(title) { mutableStateOf(initiallyOpen) }
    val rotation by animateFloatAsState(if (open) 180f else 0f, label = "expand")
    Surface(Modifier.fillMaxWidth(), shape = RoundedCornerShape(20.dp), color = MaterialTheme.colorScheme.surfaceContainer) {
        Column(Modifier.animateContentSize()) {
            Row(
                Modifier.fillMaxWidth().clickable(role = Role.Button, onClickLabel = if (open) "Collapse" else "Expand") { open = !open }.padding(16.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                Icon(icon, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                Column(Modifier.weight(1f)) {
                    Text(title, style = MaterialTheme.typography.titleMedium)
                    subtitle?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                }
                Icon(Icons.Outlined.ExpandMore, null, Modifier.rotate(rotation), tint = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            AnimatedVisibility(open) {
                Column(Modifier.padding(start = 16.dp, end = 16.dp, bottom = 16.dp), verticalArrangement = Arrangement.spacedBy(12.dp), content = content)
            }
        }
    }
}

/** The result of the last action: success in green, failure in red, never both. */
internal data class SaveNotice(val text: String, val error: Boolean)

@Composable
internal fun SaveNoticeBanner(notice: SaveNotice?, onDismiss: () -> Unit) {
    AnimatedVisibility(notice != null) {
        val value = notice ?: return@AnimatedVisibility
        val tone = if (value.error) SaveTone.WARN else SaveTone.GOOD
        Surface(Modifier.fillMaxWidth(), shape = RoundedCornerShape(16.dp), color = tone.container(), contentColor = tone.content()) {
            Row(Modifier.padding(start = 16.dp, top = 12.dp, bottom = 12.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Icon(if (value.error) Icons.Outlined.ErrorOutline else Icons.Outlined.CheckCircle, null)
                Text(value.text, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
                TextButton(onClick = onDismiss) { Text("OK", color = tone.content(), fontWeight = FontWeight.SemiBold) }
            }
        }
    }
}

/** A question asked before an action. [closure] marks the RetroArch-closed confirmation the save engine requires. */
internal data class SavePrompt(
    val title: String,
    val body: String,
    val confirm: String,
    val destructive: Boolean = false,
    val onConfirm: () -> Unit,
)

internal fun closedPrompt(action: String, onConfirm: () -> Unit) = SavePrompt(
    title = "Is RetroArch closed?",
    body = "In RetroArch, close the content and quit the app. Switching apps or pressing Home isn't enough. $action while a game is running can damage saves.",
    confirm = "It's closed",
    onConfirm = onConfirm,
)

@Composable
internal fun SavePromptDialog(prompt: SavePrompt, dismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = dismiss,
        title = { Text(prompt.title) },
        text = { Text(prompt.body) },
        confirmButton = {
            Button(
                onClick = { dismiss(); prompt.onConfirm() },
                colors = if (prompt.destructive) ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error, contentColor = MaterialTheme.colorScheme.onError) else ButtonDefaults.buttonColors(),
            ) { Text(prompt.confirm) }
        },
        dismissButton = { TextButton(onClick = dismiss) { Text("Cancel") } },
    )
}

/** A label and value on one line, for technical detail. */
@Composable
internal fun SaveDetailLine(label: String, value: String) {
    Column {
        Text(label, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(value, style = MaterialTheme.typography.bodySmall.copy(fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace))
    }
}
