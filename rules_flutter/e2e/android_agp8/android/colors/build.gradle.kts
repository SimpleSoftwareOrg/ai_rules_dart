plugins {
    id("com.android.library")
}

android {
    namespace = "dev.rdf.colors"
    compileSdk = 36
    defaultConfig { minSdk = 24 }
}

// Gradle names this one `maven`, as it names the app's own: the pin must not take the one for the other.
repositories {
    maven { url = uri("repo") }
}

// The line of an older `flutter create`, with no such folder: it adds nothing.
dependencies { implementation(fileTree("libs") { include("*.jar") }) }
