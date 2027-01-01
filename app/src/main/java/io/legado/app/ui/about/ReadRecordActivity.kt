package io.legado.app.ui.about

import android.content.Intent
import android.os.Bundle
import android.widget.FrameLayout
import androidx.activity.addCallback
import androidx.activity.viewModels
import androidx.lifecycle.createSavedStateHandle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import io.legado.app.R
import io.legado.app.base.BaseThemedActivity
import io.legado.app.data.repository.FileReadingHistoryDraftRepository
import io.legado.app.data.repository.GlideReadingHistoryCoverRepository
import io.legado.app.data.repository.ReadingHistoryDestination
import io.legado.app.data.repository.ReadingHistoryReader
import io.legado.app.data.repository.RoomReadingHistoryRepository
import io.legado.app.ui.book.audio.AudioPlayActivity
import io.legado.app.ui.book.manga.ReadMangaActivity
import io.legado.app.ui.book.read.ReadBookActivity
import io.legado.app.ui.book.search.SearchActivity
import io.legado.app.ui.video.VideoPlayerActivity
import io.legado.app.utils.toastOnUi
import kotlinx.coroutines.launch

/** Normal reading history entry. Room, drafts, covers and reading delivery remain native. */
class ReadRecordActivity : BaseThemedActivity() {
    val viewModel by
        viewModels<ReadingHistoryViewModel> {
            viewModelFactory {
                initializer {
                    ReadingHistoryViewModel(
                        RoomReadingHistoryRepository(applicationContext),
                        FileReadingHistoryDraftRepository(applicationContext),
                        createSavedStateHandle(),
                    )
                }
            }
        }
    private val covers by lazy { GlideReadingHistoryCoverRepository(applicationContext) }
    internal val coordinator by lazy {
        ReadingHistoryNativeCoordinator(
            viewModel,
            lifecycle,
            lifecycleScope,
            ::ready,
            ::onBackRequested,
            ::open,
            { toastOnUi(it) },
            covers,
        ) {
            resources.configuration.locales[0]
        }
    }
    private val fragment
        get() = supportFragmentManager.findFragmentByTag(TAG) as? ReadingHistoryFlutterFragment

    private var backRequested = false

    override fun createContentView() {
        setContentView(FrameLayout(this).apply { id = R.id.reading_history_flutter_content })
    }

    override fun onActivityCreated(savedInstanceState: Bundle?) {
        coordinator
        onBackPressedDispatcher.addCallback(this) {
            fragment?.onBackPressed() ?: onBackRequested()
        }
        if (fragment == null)
            supportFragmentManager
                .beginTransaction()
                .add(R.id.reading_history_flutter_content, ReadingHistoryFlutterFragment(), TAG)
                .commitNow()
    }

    /** Mirrors the retired Compose route: abandon the draft, then finish once. */
    internal fun onBackRequested() {
        if (backRequested || isFinishing) return
        backRequested = true
        lifecycleScope.launch {
            try {
                viewModel.abandon()
            } catch (error: Exception) {
                toastOnUi(error.localizedMessage ?: "ERROR")
            } finally {
                finish()
            }
        }
    }

    private fun ready() = !isFinishing && !isDestroyed && !supportFragmentManager.isStateSaved

    private fun open(destination: ReadingHistoryDestination) {
        if (destination.kind == ReadingHistoryReader.Search) {
            SearchActivity.start(this, destination.name)
            return
        }
        val cls =
            when (destination.kind) {
                ReadingHistoryReader.Audio -> AudioPlayActivity::class.java
                ReadingHistoryReader.Video -> VideoPlayerActivity::class.java
                ReadingHistoryReader.Manga -> ReadMangaActivity::class.java
                else -> ReadBookActivity::class.java
            }
        startActivity(
            Intent(this, cls)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra("bookUrl", destination.key)
        )
    }

    override fun onPostResume() {
        super.onPostResume()
        fragment?.onPostResume()
    }

    override fun onNewIntent(intent: Intent) {
        fragment?.onNewIntent(intent)
        super.onNewIntent(intent)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        fragment?.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onActivityResult(
        requestCode: Int,
        resultCode: Int,
        data: Intent?,
    ) {
        super.onActivityResult(requestCode, resultCode, data)
        fragment?.onActivityResult(requestCode, resultCode, data)
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        fragment?.onUserLeaveHint()
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        fragment?.onTrimMemory(level)
    }

    override fun onDestroy() {
        coordinator.close()
        super.onDestroy()
    }

    private companion object {
        const val TAG = "reading-history-flutter"
    }
}
