# Keep JNI and LoquaraCore entry points
-keep class io.loquara.mobile.core.LoquaraCore { *; }
-keep class io.loquara.mobile.core.DownloadProgressListener { *; }
-keepclassmembers class * implements io.loquara.mobile.core.DownloadProgressListener { *; }
