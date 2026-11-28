package com.sblock.cloudshelf

import com.sblock.cloudshelf.ui.theme.applySavedWindowTheme
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.feature.notebooks.NotebookEditorScreen
import com.sblock.cloudshelf.feature.notebooks.NotebookSyncState
import com.sblock.cloudshelf.feature.notebooks.NotebookViewModel
import com.sblock.cloudshelf.ui.chrome.openShelf
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import com.sblock.cloudshelf.ui.theme.ThemedEdgeToEdge
import androidx.compose.runtime.getValue
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.launch

class NotebookActivity : ComponentActivity() {
    private val notebookId: String by lazy { intent.getStringExtra(EXTRA_NOTEBOOK_ID).orEmpty() }
    private val activityTracker by lazy {
        com.sblock.cloudshelf.data.ActiveUseTracker(
            application as CloudShelfApplication,
            notebookId,
            com.sblock.cloudshelf.data.ActivityKind.CREATE,
        )
    }
    private val connectivity by lazy { getSystemService(ConnectivityManager::class.java) }
    private var progressReady by mutableStateOf(false)
    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            if (viewModel.state.value.syncState == NotebookSyncState.OFFLINE && viewModel.state.value.details != null) viewModel.retrySave()
        }
    }
    private val viewModel: NotebookViewModel by viewModels {
        val app = application as CloudShelfApplication
        val progress = app.progressSync.session()
        fun identity(details: MediaDetails.Notebook) = com.sblock.cloudshelf.feature.sync.notebookIdentity(notebookId, details)
        object : ViewModelProvider.Factory {
            @Suppress("UNCHECKED_CAST")
            override fun <T : ViewModel> create(modelClass: Class<T>): T = NotebookViewModel(notebookId, app.notebookRepository,
                lastViewedPage = { details -> progress.resolved(notebookId, identity(details), "notebook")?.getJSONObject("locator")?.optInt("page") ?: 0 },
                onViewedPage = { details, index -> progress.saveInBackground(notebookId, identity(details), "notebook", org.json.JSONObject().put("page", index).put("fraction", 0)) },
            ) as T
        }
    }

    override fun onStart() {
        super.onStart()
        activityTracker.start()
        connectivity.registerDefaultNetworkCallback(networkCallback)
    }

    override fun onStop() {
        activityTracker.stop()
        runCatching { connectivity.unregisterNetworkCallback(networkCallback) }
        super.onStop()
    }

    override fun onUserInteraction() {
        super.onUserInteraction()
        activityTracker.touch()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        // The saved theme from the window's first frame: no flash of Android's colours on a cold start.
        applySavedWindowTheme()
        super.onCreate(savedInstanceState)
        DisplayRotationPreferences.apply(this)
        if (notebookId.isBlank()) { finish(); return }
        enableEdgeToEdge()
        WindowCompat.getInsetsController(window, window.decorView).apply {
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            hide(WindowInsetsCompat.Type.systemBars())
        }
        val app = application as CloudShelfApplication
        lifecycleScope.launch {
            runCatching { app.progressSync.refresh() }
            progressReady = true
        }
        setContent {
            val item by app.repository.item(notebookId).collectAsStateWithLifecycle(initialValue = null)
            val state by viewModel.state.collectAsStateWithLifecycle()
            LaunchedEffect(item?.details, progressReady) {
                if (progressReady) (item?.details as? MediaDetails.Notebook)?.let(viewModel::configure)
            }
            CloudShelfTheme {
                ThemedEdgeToEdge()
                NotebookEditorScreen(
                    title = item?.title ?: "Notebook",
                    state = state,
                    onShelf = { openShelf(); finish() },
                    viewModel = viewModel,
                )
            }
        }
    }

    companion object {
        private const val EXTRA_NOTEBOOK_ID = "notebook_id"
        fun intent(context: Context, notebookId: String) = Intent(context, NotebookActivity::class.java).putExtra(EXTRA_NOTEBOOK_ID, notebookId)
    }
}
