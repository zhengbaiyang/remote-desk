# Keep JNI native bridges and callback interfaces invoked from C++
-keep class com.remotedesk.android.streaming.StreamCoreNative {
    *;
}
-keep interface com.remotedesk.android.streaming.StreamCoreCallback {
    *;
}
-keep class * implements com.remotedesk.android.streaming.StreamCoreCallback {
    *;
}
-keep class com.remotedesk.android.network.EasyTierNative {
    *;
}
-keepclasseswithmembernames,includedescriptorclasses class * {
    native <methods>;
}

# Keep kotlinx.serialization annotations, serializers, and @Serializable models
-keepattributes *Annotation*, InnerClasses, Signature
-dontnote kotlinx.serialization.AnnotationsKt

-keepclassmembers class kotlinx.serialization.json.** {
    *** Companion;
}
-keepclasseswithmembers class kotlinx.serialization.json.** {
    kotlinx.serialization.KSerializer serializer(...);
}
-keep,includedescriptorclasses class com.remotedesk.android.**$$serializer {
    *;
}
-keepclassmembers class com.remotedesk.android.** {
    *** Companion;
}
-keepclasseswithmembers class com.remotedesk.android.** {
    kotlinx.serialization.KSerializer serializer(...);
}
-keep @kotlinx.serialization.Serializable class com.remotedesk.android.** {
    *;
}

# OkHttp / Okio optional platform warnings
-dontwarn okhttp3.**
-dontwarn okio.**
-dontwarn org.conscrypt.**
-dontwarn org.bouncycastle.**
-dontwarn org.openjsse.**
