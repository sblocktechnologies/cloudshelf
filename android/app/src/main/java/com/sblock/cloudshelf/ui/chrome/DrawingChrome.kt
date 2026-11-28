package com.sblock.cloudshelf.ui.chrome

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay

/*
 * The bar on a drawing surface: page notes and the notebook editor.
 *
 * On a page a tap draws, so a tap there cannot bring the bar the way it does in a reader. Instead the bar
 * works like the readers' page number: a quiet band at the foot of the screen, outside the page, shows
 * where you are, and a tap on it brings the bar. The first stroke on the page puts the bar away,
 * as a page turn does in a reader. Nothing on the page itself ever opens chrome, so ink never starts or
 * stops by accident.
 */

/** The band under a drawing page. It is never part of the page, so a tap here never draws. */
@Composable
fun DrawingFootBand(
    label: String,
    color: Color,
    onShowBar: () -> Unit,
    modifier: Modifier = Modifier,
    height: Dp = 37.dp,
) {
    Box(
        modifier.fillMaxWidth().height(height).clickable(onClickLabel = "Show the bar", onClick = onShowBar)
            .semantics(mergeDescendants = true) { contentDescription = "$label. Show the bar" },
        contentAlignment = Alignment.Center,
    ) {
        Text(label, style = MaterialTheme.typography.labelMedium, color = color.copy(alpha = .62f), maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/**
 * The strip above the bar, as in the readers: the time and the place on the left, and on the right the
 * page's quick actions (Undo, and the notebook's page arrows).
 */
@Composable
fun DrawingPlaceStrip(place: String, message: String? = null, actions: @Composable RowScope.() -> Unit) {
    val context = LocalContext.current
    fun now() = android.text.format.DateFormat.getTimeFormat(context).format(java.util.Date())
    var time by remember { mutableStateOf(now()) }
    LaunchedEffect(Unit) {
        while (true) {
            delay(60_000L - (System.currentTimeMillis() % 60_000L))
            time = now()
        }
    }
    Surface(color = MaterialTheme.colorScheme.surfaceContainerLow, contentColor = MaterialTheme.colorScheme.onSurface, modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp, top = 4.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    "$time · $place", style = MaterialTheme.typography.labelMedium, maxLines = 1,
                    overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).padding(end = 8.dp),
                )
                actions()
            }
            if (message != null) Text(
                message, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error,
                modifier = Modifier.padding(end = 12.dp, bottom = 6.dp),
            )
        }
    }
}
