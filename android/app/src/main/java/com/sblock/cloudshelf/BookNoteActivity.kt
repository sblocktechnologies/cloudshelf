package com.sblock.cloudshelf

import com.sblock.cloudshelf.ui.theme.applySavedWindowTheme
import android.content.Context
import android.graphics.*
import android.graphics.pdf.PdfDocument
import android.os.Bundle
import android.util.AtomicFile
import android.view.MotionEvent
import android.view.View
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.automirrored.outlined.Undo
import androidx.compose.material.icons.outlined.Collections
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.PictureAsPdf
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.ComposeView
import androidx.compose.ui.unit.dp
import com.sblock.cloudshelf.feature.reader.ReaderControlGroup
import com.sblock.cloudshelf.ui.chrome.BarAction
import com.sblock.cloudshelf.ui.chrome.BarPanel
import com.sblock.cloudshelf.ui.chrome.BarPanelRow
import com.sblock.cloudshelf.ui.chrome.BarScrim
import com.sblock.cloudshelf.ui.chrome.DrawingFootBand
import com.sblock.cloudshelf.ui.chrome.DrawingPlaceStrip
import com.sblock.cloudshelf.ui.chrome.ShelfBar
import com.sblock.cloudshelf.ui.chrome.openShelf
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import java.util.concurrent.Executors
import kotlin.math.roundToInt
import android.widget.*
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.time.Instant
import androidx.compose.ui.graphics.toArgb
import com.sblock.cloudshelf.ui.theme.AppTheme

/** Snapshot-based handwriting: annotations never modify the EPUB or move when text reflows. */
class BookNoteActivity : ComponentActivity() {
    private lateinit var directory: File
    private lateinit var metadata: JSONObject
    private lateinit var ink: InkPage
    private var ready = false
    private companion object {
        /** The reader's fixed footer height. The page sits above it; the band in it brings the bar. */
        const val FOOT_BAND_DP = 37
        /** The band must stay big enough to tap, even when the reader's page reached nearly to the edge. */
        const val MIN_FOOT_BAND_DP = 24
        // Ordered, process-scoped writes survive finishing an activity without blocking pen input.
        val writer = Executors.newSingleThreadExecutor()
    }
    private val export = registerForActivityResult(ActivityResultContracts.CreateDocument("application/pdf")) { uri ->
        if (uri != null && ready) runCatching {
            saveNote()
            val pdf = PdfDocument()
            try {
                val page = pdf.startPage(PdfDocument.PageInfo.Builder(595, 842, 1).create())
                ink.drawDocument(page.canvas, RectF(20f, 20f, 575f, 806f))
                val caption = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.DKGRAY; textSize = 9f }
                page.canvas.drawText("Chapter ${metadata.optInt("chapter") + 1} · Page ${metadata.optInt("page") + 1} · CloudShelf notes", 20f, 825f, caption)
                pdf.finishPage(page)
                checkNotNull(contentResolver.openOutputStream(uri)).use { pdf.writeTo(it) }
            } finally { pdf.close() }
        }.onSuccess { Toast.makeText(this, "Annotated PDF exported", Toast.LENGTH_SHORT).show() }
            .onFailure { Toast.makeText(this, "Could not export PDF: ${it.message}", Toast.LENGTH_LONG).show() }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        // The saved theme from the window's first frame: no flash of Android's colours on a cold start.
        applySavedWindowTheme()
        super.onCreate(savedInstanceState)
        DisplayRotationPreferences.apply(this)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        WindowCompat.getInsetsController(window, window.decorView).apply {
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            hide(WindowInsetsCompat.Type.systemBars())
        }
        val key = intent.getStringExtra("noteId").orEmpty()
        if (!key.matches(Regex("[a-f0-9]{64}"))) { finish(); return }
        directory = File(filesDir, "book-notes/$key")
        try {
            metadata = writer.submit<JSONObject> {
                JSONObject(AtomicFile(File(directory, "note.json")).openRead().bufferedReader().use { it.readText() })
            }.get()
            val bitmap = checkNotNull(BitmapFactory.decodeFile(File(directory, "page.png").path))
            // The saved page keeps the theme it was captured in, so ink and paper match its picture.
            val theme = AppTheme.fromStored(metadata.optString("theme"))
            ink = InkPage(
                this, bitmap, metadata.optJSONArray("strokes") ?: JSONArray(),
                theme.ink.toArgb(), theme.page.toArgb(),
            ) { saveNote(); strokeCount = ink.strokes.length() }
            metadata.remove("strokes")
        } catch (failure: Exception) {
            Toast.makeText(this, "Cannot open this saved page: ${failure.message}", Toast.LENGTH_LONG).show()
            finish(); return
        }
        // The page keeps the reader's fixed footer height, so opening a note does not scale or move it.
        // The bar and its panels are Compose, drawn over the page. Where nothing of them is shown, a touch
        // falls through to the ink page itself, so pen input keeps its direct path.
        val noteTheme = AppTheme.fromStored(metadata.optString("theme"))
        val layout = FrameLayout(this).apply { setBackgroundColor(noteTheme.page.toArgb()) }
        // A note saved since the reader's page number moved into the page records what lay below its page.
        val footPx = metadata.optInt("footPx", -1).takeIf { it >= 0 }?.coerceAtLeast(dp(MIN_FOOT_BAND_DP)) ?: dp(FOOT_BAND_DP)
        footBandDp = footPx / resources.displayMetrics.density
        layout.addView(ink, FrameLayout.LayoutParams(-1, -1).apply { bottomMargin = footPx })
        strokeCount = ink.strokes.length()
        // The first stroke puts the bar away, as a page turn does in a reader.
        ink.penDown = { barShown = false; panel = null }
        layout.addView(ComposeView(this).apply {
            setContent { CloudShelfTheme { NoteChrome(noteTheme.ink) } }
        }, FrameLayout.LayoutParams(-1, -1))
        ready = true
        setContentView(layout)
    }

    private var footBandDp = FOOT_BAND_DP.toFloat()
    private enum class NotePanel { PAGES, PEN, MORE }
    private var barShown by mutableStateOf(true)
    private var panel by mutableStateOf<NotePanel?>(null)
    private var erasing by mutableStateOf(false)
    private var strokeCount by mutableIntStateOf(0)
    private var savedPages by mutableStateOf<List<SavedPage>?>(null)
    private class SavedPage(val key: String, val label: String, val strokes: Int)

    /**
     * The one bar, as in the readers: Shelf, Pages (this book's saved pages), Pen and More. It shows when
     * the note opens; the first stroke puts it away and the band at the foot brings it back. Back closes a
     * panel, then the bar, then the note.
     */
    @Composable private fun NoteChrome(pageInk: androidx.compose.ui.graphics.Color) {
        BackHandler(enabled = panel != null) { panel = null }
        BackHandler(enabled = panel == null && barShown) { barShown = false }
        LaunchedEffect(panel) { if (panel == NotePanel.PAGES) { savedPages = null; loadSavedPages { savedPages = it } } }
        Box(Modifier.fillMaxSize()) {
            DrawingFootBand(noteLabel(metadata), pageInk, onShowBar = { barShown = true }, modifier = Modifier.align(Alignment.BottomCenter), height = footBandDp.dp)
            if (!barShown) return@Box
            if (panel != null) BarScrim({ panel = null }, Modifier.fillMaxSize())
            Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth()) {
                when (panel) {
                    NotePanel.PAGES -> BarPanel("Saved pages") { SavedPagesList() }
                    NotePanel.PEN -> BarPanel("Pen") {
                        Column(Modifier.fillMaxWidth().padding(start = 20.dp, end = 20.dp, bottom = 12.dp)) {
                            ReaderControlGroup("Tool") {
                                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    FilterChip(selected = !erasing, onClick = { chooseEraser(false) }, label = { Text("Pen") }, modifier = Modifier.weight(1f))
                                    FilterChip(selected = erasing, onClick = { chooseEraser(true) }, label = { Text("Eraser") }, modifier = Modifier.weight(1f))
                                }
                                Text(
                                    "A stylus button or the pen's eraser end always erases.",
                                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    }
                    NotePanel.MORE -> BarPanel("More") {
                        BarPanelRow(Icons.Outlined.PictureAsPdf, "Export as PDF", "This page and its notes") { panel = null; exportPdf() }
                        BarPanelRow(Icons.AutoMirrored.Outlined.MenuBook, "Return to the book") { saveNote(); finish() }
                    }
                    null -> DrawingPlaceStrip("${metadata.optString("title")} · ${noteLabel(metadata)}") {
                        TextButton(onClick = { ink.undo() }, enabled = strokeCount > 0) {
                            Icon(Icons.AutoMirrored.Outlined.Undo, null, Modifier.size(18.dp))
                            Text("Undo", Modifier.padding(start = 6.dp))
                        }
                    }
                }
                ShelfBar(
                    onShelf = { saveNote(); openShelf(); finish() },
                    place = BarAction("Pages", Icons.Outlined.Collections, panel == NotePanel.PAGES, "Saved pages") { toggle(NotePanel.PAGES) },
                    fourth = BarAction("Pen", Icons.Outlined.Edit, panel == NotePanel.PEN) { toggle(NotePanel.PEN) },
                    onMore = { toggle(NotePanel.MORE) },
                    moreSelected = panel == NotePanel.MORE,
                )
            }
        }
    }

    private fun toggle(target: NotePanel) { panel = if (panel == target) null else target }
    private fun chooseEraser(value: Boolean) { erasing = value; ink.manualErase = value }

    @Composable private fun SavedPagesList() {
        val pages = savedPages
        Column(Modifier.fillMaxWidth().heightIn(max = 440.dp).verticalScroll(rememberScrollState()).padding(bottom = 8.dp)) {
            if (pages == null) {
                Text("Finding saved pages…", Modifier.padding(horizontal = 20.dp, vertical = 12.dp), style = MaterialTheme.typography.bodyMedium)
            } else pages.forEach { page ->
                val current = page.key == directory.name
                BarPanelRow(Icons.Outlined.Description, page.label, "${page.strokes} ${if (page.strokes == 1) "stroke" else "strokes"}", selected = current) {
                    panel = null
                    if (!current) {
                        saveNote()
                        startActivity(android.content.Intent(this@BookNoteActivity, BookNoteActivity::class.java).putExtra("noteId", page.key))
                        finish()
                    }
                }
            }
        }
    }

    private fun exportPdf() {
        val name = metadata.optString("title", "Book").replace(Regex("[^\\p{L}\\p{N} ._-]"), "").take(80)
        val place = if (metadata.has("label")) "p${metadata.optInt("page") + 1}" else "ch${metadata.optInt("chapter") + 1}-p${metadata.optInt("page") + 1}"
        export.launch("$name - $place-notes.pdf")
    }

    private fun saveNote() {
        if (!ready) return
        // Completed point arrays are immutable; copy only the outer list on the input thread.
        val strokes = List(ink.strokes.length()) { ink.strokes.getJSONArray(it) }
        val header = metadata.toString()
        val target = File(directory, "note.json")
        val updatedAt = Instant.now().toString()
        writer.execute {
            runCatching {
                val data = JSONObject(header).put("strokes", JSONArray(strokes)).put("updatedAt", updatedAt)
                val atomic = AtomicFile(target)
                val stream = atomic.startWrite()
                try { stream.write(data.toString().toByteArray()); atomic.finishWrite(stream) }
                catch (failure: Exception) { atomic.failWrite(stream); throw failure }
            }.onFailure { failure -> runOnUiThread {
                Toast.makeText(applicationContext, "Notes could not be saved: ${failure.message}", Toast.LENGTH_LONG).show()
            } }
        }
    }

    /** This book's saved pages in book order. Read on the writer thread, after this note's own save. */
    private fun loadSavedPages(done: (List<SavedPage>) -> Unit) {
        saveNote()
        val bookId = metadata.optString("bookId")
        writer.execute {
            val pages = File(filesDir, "book-notes").listFiles().orEmpty().mapNotNull { dir ->
                runCatching {
                    val data = JSONObject(File(dir, "note.json").readText())
                    if (data.optString("bookId") != bookId) null else dir to data
                }.getOrNull()
            }.sortedWith(compareBy({ it.second.optInt("chapter") }, { it.second.optInt("page") })).map { (dir, data) ->
                val label = if (data.has("label")) data.optString("label")
                else "Chapter ${data.optInt("chapter") + 1} · Page ${data.optInt("page") + 1} · ${data.optInt("zoom")}% text"
                SavedPage(dir.name, label, data.optJSONArray("strokes")?.length() ?: 0)
            }
            runOnUiThread { if (!isFinishing && !isDestroyed) done(pages) }
        }
    }

    @Suppress("DEPRECATION")
    override fun finish() { super.finish(); overridePendingTransition(0, 0) }

    override fun onPause() { if (ready) { ink.finishStroke(); saveNote() }; super.onPause() }
    private fun dp(value: Int) = (value * resources.displayMetrics.density).roundToInt()

    /** A fixed page (PDF or comic) carries its own label; a reflowed book page is named by chapter and page. */
    private fun noteLabel(data: JSONObject): String = data.optString("label").ifEmpty {
        "Chapter ${data.optInt("chapter") + 1}, page ${data.optInt("page") + 1}"
    }

    private class InkPage(
        context: Context,
        private val image: Bitmap,
        val strokes: JSONArray,
        inkColor: Int,
        private val pageColor: Int,
        private val changed: () -> Unit,
    ) : FrameLayout(context) {
        var penDown: () -> Unit = {}
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = inkColor; style = Paint.Style.STROKE; strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND
        }
        private val imagePaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        private var active: JSONArray? = null
        private var activePath: Path? = null
        private val paths = mutableListOf<Path>()
        private val committedLayer = object : View(context) {
            override fun onDraw(canvas: Canvas) { drawInk(canvas, paths) }
        }
        private val activeLayer = object : View(context) {
            override fun onDraw(canvas: Canvas) { activePath?.let { drawInk(canvas, listOf(it)) } }
        }
        init {
            addView(ImageView(context).apply { setImageBitmap(image); scaleType = ImageView.ScaleType.FIT_CENTER }, LayoutParams(-1, -1))
            addView(committedLayer, LayoutParams(-1, -1))
            addView(activeLayer, LayoutParams(-1, -1))
            for (i in 0 until strokes.length()) paths.add(pathFor(strokes.getJSONArray(i)))
        }
        private fun pathFor(points: JSONArray) = Path().apply {
            for (i in 0 until points.length()) {
                val p = points.getJSONArray(i)
                val x = p.getDouble(0).toFloat() * image.width
                val y = p.getDouble(1).toFloat() * image.height
                if (i == 0) { moveTo(x, y); lineTo(x + .001f, y) } else lineTo(x, y)
            }
        }
        private fun drawInk(canvas: Canvas, pathsToDraw: List<Path>, bounds: RectF = RectF(0f, 0f, width.toFloat(), height.toFloat())) {
            val rect = imageRect(bounds)
            canvas.save(); canvas.clipRect(rect)
            canvas.translate(rect.left, rect.top)
            canvas.scale(rect.width() / image.width, rect.height() / image.height)
            paint.strokeWidth = (image.width / 500f).coerceAtLeast(1.5f)
            for (path in pathsToDraw) canvas.drawPath(path, paint)
            canvas.restore()
        }
        private var pointer = -1
        private var erasing = false
        var manualErase = false
        private var dirty = false
        private fun imageRect(bounds: RectF): RectF {
            val scale = minOf(bounds.width() / image.width, bounds.height() / image.height)
            val w = image.width * scale; val h = image.height * scale
            return RectF(bounds.centerX() - w / 2, bounds.centerY() - h / 2, bounds.centerX() + w / 2, bounds.centerY() + h / 2)
        }
        fun drawDocument(canvas: Canvas, bounds: RectF) {
            val rect = imageRect(bounds)
            canvas.drawColor(pageColor)
            canvas.drawBitmap(image, null, rect, imagePaint)
            drawInk(canvas, paths, bounds)
            activePath?.let { drawInk(canvas, listOf(it), bounds) }
        }
        override fun onTouchEvent(event: MotionEvent): Boolean {
            val actionIndex = event.actionIndex
            if (event.actionMasked == MotionEvent.ACTION_DOWN || event.actionMasked == MotionEvent.ACTION_POINTER_DOWN) {
                val tool = event.getToolType(actionIndex)
                // Some foldables and capacitive pens report pen input as a
                // single finger contact. This is a dedicated ink canvas, so a
                // lone finger is a valid drawing fallback. Additional contacts
                // remain ignored for palm and accidental-touch protection.
                if (pointer != -1 || tool !in listOf(MotionEvent.TOOL_TYPE_STYLUS, MotionEvent.TOOL_TYPE_ERASER, MotionEvent.TOOL_TYPE_FINGER)) return true
                pointer = event.getPointerId(actionIndex)
                erasing = manualErase || tool == MotionEvent.TOOL_TYPE_ERASER ||
                    event.isButtonPressed(MotionEvent.BUTTON_STYLUS_PRIMARY) ||
                    event.isButtonPressed(MotionEvent.BUTTON_STYLUS_SECONDARY)
                requestUnbufferedDispatch(event)
                penDown()
                if (!erasing) { active = JSONArray(); activePath = Path() }
                parent?.requestDisallowInterceptTouchEvent(true)
            }
            val index = event.findPointerIndex(pointer)
            if (index >= 0 && event.actionMasked in listOf(MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_MOVE, MotionEvent.ACTION_UP, MotionEvent.ACTION_POINTER_UP)) {
                val rect = imageRect(RectF(0f, 0f, width.toFloat(), height.toFloat()))
                fun point(x: Float, y: Float) {
                    if (!rect.contains(x, y)) return
                    val nx = (x - rect.left) / rect.width(); val ny = (y - rect.top) / rect.height()
                    if (erasing) {
                        for (s in strokes.length() - 1 downTo 0) {
                            val points = strokes.getJSONArray(s)
                            if ((0 until points.length()).any { p ->
                                val v = points.getJSONArray(p)
                                kotlin.math.hypot((v.getDouble(0) - nx) * rect.width(), (v.getDouble(1) - ny) * rect.height()) < 16 * resources.displayMetrics.density
                            }) { strokes.remove(s); paths.removeAt(s); dirty = true; committedLayer.invalidate() }
                        }
                    } else active?.let { points ->
                        val x = nx * image.width; val y = ny * image.height
                        if (points.length() == 0) { activePath?.moveTo(x, y); activePath?.lineTo(x + .001f, y) }
                        else activePath?.lineTo(x, y)
                        points.put(JSONArray().put(nx.toDouble()).put(ny.toDouble()))
                    }
                }
                for (h in 0 until event.historySize) point(event.getHistoricalX(index, h), event.getHistoricalY(index, h))
                point(event.getX(index), event.getY(index)); activeLayer.invalidate()
            }
            if (event.actionMasked == MotionEvent.ACTION_CANCEL ||
                (event.actionMasked in listOf(MotionEvent.ACTION_UP, MotionEvent.ACTION_POINTER_UP) && event.getPointerId(actionIndex) == pointer)) finishStroke()
            return true // Ink never turns the underlying book page.
        }
        fun finishStroke() {
            active?.let { if (it.length() > 0) { strokes.put(it); paths.add(checkNotNull(activePath)); dirty = true } }
            active = null; activePath = null; pointer = -1
            if (dirty) { dirty = false; committedLayer.invalidate(); changed() }
            activeLayer.invalidate()
        }
        fun undo() { finishStroke(); if (strokes.length() > 0) {
            strokes.remove(strokes.length() - 1); paths.removeAt(paths.lastIndex)
            changed(); committedLayer.invalidate()
        } }
    }
}
