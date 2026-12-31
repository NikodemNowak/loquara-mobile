/* Thin JNI layer over loquara_core.h. Strings cross as UTF-8 byte arrays, because JNI's own
 * "modified UTF-8" differs for characters outside the basic plane. */
#include <jni.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "loquara_core.h"

#define ERR_LEN 512
#define NATIVE(ret, name) JNIEXPORT ret JNICALL Java_io_loquara_mobile_speech_LoquaraCore_##name

static void throw_error(JNIEnv *env, const char *message) {
    if ((*env)->ExceptionCheck(env)) return;
    jclass type = (*env)->FindClass(env, "java/lang/IllegalStateException");
    if (type) (*env)->ThrowNew(env, type, message[0] ? message : "native error");
}

/* Copies a Java byte array into a NUL-terminated string. Free with free(). */
static char *copy_text(JNIEnv *env, jbyteArray bytes) {
    jsize length = (*env)->GetArrayLength(env, bytes);
    char *text = malloc((size_t)length + 1);
    if (!text) {
        throw_error(env, "out of memory");
        return NULL;
    }
    (*env)->GetByteArrayRegion(env, bytes, 0, length, (jbyte *)text);
    text[length] = '\0';
    return text;
}

/* Takes ownership of a string returned by the core. */
static jbyteArray take_text(JNIEnv *env, char *text) {
    if (!text) return NULL;
    jsize length = (jsize)strlen(text);
    jbyteArray bytes = (*env)->NewByteArray(env, length);
    if (bytes) (*env)->SetByteArrayRegion(env, bytes, 0, length, (const jbyte *)text);
    loquara_string_free(text);
    return bytes;
}

static loquara_recognizer *recognizer(jlong handle) {
    return (loquara_recognizer *)(uintptr_t)handle;
}

NATIVE(jbyteArray, nativeCatalogue)(JNIEnv *env, jclass type) {
    (void)type;
    return take_text(env, loquara_catalogue_json());
}

NATIVE(jbyteArray, nativeInstalledPacks)(JNIEnv *env, jclass type, jbyteArray root) {
    (void)type;
    char *c_root = copy_text(env, root);
    if (!c_root) return NULL;
    char *packs = loquara_installed_packs(c_root);
    free(c_root);
    return take_text(env, packs);
}

typedef struct {
    JNIEnv *env;
    jobject listener;
    jmethodID on_progress;
} progress_context;

/* Runs on the thread that called nativeDownload, so `env` stays valid. */
static bool report_progress(void *user, uint64_t done, uint64_t total) {
    progress_context *context = user;
    JNIEnv *env = context->env;
    jboolean go_on = (*env)->CallBooleanMethod(
        env, context->listener, context->on_progress, (jlong)done, (jlong)total
    );
    /* A pending exception cancels the download and is rethrown in Kotlin. */
    return !(*env)->ExceptionCheck(env) && go_on;
}

NATIVE(jint, nativeDownload)(
    JNIEnv *env, jclass type, jbyteArray root, jbyteArray pack, jobject listener
) {
    (void)type;
    progress_context context = { env, listener, NULL };
    jclass listener_type = (*env)->GetObjectClass(env, listener);
    context.on_progress = (*env)->GetMethodID(env, listener_type, "onProgress", "(JJ)Z");
    if (!context.on_progress) return LOQUARA_FAILED;

    char *c_root = copy_text(env, root);
    char *c_pack = c_root ? copy_text(env, pack) : NULL;
    jint code = LOQUARA_FAILED;
    if (c_pack) code = loquara_pack_download(c_root, c_pack, report_progress, &context, NULL, 0);
    free(c_root);
    free(c_pack);
    return code;
}

NATIVE(jint, nativeRemove)(JNIEnv *env, jclass type, jbyteArray root, jbyteArray pack) {
    (void)type;
    char *c_root = copy_text(env, root);
    char *c_pack = c_root ? copy_text(env, pack) : NULL;
    jint code = c_pack ? loquara_pack_remove(c_root, c_pack, NULL, 0) : LOQUARA_FAILED;
    free(c_root);
    free(c_pack);
    return code;
}

NATIVE(jlong, nativeOpen)(JNIEnv *env, jclass type, jbyteArray root) {
    (void)type;
    char *c_root = copy_text(env, root);
    if (!c_root) return 0;
    loquara_recognizer *opened = loquara_open(c_root, 0);
    free(c_root);
    return (jlong)(uintptr_t)opened;
}

NATIVE(void, nativePreload)(JNIEnv *env, jclass type, jlong handle, jbyteArray languages) {
    (void)type;
    char *c_languages = copy_text(env, languages);
    if (!c_languages) return;
    char err[ERR_LEN] = {0};
    if (!loquara_preload(recognizer(handle), c_languages, err, sizeof err)) throw_error(env, err);
    free(c_languages);
}

NATIVE(void, nativeUnload)(JNIEnv *env, jclass type, jlong handle) {
    (void)env;
    (void)type;
    loquara_unload(recognizer(handle));
}

NATIVE(jbyteArray, nativeTranscribe)(
    JNIEnv *env, jclass type, jlong handle, jfloatArray samples, jbyteArray languages,
    jbyteArray vocabulary
) {
    (void)type;
    jsize count = (*env)->GetArrayLength(env, samples);
    char *c_languages = copy_text(env, languages);
    char *c_vocabulary = c_languages ? copy_text(env, vocabulary) : NULL;
    jfloat *c_samples = c_vocabulary ? (*env)->GetFloatArrayElements(env, samples, NULL) : NULL;
    char *json = NULL;
    if (c_samples) {
        char err[ERR_LEN] = {0};
        json = loquara_transcribe(
            recognizer(handle), c_samples, (size_t)count, c_languages, c_vocabulary, err, sizeof err
        );
        (*env)->ReleaseFloatArrayElements(env, samples, c_samples, JNI_ABORT);
        if (!json) throw_error(env, err);
    }
    free(c_languages);
    free(c_vocabulary);
    return take_text(env, json);
}

/* ---- Recognition while somebody speaks ---- */

static loquara_stream *stream(jlong handle) {
    return (loquara_stream *)(uintptr_t)handle;
}

NATIVE(jlong, nativeStreamStart)(
    JNIEnv *env, jclass type, jlong handle, jbyteArray languages, jbyteArray vocabulary
) {
    (void)type;
    char *c_languages = copy_text(env, languages);
    char *c_vocabulary = c_languages ? copy_text(env, vocabulary) : NULL;
    loquara_stream *started = NULL;
    if (c_vocabulary) {
        char err[ERR_LEN] = {0};
        started = loquara_stream_start(recognizer(handle), c_languages, c_vocabulary, err, sizeof err);
        if (!started) throw_error(env, err);
    }
    free(c_languages);
    free(c_vocabulary);
    return (jlong)(uintptr_t)started;
}

NATIVE(jbyteArray, nativeStreamPush)(JNIEnv *env, jclass type, jlong handle, jfloatArray samples) {
    (void)type;
    jsize count = (*env)->GetArrayLength(env, samples);
    jfloat *c_samples = (*env)->GetFloatArrayElements(env, samples, NULL);
    if (!c_samples) return NULL;
    char err[ERR_LEN] = {0};
    char *json = loquara_stream_push(stream(handle), c_samples, (size_t)count, err, sizeof err);
    (*env)->ReleaseFloatArrayElements(env, samples, c_samples, JNI_ABORT);
    if (!json) throw_error(env, err);
    return take_text(env, json);
}

NATIVE(jbyteArray, nativeStreamFinish)(JNIEnv *env, jclass type, jlong handle) {
    (void)type;
    char err[ERR_LEN] = {0};
    char *json = loquara_stream_finish(stream(handle), err, sizeof err);
    if (!json) throw_error(env, err);
    return take_text(env, json);
}

NATIVE(void, nativeStreamFree)(JNIEnv *env, jclass type, jlong handle) {
    (void)env;
    (void)type;
    loquara_stream_free(stream(handle));
}
