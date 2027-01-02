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

/** Version of this interface (3). */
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

/**
 * Checks once per process, in a few milliseconds, whether the matrix unit of new Apple processors
 * gives the same results and is faster, and then uses it. Call it off the main thread when nobody
 * waits, not when a recording starts; without this call it is never used.
 * `folder`: exists and belongs to this process alone. A file stays there if the app is gone before
 * the check ends; then the same `version` (of the app and the system) does not try again.
 * Returns one line for a log: what was chosen, why, and the times.
 */
char *loquara_choose_kernel(const char *folder, const char *version);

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

/**
 * Whether 16 kHz mono samples in [-1, 1] are in a language that is none of `languages` but could be added.
 * Returns its code, or "" when that is not sure: with less than 3 seconds of speech, or when it is close to one of
 * `languages`. NULL on failure, for example when the files for language detection are not there yet.
 * Reads the whole recording; a minute of it is plenty.
 */
char *loquara_foreign_language(
    const loquara_recognizer *recognizer,
    const float *samples,
    size_t count,
    const char *languages,
    char *err,
    size_t err_len
);

/* ---- Recognition while somebody speaks ---------------------------------------------------- */

/** A recording in progress. It works on a thread of its own and may outlive the recognizer. */
typedef struct loquara_stream loquara_stream;

/**
 * Starts recognizing. `languages` and `vocabulary` are as for loquara_transcribe(); with several
 * languages there is only tentative text in the first seconds, until the spoken one is certain. Put
 * the likeliest language first, for example the one used last: its text shows up sooner.
 * Returns at once: models are loaded in the background, and later calls report if that failed.
 */
loquara_stream *loquara_stream_start(
    const loquara_recognizer *recognizer,
    const char *languages,
    const char *vocabulary,
    char *err,
    size_t err_len
);

/**
 * Adds 16 kHz mono samples in [-1, 1], as many as there are. Never waits for the recognition; what
 * it cannot keep up with is kept for later.
 * Returns JSON {"phrases", "tentative", "level", "advice", "waiting", "parts"} or NULL on failure:
 * - "phrases": new pieces of the text, without spaces around them. They are final.
 * - "tentative": the text after all phrases so far, without spaces around it; "" when there is none.
 *   It replaces the one before and may still change. What became a phrase is no longer in it.
 * - "level": loudness from 0 to 1.
 * - "advice": null, "silent" (the microphone delivers nothing), "tooQuiet", "tooNoisy" or "tooLoud".
 * - "waiting": seconds of audio kept for later. Whoever reads a long recording from a file should wait
 *   while this is more than a few seconds, or all of it ends up in memory.
 * - "parts": finished parts of the text, as {"text", "language", "end", "continues"}. A part is the
 *   same as its phrases, with paragraphs. "end" counts the samples from the beginning of the stream
 *   up to its end: a new stream can go on from there after a crash. "continues" is true when the next
 *   part follows after a language switch and joins with a single space; otherwise join with an empty
 *   line.
 */
char *loquara_stream_push(
    const loquara_stream *stream,
    const float *samples,
    size_t count,
    char *err,
    size_t err_len
);

/**
 * Ends the recording and waits for the rest of the text. Returns what loquara_transcribe() does: the
 * text of all phrases, divided into paragraphs. Only loquara_stream_free() may follow.
 */
char *loquara_stream_finish(const loquara_stream *stream, char *err, size_t err_len);

/** Safe on NULL. Cancels a stream that is not finished. The model stays loaded until then. */
void loquara_stream_free(loquara_stream *stream);

#ifdef __cplusplus
}
#endif

#endif
