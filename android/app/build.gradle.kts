plugins {
    id("com.android.application")
}

android {
    namespace = "com.rajanchavda.readme"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.rajanchavda.readme.prototype"
        minSdk = 30
        targetSdk = 36
        versionCode = 1
        versionName = "prototype"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

// The web layer the Mac and Windows apps share, and two of the test books as samples. Copied at each
// build, so there's one copy of them in the repo.
abstract class BookAssets : Sync() {
    @get:OutputDirectory
    abstract val output: DirectoryProperty
}
val bookAssets = tasks.register<BookAssets>("bookAssets") {
    from(rootDir.resolve("../Readme/Web")) { into("web") }
    from(rootDir.resolve("../ReadmeTests/Fixtures")) {
        include("long.epub", "pdf-book.pdf")
        into("samples")
    }
    into(output)
}
androidComponents.onVariants { variant ->
    variant.sources.assets?.addGeneratedSourceDirectory(bookAssets, BookAssets::output)
}

dependencies {
    implementation("androidx.webkit:webkit:1.14.0")
    testImplementation("junit:junit:4.13.2")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test:core:1.6.1")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test.uiautomator:uiautomator:2.3.0")
}
