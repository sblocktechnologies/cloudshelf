package com.sblock.cloudshelf.feature.games

internal data class GameLauncherContract(
    val type: String,
    val displayName: String,
    val packageName: String,
    val activityName: String,
    val action: String,
    val requiresContentUri: Boolean,
)

internal const val STABLE_RETROARCH_PACKAGE = "com.retroarch"
internal const val NIGHTLY_RETROARCH_PACKAGE = "com.retroarch.aarch64"
internal const val RETROARCH_PACKAGE_PREFERENCE = "retroarch_package"

internal fun gameLauncherDisplayName(type: String): String = when (type) {
    "retroarch" -> "RetroArch"
    "play" -> "Play!"
    "dolphin" -> "Dolphin"
    else -> type.replace('-', ' ').replaceFirstChar(Char::uppercase)
}

internal fun gameLauncherContract(type: String): GameLauncherContract = when (type) {
    "retroarch" -> retroArchContract(NIGHTLY_RETROARCH_PACKAGE)
    "dolphin" -> GameLauncherContract(
        type = type,
        displayName = gameLauncherDisplayName(type),
        packageName = "org.dolphinemu.dolphinemu",
        activityName = "org.dolphinemu.dolphinemu.ui.main.MainActivity",
        action = "android.intent.action.VIEW",
        requiresContentUri = true,
    )
    "play" -> GameLauncherContract(
        type = type,
        displayName = gameLauncherDisplayName(type),
        packageName = "com.virtualapplications.play",
        activityName = "com.virtualapplications.play.MainActivity",
        action = "android.intent.action.VIEW",
        requiresContentUri = true,
    )
    else -> error("Unsupported launcher: $type")
}

internal fun retroArchContracts(): List<GameLauncherContract> = listOf(
    retroArchContract(STABLE_RETROARCH_PACKAGE),
    retroArchContract(NIGHTLY_RETROARCH_PACKAGE),
)

internal fun selectedRetroArchContract(
    preferredPackage: String?,
    isResolvable: (GameLauncherContract) -> Boolean,
): GameLauncherContract {
    val candidates = retroArchContracts()
    if (!preferredPackage.isNullOrBlank()) {
        val preferred = candidates.firstOrNull { it.packageName == preferredPackage }
            ?: error("The configured RetroArch app is unsupported: $preferredPackage")
        check(isResolvable(preferred)) { "The configured RetroArch app is not available: $preferredPackage" }
        return preferred
    }

    val resolvable = candidates.filter(isResolvable)
    check(resolvable.isNotEmpty()) { "RetroArch is not installed (stable or 64-bit nightly)" }
    // Preserve the launcher package used before package selection was introduced.
    return resolvable.firstOrNull { it.packageName == NIGHTLY_RETROARCH_PACKAGE } ?: resolvable.single()
}

private fun retroArchContract(packageName: String) = GameLauncherContract(
    type = "retroarch",
    displayName = gameLauncherDisplayName("retroarch"),
    packageName = packageName,
    activityName = "com.retroarch.browser.retroactivity.RetroActivityFuture",
    action = "android.intent.action.VIEW",
    requiresContentUri = false,
)
