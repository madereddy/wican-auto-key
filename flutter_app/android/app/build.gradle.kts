import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// ---------------------------------------------------------------------------
// Updates: Android installs a new APK over the old one ONLY when both are
// signed with the SAME key and the new versionCode is not lower. See
// "Updating the app" in README.md.
// ---------------------------------------------------------------------------

// Release key: flutter_app/android/key.properties (gitignored), or the
// WICAN_UPLOAD_* environment variables (CI). Never commit the keystore.
val keystoreProperties = Properties().apply {
    val f = rootProject.file("key.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}
fun signingValue(prop: String, env: String): String? =
    (keystoreProperties.getProperty(prop) ?: System.getenv(env))?.takeIf { it.isNotBlank() }
val releaseStoreFile = signingValue("storeFile", "WICAN_UPLOAD_KEYSTORE")
val releaseStorePassword = signingValue("storePassword", "WICAN_UPLOAD_KEYSTORE_PASSWORD")
val releaseKeyAlias = signingValue("keyAlias", "WICAN_UPLOAD_KEY_ALIAS")
val releaseKeyPassword = signingValue("keyPassword", "WICAN_UPLOAD_KEY_PASSWORD")
val hasReleaseKey = listOf(releaseStoreFile, releaseStorePassword, releaseKeyAlias, releaseKeyPassword)
    .all { it != null }

// versionCode must only ever go up, whoever builds the APK (laptop or CI).
// The git commit count of the checkout does that without anyone editing
// pubspec.yaml; an explicit `--build-number` that is higher still wins.
// A shallow clone (CI must use fetch-depth: 0) counts too few commits.
val gitCommitCount: Int? = try {
    providers.exec {
        commandLine("git", "rev-list", "--count", "HEAD")
        isIgnoreExitValue = true
    }.standardOutput.asText.get().trim().toIntOrNull()
} catch (e: Exception) {
    null
}

android {
    namespace = "com.local.wican.wican_auto_key"
    // permission_handler_android 13.x requires compiling against API 37+.
    compileSdk = maxOf(flutter.compileSdkVersion, 37)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.local.wican.wican_auto_key"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = maxOf(flutter.versionCode, gitCommitCount ?: 0)
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                storeFile = rootProject.file(releaseStoreFile!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseKey) {
                signingConfigs.getByName("release")
            } else {
                // Lets `flutter run --release` work on a fresh checkout, but
                // this machine's debug key is not the key on the phone:
                // such an APK will NOT install over the app already there.
                logger.warn(
                    "WARNING: release build signed with this machine's DEBUG key " +
                        "(no android/key.properties or WICAN_UPLOAD_* variables). " +
                        "It cannot update an installed copy signed with another key.",
                )
                signingConfigs.getByName("debug")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
