package io.legado.app.ui.about

import android.content.Context
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterFragment
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.plugins.util.GeneratedPluginRegister

/**
 * UI engine only: history storage, drafts and cover loading continue in the native ViewModel, Room
 * repositories and Glide.
 */
class ReadingHistoryFlutterFragment : FlutterFragment() {
    private var historyBridge: ReadingHistoryChannelBridge? = null

    override fun getRenderMode(): io.flutter.embedding.android.RenderMode =
        io.flutter.embedding.android.RenderMode.texture

    override fun getTransparencyMode(): io.flutter.embedding.android.TransparencyMode =
        io.flutter.embedding.android.TransparencyMode.opaque

    override fun onAttach(context: Context) {
        requireArguments().putBoolean(ARG_SHOULD_AUTOMATICALLY_HANDLE_ON_BACK_PRESSED, true)
        super.onAttach(context)
    }

    // Do not accept external route/entrypoint/engine carriers during Fragment restoration.
    override fun getDartEntrypointFunctionName(): String = "embeddedUiMain"

    override fun getDartEntrypointLibraryUri(): String? = null

    override fun getDartEntrypointArgs(): List<String> = emptyList()

    override fun getInitialRoute(): String = "/"

    override fun shouldHandleDeeplinking(): Boolean = false

    override fun getAppBundlePath(): String =
        FlutterInjector.instance().flutterLoader().findAppBundlePath()

    override fun getCachedEngineId(): String? = null

    override fun getCachedEngineGroupId(): String? = null

    override fun provideFlutterEngine(context: Context): FlutterEngine? = null

    override fun shouldDestroyEngineWithHost(): Boolean = true

    override fun shouldAttachEngineToActivity(): Boolean = true

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        GeneratedPluginRegister.registerGeneratedPlugins(flutterEngine)
        historyBridge =
            ReadingHistoryChannelBridge(
                requireContext(),
                flutterEngine.dartExecutor.binaryMessenger,
                (requireActivity() as ReadRecordActivity).coordinator,
            )
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        try {
            historyBridge?.close()
            historyBridge = null
        } finally {
            super.cleanUpFlutterEngine(flutterEngine)
        }
    }

    override fun popSystemNavigator(): Boolean {
        (requireActivity() as ReadRecordActivity).onBackRequested()
        return true
    }
}
