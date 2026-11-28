package com.sblock.cloudshelf.feature.books

/**
 * The reader engine shared with the Mac app, `clients/reader/cloudshelf-reader.js`. Gradle adds that
 * directory to the main Java resources, so the same file loads in the APK and in JVM unit tests.
 * Each script evaluates the whole file, which defines `window.CloudShelfReader` once per document,
 * and then one call whose value WebView returns.
 */
internal object SharedReaderScript {
    const val RESOURCE = "/cloudshelf-reader.js"

    val library: String by lazy {
        requireNotNull(SharedReaderScript::class.java.getResourceAsStream(RESOURCE)) { "Missing $RESOURCE" }
            .bufferedReader(Charsets.UTF_8).use { it.readText() }
    }

    fun call(expression: String): String = "$library\n;$expression"
}
