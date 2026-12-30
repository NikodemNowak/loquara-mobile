# Looked up by name from loquara_jni.c
-keepclasseswithmembernames,includedescriptorclasses class * {
    native <methods>;
}
-keepclassmembers class * implements io.loquara.mobile.speech.DownloadProgress {
    boolean onProgress(long, long);
}
