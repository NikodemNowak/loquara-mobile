#ifndef LOQUARA_CORE_H
#define LOQUARA_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct loquara_engine loquara_engine;

/** Returns the loquara-core API version (currently 1). */
uint32_t loquara_core_version(void);

/** Frees a UTF-8 string returned by any loquara_* function. Safe on NULL. */
void loquara_string_free(char *s);

/**
 * Loads TinyASR model files from disk (model.tzf and silero_vad.onnx).
 * `threads` = 0 picks an optimal default (up to 4 performance cores).
 * Returns NULL on error; if `err` is non-NULL, writes a NUL-terminated reason.
 */
loquara_engine *loquara_engine_load(
    const char *asr_path,
    const char *vad_path,
    uint32_t threads,
    char *err,
    size_t err_len
);

/** Frees a loaded engine. Safe on NULL. */
void loquara_engine_free(loquara_engine *engine);

/**
 * Returns the active language code (e.g. "pl") as a newly allocated UTF-8
 * string (free with loquara_string_free). Returns NULL if `engine` is NULL.
 */
char *loquara_engine_get_language(const loquara_engine *engine);

/**
 * Returns the languages supported by the loaded model as a JSON array of
 * strings (e.g. ["pl","cs","sk"]). Free with loquara_string_free.
 * Returns NULL if `engine` is NULL.
 */
char *loquara_engine_langs_json(const loquara_engine *engine);

/** Sets the default language code (e.g. "pl", "en", "cs", "sk"). */
void loquara_engine_set_language(loquara_engine *engine, const char *lang);

/**
 * Sets comma-separated vocabulary terms used for TinyASR native BPE context
 * biasing (zero measurable latency penalty). Pass NULL or "" to clear.
 */
void loquara_engine_set_context(loquara_engine *engine, const char *terms_csv);

/**
 * Transcribes 16 kHz mono float32 PCM samples in [-1, 1] with automatic
 * bounded gain normalization (+24 dB max, -50 dBFS floor).
 * `beam` = 0 uses default (4); `beam` = 1 is greedy (fastest for previews).
 * Returns a newly allocated UTF-8 string (free with loquara_string_free).
 */
char *loquara_engine_transcribe(
    loquara_engine *engine,
    const float *samples,
    size_t num_samples,
    uint32_t beam,
    char *err,
    size_t err_len
);

/**
 * Returns the built-in model catalogue as a JSON array of objects:
 * [{ "key", "display", "languages", "asrRemote", "asrGzBytes", "asrRawBytes",
 *    "asrSha256", "vadRemote", "vadGzBytes", "vadRawBytes", "vadSha256" }, ...]
 */
char *loquara_models_catalogue_json(void);

/**
 * Downloads, decompresses (.gz -> raw), and SHA-256 verifies a model pack
 * into `dest_dir` (creates `model.tzf` and `silero_vad.onnx`).
 * `progress_cb(user, downloaded, total)` is optional (may be NULL).
 * Returns 1 on success, 0 on failure (reason written into `err`).
 */
typedef void (*loquara_progress_cb)(void *user, uint64_t downloaded, uint64_t total);

int loquara_model_download(
    const char *model_key,
    const char *dest_dir,
    loquara_progress_cb progress_cb,
    void *user,
    char *err,
    size_t err_len
);

/**
 * Checks whether `dest_dir` contains valid unpacked model files for `model_key`.
 * Returns 1 if ready, 0 otherwise.
 */
int loquara_model_is_installed(const char *model_key, const char *dest_dir);

/**
 * Removes unpacked model files (and any stale .part download files) for
 * `model_key` from `dest_dir`. Returns 1 on success, 0 on failure.
 */
int loquara_model_remove(
    const char *model_key,
    const char *dest_dir,
    char *err,
    size_t err_len
);

#ifdef __cplusplus
}
#endif

#endif /* LOQUARA_CORE_H */
