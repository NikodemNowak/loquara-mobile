#include <jni.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "loquara_core.h"

static void throw_runtime(JNIEnv *env, const char *msg) {
    if ((*env)->ExceptionCheck(env)) return;
    jclass ex = (*env)->FindClass(env, "java/lang/RuntimeException");
    if (!ex) return;
    (*env)->ThrowNew(env, ex, msg ? msg : "native error");
    (*env)->DeleteLocalRef(env, ex);
}

static jstring utf8_to_jstring(JNIEnv *env, const char *utf8) {
    if (!utf8) return NULL;
    size_t len = strlen(utf8);
    if (len > (size_t)INT32_MAX) {
        throw_runtime(env, "UTF-8 output string too large");
        return NULL;
    }
    jbyteArray bytes = (*env)->NewByteArray(env, (jsize)len);
    if (!bytes) return NULL;
    if (len > 0) {
        (*env)->SetByteArrayRegion(env, bytes, 0, (jsize)len, (const jbyte *)utf8);
    }
    jclass strClass = (*env)->FindClass(env, "java/lang/String");
    if (!strClass) {
        (*env)->DeleteLocalRef(env, bytes);
        return NULL;
    }
    jmethodID ctor = (*env)->GetMethodID(env, strClass, "<init>", "([BLjava/lang/String;)V");
    if (!ctor) {
        (*env)->DeleteLocalRef(env, strClass);
        (*env)->DeleteLocalRef(env, bytes);
        return NULL;
    }
    jstring charset = (*env)->NewStringUTF(env, "UTF-8");
    if (!charset) {
        (*env)->DeleteLocalRef(env, strClass);
        (*env)->DeleteLocalRef(env, bytes);
        return NULL;
    }
    jstring result = (jstring)(*env)->NewObject(env, strClass, ctor, bytes, charset);
    (*env)->DeleteLocalRef(env, charset);
    (*env)->DeleteLocalRef(env, strClass);
    (*env)->DeleteLocalRef(env, bytes);
    return result;
}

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
    if (!asrPath || !vadPath) {
        throw_runtime(env, "ASR and VAD paths must not be null");
        return 0;
    }
    const char *asr = (*env)->GetStringUTFChars(env, asrPath, NULL);
    if (!asr) {
        throw_runtime(env, "failed to read ASR path string");
        return 0;
    }
    const char *vad = (*env)->GetStringUTFChars(env, vadPath, NULL);
    if (!vad) {
        (*env)->ReleaseStringUTFChars(env, asrPath, asr);
        throw_runtime(env, "failed to read VAD path string");
        return 0;
    }
    uint32_t safe_threads = threads > 0 ? (uint32_t)threads : 0u;
    char err[512] = {0};
    loquara_engine *e = loquara_engine_load(asr, vad, safe_threads, err, sizeof(err));
    (*env)->ReleaseStringUTFChars(env, asrPath, asr);
    (*env)->ReleaseStringUTFChars(env, vadPath, vad);
    if (!e) {
        throw_runtime(env, err[0] ? err : "failed to load TinyASR model");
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
    if (!c) return;
    loquara_engine_set_language((loquara_engine *)(uintptr_t)handle, c);
    (*env)->ReleaseStringUTFChars(env, lang, c);
}

JNIEXPORT void JNICALL
Java_io_loquara_mobile_core_LoquaraCore_nativeSetContext(
    JNIEnv *env, jobject thiz, jlong handle, jstring termsCsv
) {
    (void)thiz;
    if (handle == 0) return;
    if (!termsCsv) {
        loquara_engine_set_context((loquara_engine *)(uintptr_t)handle, "");
        return;
    }
    const char *c = (*env)->GetStringUTFChars(env, termsCsv, NULL);
    if (!c) return;
    loquara_engine_set_context((loquara_engine *)(uintptr_t)handle, c);
    (*env)->ReleaseStringUTFChars(env, termsCsv, c);
}

JNIEXPORT jstring JNICALL
Java_io_loquara_mobile_core_LoquaraCore_nativeTranscribe(
    JNIEnv *env, jobject thiz, jlong handle, jfloatArray samples, jint beam
) {
    (void)thiz;
    if (handle == 0 || !samples) return utf8_to_jstring(env, "");
    jsize len = (*env)->GetArrayLength(env, samples);
    if (len <= 0) return utf8_to_jstring(env, "");
    jfloat *ptr = (*env)->GetFloatArrayElements(env, samples, NULL);
    if (!ptr) {
        throw_runtime(env, "failed to read audio samples array");
        return NULL;
    }
    uint32_t safe_beam = beam > 0 ? (uint32_t)beam : 0u;
    char err[512] = {0};
    char *text = loquara_engine_transcribe(
        (loquara_engine *)(uintptr_t)handle, ptr, (size_t)len, safe_beam, err, sizeof(err)
    );
    (*env)->ReleaseFloatArrayElements(env, samples, ptr, JNI_ABORT);
    if (!text) {
        throw_runtime(env, err[0] ? err : "transcription failed");
        return NULL;
    }
    jstring out = utf8_to_jstring(env, text);
    loquara_string_free(text);
    return out;
}

JNIEXPORT jboolean JNICALL
Java_io_loquara_mobile_core_LoquaraCore_nativeIsInstalled(
    JNIEnv *env, jobject thiz, jstring key, jstring destDir
) {
    (void)thiz;
    if (!key || !destDir) return JNI_FALSE;
    const char *k = (*env)->GetStringUTFChars(env, key, NULL);
    if (!k) return JNI_FALSE;
    const char *d = (*env)->GetStringUTFChars(env, destDir, NULL);
    if (!d) {
        (*env)->ReleaseStringUTFChars(env, key, k);
        return JNI_FALSE;
    }
    int ok = loquara_model_is_installed(k, d);
    (*env)->ReleaseStringUTFChars(env, key, k);
    (*env)->ReleaseStringUTFChars(env, destDir, d);
    return ok == 1 ? JNI_TRUE : JNI_FALSE;
}

typedef struct {
    JNIEnv *env;
    jobject listener;
    jmethodID on_progress;
} progress_ctx;

/* Runs on the thread that called nativeDownload, so `env` stays valid. */
static void report_progress(void *user, uint64_t downloaded, uint64_t total) {
    progress_ctx *ctx = (progress_ctx *)user;
    JNIEnv *env = ctx->env;
    (*env)->CallVoidMethod(env, ctx->listener, ctx->on_progress, (jlong)downloaded, (jlong)total);
    if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
}

JNIEXPORT jboolean JNICALL
Java_io_loquara_mobile_core_LoquaraCore_nativeDownload(
    JNIEnv *env, jobject thiz, jstring key, jstring destDir, jobject listener
) {
    (void)thiz;
    if (!key || !destDir) {
        throw_runtime(env, "model key and destination directory must not be null");
        return JNI_FALSE;
    }
    const char *k = (*env)->GetStringUTFChars(env, key, NULL);
    if (!k) {
        throw_runtime(env, "failed to read model key string");
        return JNI_FALSE;
    }
    const char *d = (*env)->GetStringUTFChars(env, destDir, NULL);
    if (!d) {
        (*env)->ReleaseStringUTFChars(env, key, k);
        throw_runtime(env, "failed to read destination directory string");
        return JNI_FALSE;
    }
    progress_ctx ctx = { env, listener, NULL };
    if (listener) {
        jclass cls = (*env)->GetObjectClass(env, listener);
        ctx.on_progress = (*env)->GetMethodID(env, cls, "onProgress", "(JJ)V");
        (*env)->DeleteLocalRef(env, cls);
        if (!ctx.on_progress) (*env)->ExceptionClear(env);
    }
    char err[512] = {0};
    int ok = loquara_model_download(
        k, d, ctx.on_progress ? report_progress : NULL, &ctx, err, sizeof(err)
    );
    (*env)->ReleaseStringUTFChars(env, key, k);
    (*env)->ReleaseStringUTFChars(env, destDir, d);
    if (ok != 1) {
        throw_runtime(env, err[0] ? err : "model download failed");
        return JNI_FALSE;
    }
    return JNI_TRUE;
}
