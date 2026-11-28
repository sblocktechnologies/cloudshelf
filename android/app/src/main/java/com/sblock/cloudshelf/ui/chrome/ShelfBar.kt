package com.sblock.cloudshelf.ui.chrome

import android.content.Context
import android.content.Intent
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsIgnoringVisibility
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.MoreHoriz
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.path
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

/*
 * The one bar at the foot of every CloudShelf screen. It always has the same five places, in the same
 * order, so a thumb finds them without looking:
 *
 *   Shelf · the screen's own list (Collections, Contents, Queue) · Search · Display (Activity while browsing) · More
 *
 * A screen that has nothing for a place leaves it empty rather than moving the others along. Shelf is
 * always first and always returns to the shelf. Browse screens keep the bar on screen; readers and
 * players show it on a tap.
 *
 * The bar and its panels take their colours from the app theme, so they look the same on the shelf, in
 * a book and in a comic. The open place is marked by a solid pill behind its icon, not by hue alone, so
 * it also shows in the grey E-ink theme.
 */

/** One place in the bar. [selected] marks the place whose screen or sheet is open. */
class BarAction(
    val label: String,
    val icon: ImageVector,
    val selected: Boolean = false,
    /** What a screen reader says, when the short label alone is not enough. */
    val description: String = label,
    val onClick: () -> Unit,
)

@Composable
fun ShelfBar(
    onShelf: () -> Unit,
    modifier: Modifier = Modifier,
    /** True on the shelf itself, where the first place is lit and does nothing more. */
    onShelfScreen: Boolean = false,
    /** The screen's own list: Collections while browsing, Contents in a book, Queue in the player. */
    place: BarAction? = null,
    onSearch: (() -> Unit)? = null,
    searchSelected: Boolean = false,
    onDisplay: (() -> Unit)? = null,
    displaySelected: Boolean = false,
    displayLabel: String = "Display",
    /** Stands in the fourth place instead of Display on screens whose settings are few: Activity while browsing. */
    fourth: BarAction? = null,
    onMore: (() -> Unit)? = null,
    moreSelected: Boolean = false,
    /** Lets a controller or keyboard land on the first place when the bar appears. */
    shelfFocus: FocusRequester? = null,
    /** False when something below the bar already keeps clear of the gesture area. */
    applyNavigationInset: Boolean = true,
) {
    val contentColor = MaterialTheme.colorScheme.onSurface
    Surface(modifier = modifier.fillMaxWidth(), color = MaterialTheme.colorScheme.surfaceContainerLow, contentColor = contentColor) {
        @OptIn(ExperimentalLayoutApi::class)
        val inset = if (applyNavigationInset) {
            Modifier.windowInsetsPadding(
                WindowInsets.navigationBarsIgnoringVisibility.union(WindowInsets.displayCutout)
                    .only(WindowInsetsSides.Bottom + WindowInsetsSides.Horizontal),
            )
        } else Modifier
        Row(inset.fillMaxWidth().height(BAR_HEIGHT), verticalAlignment = Alignment.CenterVertically) {
            Slot(BarAction("Shelf", ShelfIcon, onShelfScreen, "Shelf", onShelf), contentColor, shelfFocus)
            Slot(place, contentColor)
            Slot(onSearch?.let { BarAction("Search", Icons.Outlined.Search, searchSelected, onClick = it) }, contentColor)
            Slot(fourth ?: onDisplay?.let { BarAction(displayLabel, Icons.Outlined.Tune, displaySelected, onClick = it) }, contentColor)
            Slot(onMore?.let { BarAction("More", Icons.Outlined.MoreHoriz, moreSelected, onClick = it) }, contentColor)
        }
    }
}

@Composable
private fun androidx.compose.foundation.layout.RowScope.Slot(action: BarAction?, content: Color, focus: FocusRequester? = null) {
    if (action == null) {
        Spacer(Modifier.weight(1f))
        return
    }
    val scheme = MaterialTheme.colorScheme
    var modifier = Modifier.weight(1f).fillMaxHeight()
    if (focus != null) modifier = modifier.focusRequester(focus).focusable()
    Column(
        modifier
            .clickable(onClick = action.onClick, role = Role.Tab)
            .semantics(mergeDescendants = true) {
                contentDescription = action.description
                selected = action.selected
                role = Role.Tab
            },
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        // The open place: a solid pill behind the icon, and a heavier label.
        Box(
            Modifier.size(width = 52.dp, height = 28.dp)
                .background(if (action.selected) scheme.primary else Color.Transparent, RoundedCornerShape(14.dp)),
            contentAlignment = Alignment.Center,
        ) {
            Icon(action.icon, null, Modifier.size(22.dp), tint = if (action.selected) scheme.onPrimary else content)
        }
        Text(
            action.label, color = content, style = MaterialTheme.typography.labelSmall, maxLines = 1,
            fontWeight = if (action.selected) FontWeight.Bold else null,
            overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 2.dp),
        )
    }
}

/**
 * A panel that opens directly above the bar: Display settings, the More list. It has a title and its
 * rows, and nothing else. Back, a tap outside, or the same bar place again closes it.
 */
@Composable
fun BarPanel(
    title: String,
    modifier: Modifier = Modifier,
    content: @Composable ColumnScope.() -> Unit,
) {
    Surface(
        modifier = modifier.fillMaxWidth(),
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        contentColor = MaterialTheme.colorScheme.onSurface,
        shape = RoundedCornerShape(topStart = 18.dp, topEnd = 18.dp),
    ) {
        Column(Modifier.fillMaxWidth().padding(top = 14.dp, bottom = 8.dp)) {
            Text(
                title, style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.padding(horizontal = 20.dp).padding(bottom = 8.dp).semantics { contentDescription = "$title panel" },
            )
            content()
        }
    }
}

/** One row of a [BarPanel] list: an icon, what it does, and optionally its current state. */
@Composable
fun BarPanelRow(icon: ImageVector, label: String, value: String? = null, selected: Boolean = false, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = 52.dp).clickable(onClick = onClick, role = Role.Button).padding(horizontal = 20.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        val tint = if (selected) MaterialTheme.colorScheme.primary else androidx.compose.material3.LocalContentColor.current
        Icon(icon, null, Modifier.size(22.dp), tint = tint)
        Text(label, color = tint, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(1f).padding(start = 16.dp))
        if (value != null) {
            Text(value, style = MaterialTheme.typography.bodyMedium, color = androidx.compose.material3.LocalContentColor.current.copy(alpha = .72f))
        }
    }
}

/** The dim layer behind an open [BarPanel]; a tap on it closes the panel. */
@Composable
fun BarScrim(onDismiss: () -> Unit, modifier: Modifier = Modifier) {
    Box(
        modifier.clickable(
            interactionSource = null, indication = null, onClickLabel = "Close", onClick = onDismiss,
        ),
    )
}

val BAR_HEIGHT = 60.dp

/** Three books standing on a shelf. */
val ShelfIcon: ImageVector = ImageVector.Builder("Shelf", 24.dp, 24.dp, 24f, 24f).apply {
    fun stroke(build: androidx.compose.ui.graphics.vector.PathBuilder.() -> Unit) = path(
        stroke = SolidColor(Color.Black), strokeLineWidth = 2f, strokeLineCap = StrokeCap.Round, strokeLineJoin = StrokeJoin.Round,
        pathBuilder = build,
    )
    stroke { moveTo(3f, 20f); lineTo(21f, 20f) }
    stroke { moveTo(6f, 4f); lineTo(6f, 20f) }
    stroke { moveTo(11f, 4f); lineTo(11f, 20f) }
    stroke { moveTo(15f, 7f); lineTo(19f, 20f) }
}.build()

/** Returns to the shelf from another activity (a reader, the video player, a notebook). */
fun Context.openShelf() {
    startActivity(
        Intent().setClassName(this, "com.sblock.cloudshelf.MainActivity")
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(EXTRA_SHOW_SHELF, true),
    )
}

const val EXTRA_SHOW_SHELF = "com.sblock.cloudshelf.SHOW_SHELF"
