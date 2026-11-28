package com.sblock.cloudshelf.ui.artwork

import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Handler
import android.os.Looper
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner

internal val LocalArtworkRetryGeneration = compositionLocalOf { 0L }

/** One observer for the whole artwork UI, not one network callback per image. */
@Composable
internal fun ArtworkRetryScope(content: @Composable () -> Unit) {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var generation by remember { mutableLongStateOf(0L) }
    DisposableEffect(context, lifecycle) {
        val manager = context.getSystemService(ConnectivityManager::class.java)
        val handler = Handler(Looper.getMainLooper())
        var disposed = false
        fun retry() {
            handler.post {
                if (!disposed && lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) generation++
            }
        }
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_START) retry()
        }
        val callback = object : ConnectivityManager.NetworkCallback() {
            private val validated = mutableSetOf<Network>()
            override fun onAvailable(network: Network) { retry() }
            override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
                if (capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) {
                    if (validated.add(network)) retry()
                } else validated.remove(network)
            }
            override fun onLost(network: Network) { validated.remove(network) }
        }
        lifecycle.addObserver(observer)
        // Include VPN networks: Tailscale can recover without Wi-Fi changing.
        manager.registerNetworkCallback(
            NetworkRequest.Builder().removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN).build(),
            callback,
        )
        onDispose {
            disposed = true
            lifecycle.removeObserver(observer)
            manager.unregisterNetworkCallback(callback)
        }
    }
    CompositionLocalProvider(LocalArtworkRetryGeneration provides generation, content = content)
}
