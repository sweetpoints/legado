package io.legado.app.ui.about

import android.graphics.Bitmap
import android.graphics.Canvas
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.repeatOnLifecycle
import io.legado.app.data.image.CoverImage
import io.legado.app.data.repository.ReadingHistoryCoverRepository
import io.legado.app.data.repository.ReadingHistoryDestination
import io.legado.app.data.repository.ReadingHistoryIdentity
import io.legado.app.data.repository.ReadingHistoryPreference
import io.legado.app.data.repository.ReadingHistoryPreferences
import io.legado.app.data.repository.ReadingHistoryRow
import java.io.ByteArrayOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map

/** UI bindings cannot launch activities; native delivery is claimed once, only while resumed. */
internal class ReadingHistoryNativeCoordinator(
    private val model: ReadingHistoryViewModel,
    private val lifecycle: Lifecycle,
    scope: CoroutineScope,
    private val ready: () -> Boolean,
    private val closeHost: () -> Unit,
    private val open: (ReadingHistoryDestination) -> Unit,
    private val notice: (String) -> Unit,
    private val covers: ReadingHistoryCoverRepository,
    private val locale: () -> Locale,
) : AutoCloseable {
    val generation = generations.incrementAndGet()
    val changes = model.state
    private var owner: Any? = null
    private var closed = false
    private var revision = 0L
    private var last: Map<String, Any?>? = null
    private val delivery = scope.launch {
        lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            launch { if (model.state.value.ready) model.resume() }
            launch {
                model.state
                    .map { it.navigation }
                    .distinctUntilChanged()
                    .collect { navigation ->
                        navigation ?: return@collect
                        if (closed || !ready()) return@collect
                        try {
                            val destination =
                                model.consumeNavigation(navigation.id) {
                                    !closed &&
                                        ready() &&
                                        lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)
                                }
                            currentCoroutineContext().ensureActive()
                            if (
                                destination != null &&
                                    !closed &&
                                    ready() &&
                                    lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)
                            )
                                open(destination)
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (error: Exception) {
                            currentCoroutineContext().ensureActive()
                            if (!closed) notice(error.localizedMessage ?: "ERROR")
                        }
                    }
            }
        }
    }

    fun bind(): Any =
        Any().also {
            check(!closed)
            owner = it
        }

    fun detach(binding: Any) {
        if (owner === binding) owner = null
    }

    private fun valid(binding: Any) =
        check(!closed && owner === binding) {
            "Retired reading history binding"
        }

    fun snapshot(binding: Any): Map<String, Any?> {
        valid(binding)
        val state = model.state.value
        val preferences = state.preferences
        val value =
            mapOf(
                "generation" to generation,
                "ready" to state.ready,
                "loading" to state.loading,
                "busy" to state.busy,
                "preferencesDirty" to state.preferencesDirty,
                "error" to state.error,
                "query" to state.query,
                "confirmation" to
                    state.confirmation?.let { confirmation ->
                        mapOf(
                            "name" to confirmation.identity?.name,
                            "author" to confirmation.identity?.author,
                            "remove" to confirmation.author,
                            "choose" to confirmation.chooseAuthor,
                        )
                    },
                "preferences" to
                    mapOf(
                        "enabled" to preferences.enabled,
                        "simple" to preferences.simple,
                        "days" to preferences.days,
                        "seconds" to preferences.seconds,
                        "fixed" to preferences.fixed,
                        "sort" to preferences.sort,
                        "fallback" to preferences.fallback,
                    ),
                "count" to state.snapshot.count,
                "total" to
                    formatDuring(state.snapshot.total, preferences.days, preferences.seconds),
                "top" to state.snapshot.top.map { row(it, preferences) },
                "rows" to state.snapshot.rows.map { row(it, preferences) },
            )
        if (value != last) {
            revision++
            last = value
        }
        return value + ("revision" to revision)
    }

    private fun row(
        row: ReadingHistoryRow,
        preferences: ReadingHistoryPreferences,
    ): Map<String, Any?> {
        val date =
            if (row.lastRead > 0)
                SimpleDateFormat("yyyy-MM-dd", locale()).format(Date(row.lastRead))
            else ""
        return mapOf(
            "key" to row.key,
            "name" to row.identity.name,
            "author" to row.displayAuthor,
            "combined" to row.combined,
            "authors" to row.legacyAuthors,
            "chapter" to row.chapter,
            "readTime" to formatDuring(row.readTime, preferences.days, preferences.seconds),
            "date" to date,
        )
    }

    fun command(binding: Any, arguments: Any?): Map<String, Any?> {
        valid(binding)
        check(lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED))
        val args = arguments as? Map<*, *> ?: error("Invalid reading history command")
        require(args["generation"] == generation)
        val op = args["op"] as? String ?: error("Missing operation")
        val keys =
            when (op) {
                "query" -> setOf("op", "generation", "query")
                "preference" -> setOf("op", "generation", "field", "value")
                "open",
                "delete" -> setOf("op", "generation", "key")
                "removeAuthor" -> setOf("op", "generation", "author")
                "clear",
                "confirm",
                "dismiss",
                "chooseAuthor",
                "retry",
                "dismissError",
                "back" -> setOf("op", "generation")
                else -> error("Unknown reading history operation")
            }
        require(args.keys == keys)
        when (op) {
            "query" -> model.query(args["query"] as? String ?: error("Missing query"))
            "preference" -> preference(args)
            "open" -> model.open(identity(args["key"] as? String ?: error("Missing key")))
            "delete" -> model.delete(identity(args["key"] as? String ?: error("Missing key")))
            "removeAuthor" ->
                model.removeAuthor(args["author"] as? String ?: error("Missing author"))
            "clear" -> model.clear()
            "confirm" -> model.confirmDelete()
            "dismiss" -> model.dismissConfirmation()
            "chooseAuthor" -> model.chooseAuthor()
            "retry" -> model.retry()
            "dismissError" -> model.dismissError()
            "back" ->
                if (lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) && ready())
                    closeHost()
        }
        return snapshot(binding)
    }

    private fun preference(args: Map<*, *>) {
        val current = model.state.value.preferences
        val field =
            when (val name = args["field"] as? String ?: error("Missing field")) {
                "Enabled" -> ReadingHistoryPreference.Enabled
                "Simple" -> ReadingHistoryPreference.Simple
                "Days" -> ReadingHistoryPreference.Days
                "Seconds" -> ReadingHistoryPreference.Seconds
                "Fixed" -> ReadingHistoryPreference.Fixed
                "Sort" -> ReadingHistoryPreference.Sort
                else -> error("Unknown reading history field")
            }
        val value = args["value"]
        val requested =
            when (field) {
                ReadingHistoryPreference.Enabled ->
                    current.copy(enabled = value as? Boolean ?: error("Missing enabled"))
                ReadingHistoryPreference.Simple ->
                    current.copy(simple = value as? Boolean ?: error("Missing simple"))
                ReadingHistoryPreference.Days ->
                    current.copy(days = value as? Boolean ?: error("Missing days"))
                ReadingHistoryPreference.Seconds ->
                    current.copy(seconds = value as? Boolean ?: error("Missing seconds"))
                ReadingHistoryPreference.Fixed ->
                    current.copy(fixed = value as? Boolean ?: error("Missing fixed"))
                ReadingHistoryPreference.Sort ->
                    current.copy(sort = value as? Int ?: error("Missing sort"))
            }
        model.preference(field, requested)
    }

    private fun identity(key: String): ReadingHistoryIdentity {
        val row =
            model.state.value.snapshot.rows.find { it.key == key }
                ?: error("Unknown reading history row")
        return row.identity
    }

    /** Returns PNG bytes for a rendered cover, or null when the native side has no image yet. */
    suspend fun cover(binding: Any, arguments: Any?): ByteArray? {
        valid(binding)
        val args = arguments as? Map<*, *> ?: error("Invalid cover request")
        require(args.keys == setOf("key", "width", "height"))
        val key = args["key"] as? String ?: error("Missing key")
        val width = args["width"] as? Int ?: error("Missing width")
        val height = args["height"] as? Int ?: error("Missing height")
        require(width in 1..4096 && height in 1..4096)
        val row =
            model.state.value.snapshot.rows.find { it.key == key }
                ?: model.state.value.snapshot.top.find { it.key == key }
                ?: return null
        val result =
            covers.load(
                row.cover,
                model.state.value.preferences.fallback,
                width,
                height,
            )
        if (result.placeholder) return null
        return when (val image = result.image) {
            is CoverImage.Static ->
                try {
                    encode(image.bitmap)
                } finally {
                    image.bitmap.recycle()
                }
            // Animated covers render their current frame; animation stays a pending migration item.
            is CoverImage.Animated -> {
                val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                try {
                    image.resource.drawable.setBounds(0, 0, width, height)
                    image.resource.drawable.draw(Canvas(bitmap))
                    encode(bitmap)
                } finally {
                    bitmap.recycle()
                    image.resource.release()
                }
            }
        }
    }

    private fun encode(bitmap: Bitmap): ByteArray =
        ByteArrayOutputStream()
            .also { stream ->
                check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream))
            }
            .toByteArray()

    override fun close() {
        closed = true
        owner = null
        delivery.cancel()
    }

    private companion object {
        val generations = AtomicInteger()
    }
}
