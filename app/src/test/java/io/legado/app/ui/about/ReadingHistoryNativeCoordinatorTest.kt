package io.legado.app.ui.about

import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.lifecycle.SavedStateHandle
import io.legado.app.data.repository.ReadingHistoryCover
import io.legado.app.data.repository.ReadingHistoryCoverRepository
import io.legado.app.data.repository.ReadingHistoryCoverResult
import io.legado.app.data.repository.ReadingHistoryDestination
import io.legado.app.data.repository.ReadingHistoryDraft
import io.legado.app.data.repository.ReadingHistoryDraftRepository
import io.legado.app.data.repository.ReadingHistoryIdentity
import io.legado.app.data.repository.ReadingHistoryPreference
import io.legado.app.data.repository.ReadingHistoryPreferences
import io.legado.app.data.repository.ReadingHistoryReader
import io.legado.app.data.repository.ReadingHistoryRepository
import io.legado.app.data.repository.ReadingHistoryRow
import io.legado.app.data.repository.ReadingHistorySnapshot
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class ReadingHistoryNativeCoordinatorTest {
    private val dispatcher = StandardTestDispatcher()
    private val identity = ReadingHistoryIdentity("Title", "Author")

    private fun row(
        id: ReadingHistoryIdentity = identity,
        readTime: Long = 3000,
        lastRead: Long = 1,
    ) =
        ReadingHistoryRow(
            id,
            id.author,
            listOf(id.author),
            false,
            readTime,
            lastRead,
            "Chapter",
            ReadingHistoryCover(null, null, null, false),
        )

    private class Host : LifecycleOwner {
        val registry =
            LifecycleRegistry.createUnsafe(this).apply {
                currentState = Lifecycle.State.STARTED
            }
        override val lifecycle: Lifecycle
            get() = registry
    }

    private class Drafts : ReadingHistoryDraftRepository {
        val values = mutableMapOf<String, ReadingHistoryDraft>()
        var fail = false
        var writeGate: CompletableDeferred<Unit>? = null
        var claimed = false

        override suspend fun create() =
            UUID.randomUUID().toString().also { values[it] = ReadingHistoryDraft() }

        override suspend fun read(ticket: String) = checkNotNull(values[ticket])

        override suspend fun write(ticket: String, draft: ReadingHistoryDraft) {
            if (draft.navigation == null && values[ticket]?.navigation != null) {
                claimed = true
                writeGate?.await()
            }
            check(!fail) { "Disk failure" }
            val old = checkNotNull(values[ticket])
            if (draft.revision > old.revision) values[ticket] = draft
        }

        override suspend fun release(ticket: String) {
            values.remove(ticket)
        }
    }

    private class Repo(var rows: List<ReadingHistoryRow>) : ReadingHistoryRepository {
        var prefs = ReadingHistoryPreferences()
        val preferenceValues =
            mutableListOf<Pair<ReadingHistoryPreference, ReadingHistoryPreferences>>()
        val deletes = mutableListOf<ReadingHistoryIdentity?>()

        override suspend fun load(query: String, sort: Int) =
            ReadingHistorySnapshot(
                rows.filter { query.isEmpty() || it.identity.name.contains(query) },
                rows.size,
                rows.sumOf { it.readTime },
                rows.take(3),
            )

        override suspend fun preferences() = prefs

        override suspend fun preferences(
            value: ReadingHistoryPreferences,
            fields: Set<ReadingHistoryPreference>,
        ) {
            fields.forEach { field ->
                preferenceValues.add(field to value)
                prefs =
                    when (field) {
                        ReadingHistoryPreference.Enabled -> prefs.copy(enabled = value.enabled)
                        ReadingHistoryPreference.Simple -> prefs.copy(simple = value.simple)
                        ReadingHistoryPreference.Days -> prefs.copy(days = value.days)
                        ReadingHistoryPreference.Seconds -> prefs.copy(seconds = value.seconds)
                        ReadingHistoryPreference.Fixed -> prefs.copy(fixed = value.fixed)
                        ReadingHistoryPreference.Sort -> prefs.copy(sort = value.sort)
                    }
            }
        }

        override suspend fun clear() {
            deletes.add(null)
            rows = emptyList()
        }

        override suspend fun delete(identity: ReadingHistoryIdentity) {
            deletes.add(identity)
            rows = rows.filter { it.identity != identity }
        }

        override suspend fun removeAuthor(identity: ReadingHistoryIdentity, author: String) = Unit

        override suspend fun destination(identity: ReadingHistoryIdentity) =
            ReadingHistoryDestination(ReadingHistoryReader.Text, "book-url", "Title")
    }

    /**
     * Bitmap-backed cover results cannot be constructed on the plain JVM, so the fake only counts
     * requests; every JVM cover assertion stays on the fail-closed paths.
     */
    private class Covers : ReadingHistoryCoverRepository {
        var requests = 0

        override suspend fun load(
            cover: ReadingHistoryCover,
            fallback: String?,
            width: Int,
            height: Int,
        ): ReadingHistoryCoverResult = throw AssertionError("Cover repository must not be reached")
    }

    @Before
    fun setup() {
        Dispatchers.setMain(dispatcher)
    }

    @After
    fun cleanup() {
        Dispatchers.resetMain()
    }

    @Test
    fun navigationDeliversOnceAfterResumeAndNeverReplays() =
        runTest(dispatcher) {
            val host = Host()
            val model = ReadingHistoryViewModel(Repo(listOf(row())), Drafts(), SavedStateHandle())
            val destinations = mutableListOf<ReadingHistoryDestination>()
            val notices = mutableListOf<String>()
            val coordinator =
                ReadingHistoryNativeCoordinator(
                    model,
                    host.lifecycle,
                    backgroundScope,
                    { true },
                    {},
                    { destinations += it },
                    { notices += it },
                    Covers(),
                    { Locale.ENGLISH },
                )
            try {
                runCurrent()
                advanceUntilIdle()
                model.open(identity)
                advanceUntilIdle()
                assertTrue(destinations.isEmpty())
                host.registry.currentState = Lifecycle.State.RESUMED
                runCurrent()
                assertEquals(1, destinations.size)
                assertEquals("book-url", destinations.single().key)
                host.registry.currentState = Lifecycle.State.STARTED
                runCurrent()
                host.registry.currentState = Lifecycle.State.RESUMED
                runCurrent()
                assertEquals(1, destinations.size)
                assertTrue(notices.isEmpty())
            } finally {
                coordinator.close()
                model.stop()
                runCurrent()
            }
        }

    @Test
    fun retiredBindingsWrongGenerationsAndExtraKeysFailClosedButDeleteReachesConfirmation() =
        runTest(dispatcher) {
            val host = Host()
            val repo = Repo(listOf(row()))
            val model = ReadingHistoryViewModel(repo, Drafts(), SavedStateHandle())
            val coordinator =
                ReadingHistoryNativeCoordinator(
                    model,
                    host.lifecycle,
                    backgroundScope,
                    { true },
                    {},
                    { _ -> },
                    {},
                    Covers(),
                    { Locale.ENGLISH },
                )
            try {
                runCurrent()
                val retired = coordinator.bind()
                val current = coordinator.bind()
                assertThrows(IllegalStateException::class.java) { coordinator.snapshot(retired) }
                assertThrows(IllegalStateException::class.java) {
                    coordinator.command(
                        retired,
                        mapOf("generation" to coordinator.generation, "op" to "clear"),
                    )
                }
                assertThrows(IllegalArgumentException::class.java) {
                    coordinator.command(
                        current,
                        mapOf("generation" to coordinator.generation + 1, "op" to "clear"),
                    )
                }
                assertThrows(IllegalArgumentException::class.java) {
                    coordinator.command(
                        current,
                        mapOf(
                            "generation" to coordinator.generation,
                            "op" to "clear",
                            "arbitraryUrl" to "rejected",
                        ),
                    )
                }
                val snapshot =
                    coordinator.command(
                        current,
                        mapOf(
                            "generation" to coordinator.generation,
                            "op" to "delete",
                            "key" to "5:TitleAuthor",
                        ),
                    )
                val confirmation = snapshot["confirmation"] as Map<*, *>
                assertEquals("Title", confirmation["name"])
                assertEquals("Author", confirmation["author"])
                assertNull(confirmation["remove"])
                assertEquals(false, confirmation["choose"])
                assertTrue(repo.deletes.isEmpty())
            } finally {
                coordinator.close()
                model.stop()
                runCurrent()
            }
        }

    @Test
    fun preferenceCommandsMapSingleFieldsAndRejectWrongValueTypes() =
        runTest(dispatcher) {
            val host = Host()
            val repo = Repo(listOf(row()))
            val model = ReadingHistoryViewModel(repo, Drafts(), SavedStateHandle())
            val coordinator =
                ReadingHistoryNativeCoordinator(
                    model,
                    host.lifecycle,
                    backgroundScope,
                    { true },
                    {},
                    { _ -> },
                    {},
                    Covers(),
                    { Locale.ENGLISH },
                )
            try {
                runCurrent()
                val binding = coordinator.bind()
                coordinator.command(
                    binding,
                    mapOf(
                        "generation" to coordinator.generation,
                        "op" to "preference",
                        "field" to "Simple",
                        "value" to true,
                    ),
                )
                assertTrue(model.state.value.preferences.simple)
                coordinator.command(
                    binding,
                    mapOf(
                        "generation" to coordinator.generation,
                        "op" to "preference",
                        "field" to "Sort",
                        "value" to 1,
                    ),
                )
                advanceUntilIdle()
                assertEquals(1, model.state.value.preferences.sort)
                assertEquals(1, repo.prefs.sort)
                assertThrows(IllegalStateException::class.java) {
                    coordinator.command(
                        binding,
                        mapOf(
                            "generation" to coordinator.generation,
                            "op" to "preference",
                            "field" to "Sort",
                            "value" to "one",
                        ),
                    )
                }
            } finally {
                coordinator.close()
                model.stop()
                runCurrent()
            }
        }

    @Test
    fun snapshotFormatsNativelyAndFencesRevisions() =
        runTest(dispatcher) {
            val host = Host()
            val model =
                ReadingHistoryViewModel(
                    Repo(listOf(row(readTime = 3000, lastRead = 1733800000000))),
                    Drafts(),
                    SavedStateHandle(),
                )
            val coordinator =
                ReadingHistoryNativeCoordinator(
                    model,
                    host.lifecycle,
                    backgroundScope,
                    { true },
                    {},
                    { _ -> },
                    {},
                    Covers(),
                    { Locale.ENGLISH },
                )
            try {
                runCurrent()
                val binding = coordinator.bind()
                val first = coordinator.snapshot(binding)
                val second = coordinator.snapshot(binding)
                assertEquals(first["revision"], second["revision"])
                val rowMap = (first["rows"] as List<*>).single() as Map<*, *>
                assertEquals("Title", rowMap["name"])
                assertEquals("Author", rowMap["author"])
                assertEquals(formatDuring(3000, false, true), rowMap["readTime"])
                assertEquals(
                    SimpleDateFormat("yyyy-MM-dd", Locale.ENGLISH).format(Date(1733800000000)),
                    rowMap["date"],
                )
                assertEquals(formatDuring(3000, false, true), first["total"])
                val after =
                    coordinator.command(
                        binding,
                        mapOf(
                            "generation" to coordinator.generation,
                            "op" to "query",
                            "query" to "Ti",
                        ),
                    )
                advanceUntilIdle()
                assertTrue((after["revision"] as Long) > (first["revision"] as Long))
                assertEquals("Ti", coordinator.snapshot(binding)["query"])
            } finally {
                coordinator.close()
                model.stop()
                runCurrent()
            }
        }

    @Test
    fun coverFailsClosedForUnknownRowsAndInvalidSizes() =
        runTest(dispatcher) {
            val host = Host()
            val model = ReadingHistoryViewModel(Repo(listOf(row())), Drafts(), SavedStateHandle())
            val covers = Covers()
            val coordinator =
                ReadingHistoryNativeCoordinator(
                    model,
                    host.lifecycle,
                    backgroundScope,
                    { true },
                    {},
                    { _ -> },
                    {},
                    covers,
                    { Locale.ENGLISH },
                )
            try {
                runCurrent()
                val binding = coordinator.bind()
                assertNull(
                    coordinator.cover(
                        binding,
                        mapOf("key" to "missing", "width" to 48, "height" to 64),
                    )
                )
                val wide = runCatching {
                    coordinator.cover(
                        binding,
                        mapOf("key" to row().key, "width" to 0, "height" to 64),
                    )
                }
                assertTrue(wide.exceptionOrNull() is IllegalArgumentException)
                val extra = runCatching {
                    coordinator.cover(
                        binding,
                        mapOf("key" to row().key, "width" to 48, "height" to 64, "extra" to 1),
                    )
                }
                assertTrue(extra.exceptionOrNull() is IllegalArgumentException)
                assertEquals(0, covers.requests)
            } finally {
                coordinator.close()
                model.stop()
                runCurrent()
            }
        }

    @Test
    fun backOnlyClosesHostWhenResumedAndReady() =
        runTest(dispatcher) {
            val host = Host()
            val model = ReadingHistoryViewModel(Repo(listOf(row())), Drafts(), SavedStateHandle())
            var closed = 0
            val coordinator =
                ReadingHistoryNativeCoordinator(
                    model,
                    host.lifecycle,
                    backgroundScope,
                    { true },
                    { closed++ },
                    { _ -> },
                    {},
                    Covers(),
                    { Locale.ENGLISH },
                )
            try {
                runCurrent()
                val binding = coordinator.bind()
                coordinator.command(
                    binding,
                    mapOf("generation" to coordinator.generation, "op" to "back"),
                )
                assertEquals(0, closed)
                host.registry.currentState = Lifecycle.State.RESUMED
                runCurrent()
                coordinator.command(
                    binding,
                    mapOf("generation" to coordinator.generation, "op" to "back"),
                )
                assertEquals(1, closed)
            } finally {
                coordinator.close()
                model.stop()
                runCurrent()
            }
        }
}
