#ifndef LOQUARA_CORE_H
#define LOQUARA_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Conventions
 * - All text is UTF-8. Lists are separated by '\n'.
 * - `root` is the directory that holds the language packs.
 * - Functions taking `err` write a NUL-terminated English reason there on failure; it may be NULL.
 * - Returned strings must be freed with loquara_string_free().
 * - Handles are thread-safe. Calls on one handle run one after another.
 */

/** A recognizer. Keeps one language pack in memory at a time. */
typedef struct loquara_recognizer loquara_recognizer;

/** Version of this interface (2). */
uint32_t loquara_api_version(void);

/** Safe on NULL. */
void loquara_string_free(char *s);

/* ---- Language packs ---------------------------------------------------------------------- */

/**
 * JSON: {"languages": [{"code", "tag", "pack"}], "packs": [{"key", "languages", "downloadBytes"}],
 * "sharedDownloadBytes"}. `code` is what the functions below take, `tag` is a BCP 47 tag for
 * display names, `pack` is the one to download for the language.
 */
char *loquara_catalogue_json(void);

/** Keys of the complete, verified packs. The first call after a download may take a moment. */
char *loquara_installed_packs(const char *root);

enum {
    LOQUARA_OK = 0,
    LOQUARA_FAILED = 1,
    LOQUARA_CANCELLED = 2,
    LOQUARA_NETWORK = 3,
    LOQUARA_STORAGE = 4,
};

/** Called on the downloading thread. Return false to cancel. */
typedef bool (*loquara_progress)(void *user, uint64_t done, uint64_t total);

/** Blocks until the pack is downloaded and verified. Returns one of the codes above. */
int32_t loquara_pack_download(
    const char *root,
    const char *pack,
    loquara_progress on_progress,
    void *user,
    char *err,
    size_t err_len
);

/** Call loquara_unload() first if the pack may be in use. */
int32_t loquara_pack_remove(const char *root, const char *pack, char *err, size_t err_len);

/* ---- Recognition ------------------------------------------------------------------------- */

/** `threads` = 0 picks a number that suits the device. Loads nothing yet. */
loquara_recognizer *loquara_open(const char *root, uint32_t threads);
void loquara_close(loquara_recognizer *recognizer);

/**
 * For processes with little memory, such as an iOS keyboard: keeps one model at a time and, on
 * Apple systems, all big data in temporary files, which do not count against the memory limit.
 * Call it before anything is loaded; it applies to the whole process.
 */
void loquara_save_memory(const loquara_recognizer *recognizer);

/** Loads what the first recognition in `languages` will need. */
bool loquara_preload(
    const loquara_recognizer *recognizer,
    const char *languages,
    char *err,
    size_t err_len
);

/** Frees the loaded models; the next recognition loads it again. */
void loquara_unload(const loquara_recognizer *recognizer);

/**
 * Recognizes 16 kHz mono samples in [-1, 1]. With several `languages` the spoken one is detected.
 * `vocabulary` lists names and terms to prefer; it may be NULL.
 * Returns JSON {"text", "language"}, both empty when nothing was said, or NULL on failure.
 */
char *loquara_transcribe(
    const loquara_recognizer *recognizer,
    const float *samples,
    size_t count,
    const char *languages,
    const char *vocabulary,
    char *err,
    size_t err_len
);

#ifdef __cplusplus
}
#endif

#endif
