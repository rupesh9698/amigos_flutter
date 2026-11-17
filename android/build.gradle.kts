allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)

    tasks.withType<JavaCompile>().configureEach {
        sourceCompatibility = "17"
        targetCompatibility = "17"
    }
}
// whisper_ggml pins an exact NDK build; use the NDK 29 already installed
// (same release line) instead of downloading another one. Set after the
// plugin's own build script has run, which would otherwise win.
subprojects {
    if (name == "whisper_ggml") {
        val useInstalledNdk = {
            extensions.configure<com.android.build.gradle.LibraryExtension> {
                ndkVersion = "29.0.14206865"
            }
        }
        if (state.executed) useInstalledNdk() else afterEvaluate { useInstalledNdk() }
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
