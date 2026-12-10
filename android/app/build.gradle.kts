plugins {
    id("com.android.application") version "8.10.1"
    id("org.jetbrains.kotlin.android") version "2.2.21"
    id("org.jetbrains.kotlin.plugin.compose") version "2.2.21"
    id("org.jetbrains.kotlin.plugin.serialization") version "2.2.21"
    id("com.google.devtools.ksp") version "2.2.21-2.0.4"
}

val releaseKey = providers.environmentVariable("EEKR_ANDROID_KEYSTORE").orNull

android {
    namespace = "com.eekrob.eekrdnevnik"
    compileSdk = 36

    defaultConfig {
        applicationId = namespace
        minSdk = 26
        targetSdk = 36
        versionCode = providers.environmentVariable("EEKR_VERSION_CODE").orNull?.toInt() ?: 1
        versionName = providers.environmentVariable("EEKR_VERSION").orNull ?: "0.2.0"
    }
    signingConfigs {
        if (!releaseKey.isNullOrBlank()) {
            create("stableRelease") {
                storeFile = file(releaseKey)
                storePassword = System.getenv("EEKR_ANDROID_STORE_PASSWORD")
                keyAlias = System.getenv("EEKR_ANDROID_KEY_ALIAS")
                keyPassword = System.getenv("EEKR_ANDROID_KEY_PASSWORD")
            }
        }
    }
    buildTypes {
        debug { applicationIdSuffix = ".debug" }
        release { signingConfig = signingConfigs.findByName("stableRelease") }
    }
    buildFeatures { compose = true; buildConfig = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }
    sourceSets {
        getByName("main").assets.srcDirs("../../shared/design-tokens", "../../assets/fonts")
        getByName("test").resources.srcDir("../../shared/fixtures")
    }
    lint { disable += setOf("GradleDependency", "NewerVersionAvailable", "AndroidGradlePluginVersion") }
}
dependencies {
    implementation(platform("androidx.compose:compose-bom:2025.11.00"))
    implementation("androidx.compose.material3:material3:1.4.0")
    implementation("io.github.kyant0:backdrop:1.0.0")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.9.0")
    implementation("androidx.lifecycle:lifecycle-viewmodel-ktx:2.9.0")
    implementation("androidx.core:core-ktx:1.16.0")
    implementation("androidx.fragment:fragment-ktx:1.8.6")
    implementation("androidx.biometric:biometric:1.1.0")
    implementation("androidx.browser:browser:1.8.0")
    implementation("androidx.room:room-runtime:2.7.1")
    implementation("androidx.room:room-ktx:2.7.1")
    ksp("androidx.room:room-compiler:2.7.1")
    implementation("androidx.glance:glance-appwidget:1.1.1")
    implementation("androidx.work:work-runtime-ktx:2.10.1")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.8.1")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20250107")
}
