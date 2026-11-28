package com.sblock.cloudshelf

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.DocumentsContract
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import com.sblock.cloudshelf.feature.sync.SafSaveTree

/** Instrumentation-only picker. It accepts only uniquely named disposable folders. */
class DisposableSavePickerActivity : ComponentActivity() {
    var selected: Uri? = null; private set
    var failure: String? = null; private set
    private var fixtureName = ""
    private val picker = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        if (result.resultCode == Activity.RESULT_OK) try {
            val uri = requireNotNull(result.data?.data)
            require(uri.authority == "com.android.externalstorage.documents")
            require(DocumentsContract.getTreeDocumentId(uri).substringAfter(':').split('/').contains(fixtureName))
            SafSaveTree.persistUserSelection(this, uri)
            selected = uri
        } catch (error: Exception) { failure = error.toString() }
    }
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(TextView(this).apply { text = "Disposable save-provider test. No game launch or original-save operations." })
    }
    fun choose(name: String, initial: Uri) {
        require(name.matches(Regex("CloudShelfSaveFixture-[a-f0-9-]{36}")))
        fixtureName = name; selected = null; failure = null
        picker.launch(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).putExtra(DocumentsContract.EXTRA_INITIAL_URI, initial)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION))
    }
}
