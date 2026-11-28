package com.sblock.cloudshelf

import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import com.sblock.cloudshelf.ui.theme.ThemedEdgeToEdge
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import java.util.concurrent.TimeUnit

private const val SETTINGS = "cloudshelf_settings"
private const val SERVER_URL_KEY = "server_url"
private const val ACCESS_TOKEN_KEY = "access_token"

private fun Context.settings() = getSharedPreferences(SETTINGS, Context.MODE_PRIVATE)

/** The server address the app uses: the saved one, else the build's default (empty unless set at build time). */
internal fun savedServerUrl(context: Context): String =
    context.settings().getString(SERVER_URL_KEY, BuildConfig.SERVER_URL).orEmpty()

/** True until both a server address and an access token are saved. */
internal fun needsServerSetup(context: Context): Boolean =
    savedServerUrl(context).isBlank() || context.settings().getString(ACCESS_TOKEN_KEY, null).isNullOrBlank()

/** Asks for the server address and access token, and saves them where the rest of the app reads them.
 * Shown on first run and from the More panel's Server row. */
class ServerSetupActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val settings = settings()
        val initialUrl = savedServerUrl(this)
        val initialToken = settings.getString(ACCESS_TOKEN_KEY, null).orEmpty()
        setContent {
            CloudShelfTheme {
                ThemedEdgeToEdge()
                Surface(Modifier.fillMaxSize()) {
                    ServerSetupScreen(initialUrl, initialToken) { url, token -> save(url, token) }
                }
            }
        }
    }

    private fun save(url: String, token: String) {
        check(settings().edit().putString(SERVER_URL_KEY, url).putString(ACCESS_TOKEN_KEY, token).commit())
        // The app reads its server profile once per process, so a new one needs a fresh process.
        startActivity(Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        finishAffinity()
        Runtime.getRuntime().exit(0)
    }

    companion object {
        fun intent(context: Context) = Intent(context, ServerSetupActivity::class.java)
    }
}

/** Accepts an address with or without a scheme and returns it without a trailing slash, or null if it isn't one. */
internal fun normalizedServerUrl(input: String): String? {
    val trimmed = input.trim().trimEnd('/')
    if (trimmed.isEmpty()) return null
    val withScheme = if ("://" in trimmed) trimmed else "https://$trimmed"
    val url = runCatching { java.net.URL(withScheme) }.getOrNull() ?: return null
    return if (url.protocol in setOf("http", "https") && !url.host.isNullOrBlank()) withScheme else null
}

/** Asks the server for its libraries with the token. Returns null when it answers, else what to tell the person. */
internal fun serverCheckError(server: String, token: String): String? {
    val client = OkHttpClient.Builder().connectTimeout(10, TimeUnit.SECONDS).readTimeout(15, TimeUnit.SECONDS).build()
    val request = runCatching {
        Request.Builder().url("$server/api/v1/libraries").header("Authorization", "Bearer $token").build()
    }.getOrElse { return "Enter a server address, such as https://example.ts.net:8765." }
    return try {
        client.newCall(request).execute().use { response ->
            when {
                response.isSuccessful -> null
                response.code == 401 || response.code == 403 -> "The server didn't accept this access token. Check the token in the server's config."
                else -> "The server at $server answered with HTTP ${response.code}. Check the address."
            }
        }
    } catch (_: java.io.IOException) {
        "Couldn't reach $server. Check the address and that the server is running."
    }
}

@Composable
private fun ServerSetupScreen(initialUrl: String, initialToken: String, onSave: (String, String) -> Unit) {
    var url by rememberSaveable { mutableStateOf(initialUrl) }
    var token by rememberSaveable { mutableStateOf(initialToken) }
    var error by rememberSaveable { mutableStateOf<String?>(null) }
    var checking by rememberSaveable { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    fun submit() {
        if (checking) return
        val server = normalizedServerUrl(url)
        val key = token.trim()
        when {
            server == null -> error = "Enter a server address, such as https://example.ts.net:8765."
            key.isEmpty() -> error = "Enter the server's access token."
            else -> scope.launch {
                checking = true
                val problem = withContext(Dispatchers.IO) { serverCheckError(server, key) }
                checking = false
                if (problem == null) onSave(server, key) else error = problem
            }
        }
    }
    Column(
        Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing).imePadding().verticalScroll(rememberScrollState()).padding(24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Column(Modifier.widthIn(max = 520.dp).fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Text("Connect to your server", style = MaterialTheme.typography.headlineSmall)
            Text(
                "Enter your CloudShelf server's address and its access token. Use an HTTPS address for cloud sync.",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            OutlinedTextField(
                value = url,
                onValueChange = { url = it; error = null },
                label = { Text("Server address") },
                placeholder = { Text("https://example.ts.net:8765") },
                singleLine = true,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Next),
                modifier = Modifier.fillMaxWidth(),
            )
            OutlinedTextField(
                value = token,
                onValueChange = { token = it; error = null },
                label = { Text("Access token") },
                singleLine = true,
                visualTransformation = PasswordVisualTransformation(),
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions(onDone = { submit() }),
                modifier = Modifier.fillMaxWidth(),
            )
            error?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }
            Button(onClick = { submit() }, enabled = !checking, modifier = Modifier.fillMaxWidth()) {
                Text(if (checking) "Connecting…" else "Save")
            }
        }
    }
}
