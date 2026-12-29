#include <jni.h>
#include <stdint.h>
#include <stdlib.h>
#include "loquara_core.h"

JNIEXPORT jint JNICALL
Java_io_loquara_mobile_core_LoquaraCore_nativeVersion(JNIEnv *env, jobject thiz) {
    (void)env; (void)thiz;
    return (jint)loquara_core_version();
}

JNIEXPORT jlong JNICALL
Java_io_loquara_mobile_core_LoquaraCore_nativeLoad(
    JNIEnv *env, jobject thiz, jstring asrPath, jstring vadPath, jint threads
) {
    (void)thiz;
    const char *asr = (*env)->GetStringUTFChars(env, asrPath, NULL);
    const char *vad = (*env)->GetStringUTFChars(env, vadPath, NULL);
    char err[512] = {0};
    loquara_engine *e = loquara_engine_load(asr, vad, (uint32_t)threads, err, sizeof(err));
    (*env)->ReleaseStringUTFChars(env, asrPath, asr);
    (*env)->ReleaseStringUTFChars(env, vadPath, vad);
    if (!e) {
        jclass ex = (*env)->FindClass(env, "java/lang/RuntimeException");
        (*env)->ThrowNew(env, ex, err[0] ? err : "failed to load TinyASR model");
        return 0;
    }
    return (jlong)(uintptr_t)e;
}

JNIEXPORT void JNICALL
Java_io_loquara_mobile_core_LoquaraCore_nativeFree(JNIEnv *env, jobject thiz, jlong handle) {
    (void)env; (void)thiz;
    if (handle != 0) loquara_engine_free((loquara_engine *)(uintptr_t)handle);
}

JNIEXPORT void JNICALL
Java_io_loquara_mobile_core_LoquaraCore_nativeSetLanguage(
    JNIEnv *env, jobject thiz, jlong handle, jstring lang
) {
    (void)thiz;
    if (handle == 0 || !lang) return;
    const char *c = (*env)->GetStringUTFChars(env, lang, NULL);
    loquara_engine_set_language((loquara_engine *)(uintptr_t)handle, c);
    (*env)->ReleaseStringUTFChars(env, lang, c);
}

JNIEXPORT void JNICALL
Java_io_loquara_mobile_core_LoquaraCore_nativeSetContext(
    JNIEnv *env, jobject thiz, jlong handle, jstring termsCsv
) {
    (void)thiz;
    if (handle == 0) return;
    const char *c = termsCsv ? (*env)->GetStringUTFChars(env, termsCsv, NULL) : "";
    loquara_engine_set_context((loquara_engine *)(uintptr_t)handle, c);
    if (termsCsv) (*env)->ReleaseStringUTFChars(env, termsCsv, c);
}

JNIEXPORT jstring JNICALL
Java_io_loquara_mobile_core_LoquaraCore_nativeTranscribe(
    JNIEnv *env, jobject thiz, jlong handle, jfloatArray samples, jint beam
) {
    (void)thiz;
    if (handle == 0 || !samples) return (*env)->NewStringUTF(env, "");
    jsize len = (*env)->GetArrayLength(env, samples);
    jfloat *ptr = (*env)->GetFloatArrayElements(env, samples, NULL);
    char err[512] = {0};
    char *text = loquara_engine_transcribe(
        (loquara_engine *)(uintptr_t)handle, ptr, (size_t)len, (uint32_t)beam, err, sizeof(err)
    );
    (*env)->ReleaseFloatArrayElements(env, samples, ptr, JNI_ABORT);
    if (!text) {
        jclass ex = (*env)->FindClass(env, "java/lang/RuntimeException");
        (*env)->ThrowNew(env, ex, err[0] ? err : "transcription failed");
        return NULL;
    }
    jstring out = (*env)->NewStringUTF(env, text);
    loquara_string_free(text);
    return out;
}

JNIEXPORT jboolean JNICALL
Java_io_loquara_mobile_core_LoquaraCore_nativeIsInstalled(
    JNIEnv *env, jobject thiz, jstring key, jstring destDir
) {
    (void)thiz;
    const char *k = (*env)->GetStringUTFChars(env, key, NULL);
    const char *d = (*env)->GetStringUTFChars(env, destDir, NULL);
    int ok = loquara_model_is_installed(k, d);
    (*env)->ReleaseStringUTFChars(env, key, k);
    (*env)->ReleaseStringUTFChars(env, destDir, d);
    return ok == 1 ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT jboolean JNICALL
Java_io_loquara_mobile_core_LoquaraCore_nativeDownload(
    JNIEnv *env, jobject thiz, jstring key, jstring destDir
) {
    (void)thiz;
    const char *k = (*env)->GetStringUTFChars(env, key, NULL);
    const char *d = (*env)->GetStringUTFChars(env, destDir, NULL);
    char err[512] = {0};
    int ok = loquara_model_download(k, d, NULL, NULL, err, sizeof(err));
    (*env)->ReleaseStringUTFChars(env, key, k);
    (*env)->ReleaseStringUTFChars(env, destDir, d);
    if (ok != 1) {
        jclass ex = (*env)->FindClass(env, "java/lang/RuntimeException");
        (*env)->ThrowNew(env, ex, err[0] ? err : "model download failed");
        return JNI_FALSE;
    }
    return JNI_TRUE;
}
