import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.kapt")
}

val signingProperties = Properties().apply {
    val file = rootProject.file("signing.properties")
    if (file.isFile) file.inputStream().use(::load)
    // S-Builder passes the same key as ANDROID_UPLOAD_* variables instead of a file.
    else System.getenv("ANDROID_UPLOAD_STORE_FILE")?.let { storeFile ->
        setProperty("storeFile", storeFile)
        setProperty("storePassword", System.getenv("ANDROID_UPLOAD_STORE_PASSWORD"))
        setProperty("keyAlias", System.getenv("ANDROID_UPLOAD_KEY_ALIAS"))
        setProperty("keyPassword", System.getenv("ANDROID_UPLOAD_KEY_PASSWORD"))
    }
}

android {
    namespace = "com.sblock.cloudshelf"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.sblock.cloudshelf"
        minSdk = 26
        targetSdk = 35
        versionCode = 71
        versionName = "0.8.0-alpha.35"
        // The default server address, from -PcloudshelfServerUrl=... or CLOUDSHELF_SERVER_URL. Empty means
        // the app asks for one on first run (ServerSetupActivity).
        val serverUrl = providers.gradleProperty("cloudshelfServerUrl").orElse(providers.environmentVariable("CLOUDSHELF_SERVER_URL")).getOrElse("")
        buildConfigField("String", "SERVER_URL", "\"${serverUrl.replace("\\", "\\\\").replace("\"", "\\\"")}\"")
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        // The EPUB reader tests build their own book and restore every setting they touch,
        // so they run by default instead of only when someone remembers the flag.
        testInstrumentationRunnerArguments["readerFixture"] = "true"
    }
    // Each device test runs in its own instrumentation process. Several fixtures set the
    // server profile or the player service once per process and refuse a shared one.
    testOptions { execution = "ANDROIDX_TEST_ORCHESTRATOR" }

    sourceSets {
        getByName("androidTest").assets.srcDir("$projectDir/schemas")
        getByName("androidTest").assets.srcDir("$projectDir/../../internal/server/testdata/playback")
        getByName("test").resources.srcDir("$projectDir/../../internal/server/testdata/playback")
        // The reader engine shared with the Mac app.
        getByName("main").resources.srcDir("$projectDir/../../clients/reader")
    }
    buildFeatures {
        buildConfig = true
        compose = true
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }

    signingConfigs {
        if (signingProperties.isNotEmpty()) create("release") {
            storeFile = file(signingProperties.getProperty("storeFile"))
            storePassword = signingProperties.getProperty("storePassword")
            keyAlias = signingProperties.getProperty("keyAlias")
            keyPassword = signingProperties.getProperty("keyPassword")
        }
    }
    buildTypes {
        debug {
            applicationIdSuffix = ".debug"
            versionNameSuffix = "-debug"
        }
        release {
            if (signingProperties.isNotEmpty()) signingConfig = signingConfigs.getByName("release")
            isMinifyEnabled = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
        // The release build under the debug app's package and key, so it installs over a debug
        // build and keeps that device's token, downloads and places. Android never compiles a
        // debuggable app to native code, which a slow device shows as dropped frames. `run-as`
        // does not work on it: put the token in with a debug build first.
        create("fast") {
            initWith(getByName("release"))
            applicationIdSuffix = ".debug"
            versionNameSuffix = "-fast"
            signingConfig = signingConfigs.getByName("debug")
            matchingFallbacks += "release"
        }
    }
}

kapt {
    correctErrorTypes = true
    arguments { arg("room.schemaLocation", "$projectDir/schemas") }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2024.12.01")
    implementation(composeBom)
    androidTestImplementation(composeBom)

    implementation("androidx.activity:activity-compose:1.10.0")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.ui:ui-tooling-preview")
    debugImplementation("androidx.compose.ui:ui-tooling")
    implementation("androidx.navigation:navigation-compose:2.8.5")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.8.7")
    implementation("androidx.lifecycle:lifecycle-viewmodel-ktx:2.8.7")
    implementation("androidx.window:window:1.3.0")
    implementation("androidx.exifinterface:exifinterface:1.3.7")

    implementation("androidx.room:room-runtime:2.6.1")
    implementation("androidx.room:room-ktx:2.6.1")
    kapt("androidx.room:room-compiler:2.6.1")
    implementation("androidx.work:work-runtime-ktx:2.10.0")
    implementation("androidx.media3:media3-exoplayer:1.5.1")
    implementation("androidx.media3:media3-datasource-okhttp:1.5.1")
    implementation("androidx.media3:media3-exoplayer-hls:1.5.1")
    implementation("androidx.media3:media3-session:1.5.1")
    implementation("androidx.media3:media3-ui:1.5.1")
    implementation("androidx.documentfile:documentfile:1.0.1")
    implementation("io.coil-kt:coil-compose:2.7.0")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
    androidTestImplementation("androidx.test.ext:junit:1.3.0")
    androidTestUtil("androidx.test:orchestrator:1.6.1")
    androidTestImplementation("androidx.test.espresso:espresso-core:3.7.0")
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
    androidTestImplementation("androidx.room:room-testing:2.6.1")
    androidTestImplementation("androidx.work:work-testing:2.10.0")
    androidTestImplementation("com.squareup.okhttp3:mockwebserver:4.12.0")
}
