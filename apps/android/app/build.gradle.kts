plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

fun setting(property: String, environment: String) = providers.gradleProperty(property)
    .orElse(providers.environmentVariable(environment)).orNull.orEmpty().trim()

val gamesId = setting("playGamesAppId", "PLAY_GAMES_APP_ID")
val leaderboardId = setting("playGamesDailyLeaderboardId", "PLAY_GAMES_DAILY_LEADERBOARD_ID")
require(gamesId.isEmpty() == leaderboardId.isEmpty() && gamesId.all { it in '0'..'9' }) {
    "Set both a numeric playGamesAppId and playGamesDailyLeaderboardId, or leave both unset."
}

val licenceAssets = layout.buildDirectory.dir("generated/licences")
val licences = tasks.register<Sync>("bundleLicences") {
    from(rootProject.file("../licences.txt"))
    into(licenceAssets)
}
tasks.named("preBuild") { dependsOn(licences) }

android {
    namespace = "org.reliq.filling"
    compileSdkVersion("android-37.0")
    buildToolsVersion = "36.0.0"
    ndkVersion = "27.1.12297006"

    defaultConfig {
        applicationId = "org.reliq.filling"
        minSdk = 24
        targetSdk = 36
        versionCode = 1
        versionName = "1.0.0"
        ndk { abiFilters += listOf("arm64-v8a", "armeabi-v7a", "x86_64") }
        resValue("string", "game_services_project_id", gamesId)
        resValue("string", "daily_speed_leaderboard_id", leaderboardId)
    }

    sourceSets["main"].assets.srcDir(licenceAssets)

    val keystore = providers.gradleProperty("releaseStoreFile").orNull
    if (keystore != null) {
        signingConfigs.create("release") {
            storeFile = rootProject.file(keystore)
            storePassword = providers.gradleProperty("releaseStorePassword").get()
            keyAlias = providers.gradleProperty("releaseKeyAlias").get()
            keyPassword = providers.gradleProperty("releaseKeyPassword").get()
        }
    }
    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
            isMinifyEnabled = false
        }
    }
    buildFeatures {
        compose = true
        resValues = true
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

dependencies {
    implementation(project(":core"))
    implementation("com.google.android.gms:play-services-games-v2:22.1.0")
    implementation(platform("androidx.compose:compose-bom:2026.02.01"))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-core")
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.9.1")

    testImplementation("junit:junit:4.13.2")
}
