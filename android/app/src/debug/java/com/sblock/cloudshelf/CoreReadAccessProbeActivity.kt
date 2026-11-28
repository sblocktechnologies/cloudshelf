package com.sblock.cloudshelf

import android.app.Activity
import android.net.Uri
import android.os.Bundle
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import com.sblock.cloudshelf.feature.sync.CoreReadAccess

/** Debug-only target for a real cross-UID document-grant instrumentation test. */
class CoreReadAccessProbeActivity : ComponentActivity() {
    var selected: Uri? = null
        private set
    var failure: String? = null
        private set
    private var targetPackage = ""
    private val picker = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        if (result.resultCode == Activity.RESULT_OK) try {
            val uri = requireNotNull(result.data?.data)
            CoreReadAccess.rememberSelection(this, targetPackage, uri)
            selected = uri
        } catch (error: Exception) { failure = error.toString() }
    }
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(TextView(this).apply { text = "Core read-access test. No game or save operations." })
    }
    fun choose(packageName: String) {
        targetPackage = packageName
        picker.launch(CoreReadAccess.picker(this, packageName))
    }
}
