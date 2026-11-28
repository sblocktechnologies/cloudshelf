package com.sblock.cloudshelf.feature.reader

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.KeyboardArrowDown
import androidx.compose.material.icons.outlined.KeyboardArrowUp
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

/*
 * The search bar both readers share: a field across the top of the page, the count with previous and
 * next, and under them the results. The page reader lists a PDF's pages, the text reader a book's
 * chapters; both look and work the same.
 */

/** One result as the list shows it: where it is ("Page 12", a chapter's name) and the words around it. */
data class ReaderSearchResult(val place: String, val snippet: String)

/** Where a reader draws a match on the page, and the stronger colour of the one being looked at. */
val SearchMatchColor = Color(0xffffc94d)
val SearchCurrentColor = Color(0xffff8a3d)

/**
 * The search bar and, under it, the results. Choosing a result jumps to it and folds the list away.
 * [searching] shows a spinner beside what has been found so far, so a long book lists results as they come.
 */
@Composable
fun ReaderSearchPanel(
    query: String,
    searching: Boolean,
    results: List<ReaderSearchResult>,
    current: Int,
    message: String?,
    placeholder: String,
    onClose: () -> Unit,
    onSearch: (String) -> Unit,
    onResult: (Int) -> Unit,
    onStep: (Int) -> Unit,
    modifier: Modifier = Modifier,
) {
    var text by remember { mutableStateOf(query) }
    var resultsOpen by remember { mutableStateOf(true) }
    val keyboard = LocalSoftwareKeyboardController.current
    val focusRequester = remember { FocusRequester() }
    LaunchedEffect(Unit) { if (query.isEmpty()) focusRequester.requestFocus() }
    // A chosen or stepped-to result folds the list away so its page shows.
    LaunchedEffect(current) { if (current >= 0) resultsOpen = false }
    val surface = MaterialTheme.colorScheme.surface
    val onSurface = MaterialTheme.colorScheme.onSurface
    Column(modifier.fillMaxSize()) {
        Surface(color = surface, contentColor = onSurface) {
            Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = onClose, modifier = Modifier.size(48.dp)) { Icon(Icons.Outlined.Close, "Close search") }
                TextField(
                    value = text,
                    onValueChange = { text = it },
                    placeholder = { Text(placeholder) },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                    keyboardActions = KeyboardActions(onSearch = { keyboard?.hide(); resultsOpen = true; onSearch(text) }),
                    colors = TextFieldDefaults.colors(focusedContainerColor = Color.Transparent, unfocusedContainerColor = Color.Transparent),
                    modifier = Modifier.weight(1f).focusRequester(focusRequester),
                )
                if (searching) CircularProgressIndicator(Modifier.padding(horizontal = 12.dp).size(22.dp), strokeWidth = 2.dp)
                if (results.isNotEmpty()) {
                    TextButton(onClick = { resultsOpen = !resultsOpen }) {
                        Text(if (current >= 0) "${current + 1} of ${results.size}" else "${results.size} found")
                    }
                    IconButton(onClick = { resultsOpen = false; onStep(-1) }, modifier = Modifier.size(44.dp)) {
                        Icon(Icons.Outlined.KeyboardArrowUp, "Previous match")
                    }
                    IconButton(onClick = { resultsOpen = false; onStep(1) }, modifier = Modifier.size(44.dp)) {
                        Icon(Icons.Outlined.KeyboardArrowDown, "Next match")
                    }
                }
            }
        }
        message?.let {
            Surface(color = surface, contentColor = onSurface.copy(alpha = .78f)) {
                Text(it, Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 12.dp), style = MaterialTheme.typography.bodyMedium)
            }
        }
        if (resultsOpen && results.isNotEmpty()) {
            val mark = SpanStyle(background = SearchMatchColor.copy(alpha = .55f), color = Color(0xff1d1b16), fontWeight = FontWeight.SemiBold)
            Surface(color = surface.copy(alpha = .97f), contentColor = onSurface, modifier = Modifier.fillMaxWidth().weight(1f, fill = false)) {
                LazyColumn(Modifier.fillMaxWidth().heightIn(max = 420.dp)) {
                    itemsIndexed(results) { index, result ->
                        Column(
                            Modifier.fillMaxWidth()
                                .clickable { keyboard?.hide(); resultsOpen = false; onResult(index) }
                                .padding(horizontal = 20.dp, vertical = 10.dp),
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                        ) {
                            Text(result.place, color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.labelLarge,
                                maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(markMatches(result.snippet, query, mark), maxLines = 2, overflow = TextOverflow.Ellipsis,
                                style = MaterialTheme.typography.bodyMedium,
                                fontWeight = if (index == current) FontWeight.SemiBold else null)
                        }
                    }
                }
            }
        }
    }
}

/** [snippet] with every place [query] appears marked, matched the way the readers search: by case and runs of space. */
internal fun markMatches(snippet: String, query: String, style: SpanStyle): AnnotatedString {
    val ranges = SearchText.matchRanges(snippet, query)
    if (ranges.isEmpty()) return AnnotatedString(snippet)
    return buildAnnotatedString {
        append(snippet)
        ranges.forEach { addStyle(style, it.first, it.last + 1) }
    }
}
