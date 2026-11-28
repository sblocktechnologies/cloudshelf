package com.sblock.cloudshelf

import android.content.pm.ActivityInfo
import org.junit.Assert.assertEquals
import org.junit.Test

class DisplayRotationPreferenceTest {
    @Test fun missingOrUnknownPreferenceFollowsAndroid() {
        assertEquals(DisplayRotationPreference.FOLLOW_ANDROID, DisplayRotationPreference.fromStoredValue(null))
        assertEquals(DisplayRotationPreference.FOLLOW_ANDROID, DisplayRotationPreference.fromStoredValue("old-value"))
        assertEquals(ActivityInfo.SCREEN_ORIENTATION_FULL_USER, DisplayRotationPreference.FOLLOW_ANDROID.requestedOrientation)
    }

    @Test fun explicitPreferencesMapToExpectedAndroidPolicies() {
        assertEquals(
            DisplayRotationPreference.ALWAYS_ROTATE,
            DisplayRotationPreference.fromStoredValue(DisplayRotationPreference.ALWAYS_ROTATE.storedValue),
        )
        assertEquals(ActivityInfo.SCREEN_ORIENTATION_FULL_SENSOR, DisplayRotationPreference.ALWAYS_ROTATE.requestedOrientation)
        assertEquals(
            DisplayRotationPreference.LOCK_CURRENT,
            DisplayRotationPreference.fromStoredValue(DisplayRotationPreference.LOCK_CURRENT.storedValue),
        )
        assertEquals(ActivityInfo.SCREEN_ORIENTATION_LOCKED, DisplayRotationPreference.LOCK_CURRENT.requestedOrientation)
    }
}
