package com.sblock.cloudshelf.feature.sync

import org.junit.Assert.*
import org.junit.Test

class CoreReadAccessTest {
    private val pkg = "com.retroarch.aarch64"
    private val data = "/data/user/0/$pkg"
    @Test fun exactInstalledCoreAndLegacyAlias() {
        for (directory in listOf("$data/cores", "/data/data/$pkg/cores")) {
            assertTrue(coreDirectoryMatches(pkg, data, directory))
            assertEquals("mgba_libretro_android.so", installedCoreName(pkg, data, "$directory/mgba_libretro_android.so"))
        }
    }
    @Test fun rejectOtherPackagesAncestorsCopiesAndTraversal() {
        for (directory in listOf(data, "$data/cores-copy", "$data/cores/", "$data/cores/../cores", "$data/files/cores", "/data/user/0/com.retroarch/cores", "/storage/emulated/0/cores", "/data/user/10/$pkg/cores")) {
            assertFalse(directory, coreDirectoryMatches(pkg, data, directory))
            assertNull(installedCoreName(pkg, data, "$directory/mgba_libretro_android.so"))
        }
        for (name in listOf("../mgba.so", "nested/mgba.so", "mgba.so/other.so", ".so", "mgba.dll", "mgba%2fother.so")) {
            assertNull(name, installedCoreName(pkg, data, "$data/cores/$name"))
        }
    }
    @Test fun secondaryAndroidUsersDoNotAcceptUserZeroAliases() {
        val secondary = "/data/user/10/$pkg"
        assertTrue(coreDirectoryMatches(pkg, secondary, "$secondary/cores"))
        assertFalse(coreDirectoryMatches(pkg, secondary, "/data/data/$pkg/cores"))
        assertFalse(coreDirectoryMatches(pkg, secondary, "$data/cores"))
    }
}
