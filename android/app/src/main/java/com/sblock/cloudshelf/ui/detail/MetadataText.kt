package com.sblock.cloudshelf.ui.detail

import android.text.Html

/** Publisher descriptions are HTML, not executable UI. Display readable text without a WebView. */
internal fun metadataPlainText(value: String): String {
    if (!Regex("<[/!A-Za-z]|&(?:#\\d+|#x[0-9A-Fa-f]+|[A-Za-z]+);").containsMatchIn(value)) return value
    return Html.fromHtml(value, Html.FROM_HTML_MODE_LEGACY).toString()
        .replace('\u00a0', ' ').replace(Regex("\n[ \\t]+"), "\n")
        .replace(Regex("\n{3,}"), "\n\n").trim()
}
