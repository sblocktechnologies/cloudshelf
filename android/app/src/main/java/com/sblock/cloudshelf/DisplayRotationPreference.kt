package com.sblock.cloudshelf

import android.app.Activity
import android.content.Context
import android.content.pm.ActivityInfo

internal enum class DisplayRotationPreference(
    val storedValue: String,
    val label: String,
    val requestedOrientation: Int,
) {
    FOLLOW_ANDROID("follow_android", "Follow Android", ActivityInfo.SCREEN_ORIENTATION_FULL_USER),
    ALWAYS_ROTATE("always_rotate", "Always rotate", ActivityInfo.SCREEN_ORIENTATION_FULL_SENSOR),
    LOCK_CURRENT("lock_current", "Lock current", ActivityInfo.SCREEN_ORIENTATION_LOCKED),
    ;

    companion object {
        fun fromStoredValue(value: String?): DisplayRotationPreference =
            entries.firstOrNull { it.storedValue == value } ?: FOLLOW_ANDROID
    }
}

internal object DisplayRotationPreferences {
    private const val PREFERENCES = "cloudshelf_settings"
    private const val KEY = "display_rotation"

    fun read(context: Context): DisplayRotationPreference = DisplayRotationPreference.fromStoredValue(
        context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).getString(KEY, null),
    )

    fun apply(activity: Activity, preference: DisplayRotationPreference = read(activity)) {
        activity.requestedOrientation = preference.requestedOrientation
    }

    fun writeAndApply(activity: Activity, preference: DisplayRotationPreference) {
        check(activity.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).edit()
            .putString(KEY, preference.storedValue).commit())
        apply(activity, preference)
    }
}
