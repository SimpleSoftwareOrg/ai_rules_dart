plugins {
    id("com.android.library")
}

android {
    namespace = "dev.rdf.colors"
    compileSdk = 36
    defaultConfig { minSdk = 24 }
}

// The line of an older `flutter create`, with no such folder: it adds nothing.
dependencies { implementation(fileTree("libs") { include("*.jar") }) }
