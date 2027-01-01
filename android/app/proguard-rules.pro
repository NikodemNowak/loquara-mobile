# Looked up by name from loquara_jni.c
-keepclasseswithmembernames,includedescriptorclasses class * {
    native <methods>;
}
# In the interface itself: a rule for the classes that implement it does not reach lambdas.
-keep interface io.loquara.mobile.speech.DownloadProgress {
    boolean onProgress(long, long);
}
