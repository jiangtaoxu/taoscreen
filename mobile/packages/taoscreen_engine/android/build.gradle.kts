group = "com.taoscreen.remote"
version = "1.0"

buildscript {
    repositories {
        google()
        mavenCentral()
    }

    dependencies {
        classpath("com.android.tools.build:gradle:8.11.1")
    }
}

allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

plugins {
    id("com.android.library")
}

android {
    namespace = "com.taoscreen.remote"

    compileSdk = 36

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        minSdk = 26
    }

    sourceSets["main"].java.srcDir("../../../../android/rtc")
}

dependencies {
    testImplementation("junit:junit:4.13.2")
    implementation("io.github.webrtc-sdk:android:150.7871.01")
}
