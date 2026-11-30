// ---------------------------------------------------------------------------
// frk release signing – paste into android/app/build.gradle.kts.
// Guide: https://github.com/repasscloud/flutter-release-kit/blob/main/doc/RELEASING.md (part 3)
//
// Release signing is opt-in: only `frk release` sets FRK_RELEASE_SIGNING=1 and
// the FRK_ANDROID_* variables (read from ~/.config/flutter-release/<app>/
// android-signing.env, which is never inside the repository). Every other build
// – flutter run, flutter build, frk build, Android Studio – uses the debug key.
// If FRK_RELEASE_SIGNING=1 is set but a value is missing, the build FAILS
// instead of quietly signing with the debug key.
// ---------------------------------------------------------------------------

// (1) Put this ABOVE the `android {` block:
val frkReleaseSigning = providers.environmentVariable("FRK_RELEASE_SIGNING").orNull == "1"
fun frkSigningValue(name: String): String =
    providers.environmentVariable(name).orNull?.takeIf { it.isNotBlank() }
        ?: throw GradleException("FRK_RELEASE_SIGNING=1 but $name is not set. Release with `frk release`.")

// (2) Put this INSIDE the existing `android { ... }` block (do not add a second
//     android block), replacing any signingConfigs/buildTypes signing lines:
//
//    signingConfigs {
//        if (frkReleaseSigning) {
//            create("release") {
//                storeFile = file(frkSigningValue("FRK_ANDROID_KEYSTORE"))
//                storePassword = frkSigningValue("FRK_ANDROID_STORE_PASSWORD")
//                keyAlias = frkSigningValue("FRK_ANDROID_KEY_ALIAS")
//                keyPassword = frkSigningValue("FRK_ANDROID_KEY_PASSWORD")
//            }
//        }
//    }
//
//    buildTypes {
//        release {
//            signingConfig = signingConfigs.getByName(if (frkReleaseSigning) "release" else "debug")
//        }
//    }
//
// (3) Apps with product flavors: set the signing config on the flavor that ships
//     instead of on buildTypes.release, e.g.
//
//    productFlavors {
//        create("production") {
//            dimension = "environment"
//            signingConfig = signingConfigs.getByName(if (frkReleaseSigning) "release" else "debug")
//        }
//    }
