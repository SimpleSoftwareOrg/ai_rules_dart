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
