plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.sdpong.proxiroute"
    compileSdk = 34

    defaultConfig {
        applicationId = "com.sdpong.proxiroute"
        // The attribution of a connection to the app that opened it needs
        // getConnectionOwnerUid, which is there from Android 10.
        minSdk = 29
        targetSdk = 34
        versionCode = 1
        versionName = "0.2.0-gateway"
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    buildFeatures {
        compose = true
    }

    composeOptions {
        // The Compose compiler that goes with Kotlin 1.9.0. The official
        // compatibility map pairs 1.5.2 with 1.9.0; 1.5.3 already wants
        // 1.9.10 and the Kotlin plugin refuses to compile against it.
        kotlinCompilerExtensionVersion = "1.5.2"
    }

    packaging {
        resources.excludes += "/META-INF/{AL2.0,LGPL2.1}"
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.12.0")
    implementation("androidx.activity:activity-compose:1.8.2")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.7.0")
    implementation(platform("androidx.compose:compose-bom:2023.10.01"))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.material3:material3")
    debugImplementation("androidx.compose.ui:ui-tooling")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.7.3")

    // The rules of the engine and the layers of the packets are plain
    // Kotlin, so they are tested on the machine and not on a phone.
    testImplementation("junit:junit:4.13.2")
}
