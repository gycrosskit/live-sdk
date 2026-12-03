plugins {
    alias(libs.plugins.kotlin.multiplatform)
    alias(libs.plugins.android.library)
    alias(libs.plugins.compose.compiler)
    `maven-publish`
}
group = rootProject.group
version = rootProject.version
kotlin {
    androidTarget { publishLibraryVariants("release"); compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_11) } }
    iosX64()
    iosArm64()
    iosSimulatorArm64()
    ohosArm64()
    // Native 测试与最终宿主一样，必须链接真实 Render 提供的 C 符号。
    providers.gradleProperty("liveKuiklyIosRenderFrameworkDir").orNull?.let { frameworkDir ->
        targets.withType<org.jetbrains.kotlin.gradle.plugin.mpp.KotlinNativeTarget>().configureEach {
            binaries.withType<org.jetbrains.kotlin.gradle.plugin.mpp.TestExecutable>().configureEach {
                linkerOpts("-F$frameworkDir", "-framework", "OpenKuiklyIOSRender", "-rpath", frameworkDir)
            }
        }
    }
    if (providers.gradleProperty("liveVerification").isPresent) {
        targets.withType<org.jetbrains.kotlin.gradle.plugin.mpp.KotlinNativeTarget>().configureEach {
            if (konanTarget.family != org.jetbrains.kotlin.konan.target.Family.IOS) return@configureEach
            binaries.framework {
                baseName = "LiveKuikly"
                isStatic = true
                export(project(":live-core"))
            }
        }
    }
    sourceSets {
        commonMain.dependencies {
            api(project(":live-core"))
            api("com.tencent.kuikly-open:core:2.29.1-2.0.21-ohos")
            api("com.tencent.kuikly-open:compose:2.29.1-2.0.21-ohos")
        }
        androidMain.dependencies {
            api("com.tencent.kuikly-open:core-render-android:2.29.1-2.0.21-ohos")
            implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.10.0")
        }
        commonTest.dependencies {
            implementation(kotlin("test"))
            implementation(libs.kotlinx.coroutines.test)
        }
        androidUnitTest.dependencies { implementation("org.robolectric:robolectric:4.16.1") }
    }
}
publishing { repositories.maven { name = "staging"; url = uri(rootProject.layout.buildDirectory.dir("maven")) } }
android {
    namespace = "io.github.gycrosskit.livesdk.kuikly"
    compileSdk = 36
    defaultConfig { minSdk = 24 }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_11; targetCompatibility = JavaVersion.VERSION_11 }
}
