plugins {
    id("com.android.library")
}

android {
    namespace = "dev.rdf.notes"
    compileSdk = 36
    defaultConfig { minSdk = 24 }
}

dependencies { implementation(fileTree("libs")) }
