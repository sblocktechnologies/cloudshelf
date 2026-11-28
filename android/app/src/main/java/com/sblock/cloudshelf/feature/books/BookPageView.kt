package com.sblock.cloudshelf.feature.books

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.os.Handler
import android.os.Looper
import android.view.MotionEvent
import android.view.PixelCopy
import android.view.View
import android.view.ViewConfiguration
import android.view.animation.DecelerateInterpolator
import android.webkit.WebView
import android.widget.FrameLayout
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** Native interactive page curl. Publication JavaScript and remote resources stay disabled. */
import com.sblock.cloudshelf.feature.reader.PageCurlPainter

class BookPageView(context: Context, private val turn: (Boolean) -> Unit) : FrameLayout(context) {
    class PageWebView(context: Context) : WebView(context) {
        /** The page is about to take a new size, given in pixels. */
        var onViewportChanging: ((Int, Int) -> Unit)? = null
        internal var readerLayout: ResolvedReaderLayout = ResolvedReaderLayout.HORIZONTAL
            set(value) {
                if (field == value) return
                field = value
                verticalPageIndex = 0
                verticalLastPage = -1
            }
        private var verticalPageIndex = 0
        private var verticalLastPage = -1
        private var gestureViewportX: Int? = null
        private var touchDownX = 0f
        private var touchDownY = 0f
        private var touchDownTime = 0L
        /** Chromium's measured column stride in pixels ([horizontalPagePitch]); 0 until measured. */
        internal var horizontalPagePitch = 0
        override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
            if (w != oldw) horizontalPagePitch = 0
            // Suspend bookmark writes BEFORE WebView reports scroll changes for the new extent.
            if (w != oldw || h != oldh) onViewportChanging?.invoke(w, h)
            super.onSizeChanged(w, h, oldw, oldh)
        }
        private val pageGrid: ReaderPageGrid get() = ReaderPageGrid(
            viewportWidth = width,
            scrollExtent = computeHorizontalScrollRange(),
            vertical = readerLayout.vertical,
            pagePitch = horizontalPagePitch,
        )
        val lastPage: Int get() = if (readerLayout.vertical && verticalLastPage >= 0) verticalLastPage else pageGrid.lastPage
        val pageIndex: Int get() = if (readerLayout.vertical) {
            verticalPageIndex.coerceIn(0, lastPage)
        } else {
            pageGrid.pageAt(scrollX)
        }
        val pageFraction: Float get() = if (lastPage == 0) 0f else pageIndex.toFloat() / lastPage
        fun lockGestureViewport() { gestureViewportX = scrollX }
        fun unlockGestureViewport() { gestureViewportX = null }
        override fun onTouchEvent(event: MotionEvent): Boolean {
            if (event.actionMasked == MotionEvent.ACTION_DOWN) {
                touchDownX = event.x
                touchDownY = event.y
                touchDownTime = event.eventTime
            } else if (event.actionMasked == MotionEvent.ACTION_MOVE && gestureViewportX != null &&
                event.eventTime - touchDownTime < ViewConfiguration.getLongPressTimeout() &&
                abs(event.x - touchDownX) > abs(event.y - touchDownY)) {
                // The parent owns page drags. Do not let Chromium compositor-pan before
                // interception, because its snap-back is visible as a small page jitter.
                return true
            }
            return super.onTouchEvent(event)
        }
        override fun scrollTo(x: Int, y: Int) {
            val lockedX = gestureViewportX
            super.scrollTo(lockedX ?: x, if (lockedX == null) y else 0)
        }
        fun resetPagePosition() {
            verticalPageIndex = 0
            verticalLastPage = -1
        }

        fun openPage(index: Int) {
            val logical = index.coerceIn(0, lastPage)
            if (!readerLayout.vertical) {
                scrollTo(pageGrid.physicalOffset(logical), 0)
                return
            }
            verticalPageIndex = logical
            // Android WebView accepts a negative View.scrollX but Samsung Chromium does not
            // apply that native offset to vertical-rl compositor pixels. Chromium scrolls its own
            // layout viewport along the measured line grid: reading starts at CSS offset zero and
            // every later page is exactly one grid stride more negative.
            evaluateJavascript(verticalPageScript(logical)) { result ->
                val values = Regex("-?\\d+").findAll(result).mapNotNull { it.value.toIntOrNull() }.toList()
                if (values.size >= 2) {
                    verticalPageIndex = values[0].coerceAtLeast(0)
                    verticalLastPage = values[1].coerceAtLeast(0)
                }
            }
        }
        override fun flingScroll(vx: Int, vy: Int) { /* Turns snap to complete columns. */ }
    }

    val page = PageWebView(context)
    var turning = false
        private set
    var animateTurns = true
    internal var readerLayout: ResolvedReaderLayout = ResolvedReaderLayout.HORIZONTAL
        set(value) {
            if (field == value) return
            field = value
            page.readerLayout = value
        }
    var onTurnCancellationRequested: (() -> Unit)? = null
    var onTurnFinished: ((Boolean) -> Unit)? = null
    /** The turn will land: a tap or fling as it starts, a held curl when the finger lets go. */
    var onTurnCommitted: (() -> Unit)? = null
    /** The curl starts falling back to the page it came from. */
    var onTurnCancelling: (() -> Unit)? = null
    val hasTurnBitmap: Boolean get() = turnBitmap?.isRecycled == false
    val hasFrozenPage: Boolean get() = frozenPage != null
    val hasVisibleFrozenPage: Boolean get() = frozenPage?.visibility == View.VISIBLE
    val awaitingInteractiveNavigation: Boolean get() = interactiveNavigationPending
    val shouldRestoreOriginOnInterruption: Boolean
        get() = turning && (interactiveTurn || cancellationPending || waitingForCancellationRestore)
    val turnProgress: Float get() = overlay?.progress ?: 0f
    val turnTouchY: Float get() = overlay?.touchY ?: 0f
    val turnStartsAtTop: Boolean get() = overlay?.fromTop == true
    var lastSnapshotUsedPixelCopy = false
        private set
    val awaitingCancellationRestore: Boolean get() = waitingForCancellationRestore

    private var curlBackColor = Color.WHITE
    private var downX = 0f
    private var downY = 0f
    private var downTime = 0L
    private var horizontal = false
    private var cancelledGesture = false
    private var gestureRequested = false
    private var gestureForward = true
    private var gestureCurlForward = true
    private var gestureProgress = 0f
    private var gestureTouchY = 0f
    private var gestureFromTop = false
    private var interactiveTurn = false
    private var interactiveOriginUnchanged = false
    private var interactiveNavigationPending = false
    private var incomingReady = false
    private var pendingCompletion = false
    private var cancellationPending = false
    private var waitingForCancellationRestore = false
    private var overlay: PageCurlOverlay? = null
    private var frozenPage: PageSnapshotView? = null
    private var turnBitmap: Bitmap? = null
    private var preparingInteractive = false
    private var preparedSnapshot: Bitmap? = null
    private var pendingRelease: Boolean? = null
    private var captureGeneration = 0L
    private val mainHandler = Handler(Looper.getMainLooper())
    private var generation = 0L

    // A touch that began while a page was turning: on release it asks for one more turn.
    private var queuedGestureActive = false
    private var queuedDownX = 0f
    private var queuedDownY = 0f
    private var queuedDownTime = 0L
    /** More turns are waiting: finish this one quickly. Cleared when the turn ends. */
    private var hurried = false

    private var animating = false
    private var animationStartedAt = 0L
    private var animationDuration = 0L
    private var animationFrom = 0f
    private var animationTo = 0f
    private var animationFinished: (() -> Unit)? = null
    private val easing = DecelerateInterpolator(1.5f)
    private val frame = object : Runnable {
        override fun run() {
            if (!animating) return
            val elapsed = android.os.SystemClock.uptimeMillis() - animationStartedAt
            val amount = (elapsed.toFloat() / animationDuration.coerceAtLeast(1L)).coerceIn(0f, 1f)
            setCurlProgress(animationFrom + (animationTo - animationFrom) * easing.getInterpolation(amount))
            if (amount >= 1f) {
                animating = false
                val completed = animationFinished
                animationFinished = null
                completed?.invoke()
            } else postOnAnimation(this)
        }
    }
    private val timeout = Runnable { if (turning) cancelAndRestore() }
    private val cancellationFallback = Runnable { if (turning && waitingForCancellationRestore) finishTurn(false) }

    init {
        setBackgroundColor(Color.WHITE)
        clipChildren = true
        addView(page, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
    }

    override fun setBackgroundColor(color: Int) {
        curlBackColor = color
        super.setBackgroundColor(color)
    }

    override fun onInterceptTouchEvent(event: MotionEvent): Boolean {
        // While a page turns, or while it is being copied to turn, a touch is a request for one more turn.
        if (turning || capturingTurn) {
            if (event.actionMasked == MotionEvent.ACTION_DOWN) beginQueuedGesture(event)
            return true
        }
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                page.lockGestureViewport()
                downX = event.x
                downY = event.y
                downTime = event.eventTime
                horizontal = false
                cancelledGesture = false
                gestureRequested = false
                gestureProgress = 0f
                gestureTouchY = event.y
                gestureFromTop = event.y < height * .5f
            }
            MotionEvent.ACTION_POINTER_DOWN -> cancelledGesture = true
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                if (!preparingInteractive && !turning) page.unlockGestureViewport()
            }
            MotionEvent.ACTION_MOVE -> {
                val dx = event.x - downX
                val dy = event.y - downY
                val slop = ViewConfiguration.get(context).scaledTouchSlop
                if (abs(dy) > slop && abs(dy) > abs(dx)) {
                    cancelledGesture = true
                    horizontal = true // Consume vertical drags without moving off the page grid.
                    return true
                }
                // Leave text selection and long presses to WebView.
                if (!cancelledGesture && event.eventTime - downTime < ViewConfiguration.getLongPressTimeout() &&
                    abs(dx) > slop && abs(dx) > abs(dy) * 1.5f) {
                    horizontal = true
                    parent?.requestDisallowInterceptTouchEvent(true)
                    // Vertical Chromium scrolling is asynchronous. Finish its swipe as one
                    // reliable snapped turn instead of racing an interactive bitmap curl.
                    if (animateTurns && !readerLayout.vertical) {
                        gestureCurlForward = dx < 0f
                        gestureForward = logicalForwardForPhysicalLeft(
                            gestureCurlForward, readerLayout.pageProgression,
                        )
                        gestureProgress = pageCurlDragProgress(abs(dx), width)
                        gestureTouchY = event.y
                        gestureRequested = true
                        prepareInteractiveTurn()
                    }
                    return true
                }
            }
        }
        return false
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (preparingInteractive) {
            when (event.actionMasked) {
                MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_CANCEL -> {
                    cancelledGesture = true
                    pendingRelease = false
                    horizontal = false
                    page.unlockGestureViewport()
                }
                MotionEvent.ACTION_MOVE -> {
                    val directed = if (gestureCurlForward) downX - event.x else event.x - downX
                    gestureProgress = pageCurlDragProgress(directed, width)
                    gestureTouchY = event.y
                }
                MotionEvent.ACTION_UP -> {
                    val directed = if (gestureCurlForward) downX - event.x else event.x - downX
                    gestureProgress = pageCurlDragProgress(directed, width)
                    gestureTouchY = event.y
                    val seconds = ((event.eventTime - downTime).coerceAtLeast(1L) / 1000f)
                    val velocityDp = directed / resources.displayMetrics.density / seconds
                    pendingRelease = !cancelledGesture && pageCurlReleaseCompletes(gestureProgress, velocityDp)
                    if (pendingRelease == false) horizontal = false
                }
            }
            return true
        }
        if (turning && interactiveTurn) {
            when (event.actionMasked) {
                MotionEvent.ACTION_POINTER_DOWN -> {
                    cancelledGesture = true
                    cancelAndRestore()
                }
                MotionEvent.ACTION_MOVE -> {
                    val directed = if (gestureCurlForward) downX - event.x else event.x - downX
                    gestureProgress = pageCurlDragProgress(directed, width)
                    gestureTouchY = event.y
                    setCurlProgress(gestureProgress, event.y)
                }
                MotionEvent.ACTION_UP -> {
                    val directed = if (gestureCurlForward) downX - event.x else event.x - downX
                    val progress = pageCurlDragProgress(directed, width)
                    val seconds = ((event.eventTime - downTime).coerceAtLeast(1L) / 1000f)
                    val velocityDp = directed / resources.displayMetrics.density / seconds
                    interactiveTurn = false
                    horizontal = false
                    if (!cancelledGesture && pageCurlReleaseCompletes(progress, velocityDp)) requestCompletion()
                    else cancelAndRestore()
                }
                MotionEvent.ACTION_CANCEL -> {
                    interactiveTurn = false
                    horizontal = false
                    cancelAndRestore()
                }
            }
            return true
        }
        if (turning || queuedGestureActive) {
            trackQueuedGesture(event)
            return true
        }
        if (!horizontal) return super.onTouchEvent(event)
        if (event.actionMasked == MotionEvent.ACTION_POINTER_DOWN) cancelledGesture = true
        if (event.actionMasked == MotionEvent.ACTION_UP) {
            val result = pageSwipeDirection(event.x - downX, event.y - downY, 48 * resources.displayMetrics.density)
            if (!gestureRequested && !cancelledGesture && result != 0) {
                val physicalLeft = result > 0
                turn(logicalForwardForPhysicalLeft(physicalLeft, readerLayout.pageProgression))
            }
            horizontal = false
            if (!turning) page.unlockGestureViewport()
        } else if (event.actionMasked == MotionEvent.ACTION_CANCEL) {
            horizontal = false
            page.unlockGestureViewport()
        }
        return true
    }

    private fun beginQueuedGesture(event: MotionEvent) {
        queuedGestureActive = true
        queuedDownX = event.x
        queuedDownY = event.y
        queuedDownTime = event.eventTime
    }

    /**
     * A tap or swipe made while a page is turning. It is not lost: on release it asks for the next turn,
     * which the reader queues behind this one (see [hurry]).
     */
    private fun trackQueuedGesture(event: MotionEvent) {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> beginQueuedGesture(event)
            MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_CANCEL -> queuedGestureActive = false
            MotionEvent.ACTION_UP -> {
                if (!queuedGestureActive) return
                queuedGestureActive = false
                val forward = queuedTurnGesture(
                    queuedDownX, event.x - queuedDownX, event.y - queuedDownY, event.eventTime - queuedDownTime, width,
                    ViewConfiguration.get(context).scaledTouchSlop.toFloat(), 48 * resources.displayMetrics.density,
                    ViewConfiguration.getLongPressTimeout().toLong(), readerLayout.pageProgression,
                ) ?: return
                turn(forward)
            }
        }
    }

    /**
     * Another turn is waiting behind this one: let this one land quickly rather than play its whole
     * curl. A held curl is left to the finger; it lands quickly once released.
     */
    fun hurry() {
        if (!turning || hurried) return
        hurried = true
        if (animating && !cancellationPending && animationTo >= 1f) {
            val finished = animationFinished
            animateTo(1f) { finished?.invoke() }
        }
    }

    private fun prepareInteractiveTurn() {
        if (preparingInteractive || turning || width <= 0 || height <= 0) return
        preparingInteractive = true
        pendingRelease = null
        val request = ++captureGeneration
        captureVisiblePage { bitmap, usedPixelCopy ->
            if (request != captureGeneration || !preparingInteractive) {
                bitmap.recycle()
                return@captureVisiblePage
            }
            val release = pendingRelease
            if (release == false) {
                preparingInteractive = false
                bitmap.recycle()
                gestureRequested = false
                gestureProgress = 0f
                page.unlockGestureViewport()
                return@captureVisiblePage
            }
            preparedSnapshot = bitmap
            lastSnapshotUsedPixelCopy = usedPixelCopy
            preparingInteractive = false
            horizontal = true
            val preparedProgress = gestureProgress
            val preparedTouchY = gestureTouchY
            beginTurn(gestureForward)
            setCurlProgress(preparedProgress, preparedTouchY)
            val destinationRequested = requestInteractiveNavigation()
            if (release == true && destinationRequested && turning) {
                interactiveTurn = false
                horizontal = false
                requestCompletion()
            }
        }
    }

    /** True from a tap until its page image has been copied off the screen, a frame or two later. */
    var capturingTurn = false
        private set

    /**
     * Copies the page as it is on screen, then runs [turn], whose [beginTurn] curls that copy. A tap or
     * fling turn starts here: redrawing the page into an image on the UI thread instead held every turn
     * up by tens of milliseconds before it could begin.
     */
    fun captureForTurn(turn: () -> Unit) {
        if (capturingTurn) return
        if (!animateTurns || turning || preparingInteractive || width <= 0 || height <= 0 || !isAttachedToWindow) {
            turn()
            return
        }
        capturingTurn = true
        val request = ++captureGeneration
        captureVisiblePage { bitmap, usedPixelCopy ->
            capturingTurn = false
            if (request != captureGeneration || turning || preparingInteractive || !isAttachedToWindow) {
                // A drag took over, or the reader closed, while the copy was being made.
                bitmap.recycle()
                return@captureVisiblePage
            }
            // Start the texture upload now, so the curl's first frame does not wait for it.
            bitmap.prepareToDraw()
            preparedSnapshot = bitmap
            lastSnapshotUsedPixelCopy = usedPixelCopy
            turn()
            // A turn that did not begin (the end of the book) leaves the copy unused.
            preparedSnapshot?.let { unused ->
                if (unused === bitmap) {
                    preparedSnapshot = null
                    unused.recycle()
                }
            }
        }
    }

    private fun captureVisiblePage(result: (Bitmap, Boolean) -> Unit) {
        val scale = min(1f, sqrt(MAX_SNAPSHOT_PIXELS.toFloat() / (width.toLong() * height).coerceAtLeast(1L)))
        val bitmapWidth = max(1, (width * scale).roundToInt())
        val bitmapHeight = max(1, (height * scale).roundToInt())
        val bitmap = Bitmap.createBitmap(bitmapWidth, bitmapHeight, Bitmap.Config.ARGB_8888)
        val activity = generateSequence(context as Context?) { (it as? ContextWrapper)?.baseContext }
            .filterIsInstance<Activity>().firstOrNull()
        if (activity == null || !isAttachedToWindow || scale < .999f) {
            drawSnapshot(bitmap)
            result(bitmap, false)
            return
        }
        val location = IntArray(2)
        getLocationInWindow(location)
        val source = Rect(location[0], location[1], location[0] + width, location[1] + height)
        PixelCopy.request(activity.window, source, bitmap, { status ->
            if (status == PixelCopy.SUCCESS) result(bitmap, true)
            else {
                drawSnapshot(bitmap)
                result(bitmap, false)
            }
        }, mainHandler)
    }

    private fun requestInteractiveNavigation(): Boolean {
        if (!turning || !interactiveOriginUnchanged || interactiveNavigationPending) return false
        interactiveNavigationPending = true
        turn(gestureForward)
        // A boundary turn does not enter BookReaderActivity's navigation path.
        if (interactiveNavigationPending) {
            interactiveNavigationPending = false
            cancelAndRestore()
            return false
        }
        return true
    }

    fun commitInteractiveNavigation(): Boolean {
        if (!turning || !interactiveNavigationPending) return false
        interactiveNavigationPending = false
        interactiveOriginUnchanged = false
        return true
    }

    private fun drawSnapshot(bitmap: Bitmap) {
        val canvas = Canvas(bitmap)
        canvas.drawColor(solidColor.takeIf { it != 0 } ?: Color.WHITE)
        canvas.scale(bitmap.width.toFloat() / width, bitmap.height.toFloat() / height)
        draw(canvas)
    }

    fun beginTurn(forward: Boolean) {
        page.unlockGestureViewport()
        val prepared = preparedSnapshot
        preparedSnapshot = null
        val curlForward = physicalLeftForLogicalForward(forward, readerLayout.pageProgression)
        val requestedInteractively = gestureRequested && horizontal && gestureForward == forward &&
            gestureCurlForward == curlForward && animateTurns
        val initialProgress = gestureProgress
        val initialTouchY = gestureTouchY
        val initialFromTop = gestureFromTop
        clearTurnVisuals()
        // clearTurnVisuals resets the drag direction; the rest of this drag still measures against it.
        gestureCurlForward = curlForward
        turning = true
        incomingReady = false
        pendingCompletion = false
        cancellationPending = false
        waitingForCancellationRestore = false
        interactiveTurn = requestedInteractively
        interactiveOriginUnchanged = requestedInteractively
        interactiveNavigationPending = false
        com.sblock.cloudshelf.feature.reader.TurnFrames.begin(
            generateSequence(context as Context?) { (it as? ContextWrapper)?.baseContext }.filterIsInstance<Activity>().firstOrNull()?.window,
            if (requestedInteractively) "epub drag" else "epub tap",
        )
        if (width > 0 && height > 0 && animateTurns) {
            val scale = min(1f, sqrt(MAX_SNAPSHOT_PIXELS.toFloat() / (width.toLong() * height).coerceAtLeast(1L)))
            val bitmapWidth = max(1, (width * scale).roundToInt())
            val bitmapHeight = max(1, (height * scale).roundToInt())
            val bitmap = prepared?.takeIf { it.width == bitmapWidth && it.height == bitmapHeight } ?: run {
                prepared?.recycle()
                lastSnapshotUsedPixelCopy = false
                Bitmap.createBitmap(bitmapWidth, bitmapHeight, Bitmap.Config.ARGB_8888).also(::drawSnapshot)
            }
            turnBitmap = bitmap
            frozenPage = PageSnapshotView(context, bitmap, bitmapWidth != width).also {
                if (interactiveTurn) it.visibility = View.INVISIBLE
                addView(it, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
            }
            overlay = PageCurlOverlay(
                context, bitmap, curlForward,
                fromTop = if (interactiveTurn) initialFromTop else false,
                filterBitmap = bitmapWidth != width || bitmapHeight != height,
                backColor = curlBackColor,
            ).also {
                it.touchY = if (interactiveTurn) initialTouchY else height * .75f
                addView(it, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
            }
            setCurlProgress(if (interactiveTurn) initialProgress else 0f)
        } else prepared?.recycle()
        postDelayed(timeout, NAVIGATION_TIMEOUT_MS)
    }

    fun revealTurn() {
        if (!turning) return
        if (waitingForCancellationRestore) {
            completeCancellation()
            return
        }
        val outgoing = overlay
        if (outgoing == null) {
            finishTurn(true)
            return
        }
        val request = generation
        page.postVisualStateCallback(request, object : WebView.VisualStateCallback() {
            override fun onComplete(requestId: Long) {
                if (!turning || requestId != generation || cancellationPending || waitingForCancellationRestore) return
                incomingReady = true
                // Navigation arrived, so the timeout no longer applies. A held curl waits for the finger.
                removeCallbacks(timeout)
                // The exact PixelCopy snapshot remains the curling front. Once Chromium
                // has presented the destination, expose that live page below the curl.
                frozenPage?.visibility = View.INVISIBLE
                if (pendingCompletion && !animating) finishCompletionAnimation()
                else if (!interactiveTurn && !pendingCompletion) requestCompletion()
            }
        })
    }

    fun completeCancellation() {
        if (!turning || !waitingForCancellationRestore) return
        finishTurn(false)
    }

    fun endTurn() {
        clearTurnVisuals()
    }

    private fun requestCompletion() {
        if (!turning) return
        pendingCompletion = true
        onTurnCommitted?.invoke()
        if (overlay == null) {
            finishTurn(true)
        } else if (incomingReady) {
            finishCompletionAnimation()
        } else {
            animateTo(min(turnProgress.coerceAtLeast(.35f), HOLD_PROGRESS)) {
                if (incomingReady) finishCompletionAnimation()
            }
        }
    }

    private fun finishCompletionAnimation() {
        pendingCompletion = false
        animateTo(1f) { finishTurn(true) }
    }

    private fun cancelAndRestore() {
        if (!turning || cancellationPending || waitingForCancellationRestore) return
        pendingCompletion = false
        cancellationPending = true
        onTurnCancelling?.invoke()
        interactiveTurn = false
        val canFinishWithoutRestore = interactiveOriginUnchanged
        animateTo(0f) {
            if (!turning) return@animateTo
            if (canFinishWithoutRestore) {
                finishTurn(false)
            } else {
                waitingForCancellationRestore = true
                removeCallbacks(timeout)
                postDelayed(cancellationFallback, CANCELLATION_FALLBACK_MS)
                onTurnCancellationRequested?.invoke() ?: finishTurn(false)
            }
        }
    }

    private fun animateTo(target: Float, finished: () -> Unit) {
        removeCallbacks(frame)
        animating = false
        animationFinished = null
        val start = turnProgress
        if (overlay == null || abs(target - start) < .001f) {
            setCurlProgress(target)
            finished()
            return
        }
        animationFrom = start
        animationTo = target
        animationStartedAt = android.os.SystemClock.uptimeMillis()
        animationDuration = if (hurried && !cancellationPending) {
            max(24L, (HURRIED_TURN_DURATION_MS * abs(target - start)).roundToInt().toLong())
        } else max(90L, (TURN_DURATION_MS * abs(target - start)).roundToInt().toLong())
        animationFinished = finished
        animating = true
        postOnAnimation(frame)
    }

    private fun setCurlProgress(value: Float, touchY: Float? = null) {
        overlay?.let {
            if (touchY != null) it.touchY = touchY.coerceIn(0f, height.toFloat())
            it.progress = value.coerceIn(0f, 1f)
        }
    }

    private fun finishTurn(completed: Boolean) {
        com.sblock.cloudshelf.feature.reader.TurnFrames.end()
        clearTurnVisuals()
        onTurnFinished?.invoke(completed)
    }

    private fun clearTurnVisuals() {
        generation++
        captureGeneration++
        preparingInteractive = false
        pendingRelease = null
        preparedSnapshot?.takeUnless { it.isRecycled }?.recycle()
        preparedSnapshot = null
        removeCallbacks(timeout)
        removeCallbacks(cancellationFallback)
        removeCallbacks(frame)
        animating = false
        animationFinished = null
        val outgoing = overlay
        val frozen = frozenPage
        outgoing?.visibility = View.GONE
        frozen?.visibility = View.GONE
        outgoing?.release()
        frozen?.release()
        // PageWebView can report a size change while FrameLayout is iterating children.
        // Always defer structural removal so API 26 never observes a null child mid-layout.
        if (outgoing != null || frozen != null) post {
            outgoing?.let(::removeView)
            frozen?.let(::removeView)
        }
        overlay = null
        frozenPage = null
        turnBitmap?.takeUnless { it.isRecycled }?.recycle()
        turnBitmap = null
        page.unlockGestureViewport()
        turning = false
        incomingReady = false
        pendingCompletion = false
        cancellationPending = false
        waitingForCancellationRestore = false
        interactiveTurn = false
        interactiveOriginUnchanged = false
        interactiveNavigationPending = false
        hurried = false
        gestureRequested = false
        gestureCurlForward = true
        gestureProgress = 0f
        gestureTouchY = 0f
        gestureFromTop = false
        page.translationX = 0f
    }

    override fun onDetachedFromWindow() {
        clearTurnVisuals()
        super.onDetachedFromWindow()
    }

    private class PageSnapshotView(
        context: Context,
        private var bitmap: Bitmap?,
        filterBitmap: Boolean,
    ) : View(context) {
        private val paint = Paint(if (filterBitmap) Paint.FILTER_BITMAP_FLAG else 0)
        private val target = RectF()

        override fun onDraw(canvas: Canvas) {
            val image = bitmap ?: return
            target.set(0f, 0f, width.toFloat(), height.toFloat())
            canvas.drawBitmap(image, null, target, paint)
        }

        fun release() { bitmap = null }
    }

    private class PageCurlOverlay(
        context: Context,
        private var bitmap: Bitmap?,
        private val forward: Boolean,
        val fromTop: Boolean,
        filterBitmap: Boolean,
        private val backColor: Int,
    ) : View(context) {
        var progress = 0f
            set(value) {
                field = value.coerceIn(0f, 1f)
                invalidate()
            }
        var touchY = 0f
            set(value) {
                field = value
                invalidate()
            }
        private val painter = PageCurlPainter(filterBitmap)

        override fun onDraw(canvas: Canvas) {
            val image = bitmap ?: return
            painter.draw(canvas, image, width, height, progress, forward, fromTop, touchY, backColor, resources.displayMetrics.density)
        }

        fun release() { bitmap = null }
    }

    companion object {
        private const val MAX_SNAPSHOT_PIXELS = 5_500_000
        private const val HOLD_PROGRESS = .86f
        private const val TURN_DURATION_MS = 260f
        /** A turn with more queued behind it: quick, but still seen to turn. */
        private const val HURRIED_TURN_DURATION_MS = 110f
        private const val NAVIGATION_TIMEOUT_MS = 2500L
        private const val CANCELLATION_FALLBACK_MS = 2000L
    }
}
