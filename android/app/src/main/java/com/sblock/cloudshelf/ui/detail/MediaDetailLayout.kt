package com.sblock.cloudshelf.ui.detail

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.outlined.BarChart
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.feature.activity.ActivityPeriod
import com.sblock.cloudshelf.feature.activity.activityRange
import com.sblock.cloudshelf.feature.activity.formatActivityDuration
import com.sblock.cloudshelf.feature.activity.sliceSessions
import com.sblock.cloudshelf.ui.collection.MediaShelfCard
import com.sblock.cloudshelf.ui.collection.ShelfPlank
import com.sblock.cloudshelf.ui.collection.ShelfSelectionHost
import com.sblock.cloudshelf.ui.collection.ShelfSelectionState
import com.sblock.cloudshelf.ui.collection.rememberShelfSelection
import com.sblock.cloudshelf.ui.collection.physicalPackageSpec
import com.sblock.cloudshelf.ui.collection.shelfTitle
import java.time.LocalDate
import java.util.Locale

/** One thing a details screen can do: the main button, a quiet icon button, or a row in the More menu. */
class DetailAction(
    val label: String,
    val icon: ImageVector,
    val enabled: Boolean = true,
    /** Removes something. Shown in the error colour in the More menu. */
    val destructive: Boolean = false,
    val onClick: () -> Unit,
)

/** What a download is doing right now: one line under the actions, with a bar when progress is known. */
class DetailStatus(val text: String, val progress: Float? = null, val isError: Boolean = false)

private val BodyMaxWidth = 640.dp
private const val HeroPaneWeight = .44f

/**
 * The one details screen every kind of item uses. From the top: the turning object, the title,
 * one line about it, one main action with a few quiet icon buttons and a More menu, a short
 * summary, a plain list of facts, then the kind's own sections (tracks, episodes, saves),
 * related items and files. A kind supplies data and its sections, never its own layout.
 *
 * A wide or low window puts the object on the left and the same column on the right.
 * The bar at the foot of the screen belongs to MainActivity.
 */
@Composable
fun MediaDetailLayout(
    item: MediaItem,
    onBack: () -> Unit,
    /** Who, when and what, in one line. */
    byline: String?,
    /** The main action. Null when nothing can be started here; say why in [unavailable]. */
    primary: DetailAction?,
    /** Facts that exist for this item, as label and value. Blank values are dropped. */
    facts: List<Pair<String, String>>,
    related: List<MediaItem> = emptyList(),
    onRelated: (MediaItem) -> Unit = {},
    unavailable: String? = null,
    status: DetailStatus? = null,
    /** At most three, each a quiet icon button with its label as the spoken description. */
    secondary: List<DetailAction> = emptyList(),
    /** Rare actions, behind the More button. Activity is added here when [onActivity] is set. */
    more: List<DetailAction> = emptyList(),
    summary: String? = detailSummary(item),
    showFiles: Boolean = true,
    onActivity: (() -> Unit)? = null,
    activityItemIds: Set<String> = setOf(item.id),
    sections: @Composable ColumnScope.() -> Unit = {},
) {
    val app = LocalContext.current.applicationContext as CloudShelfApplication
    val activitySessions by app.activityRepository.sessions.collectAsStateWithLifecycle(initialValue = emptyList())
    val timeFact = remember(activitySessions, activityItemIds) {
        val sessions = activitySessions.filter { it.itemId in activityItemIds }
        val all = sessions.sumOf { it.activeSeconds }
        if (all < 60) null else {
            val week = sliceSessions(sessions, activityRange(ActivityPeriod.WEEK, LocalDate.now())).sumOf { it.seconds }
            "Time spent" to if (week >= 60) "${formatActivityDuration(all)} · ${formatActivityDuration(week)} this week" else formatActivityDuration(all)
        }
    }
    val allFacts = remember(facts, timeFact) { (facts + listOfNotNull(timeFact)).filter { it.second.isNotBlank() } }
    val allMore = if (onActivity == null) more else more + DetailAction("Activity", Icons.Outlined.BarChart, onClick = onActivity)
    val glow = MaterialTheme.colorScheme.primaryContainer
    // A related item follows the same tap rule as every shelf: select, then start or open Details.
    val relatedSelection = rememberShelfSelection(item.id)

    ShelfSelectionHost(relatedSelection, related, onRelated, Modifier.fillMaxSize()) { relatedPrimary, rowHeight ->
    BoxWithConstraints(
        Modifier.fillMaxSize().background(
            Brush.verticalGradient(listOf(MaterialTheme.colorScheme.background, MaterialTheme.colorScheme.surfaceContainerLowest)),
        ),
    ) {
        val compact = maxWidth < 600.dp
        val twoPane = maxWidth >= 840.dp || (maxWidth > maxHeight && maxWidth >= 560.dp)
        val margin = if (compact) 20.dp else 32.dp
        val header: @Composable (Boolean) -> Unit = { centered ->
            DetailHeader(item, byline, primary, unavailable, status, secondary, allMore, centered)
        }
        val body: @Composable ColumnScope.() -> Unit = {
            summary?.takeIf { it.isNotBlank() }?.let { DetailSummary(item.id, it) }
            if (allFacts.isNotEmpty()) DetailSection("Details") { DetailFacts(allFacts) }
            sections()
            if (related.isNotEmpty()) RelatedShelf(related, relatedSelection, relatedPrimary)
            if (showFiles && item.files.isNotEmpty()) FileList(item)
            Spacer(Modifier.height(32.dp + rowHeight))
        }
        val scroll = rememberScrollState()
        if (twoPane) {
            Row(Modifier.fillMaxSize()) {
                DetailHero(item, glow, Modifier.weight(HeroPaneWeight).fillMaxHeight().statusBarsPadding(), yieldVerticalDrags = false)
                Column(
                    Modifier.weight(1f - HeroPaneWeight).fillMaxHeight().verticalScroll(scroll).statusBarsPadding()
                        .padding(start = 8.dp, end = margin, top = 20.dp).widthIn(max = BodyMaxWidth),
                ) {
                    header(false)
                    body()
                }
            }
        } else {
            val heroHeight = (maxHeight * .48f).coerceIn(232.dp, 520.dp)
            Column(Modifier.fillMaxSize().verticalScroll(scroll), horizontalAlignment = Alignment.CenterHorizontally) {
                DetailHero(item, glow, Modifier.fillMaxWidth().height(heroHeight).statusBarsPadding(), yieldVerticalDrags = true)
                Column(Modifier.widthIn(max = BodyMaxWidth).fillMaxWidth().padding(horizontal = margin)) {
                    header(true)
                    body()
                }
            }
        }
        // Once the page scrolls, fade what passes under the status bar and the Back button.
        val scrim = MaterialTheme.colorScheme.background
        val statusBar = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
        Box(
            Modifier.align(Alignment.TopEnd).fillMaxWidth(if (twoPane) 1f - HeroPaneWeight else 1f).height(statusBar + 72.dp)
                .graphicsLayer { alpha = (scroll.value / 96.dp.toPx()).coerceIn(0f, 1f) }
                .background(Brush.verticalGradient(listOf(scrim, scrim.copy(alpha = .86f), Color.Transparent))),
        )
        IconButton(
            onClick = onBack,
            modifier = Modifier.statusBarsPadding().padding(start = if (compact) 8.dp else 16.dp, top = 8.dp)
                .background(MaterialTheme.colorScheme.surface.copy(alpha = .55f), CircleShape),
        ) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back") }
    }
    }
}

/** The stage for the turning object. The whole area takes the drag, so the object has room to turn. */
@Composable
private fun DetailHero(item: MediaItem, glow: Color, modifier: Modifier, yieldVerticalDrags: Boolean) {
    Box(modifier, contentAlignment = Alignment.Center) {
        Box(Modifier.fillMaxSize().background(Brush.radialGradient(listOf(glow.copy(alpha = .30f), Color.Transparent))))
        RotatableCaseArtwork(
            item,
            Modifier.fillMaxSize().padding(top = 12.dp),
            yieldVerticalDrags = yieldVerticalDrags,
        )
    }
}

@Composable
private fun DetailHeader(
    item: MediaItem,
    byline: String?,
    primary: DetailAction?,
    unavailable: String?,
    status: DetailStatus?,
    secondary: List<DetailAction>,
    more: List<DetailAction>,
    centered: Boolean,
) {
    val alignment = if (centered) Alignment.CenterHorizontally else Alignment.Start
    val textAlign = if (centered) TextAlign.Center else TextAlign.Start
    Column(Modifier.fillMaxWidth().padding(top = 4.dp), horizontalAlignment = alignment) {
        Text(
            shelfTitle(item),
            style = MaterialTheme.typography.headlineMedium,
            textAlign = textAlign,
            maxLines = 3,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.semantics { heading() },
        )
        byline?.takeIf { it.isNotBlank() }?.let {
            Text(
                it,
                style = MaterialTheme.typography.bodyLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = textAlign,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(top = 4.dp),
            )
        }
        Row(
            Modifier.padding(top = 20.dp).widthIn(max = 420.dp).fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            if (primary != null) {
                Button(
                    onClick = primary.onClick,
                    enabled = primary.enabled,
                    modifier = Modifier.weight(1f).height(52.dp),
                    shape = CircleShape,
                    contentPadding = PaddingValues(horizontal = 20.dp),
                ) {
                    Icon(primary.icon, null, Modifier.size(22.dp))
                    Text(
                        primary.label,
                        Modifier.padding(start = 8.dp),
                        style = MaterialTheme.typography.titleMedium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            } else {
                Text(
                    unavailable ?: "Nothing to open on this device.",
                    Modifier.weight(1f),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            secondary.take(3).forEach { action -> QuietIconButton(action.icon, action.label, action.enabled, action.onClick) }
            if (more.isNotEmpty()) {
                var open by remember { mutableStateOf(false) }
                Box {
                    QuietIconButton(Icons.Filled.MoreHoriz, "More options", true) { open = true }
                    DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
                        more.forEach { action ->
                            val tint = if (action.destructive) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface
                            DropdownMenuItem(
                                text = { Text(action.label, color = if (action.enabled) tint else Color.Unspecified) },
                                leadingIcon = { Icon(action.icon, null, tint = if (action.enabled) tint else MaterialTheme.colorScheme.onSurface.copy(alpha = .38f)) },
                                enabled = action.enabled,
                                onClick = { open = false; action.onClick() },
                            )
                        }
                    }
                }
            }
        }
        status?.let {
            Column(Modifier.padding(top = 12.dp).widthIn(max = 420.dp).fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    it.text,
                    style = MaterialTheme.typography.labelLarge,
                    color = if (it.isError) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
                )
                it.progress?.let { progress ->
                    LinearProgressIndicator(progress = { progress.coerceIn(0f, 1f) }, modifier = Modifier.fillMaxWidth().height(3.dp))
                }
            }
        }
    }
}

@Composable
private fun QuietIconButton(icon: ImageVector, label: String, enabled: Boolean, onClick: () -> Unit) {
    FilledTonalIconButton(
        onClick = onClick,
        enabled = enabled,
        modifier = Modifier.size(48.dp),
        colors = IconButtonDefaults.filledTonalIconButtonColors(
            containerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
            contentColor = MaterialTheme.colorScheme.onSurface,
        ),
    ) { Icon(icon, label, Modifier.size(22.dp)) }
}

/** A few lines of the description. Read more shows the rest; Show less folds it again. */
@Composable
private fun DetailSummary(itemId: String, text: String) {
    var expanded by rememberSaveable(itemId) { mutableStateOf(false) }
    var overflows by remember(itemId) { mutableStateOf(false) }
    val toggle = Modifier.clickable(enabled = overflows || expanded, role = Role.Button, onClickLabel = if (expanded) "Show less" else "Show more") { expanded = !expanded }
    Column(Modifier.fillMaxWidth().padding(top = 24.dp).then(toggle)) {
        Text(
            text,
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = if (expanded) Int.MAX_VALUE else 4,
            overflow = TextOverflow.Ellipsis,
            onTextLayout = { if (!expanded) overflows = it.hasVisualOverflow },
        )
        if (overflows || expanded) {
            Text(
                if (expanded) "Show less" else "Read more",
                Modifier.padding(top = 6.dp),
                style = MaterialTheme.typography.labelLarge,
                color = MaterialTheme.colorScheme.primary,
            )
        }
    }
}

/** A titled block below the header. Every list on a details screen sits in one of these. */
@Composable
fun ColumnScope.DetailSection(
    title: String,
    trailing: @Composable RowScope.() -> Unit = {},
    content: @Composable ColumnScope.() -> Unit,
) {
    Row(Modifier.fillMaxWidth().padding(top = 28.dp, bottom = 6.dp).heightIn(min = 32.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(
            title,
            Modifier.weight(1f).semantics { heading() },
            style = MaterialTheme.typography.titleMedium,
            color = MaterialTheme.colorScheme.onSurface,
        )
        trailing()
    }
    content()
}

/** Facts as label and value, one per line. */
@Composable
private fun DetailFacts(facts: List<Pair<String, String>>) {
    Column(Modifier.fillMaxWidth()) {
        facts.forEach { (label, value) ->
            Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}.padding(vertical = 6.dp)) {
                Text(label, Modifier.weight(.36f).padding(end = 12.dp), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(metadataPlainText(value), Modifier.weight(.64f), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurface)
            }
        }
    }
}

/**
 * One row of a list on a details screen: a track, an episode or a file. A short lead (a number),
 * a title, an optional second line, and whatever the caller puts at the end.
 */
@Composable
fun DetailListRow(
    title: String,
    modifier: Modifier = Modifier,
    leading: String? = null,
    supporting: String? = null,
    highlighted: Boolean = false,
    enabled: Boolean = true,
    onClickLabel: String? = null,
    onClick: (() -> Unit)? = null,
    trailing: @Composable RowScope.() -> Unit = {},
) {
    val accent = if (highlighted) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface
    Column(modifier.fillMaxWidth()) {
        Row(
            Modifier.fillMaxWidth()
                .then(if (onClick != null) Modifier.clickable(enabled = enabled, role = Role.Button, onClickLabel = onClickLabel, onClick = onClick) else Modifier)
                .heightIn(min = 56.dp).padding(vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (leading != null) {
                Text(
                    leading,
                    Modifier.widthIn(min = 32.dp).padding(end = 8.dp),
                    style = MaterialTheme.typography.bodyMedium,
                    color = if (highlighted) accent else MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Column(Modifier.weight(1f)) {
                Text(title, style = MaterialTheme.typography.bodyLarge, color = if (enabled) accent else accent.copy(alpha = .5f), maxLines = 2, overflow = TextOverflow.Ellipsis)
                supporting?.takeIf { it.isNotBlank() }?.let {
                    Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            trailing()
        }
        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = .5f))
    }
}

/** A quiet label inside a section, such as a season above its episodes. */
@Composable
fun DetailSubheading(text: String) = Text(
    text,
    Modifier.padding(top = 14.dp, bottom = 2.dp).semantics { heading() },
    style = MaterialTheme.typography.labelLarge,
    color = MaterialTheme.colorScheme.onSurfaceVariant,
)

@Composable
private fun ColumnScope.RelatedShelf(related: List<MediaItem>, selection: ShelfSelectionState, onPrimary: (MediaItem) -> Unit) {
    DetailSection("More from this collection") {
        Box(Modifier.fillMaxWidth().height(126.dp)) {
            ShelfPlank(Modifier.align(Alignment.BottomCenter).fillMaxWidth())
            LazyRow(Modifier.testTag("related-shelf"), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                items(related, key = { it.id }) { relatedItem ->
                    MediaShelfCard(
                        relatedItem, { selection.tap(RELATED_SHELF, relatedItem, onPrimary) }, Modifier.width(70.dp), showTitle = false,
                        selected = selection.isSelected(RELATED_SHELF, relatedItem),
                        onFocused = { selection.select(RELATED_SHELF, relatedItem.id) },
                    )
                }
            }
        }
    }
}

private const val RELATED_SHELF = "related"

/** The item's files, folded until asked for. */
@Composable
private fun ColumnScope.FileList(item: MediaItem) {
    var expanded by rememberSaveable(item.id) { mutableStateOf(false) }
    val total = item.files.sumOf { it.size }
    Row(
        Modifier.fillMaxWidth().padding(top = 20.dp)
            .clickable(role = Role.Button, onClickLabel = if (expanded) "Hide files" else "Show files") { expanded = !expanded }
            .heightIn(min = 48.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text("Files", Modifier.semantics { heading() }, style = MaterialTheme.typography.titleMedium)
        Text(
            "${item.files.size} · ${formatBytes(total)}",
            Modifier.weight(1f).padding(start = 12.dp),
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Icon(if (expanded) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
    if (expanded) item.files.forEach { file ->
        DetailListRow(
            title = file.name,
            supporting = file.role.replace('-', ' ').replaceFirstChar { it.uppercase() },
        ) {
            Text(formatBytes(file.size), Modifier.padding(start = 12.dp), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

/** The text under the actions: the long description when there is one, led by the short summary if it says something else. */
fun detailSummary(item: MediaItem): String? {
    val summary = item.summary?.takeIf { it.isNotBlank() }?.let(::metadataPlainText)
    val description = item.description?.takeIf { it.isNotBlank() }?.let(::metadataPlainText)
    return when {
        description == null -> summary
        summary == null || description.contains(summary.trimEnd('.', '…', ' ').take(60)) -> description
        else -> "${summary.trimEnd()}\n$description"
    }
}

internal fun physicalDepthRatio(item: MediaItem): Float = physicalPackageSpec(item).depthRatio

fun languageDisplayName(code: String): String = when (code.lowercase()) {
    "ja", "ja-jp" -> "日本語"
    "en", "en-us", "en-gb" -> "English"
    else -> Locale.forLanguageTag(code).getDisplayName(Locale.ENGLISH).ifBlank { code }
}

/** Subject lists from publishers run long and repeat themselves. Keep the first few plain ones. */
fun displayGenres(genres: List<String>): String? =
    genres.map { it.trim() }.filter { it.isNotEmpty() && "--" !in it }.distinct().take(4).joinToString(", ").ifBlank { null }

/** Size of a file or a set of files, in the largest unit that fits. */
fun formatBytes(bytes: Long): String = when {
    bytes >= 1_073_741_824 -> "%.1f GB".format(bytes / 1_073_741_824.0)
    bytes >= 1_048_576 -> "%.1f MB".format(bytes / 1_048_576.0)
    bytes >= 1024 -> "%.0f KB".format(bytes / 1024.0)
    else -> "$bytes B"
}

/** "On this device" as a fact, or null when nothing is stored. */
fun storedFact(item: MediaItem, complete: Boolean = item.isCached): Pair<String, String>? = when {
    complete -> "Stored" to "On this device"
    item.files.any { !it.localUri.isNullOrBlank() } -> "Stored" to "Partly on this device"
    else -> null
}

/** Total size of an item's files as a fact, or null when it has none. */
fun sizeFact(item: MediaItem): Pair<String, String>? =
    item.files.sumOf { it.size }.takeIf { it > 0 }?.let { "Size" to formatBytes(it) }
