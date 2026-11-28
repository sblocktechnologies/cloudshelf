package com.sblock.cloudshelf.feature.activity

import android.Manifest
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.BarChart
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.Pause
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Stop
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TimePicker
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.material3.rememberTimePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.data.ActivityKind
import com.sblock.cloudshelf.data.ActivitySource
import com.sblock.cloudshelf.data.toActivityKind
import com.sblock.cloudshelf.data.local.ActivitySessionEntity
import com.sblock.cloudshelf.ui.artwork.ArtworkImage
import com.sblock.cloudshelf.ui.theme.CloudShelfTokens
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.launch

private val ReadColor = Color(0xFF70B7FF)
private val PlayColor = Color(0xFFA78BFA)
private val WatchColor = Color(0xFF55C8BD)
private val ListenColor = Color(0xFFF2B763)
private val CreateColor = Color(0xFF71D3A7)

@Composable
fun rememberTimerPermissionAction(): ((() -> Unit) -> Unit) {
    val context = LocalContext.current
    var pending by remember { mutableStateOf<(() -> Unit)?>(null) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        pending?.invoke()
        pending = null
    }
    return remember(context, launcher) {
        { action ->
            if (Build.VERSION.SDK_INT >= 33 && context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
                pending = action
                launcher.launch(Manifest.permission.POST_NOTIFICATIONS)
            } else action()
        }
    }
}

private fun kindColor(kind: ActivityKind) = when (kind) {
    ActivityKind.READ -> ReadColor
    ActivityKind.PLAY -> PlayColor
    ActivityKind.WATCH -> WatchColor
    ActivityKind.LISTEN -> ListenColor
    ActivityKind.CREATE -> CreateColor
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun ActivityOverviewScreen(
    sessions: List<ActivitySessionEntity>,
    onAdd: () -> Unit,
    onItem: (String) -> Unit,
    onEdit: (String) -> Unit,
) {
    var periodName by rememberSaveable { mutableStateOf(ActivityPeriod.WEEK.name) }
    var anchorEpoch by rememberSaveable { mutableStateOf(LocalDate.now().toEpochDay()) }
    val period = ActivityPeriod.entries.firstOrNull { it.name == periodName } ?: ActivityPeriod.WEEK
    val anchor = LocalDate.ofEpochDay(anchorEpoch)
    val range = remember(period, anchor) { activityRange(period, anchor) }
    var selectedBucketDate by rememberSaveable { mutableStateOf<Long?>(null) }
    LaunchedEffect(period, anchor) { selectedBucketDate = null }
    val slices = remember(sessions, range) { sliceSessions(sessions, range) }
    val buckets = remember(sessions, period, anchor) { activityBuckets(sessions, period, anchor) }
    val total = slices.sumOf { it.seconds }
    val previousRange = remember(period, anchor) { activityRange(period, shiftAnchor(period, anchor, -1)) }
    val previousTotal = remember(sessions, previousRange) { sliceSessions(sessions, previousRange).sumOf { it.seconds } }
    val byKind = slices.groupBy { ActivityKind.fromWire(it.session.kind) }.mapValues { (_, values) -> values.sumOf { it.seconds } }
    val top = slices.groupBy { it.session.itemId }.map { (id, values) ->
        Triple(id, values.first().session, values.sumOf { it.seconds })
    }.sortedByDescending { it.third }
    val visibleSessions = slices.map { it.session }.distinctBy { it.id }.filter { session ->
        selectedBucketDate == null || Instant.ofEpochMilli(session.startedAt).atZone(ZoneId.systemDefault()).toLocalDate().toEpochDay() == selectedBucketDate
    }.sortedByDescending { it.startedAt }
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Activity", style = MaterialTheme.typography.headlineMedium) },
                actions = { IconButton(onClick = onAdd) { Icon(Icons.Outlined.Add, "Add time") } },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
            )
        },
    ) { padding ->
        LazyColumn(
            Modifier.padding(padding).fillMaxSize(),
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            item {
                PeriodChooser(period, anchor, range.label, { periodName = it.name }) { delta ->
                    anchorEpoch = shiftAnchor(period, anchor, delta).toEpochDay()
                }
            }
            item {
                Column(Modifier.fillMaxWidth().padding(vertical = 5.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    Text("TIME WITH YOUR COLLECTION", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.primary)
                    Text(formatActivityDuration(total), style = MaterialTheme.typography.displaySmall, modifier = Modifier.padding(top = 5.dp))
                    val comparison = if (previousTotal > 0) ((total - previousTotal) * 100 / previousTotal) else null
                    Text(
                        comparison?.let { "${if (it >= 0) "+" else ""}$it% from the previous ${period.label.lowercase()}" }
                            ?: if (total == 0L) "Add time or open something from your shelf" else "${slices.size} tracked ${if (slices.size == 1) "session" else "sessions"}",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            item { ActivityChart(buckets) { bucket -> selectedBucketDate = bucket.date.toEpochDay().takeUnless { it == selectedBucketDate } } }
            if (byKind.isNotEmpty()) item {
                FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(9.dp), verticalArrangement = Arrangement.spacedBy(9.dp), maxItemsInEachRow = 2) {
                    ActivityKind.entries.filter { (byKind[it] ?: 0) > 0 }.forEach { kind ->
                        KindTotalCard(kind, byKind.getValue(kind), Modifier.weight(1f))
                    }
                }
            }
            if (top.isNotEmpty()) {
                item { SectionTitle("Top ${period.label.lowercase()}") }
                items(top.take(8), key = { "top-${it.first}" }) { (_, sample, seconds) ->
                    ActivityItemRow(sample, seconds, total) { onItem(sample.itemId) }
                }
            }
            if (visibleSessions.isNotEmpty()) {
                item { SectionTitle(selectedBucketDate?.let { "Sessions · ${LocalDate.ofEpochDay(it).format(DateTimeFormatter.ofPattern("MMM d"))}" } ?: "Recent sessions") }
                items(visibleSessions, key = { "session-${it.id}" }) { session ->
                    SessionRow(session, onClick = { onEdit(session.id) })
                }
            }
            if (sessions.isEmpty()) item { ActivityEmpty(onAdd) }
        }
    }
}

@Composable
private fun PeriodChooser(period: ActivityPeriod, anchor: LocalDate, rangeLabel: String, onPeriod: (ActivityPeriod) -> Unit, onShift: (Long) -> Unit) {
    Column(Modifier.fillMaxWidth().padding(top = 10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = { onShift(-1) }) { Text("‹", style = MaterialTheme.typography.headlineMedium) }
            Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(if (anchor == LocalDate.now()) "This ${period.label.lowercase()}" else period.label, style = MaterialTheme.typography.titleMedium)
                Text(rangeLabel, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            IconButton(onClick = { onShift(1) }, enabled = shiftAnchor(period, anchor, 1) <= LocalDate.now().plusYears(1)) { Text("›", style = MaterialTheme.typography.headlineMedium) }
        }
        Row(Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.surfaceContainerLow, RoundedCornerShape(10.dp)).padding(3.dp)) {
            ActivityPeriod.entries.forEach { value ->
                Surface(
                    onClick = { onPeriod(value) }, modifier = Modifier.weight(1f), shape = RoundedCornerShape(8.dp),
                    color = if (period == value) MaterialTheme.colorScheme.primaryContainer else Color.Transparent,
                ) { Text(value.label, Modifier.padding(vertical = 9.dp), textAlign = androidx.compose.ui.text.style.TextAlign.Center, style = MaterialTheme.typography.labelLarge) }
            }
        }
    }
}

@Composable
private fun ActivityChart(buckets: List<ActivityBucket>, onBucket: (ActivityBucket) -> Unit) {
    val max = buckets.maxOfOrNull { it.seconds }?.coerceAtLeast(1) ?: 1
    Surface(shape = RoundedCornerShape(15.dp), color = MaterialTheme.colorScheme.surfaceContainerLow, border = androidx.compose.foundation.BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)) {
        Column(Modifier.fillMaxWidth().padding(14.dp)) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Text("Daily rhythm", style = MaterialTheme.typography.titleMedium)
                Text("Tap totals below for detail", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Row(Modifier.fillMaxWidth().height(150.dp).padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(if (buckets.size > 12) 2.dp else 7.dp), verticalAlignment = Alignment.Bottom) {
                buckets.forEach { bucket ->
                    Column(Modifier.weight(1f).height(138.dp).clickable { onBucket(bucket) }.semantics { contentDescription = "${bucket.label}: ${formatActivityDuration(bucket.seconds)}" }, horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Bottom) {
                        val height = (112f * bucket.seconds / max).coerceAtLeast(if (bucket.seconds > 0) 3f else 0f).dp
                        Column(Modifier.widthIn(min = 3.dp, max = 28.dp).fillMaxWidth().height(height).clip(RoundedCornerShape(topStart = 5.dp, topEnd = 5.dp))) {
                            val kinds = ActivityKind.entries.filter { (bucket.byKind[it] ?: 0) > 0 }
                            kinds.forEach { kind ->
                                Box(Modifier.fillMaxWidth().weight(bucket.byKind.getValue(kind).toFloat()).background(kindColor(kind)))
                            }
                        }
                        Text(bucket.label, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                    }
                }
            }
        }
    }
}

@Composable
private fun KindTotalCard(kind: ActivityKind, seconds: Long, modifier: Modifier = Modifier) {
    Surface(modifier.heightIn(min = 76.dp), shape = RoundedCornerShape(13.dp), color = MaterialTheme.colorScheme.surfaceContainerLow, border = androidx.compose.foundation.BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)) {
        Column(Modifier.padding(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                Box(Modifier.size(8.dp).background(kindColor(kind), CircleShape))
                Text(kind.label, style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Text(formatActivityDuration(seconds), style = MaterialTheme.typography.headlineSmall, modifier = Modifier.padding(top = 8.dp))
        }
    }
}

@Composable
private fun ActivityItemRow(sample: ActivitySessionEntity, seconds: Long, total: Long, onClick: () -> Unit) {
    Surface(onClick = onClick, shape = RoundedCornerShape(12.dp), color = MaterialTheme.colorScheme.surfaceContainerLow) {
        Row(Modifier.fillMaxWidth().padding(10.dp), verticalAlignment = Alignment.CenterVertically) {
            ArtworkImage(sample.itemCoverUrl, null, Modifier.width(46.dp).height(58.dp).clip(RoundedCornerShape(4.dp)))
            Column(Modifier.weight(1f).padding(horizontal = 11.dp)) {
                Text(sample.itemTitle, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(ActivityKind.fromWire(sample.kind).label, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Column(horizontalAlignment = Alignment.End) {
                Text(formatActivityDuration(seconds), style = MaterialTheme.typography.titleMedium)
                if (total > 0) Text("${seconds * 100 / total}%", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

@Composable
private fun SessionRow(session: ActivitySessionEntity, onClick: () -> Unit) {
    val date = Instant.ofEpochMilli(session.startedAt).atZone(ZoneId.systemDefault())
    Surface(onClick = onClick, shape = RoundedCornerShape(11.dp), color = MaterialTheme.colorScheme.surfaceContainerLow) {
        Row(Modifier.fillMaxWidth().padding(11.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.width(58.dp)) {
                Text(date.format(DateTimeFormatter.ofPattern("EEE")).uppercase(), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.primary)
                Text(date.format(DateTimeFormatter.ofPattern("MMM d")), style = MaterialTheme.typography.labelMedium)
            }
            Column(Modifier.weight(1f)) {
                Text(session.itemTitle, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text("${session.source.replaceFirstChar { it.uppercase() }} · ${date.format(DateTimeFormatter.ofPattern("h:mm a"))}", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Text(formatActivityDuration(session.activeSeconds), style = MaterialTheme.typography.titleMedium)
            Icon(Icons.Outlined.Edit, null, Modifier.padding(start = 9.dp).size(17.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ItemActivityScreen(
    itemIds: Set<String>,
    displayTitle: String?,
    displayCoverUrl: String?,
    sessions: List<ActivitySessionEntity>,
    onBack: () -> Unit,
    onAdd: (String) -> Unit,
    onEdit: (String) -> Unit,
) {
    val itemSessions = remember(itemIds, sessions) { sessions.filter { it.itemId in itemIds }.sortedByDescending { it.startedAt } }
    val sample = itemSessions.firstOrNull()
    val now = LocalDate.now()
    val month = sliceSessions(itemSessions, activityRange(ActivityPeriod.MONTH, now)).sumOf { it.seconds }
    val all = itemSessions.sumOf { it.activeSeconds }
    val average = if (itemSessions.isEmpty()) 0 else all / itemSessions.size
    Scaffold(topBar = {
        TopAppBar(
            title = { Column { Text("ITEM ACTIVITY", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.primary); Text(displayTitle ?: sample?.itemTitle ?: "Activity", style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis) } },
            navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back") } },
            actions = { IconButton(onClick = { onAdd(itemIds.firstOrNull().orEmpty()) }) { Icon(Icons.Outlined.Add, "Add time") } },
        )
    }) { padding ->
        LazyColumn(Modifier.padding(padding).fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            item {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    ArtworkImage(displayCoverUrl ?: sample?.itemCoverUrl, null, Modifier.width(92.dp).height(116.dp).clip(RoundedCornerShape(7.dp)))
                    Column(Modifier.padding(start = 18.dp)) {
                        Text("THIS MONTH", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.primary)
                        Text(formatActivityDuration(month), style = MaterialTheme.typography.headlineLarge)
                        Text("${formatActivityDuration(all)} all time", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
            item {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    ItemMetric(itemSessions.size.toString(), "SESSIONS", Modifier.weight(1f))
                    ItemMetric(formatActivityDuration(average), "AVERAGE", Modifier.weight(1f))
                    ItemMetric("${activityStreak(itemSessions)} days", "STREAK", Modifier.weight(1f))
                }
            }
            item { ActivityTrendChart(itemSessions) }
            if (itemSessions.size >= 3) item { ActivityHeatMap(itemSessions) }
            item { SectionTitle("Recent sessions") }
            items(itemSessions, key = { it.id }) { SessionRow(it) { onEdit(it.id) } }
            if (itemSessions.isEmpty()) item { ActivityEmpty { onAdd(itemIds.firstOrNull().orEmpty()) } }
        }
    }
}

@Composable
private fun ActivityTrendChart(sessions: List<ActivitySessionEntity>) {
    val today = LocalDate.now()
    val totals = (7 downTo 0).map { weeksAgo ->
        val anchor = today.minusWeeks(weeksAgo.toLong())
        sliceSessions(sessions, activityRange(ActivityPeriod.WEEK, anchor)).sumOf { it.seconds }
    }
    val maximum = totals.maxOrNull()?.coerceAtLeast(1) ?: 1
    Surface(shape = RoundedCornerShape(15.dp), color = MaterialTheme.colorScheme.surfaceContainerLow, border = androidx.compose.foundation.BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)) {
        Column(Modifier.fillMaxWidth().padding(14.dp)) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Text("Last 8 weeks", style = MaterialTheme.typography.titleMedium)
                Text(formatActivityDuration(totals.sum()), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Row(Modifier.fillMaxWidth().height(126.dp).padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.Bottom) {
                totals.forEachIndexed { index, seconds ->
                    Column(Modifier.weight(1f).semantics { contentDescription = "Week ${index + 1}: ${formatActivityDuration(seconds)}" }, horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Bottom) {
                        Box(Modifier.fillMaxWidth().height((96f * seconds / maximum).coerceAtLeast(if (seconds > 0) 3f else 0f).dp).background(MaterialTheme.colorScheme.primary, RoundedCornerShape(topStart = 5.dp, topEnd = 5.dp)))
                        Text(if (index == 7) "Now" else "-${7 - index}", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
        }
    }
}

@Composable
private fun ActivityHeatMap(sessions: List<ActivitySessionEntity>) {
    val values = Array(4) { LongArray(7) }
    sessions.forEach { session ->
        val time = Instant.ofEpochMilli(session.startedAt).atZone(ZoneId.systemDefault())
        val row = (time.hour / 6).coerceIn(0, 3)
        val column = (time.dayOfWeek.value - 1).coerceIn(0, 6)
        values[row][column] += session.activeSeconds
    }
    val maximum = values.flatMap { it.asIterable() }.maxOrNull()?.coerceAtLeast(1) ?: 1
    val labels = listOf("Night", "Morning", "Afternoon", "Evening")
    Surface(shape = RoundedCornerShape(15.dp), color = MaterialTheme.colorScheme.surfaceContainerLow, border = androidx.compose.foundation.BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)) {
        Column(Modifier.fillMaxWidth().padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text("When you spend time", style = MaterialTheme.typography.titleMedium)
            labels.forEachIndexed { row, label ->
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                    Text(label, Modifier.width(58.dp), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    values[row].forEach { seconds ->
                        Box(Modifier.weight(1f).height(17.dp).semantics { contentDescription = "$label: ${formatActivityDuration(seconds)}" }.background(MaterialTheme.colorScheme.primary.copy(alpha = if (seconds == 0L) .08f else (.22f + .68f * seconds / maximum).coerceIn(.22f, .9f)), RoundedCornerShape(4.dp)))
                    }
                }
            }
            Row(Modifier.padding(start = 63.dp), horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                listOf("M", "T", "W", "T", "F", "S", "S").forEach { Text(it, Modifier.weight(1f), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = androidx.compose.ui.text.style.TextAlign.Center) }
            }
        }
    }
}

@Composable
private fun ItemMetric(value: String, label: String, modifier: Modifier) {
    Surface(modifier, shape = RoundedCornerShape(11.dp), color = MaterialTheme.colorScheme.surfaceContainerLow, border = androidx.compose.foundation.BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)) {
        Column(Modifier.padding(vertical = 11.dp, horizontal = 6.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Text(value, style = MaterialTheme.typography.titleMedium, maxLines = 1)
            Text(label, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ActivityEditorScreen(
    initialItemId: String?,
    editSession: ActivitySessionEntity?,
    allItems: List<MediaItem>,
    onBack: () -> Unit,
) {
    val context = LocalContext.current
    val app = context.applicationContext as CloudShelfApplication
    val scope = rememberCoroutineScope()
    var selectedId by rememberSaveable { mutableStateOf(editSession?.itemId ?: initialItemId.orEmpty()) }
    var minutes by rememberSaveable { mutableIntStateOf(((editSession?.activeSeconds ?: 3600) / 60).toInt().coerceAtLeast(1)) }
    var selectedDate by rememberSaveable { mutableStateOf(editSession?.let { Instant.ofEpochMilli(it.startedAt).atZone(ZoneId.systemDefault()).toLocalDate().toEpochDay() } ?: LocalDate.now().toEpochDay()) }
    var note by rememberSaveable { mutableStateOf(editSession?.note.orEmpty()) }
    var endMinuteOfDay by rememberSaveable {
        mutableIntStateOf(editSession?.let { Instant.ofEpochMilli(it.endedAt).atZone(ZoneId.systemDefault()).toLocalTime().let { time -> time.hour * 60 + time.minute } } ?: LocalTime.now().let { it.hour * 60 + it.minute })
    }
    var chooseItem by remember { mutableStateOf(false) }
    var chooseDate by remember { mutableStateOf(false) }
    var chooseTime by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    val selected = allItems.firstOrNull { it.id == selectedId }
    val notificationPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted || Build.VERSION.SDK_INT < 33) selected?.let { ActivityTimerService.start(context, it.id, it.title, it.kind.toActivityKind()); onBack() }
    }
    Scaffold(topBar = {
        TopAppBar(
            title = { Text(if (editSession == null) "Add time" else "Edit session", style = MaterialTheme.typography.titleLarge) },
            navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back") } },
            actions = { if (editSession != null) IconButton(onClick = { confirmDelete = true }) { Icon(Icons.Outlined.Delete, "Delete session", tint = MaterialTheme.colorScheme.error) } },
        )
    }) { padding ->
        LazyColumn(Modifier.padding(padding).fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
            item {
                EditorLabel("ITEM")
                Surface(onClick = { if (editSession == null) chooseItem = true }, shape = RoundedCornerShape(13.dp), color = MaterialTheme.colorScheme.surfaceContainerLow, border = androidx.compose.foundation.BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)) {
                    Row(Modifier.fillMaxWidth().padding(11.dp), verticalAlignment = Alignment.CenterVertically) {
                        ArtworkImage(selected?.coverUrl ?: editSession?.itemCoverUrl, null, Modifier.width(54.dp).height(68.dp).clip(RoundedCornerShape(4.dp)))
                        Column(Modifier.weight(1f).padding(horizontal = 11.dp)) {
                            Text(selected?.title ?: editSession?.itemTitle ?: "Choose an item", style = MaterialTheme.typography.titleMedium)
                            Text(selected?.kind?.name?.lowercase()?.replaceFirstChar { it.uppercase() } ?: "Search your collection", color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        if (editSession == null) Text("Change", color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.labelLarge)
                    }
                }
            }
            item {
                EditorLabel("DURATION")
                Row(horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                    listOf(15, 30, 45, 60).forEach { value ->
                        OutlinedButton(onClick = { minutes = value }, modifier = Modifier.weight(1f), contentPadding = PaddingValues(0.dp)) { Text(if (value == 60) "1h" else "${value}m") }
                    }
                }
                Surface(Modifier.fillMaxWidth().padding(top = 10.dp), shape = RoundedCornerShape(15.dp), color = MaterialTheme.colorScheme.surfaceContainerLow, border = androidx.compose.foundation.BorderStroke(1.dp, MaterialTheme.colorScheme.primary.copy(.45f))) {
                    Row(Modifier.padding(18.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceEvenly) {
                        IconButton(onClick = { minutes = (minutes - 5).coerceAtLeast(1) }, modifier = Modifier.border(1.dp, MaterialTheme.colorScheme.outlineVariant, CircleShape)) { Text("−") }
                        Text(formatActivityDuration(minutes * 60L), style = MaterialTheme.typography.headlineLarge)
                        IconButton(onClick = { minutes = (minutes + 5).coerceAtMost(1440) }, modifier = Modifier.border(1.dp, MaterialTheme.colorScheme.outlineVariant, CircleShape)) { Text("+") }
                    }
                }
            }
            item {
                EditorLabel("WHEN")
                Surface(onClick = { chooseDate = true }, shape = RoundedCornerShape(11.dp), color = MaterialTheme.colorScheme.surfaceContainerLow) {
                    Row(Modifier.fillMaxWidth().padding(15.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                        Text("Date", color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Text(LocalDate.ofEpochDay(selectedDate).let { if (it == LocalDate.now()) "Today" else it.format(DateTimeFormatter.ofPattern("MMM d, yyyy")) }, fontWeight = FontWeight.SemiBold)
                    }
                }
                val endTime = LocalTime.of(endMinuteOfDay / 60, endMinuteOfDay % 60)
                val startTime = endTime.minusMinutes(minutes.toLong())
                Row(Modifier.fillMaxWidth().padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Surface(shape = RoundedCornerShape(11.dp), color = MaterialTheme.colorScheme.surfaceContainerLow, modifier = Modifier.weight(1f)) {
                        Row(Modifier.padding(15.dp), horizontalArrangement = Arrangement.SpaceBetween) { Text("Start", color = MaterialTheme.colorScheme.onSurfaceVariant); Text(startTime.format(DateTimeFormatter.ofPattern("h:mm a")), fontWeight = FontWeight.SemiBold) }
                    }
                    Surface(onClick = { chooseTime = true }, shape = RoundedCornerShape(11.dp), color = MaterialTheme.colorScheme.surfaceContainerLow, modifier = Modifier.weight(1f)) {
                        Row(Modifier.padding(15.dp), horizontalArrangement = Arrangement.SpaceBetween) { Text("End", color = MaterialTheme.colorScheme.onSurfaceVariant); Text(endTime.format(DateTimeFormatter.ofPattern("h:mm a")), fontWeight = FontWeight.SemiBold) }
                    }
                }
            }
            item {
                EditorLabel("NOTE · OPTIONAL")
                OutlinedTextField(note, { if (it.length <= 1000) note = it }, modifier = Modifier.fillMaxWidth().heightIn(min = 92.dp), placeholder = { Text("What did you do?") })
            }
            item {
                Button(
                    onClick = {
                        val item = selected ?: return@Button
                        val date = LocalDate.ofEpochDay(selectedDate)
                        val zone = ZoneId.systemDefault()
                        val endTime = LocalTime.of(endMinuteOfDay / 60, endMinuteOfDay % 60)
                        val end = date.atTime(endTime).atZone(zone).toInstant().toEpochMilli()
                        val start = end - minutes * 60_000L
                        scope.launch {
                            if (editSession == null) app.activityRepository.add(item, start, end, minutes * 60L, ActivitySource.MANUAL, note)
                            else app.activityRepository.update(editSession, start, end, minutes * 60L, note)
                            onBack()
                        }
                    },
                    enabled = selected != null && minutes > 0,
                    modifier = Modifier.fillMaxWidth().height(48.dp),
                ) { Text(if (editSession == null) "Save ${formatActivityDuration(minutes * 60L)}" else "Save changes") }
                if (editSession == null) OutlinedButton(
                    onClick = {
                        val item = selected ?: return@OutlinedButton
                        if (Build.VERSION.SDK_INT >= 33 && context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED) notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
                        else { ActivityTimerService.start(context, item.id, item.title, item.kind.toActivityKind()); onBack() }
                    },
                    enabled = selected != null,
                    modifier = Modifier.fillMaxWidth().padding(top = 8.dp).height(46.dp),
                ) { Icon(Icons.Outlined.PlayArrow, null); Text("Start a live timer instead") }
            }
        }
    }
    if (chooseItem) ItemPicker(allItems, { chooseItem = false }, { selectedId = it.id; chooseItem = false })
    if (chooseTime) {
        val picker = rememberTimePickerState(initialHour = endMinuteOfDay / 60, initialMinute = endMinuteOfDay % 60)
        AlertDialog(
            onDismissRequest = { chooseTime = false },
            title = { Text("End time") },
            text = { Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) { TimePicker(picker) } },
            confirmButton = { TextButton(onClick = { endMinuteOfDay = picker.hour * 60 + picker.minute; chooseTime = false }) { Text("Done") } },
            dismissButton = { TextButton(onClick = { chooseTime = false }) { Text("Cancel") } },
        )
    }
    if (chooseDate) {
        val picker = rememberDatePickerState(initialSelectedDateMillis = LocalDate.ofEpochDay(selectedDate).atStartOfDay(ZoneId.of("UTC")).toInstant().toEpochMilli())
        DatePickerDialog(onDismissRequest = { chooseDate = false }, confirmButton = {
            TextButton(onClick = { picker.selectedDateMillis?.let { selectedDate = Instant.ofEpochMilli(it).atZone(ZoneId.of("UTC")).toLocalDate().toEpochDay() }; chooseDate = false }) { Text("Done") }
        }, dismissButton = { TextButton(onClick = { chooseDate = false }) { Text("Cancel") } }) { DatePicker(picker) }
    }
    if (confirmDelete && editSession != null) AlertDialog(
        onDismissRequest = { confirmDelete = false },
        title = { Text("Delete this session?") },
        text = { Text("The session will be removed from activity totals on every synced device.") },
        confirmButton = { TextButton(onClick = { scope.launch { app.activityRepository.delete(editSession); onBack() } }) { Text("Delete", color = MaterialTheme.colorScheme.error) } },
        dismissButton = { TextButton(onClick = { confirmDelete = false }) { Text("Cancel") } },
    )
}

@Composable
private fun ItemPicker(allItems: List<MediaItem>, dismiss: () -> Unit, choose: (MediaItem) -> Unit) {
    var query by remember { mutableStateOf("") }
    val visible = remember(allItems, query) { allItems.filter { query.isBlank() || it.title.contains(query, true) }.take(30) }
    AlertDialog(
        onDismissRequest = dismiss,
        title = { Text("Choose an item") },
        text = {
            Column {
                OutlinedTextField(query, { query = it }, leadingIcon = { Icon(Icons.Outlined.Search, null) }, placeholder = { Text("Search your collection") }, singleLine = true)
                LazyColumn(Modifier.heightIn(max = 420.dp).padding(top = 8.dp)) {
                    items(visible, key = { it.id }) { item ->
                        Row(Modifier.fillMaxWidth().clickable { choose(item) }.padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                            ArtworkImage(item.coverUrl, null, Modifier.width(36.dp).height(46.dp).clip(RoundedCornerShape(3.dp)))
                            Column(Modifier.padding(start = 10.dp)) { Text(item.title, maxLines = 1, overflow = TextOverflow.Ellipsis); Text(item.kind.name.lowercase().replaceFirstChar { it.uppercase() }, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = dismiss) { Text("Cancel") } },
    )
}

@Composable
fun ActivityTimerStrip(timer: ActivityTimerService.TimerState, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    Surface(modifier.fillMaxWidth(), color = MaterialTheme.colorScheme.primaryContainer, tonalElevation = 0.dp) {
        Row(Modifier.padding(horizontal = 14.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(8.dp).background(if (timer.paused) MaterialTheme.colorScheme.outline else MaterialTheme.colorScheme.tertiary, CircleShape))
            Column(Modifier.weight(1f).padding(horizontal = 10.dp)) {
                Text(timer.title, style = MaterialTheme.typography.labelLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text("${if (timer.paused) "Paused" else "Tracking"} · ${formatDuration(timer.elapsedSeconds)}", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            IconButton(onClick = { if (timer.paused) ActivityTimerService.resume(context) else ActivityTimerService.pause(context) }) { Icon(if (timer.paused) Icons.Outlined.PlayArrow else Icons.Outlined.Pause, if (timer.paused) "Resume timer" else "Pause timer") }
            IconButton(onClick = { ActivityTimerService.stop(context) }) { Icon(Icons.Outlined.Stop, "Stop timer") }
        }
    }
}

@Composable private fun EditorLabel(value: String) = Text(value, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.primary, modifier = Modifier.padding(bottom = 8.dp))
@Composable private fun SectionTitle(value: String) = Text(value, style = MaterialTheme.typography.headlineSmall, modifier = Modifier.padding(top = 5.dp))
@Composable private fun ActivityEmpty(onAdd: () -> Unit) {
    Column(Modifier.fillMaxWidth().padding(38.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Icon(Icons.Outlined.BarChart, null, tint = MaterialTheme.colorScheme.primary)
        Text("No activity yet", style = MaterialTheme.typography.headlineSmall)
        Text("Open something from your shelf or add time manually.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        Button(onClick = onAdd) { Icon(Icons.Outlined.Add, null); Text("Add time") }
    }
}
