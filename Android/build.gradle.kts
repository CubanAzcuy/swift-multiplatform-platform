plugins { id("com.android.library") }

// The Kotlin half: Android's launchers, permissions and services.
android {
    namespace = "dev.swiftmultiplatform.platform"
    compileSdk = 37
    defaultConfig { minSdk = 28; consumerProguardFiles("consumer-rules.pro") }
}

dependencies {
    // ComponentActivity and its ActivityResultRegistry.
    api("androidx.activity:activity:1.13.1")
    // FileProvider, for the files the camera writes to.
    implementation("androidx.core:core:1.8.0")
    testImplementation("junit:junit:4.13.2")
}
