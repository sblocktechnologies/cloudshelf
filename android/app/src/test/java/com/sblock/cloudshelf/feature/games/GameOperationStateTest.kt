package com.sblock.cloudshelf.feature.games

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class GameOperationStateTest {
    @Test fun launchAndRemoveAreSerializedUntilActiveOperationFinishes() {
        val state = GameOperationState()

        assertTrue(state.tryStart(GameOperation.LAUNCH))
        assertTrue(state.isActive)
        assertFalse(state.tryStart(GameOperation.REMOVE))
        assertEquals(GameOperation.LAUNCH, state.active)

        state.finish(GameOperation.LAUNCH)

        assertFalse(state.isActive)
        assertNull(state.active)
        assertTrue(state.tryStart(GameOperation.REMOVE))
        assertFalse(state.tryStart(GameOperation.LAUNCH))
    }

    @Test fun staleCompletionCannotReleaseADifferentOperation() {
        val state = GameOperationState()
        state.tryStart(GameOperation.REMOVE)

        state.finish(GameOperation.LAUNCH)

        assertEquals(GameOperation.REMOVE, state.active)
    }
}
