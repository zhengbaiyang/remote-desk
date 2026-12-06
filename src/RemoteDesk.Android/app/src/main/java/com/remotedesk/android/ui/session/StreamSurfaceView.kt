package com.remotedesk.android.ui.session

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.view.GestureDetector
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputConnectionWrapper
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.viewinterop.AndroidView
import com.remotedesk.android.policies.AndroidKeyMapper
import com.remotedesk.android.policies.AndroidStickyModifiers
import com.remotedesk.android.policies.StreamViewportMapper
import com.remotedesk.android.streaming.StreamSessionManager
import com.remotedesk.android.streaming.StreamSessionManager.Companion.BTN_ACTION_PRESS
import com.remotedesk.android.streaming.StreamSessionManager.Companion.BTN_ACTION_RELEASE
import com.remotedesk.android.streaming.StreamSessionManager.Companion.BTN_LEFT
import com.remotedesk.android.streaming.StreamSessionManager.Companion.BTN_RIGHT
import com.remotedesk.android.ui.viewmodel.AndroidTouchMode
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.roundToInt

private class VirtualCursorOverlayView(context: Context) : View(context) {
    private val density = context.resources.displayMetrics.density
    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        style = Paint.Style.FILL
    }
    private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.BLACK
        style = Paint.Style.STROKE
        strokeWidth = 1.4f * density
        strokeJoin = Paint.Join.ROUND
    }
    private val cursorPath = Path().apply {
        moveTo(0f, 0f)
        lineTo(0f, 18f * density)
        lineTo(4.5f * density, 14f * density)
        lineTo(8.2f * density, 21f * density)
        lineTo(10.6f * density, 19.8f * density)
        lineTo(7.0f * density, 12.8f * density)
        lineTo(12.5f * density, 12.5f * density)
        close()
    }

    var cursorX: Float = 0f
    var cursorY: Float = 0f
    var showCursor: Boolean = true
        set(value) {
            if (field != value) {
                field = value
                visibility = if (value) VISIBLE else GONE
                invalidate()
            }
        }

    fun updatePosition(x: Float, y: Float) {
        cursorX = x
        cursorY = y
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        if (!showCursor) return
        canvas.save()
        canvas.translate(cursorX, cursorY)
        canvas.drawPath(cursorPath, fillPaint)
        canvas.drawPath(cursorPath, strokePaint)
        canvas.restore()
    }
}

private class RemoteImeEditText(context: Context) : EditText(context) {
    var onDeleteBackwardEmpty: (() -> Unit)? = null
    var onEnterPressed: (() -> Unit)? = null

    init {
        isSingleLine = true
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_ACTION_NONE
        background = null
        setTextColor(Color.TRANSPARENT)
        isCursorVisible = false
        alpha = 0.01f
    }

    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? {
        val base = super.onCreateInputConnection(outAttrs) ?: return null
        return object : InputConnectionWrapper(base, true) {
            override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean {
                val len = text?.length ?: 0
                if (len <= 1 && beforeLength > 0) {
                    onDeleteBackwardEmpty?.invoke()
                    return true
                }
                return super.deleteSurroundingText(beforeLength, afterLength)
            }

            override fun sendKeyEvent(event: KeyEvent): Boolean {
                if (event.action == KeyEvent.ACTION_DOWN) {
                    if (event.keyCode == KeyEvent.KEYCODE_DEL && (text?.length ?: 0) <= 1) {
                        onDeleteBackwardEmpty?.invoke()
                        return true
                    }
                    if (event.keyCode == KeyEvent.KEYCODE_ENTER || event.keyCode == KeyEvent.KEYCODE_NUMPAD_ENTER) {
                        onEnterPressed?.invoke()
                        return true
                    }
                }
                return super.sendKeyEvent(event)
            }
        }
    }
}

class RemoteStreamHostView(context: Context) : FrameLayout(context) {
    val surfaceView = SurfaceView(context)
    private val cursorOverlay = VirtualCursorOverlayView(context)
    private val imeEditText = RemoteImeEditText(context)

    var session: StreamSessionManager? = null
    var streamWidth: Int = 1920
        set(value) {
            if (field != value && value > 0) {
                field = value
                clampVirtualCursor()
                requestLayout()
                updateCursorOverlayPosition()
            }
        }
    var streamHeight: Int = 1080
        set(value) {
            if (field != value && value > 0) {
                field = value
                clampVirtualCursor()
                requestLayout()
                updateCursorOverlayPosition()
            }
        }
    var touchMode: AndroidTouchMode = AndroidTouchMode.TRACKPAD
        set(value) {
            if (field != value) {
                field = value
                cursorOverlay.showCursor = (value == AndroidTouchMode.TRACKPAD)
                updateCursorOverlayPosition()
            }
        }
    var trackpadSensitivity: Float = 1.25f
    var stickyModifiers: AndroidStickyModifiers = AndroidStickyModifiers()

    var onSurfaceReady: ((Surface, Int, Int) -> Unit)? = null
    var onSurfaceSizeChanged: ((Int, Int) -> Unit)? = null
    var onSurfaceDestroyed: (() -> Unit)? = null
    var onZoomChanged: ((Float) -> Unit)? = null
    var onImeActiveChanged: ((Boolean) -> Unit)? = null
    var onStickyModifiersConsumed: ((AndroidStickyModifiers) -> Unit)? = null

    private var surfaceAvailable = false
    private var zoomScale = 1.0f
    private var panOffsetX = 0f
    private var panOffsetY = 0f

    private var virtualCursorX = 960f
    private var virtualCursorY = 540f

    private var isDoubleTapDragging = false
    private var doubleTapLastX = 0f
    private var doubleTapLastY = 0f

    private var isPinchZooming = false
    private var pinchPrevFocusX = 0f
    private var pinchPrevFocusY = 0f

    private var twoFingerDownTime = 0L
    private var twoFingerMoved = false
    private var hadMultiTouchInGesture = false
    private var twoFingerStartCenterX = 0f
    private var twoFingerStartCenterY = 0f
    private var lastTwoFingerCenterX = 0f
    private var lastTwoFingerCenterY = 0f

    private var isResettingImeText = false

    private val touchSlop = android.view.ViewConfiguration.get(context).scaledTouchSlop.toFloat()

    private val gestureDetector = GestureDetector(
        context,
        object : GestureDetector.SimpleOnGestureListener() {
            override fun onDown(e: MotionEvent): Boolean = true

            override fun onSingleTapConfirmed(e: MotionEvent): Boolean {
                if (e.pointerCount > 1 || hadMultiTouchInGesture) return false
                sendClickAt(e.x, e.y, BTN_LEFT)
                return true
            }

            override fun onLongPress(e: MotionEvent) {
                if (isDoubleTapDragging || isPinchZooming || hadMultiTouchInGesture || e.pointerCount > 1) return
                performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
                sendClickAt(e.x, e.y, BTN_RIGHT)
            }

            override fun onScroll(
                e1: MotionEvent?,
                e2: MotionEvent,
                distanceX: Float,
                distanceY: Float,
            ): Boolean {
                if (e2.pointerCount > 1 || hadMultiTouchInGesture || isDoubleTapDragging || isPinchZooming) return false
                val dx = -distanceX
                val dy = -distanceY
                if (touchMode == AndroidTouchMode.TRACKPAD) {
                    advanceVirtualCursor(dx, dy)
                    sendCurrentVirtualCursorPosition()
                } else {
                    sendAbsoluteCursorPosition(e2.x, e2.y)
                }
                return true
            }
        },
    ).apply {
        setIsLongpressEnabled(true)
        setOnDoubleTapListener(object : GestureDetector.OnDoubleTapListener {
            override fun onSingleTapConfirmed(e: MotionEvent): Boolean {
                if (hadMultiTouchInGesture) return false
                sendClickAt(e.x, e.y, BTN_LEFT)
                return true
            }

            override fun onDoubleTap(e: MotionEvent): Boolean {
                val sess = session ?: return false
                if (!sess.isStarted) return false
                isDoubleTapDragging = true
                doubleTapLastX = e.x
                doubleTapLastY = e.y
                if (touchMode == AndroidTouchMode.DIRECT_TOUCH) {
                    sendAbsoluteCursorPosition(e.x, e.y)
                } else {
                    sendCurrentVirtualCursorPosition()
                }
                sess.sendMouseButton(BTN_ACTION_PRESS, BTN_LEFT)
                return true
            }

            override fun onDoubleTapEvent(e: MotionEvent): Boolean {
                if (!isDoubleTapDragging) return false
                val sess = session
                when (e.actionMasked) {
                    MotionEvent.ACTION_MOVE -> {
                        if (touchMode == AndroidTouchMode.DIRECT_TOUCH) {
                            sendAbsoluteCursorPosition(e.x, e.y)
                        } else {
                            val dx = e.x - doubleTapLastX
                            val dy = e.y - doubleTapLastY
                            doubleTapLastX = e.x
                            doubleTapLastY = e.y
                            advanceVirtualCursor(dx, dy)
                            sendCurrentVirtualCursorPosition()
                        }
                    }
                    MotionEvent.ACTION_UP,
                    MotionEvent.ACTION_CANCEL,
                    -> {
                        isDoubleTapDragging = false
                        sess?.sendMouseButton(BTN_ACTION_RELEASE, BTN_LEFT)
                    }
                }
                return true
            }
        })
    }

    private val scaleGestureDetector = ScaleGestureDetector(
        context,
        object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
            override fun onScaleBegin(detector: ScaleGestureDetector): Boolean {
                pinchPrevFocusX = detector.focusX
                pinchPrevFocusY = detector.focusY
                return true
            }

            override fun onScale(detector: ScaleGestureDetector): Boolean {
                val factor = detector.scaleFactor
                if (abs(factor - 1f) > 0.015f || zoomScale > 1.02f) {
                    isPinchZooming = true
                }
                if (!isPinchZooming) return false

                val prevScale = zoomScale
                val nextScale = (prevScale * factor).coerceIn(1.0f, 4.0f)
                val ratio = nextScale / prevScale.coerceAtLeast(1.0f)
                val cx = width * 0.5f
                val cy = height * 0.5f
                val anchorDx = pinchPrevFocusX - cx - panOffsetX
                val anchorDy = pinchPrevFocusY - cy - panOffsetY
                val moveDx = detector.focusX - pinchPrevFocusX
                val moveDy = detector.focusY - pinchPrevFocusY

                zoomScale = nextScale
                panOffsetX = (detector.focusX - cx) - anchorDx * ratio + moveDx * 0.5f
                panOffsetY = (detector.focusY - cy) - anchorDy * ratio + moveDy * 0.5f
                pinchPrevFocusX = detector.focusX
                pinchPrevFocusY = detector.focusY

                clampPanOffset()
                applySurfaceZoomPan()
                updateCursorOverlayPosition()
                onZoomChanged?.invoke(zoomScale)
                return true
            }

            override fun onScaleEnd(detector: ScaleGestureDetector) {
                isPinchZooming = false
                if (zoomScale < 1.04f) {
                    resetZoom()
                }
            }
        },
    )

    init {
        setBackgroundColor(Color.BLACK)
        isFocusable = true
        isFocusableInTouchMode = true

        addView(surfaceView, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        addView(cursorOverlay, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        addView(imeEditText, LayoutParams(2, 2))

        imeEditText.translationX = -20f
        imeEditText.translationY = -20f

        configureSurfaceHolder()
        configureImeProxy()
    }

    private fun configureSurfaceHolder() {
        surfaceView.holder.addCallback(object : SurfaceHolder.Callback {
            override fun surfaceCreated(holder: SurfaceHolder) {
                surfaceAvailable = true
                val w = surfaceView.width.coerceAtLeast(1)
                val h = surfaceView.height.coerceAtLeast(1)
                onSurfaceReady?.invoke(holder.surface, w, h)
            }

            override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
                surfaceAvailable = true
                onSurfaceSizeChanged?.invoke(width.coerceAtLeast(1), height.coerceAtLeast(1))
            }

            override fun surfaceDestroyed(holder: SurfaceHolder) {
                surfaceAvailable = false
                onSurfaceDestroyed?.invoke()
            }
        })
    }

    private fun configureImeProxy() {
        imeEditText.setText(SENTINEL_PREFIX)
        imeEditText.setSelection(SENTINEL_PREFIX.length)

        imeEditText.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
            override fun afterTextChanged(s: Editable?) {
                if (isResettingImeText) return
                val text = s?.toString().orEmpty()
                // Wait for IME composing span to commit.
                val composingStart = BaseInputConnection.getComposingSpanStart(s ?: return)
                if (composingStart != -1) return

                if (text.isEmpty()) {
                    resetImeSentinel()
                    sendBackspaceKey()
                    return
                }

                val committed = if (text.startsWith(SENTINEL_PREFIX)) {
                    text.substring(SENTINEL_PREFIX.length)
                } else {
                    text
                }
                resetImeSentinel()
                if (committed.isNotEmpty()) {
                    val sticky = stickyModifiers.copy()
                    AndroidKeyMapper.sendTextWithStickyModifiers(session, committed, sticky)
                    if (sticky != stickyModifiers) {
                        stickyModifiers = sticky
                        onStickyModifiersConsumed?.invoke(sticky)
                    }
                }
            }
        })

        imeEditText.setOnEditorActionListener { _, _, _ ->
            sendEnterKey()
            true
        }

        imeEditText.setOnKeyListener { _, keyCode, event ->
            if (event.action == KeyEvent.ACTION_DOWN) {
                if (keyCode == KeyEvent.KEYCODE_DEL && (imeEditText.text?.length ?: 0) <= 1) {
                    sendBackspaceKey()
                    return@setOnKeyListener true
                }
                if (keyCode == KeyEvent.KEYCODE_ENTER || keyCode == KeyEvent.KEYCODE_NUMPAD_ENTER) {
                    sendEnterKey()
                    return@setOnKeyListener true
                }
            }
            false
        }
    }

    private fun resetImeSentinel() {
        isResettingImeText = true
        imeEditText.setText(SENTINEL_PREFIX)
        imeEditText.setSelection(SENTINEL_PREFIX.length)
        isResettingImeText = false
    }

    fun setImeKeyboardVisible(visible: Boolean) {
        val imm = context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager ?: return
        if (visible) {
            resetImeSentinel()
            imeEditText.requestFocus()
            imm.showSoftInput(imeEditText, InputMethodManager.SHOW_IMPLICIT)
            onImeActiveChanged?.invoke(true)
        } else {
            imm.hideSoftInputFromWindow(imeEditText.windowToken, 0)
            requestFocus()
            onImeActiveChanged?.invoke(false)
        }
    }

    fun resetZoom() {
        zoomScale = 1.0f
        panOffsetX = 0f
        panOffsetY = 0f
        applySurfaceZoomPan()
        updateCursorOverlayPosition()
        onZoomChanged?.invoke(zoomScale)
    }

    fun currentSurfaceSize(): Pair<Int, Int> =
        surfaceView.width.coerceAtLeast(1) to surfaceView.height.coerceAtLeast(1)

    fun handleHardwareKeyEvent(event: KeyEvent): Boolean {
        val sess = session ?: return false
        if (!sess.isStarted) return false
        val mapped = AndroidKeyMapper.mapKeyEvent(event) ?: return false
        val action = when (event.action) {
            KeyEvent.ACTION_DOWN -> StreamSessionManager.KEY_DOWN
            KeyEvent.ACTION_UP -> StreamSessionManager.KEY_UP
            else -> return false
        }
        val mods = AndroidKeyMapper.moonlightModifiers(event.metaState, mapped.isExtended)
        sess.sendKeyEvent(mapped.moonlightKeyCode, action, mods)
        return true
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean =
        if (handleHardwareKeyEvent(event)) true else super.onKeyDown(keyCode, event)

    override fun onKeyUp(keyCode: Int, event: KeyEvent): Boolean =
        if (handleHardwareKeyEvent(event)) true else super.onKeyUp(keyCode, event)

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val hostW = (right - left).coerceAtLeast(1)
        val hostH = (bottom - top).coerceAtLeast(1)
        val rect = StreamViewportMapper.computeLetterboxRect(
            hostWidth = hostW,
            hostHeight = hostH,
            streamWidth = streamWidth.coerceAtLeast(1),
            streamHeight = streamHeight.coerceAtLeast(1),
        )
        surfaceView.layout(
            rect.offsetX,
            rect.offsetY,
            rect.offsetX + rect.drawWidth,
            rect.offsetY + rect.drawHeight,
        )
        cursorOverlay.layout(0, 0, hostW, hostH)
        imeEditText.layout(-20, -20, -18, -18)
        clampPanOffset()
        applySurfaceZoomPan()
        updateCursorOverlayPosition()
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        scaleGestureDetector.onTouchEvent(event)

        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                hadMultiTouchInGesture = false
            }
            MotionEvent.ACTION_POINTER_DOWN -> {
                hadMultiTouchInGesture = true
                if (event.pointerCount == 2) {
                    twoFingerDownTime = System.currentTimeMillis()
                    twoFingerMoved = false
                    val cx = (event.getX(0) + event.getX(1)) * 0.5f
                    val cy = (event.getY(0) + event.getY(1)) * 0.5f
                    twoFingerStartCenterX = cx
                    twoFingerStartCenterY = cy
                    lastTwoFingerCenterX = cx
                    lastTwoFingerCenterY = cy
                }
            }
            MotionEvent.ACTION_MOVE -> {
                if (event.pointerCount == 2) {
                    val cx = (event.getX(0) + event.getX(1)) * 0.5f
                    val cy = (event.getY(0) + event.getY(1)) * 0.5f
                    if (hypot(cx - twoFingerStartCenterX, cy - twoFingerStartCenterY) > touchSlop) {
                        twoFingerMoved = true
                    }
                    if (!isPinchZooming && twoFingerMoved) {
                        val dx = cx - lastTwoFingerCenterX
                        val dy = cy - lastTwoFingerCenterY
                        val sess = session
                        if (sess != null && sess.isStarted) {
                            val scrollV = (dy * 3.5f).roundToInt()
                                .coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
                            val scrollH = (-dx * 3.5f).roundToInt()
                                .coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
                            if (scrollV.toInt() != 0) sess.sendScrollV(scrollV)
                            if (scrollH.toInt() != 0) sess.sendScrollH(scrollH)
                        }
                    }
                    lastTwoFingerCenterX = cx
                    lastTwoFingerCenterY = cy
                }
            }
            MotionEvent.ACTION_POINTER_UP -> {
                if (event.pointerCount == 2 && !twoFingerMoved && !isPinchZooming) {
                    val elapsed = System.currentTimeMillis() - twoFingerDownTime
                    if (elapsed <= 320L) {
                        sendClickAt(twoFingerStartCenterX, twoFingerStartCenterY, BTN_RIGHT)
                    }
                }
            }
            MotionEvent.ACTION_UP,
            MotionEvent.ACTION_CANCEL,
            -> {
                if (isDoubleTapDragging) {
                    isDoubleTapDragging = false
                    session?.sendMouseButton(BTN_ACTION_RELEASE, BTN_LEFT)
                }
            }
        }

        if (event.pointerCount == 1) {
            gestureDetector.onTouchEvent(event)
        }
        return true
    }

    private fun sendBackspaceKey() {
        val sticky = stickyModifiers.copy()
        AndroidKeyMapper.sendVirtualKeyWithStickyModifiers(session, 0x08.toShort(), isExtended = false, sticky = sticky)
        if (sticky != stickyModifiers) {
            stickyModifiers = sticky
            onStickyModifiersConsumed?.invoke(sticky)
        }
    }

    private fun sendEnterKey() {
        val sticky = stickyModifiers.copy()
        AndroidKeyMapper.sendVirtualKeyWithStickyModifiers(session, 0x0D.toShort(), isExtended = false, sticky = sticky)
        if (sticky != stickyModifiers) {
            stickyModifiers = sticky
            onStickyModifiersConsumed?.invoke(sticky)
        }
    }

    private fun applySurfaceZoomPan() {
        surfaceView.pivotX = surfaceView.width * 0.5f
        surfaceView.pivotY = surfaceView.height * 0.5f
        surfaceView.scaleX = zoomScale
        surfaceView.scaleY = zoomScale
        surfaceView.translationX = panOffsetX
        surfaceView.translationY = panOffsetY
    }

    private fun clampPanOffset() {
        if (zoomScale <= 1.01f) {
            panOffsetX = 0f
            panOffsetY = 0f
            return
        }
        val maxX = width * (zoomScale - 1.0f) * 0.55f
        val maxY = height * (zoomScale - 1.0f) * 0.55f
        panOffsetX = panOffsetX.coerceIn(-maxX, maxX)
        panOffsetY = panOffsetY.coerceIn(-maxY, maxY)
    }

    private fun clampVirtualCursor() {
        val refW = streamWidth.coerceAtLeast(1)
        val refH = streamHeight.coerceAtLeast(1)
        virtualCursorX = virtualCursorX.coerceIn(0f, (refW - 1).coerceAtLeast(0).toFloat())
        virtualCursorY = virtualCursorY.coerceIn(0f, (refH - 1).coerceAtLeast(0).toFloat())
    }

    private fun advanceVirtualCursor(dx: Float, dy: Float) {
        val refW = streamWidth.coerceAtLeast(1).toFloat()
        val refH = streamHeight.coerceAtLeast(1).toFloat()
        val hostW = width.coerceAtLeast(1).toFloat()
        val hostH = height.coerceAtLeast(1).toFloat()
        val scaleX = (refW / hostW) * trackpadSensitivity / zoomScale.coerceAtLeast(1.0f)
        val scaleY = (refH / hostH) * trackpadSensitivity / zoomScale.coerceAtLeast(1.0f)
        virtualCursorX += dx * scaleX
        virtualCursorY += dy * scaleY
        clampVirtualCursor()
        updateCursorOverlayPosition()
    }

    private fun updateCursorOverlayPosition() {
        if (touchMode != AndroidTouchMode.TRACKPAD || width <= 0 || height <= 0) return
        val rect = StreamViewportMapper.computeLetterboxRect(
            hostWidth = width,
            hostHeight = height,
            streamWidth = streamWidth.coerceAtLeast(1),
            streamHeight = streamHeight.coerceAtLeast(1),
        )
        val refW = streamWidth.coerceAtLeast(1).toFloat()
        val refH = streamHeight.coerceAtLeast(1).toFloat()
        val baseX = rect.offsetX + (virtualCursorX / refW) * rect.drawWidth
        val baseY = rect.offsetY + (virtualCursorY / refH) * rect.drawHeight
        val cx = width * 0.5f
        val cy = height * 0.5f
        val viewX = (baseX - cx) * zoomScale + cx + panOffsetX
        val viewY = (baseY - cy) * zoomScale + cy + panOffsetY
        cursorOverlay.updatePosition(viewX, viewY)
    }

    private fun sendCurrentVirtualCursorPosition() {
        val sess = session ?: return
        if (!sess.isStarted) return
        val refW = streamWidth.coerceAtLeast(1).coerceAtMost(Short.MAX_VALUE.toInt()).toShort()
        val refH = streamHeight.coerceAtLeast(1).coerceAtMost(Short.MAX_VALUE.toInt()).toShort()
        val x = virtualCursorX.roundToInt().coerceIn(0, (refW - 1).coerceAtLeast(0)).toShort()
        val y = virtualCursorY.roundToInt().coerceIn(0, (refH - 1).coerceAtLeast(0)).toShort()
        sess.sendMousePosition(x, y, refW, refH)
    }

    private fun sendAbsoluteCursorPosition(viewX: Float, viewY: Float) {
        val sess = session ?: return
        if (!sess.isStarted) return
        val hostW = width.coerceAtLeast(1)
        val hostH = height.coerceAtLeast(1)
        val cx = hostW * 0.5f
        val cy = hostH * 0.5f
        val ux = (viewX - cx - panOffsetX) / zoomScale.coerceAtLeast(1.0f) + cx
        val uy = (viewY - cy - panOffsetY) / zoomScale.coerceAtLeast(1.0f) + cy
        val refW = streamWidth.coerceAtLeast(1)
        val refH = streamHeight.coerceAtLeast(1)
        val (sx, sy) = StreamViewportMapper.mapClientToStream(
            clientX = ux.toDouble(),
            clientY = uy.toDouble(),
            hostWidth = hostW,
            hostHeight = hostH,
            streamWidth = refW,
            streamHeight = refH,
        )
        virtualCursorX = sx.toFloat()
        virtualCursorY = sy.toFloat()
        sess.sendMousePosition(
            x = sx,
            y = sy,
            refWidth = refW.coerceAtMost(Short.MAX_VALUE.toInt()).toShort(),
            refHeight = refH.coerceAtMost(Short.MAX_VALUE.toInt()).toShort(),
        )
    }

    private fun sendClickAt(viewX: Float, viewY: Float, button: Int) {
        val sess = session ?: return
        if (!sess.isStarted) return
        if (touchMode == AndroidTouchMode.DIRECT_TOUCH) {
            sendAbsoluteCursorPosition(viewX, viewY)
        } else {
            sendCurrentVirtualCursorPosition()
        }
        sess.sendMouseButton(BTN_ACTION_PRESS, button)
        sess.sendMouseButton(BTN_ACTION_RELEASE, button)
    }

    companion object {
        private const val SENTINEL_PREFIX = " "
    }
}

@Composable
fun StreamSurfaceView(
    session: StreamSessionManager?,
    streamWidth: Int,
    streamHeight: Int,
    touchMode: AndroidTouchMode,
    trackpadSensitivity: Float,
    stickyModifiers: AndroidStickyModifiers,
    onHostViewCreated: (RemoteStreamHostView) -> Unit,
    modifier: Modifier = Modifier,
) {
    AndroidView(
        modifier = modifier,
        factory = { ctx ->
            RemoteStreamHostView(ctx).apply {
                this.session = session
                this.streamWidth = streamWidth
                this.streamHeight = streamHeight
                this.touchMode = touchMode
                this.trackpadSensitivity = trackpadSensitivity
                this.stickyModifiers = stickyModifiers
                onHostViewCreated(this)
            }
        },
        update = { view ->
            if (view.session !== session) view.session = session
            if (view.streamWidth != streamWidth) view.streamWidth = streamWidth
            if (view.streamHeight != streamHeight) view.streamHeight = streamHeight
            if (view.touchMode != touchMode) view.touchMode = touchMode
            view.trackpadSensitivity = trackpadSensitivity
            if (view.stickyModifiers != stickyModifiers) view.stickyModifiers = stickyModifiers
        },
    )
}
