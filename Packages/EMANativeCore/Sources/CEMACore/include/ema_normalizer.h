// SPDX-License-Identifier: Apache-2.0
// Bounded C ABI over normalizer-tr (Erdem Tuna, Apache-2.0) used by EMA Lightning's native engine.
#ifndef EMA_NORMALIZER_H
#define EMA_NORMALIZER_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

/// Status codes. The caller always owns nothing on a non-zero status.
enum {
    EMA_NORMALIZER_OK = 0,
    EMA_NORMALIZER_NULL_ARGUMENT = 1,
    EMA_NORMALIZER_INVALID_UTF8 = 2,
    EMA_NORMALIZER_INPUT_TOO_LARGE = 3,
    EMA_NORMALIZER_REJECTED = 4,      // normalizer-tr returned an error; caller decides the fallback
    EMA_NORMALIZER_OUTPUT_TOO_LARGE = 5,
    EMA_NORMALIZER_PANIC = 6,
    EMA_NORMALIZER_UNAVAILABLE = 7,
};

/// Maximum accepted input bytes (normalizer-tr MAX_INPUT_BYTES).
size_t ema_normalizer_max_input_bytes(void);
/// Maximum produced output bytes (normalizer-tr MAX_RESULT_BYTES).
size_t ema_normalizer_max_output_bytes(void);
/// Validates the built-in resources once. Thread-safe and idempotent.
int32_t ema_normalizer_prepare(void);
/// Normalizes `input` (UTF-8, not NUL-terminated) with the "fallback" ambiguity policy, the same
/// policy as the bundled normalizer.wasm. On EMA_NORMALIZER_OK, `*output`/`*output_len` receive a
/// UTF-8 buffer that the caller must release with ema_normalizer_free exactly once.
/// An empty result yields a NULL pointer and length 0 (nothing to free).
/// Thread-safe. Never unwinds across the ABI boundary.
int32_t ema_normalize(const uint8_t *input, size_t input_len, uint8_t **output, size_t *output_len);
/// Same contract as ema_normalize, for the optional Yazgı-TTS-1 voice: normalizer-tr 0.7.0 with the
/// "preserve" policy (symbols are never read aloud), exactly as the model's own text front end.
int32_t ema_normalize_yazgi(const uint8_t *input, size_t input_len, uint8_t **output, size_t *output_len);
/// Same contract, for the optional Seda voice: normalizer-tr 0.8.0, "fallback" policy.
int32_t ema_normalize_seda(const uint8_t *input, size_t input_len, uint8_t **output, size_t *output_len);
/// Same contract, for the optional Okur voice: its whole text front end. The output holds only letters and marks its model knows.
int32_t ema_okur_letters(const uint8_t *input, size_t input_len, uint8_t **output, size_t *output_len);
/// Releases a buffer returned by one of the functions above. NULL is ignored.
void ema_normalizer_free(uint8_t *output, size_t output_len);

#ifdef __cplusplus
}
#endif
#endif
