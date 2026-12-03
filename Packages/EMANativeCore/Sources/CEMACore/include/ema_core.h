// SPDX-License-Identifier: Apache-2.0
// C layer of the EMA Lightning native engine: ONNX Runtime C API sessions and a lock-free,
// allocation-free PCM stream that an Audio Unit render callback can read safely.
#ifndef EMA_CORE_H
#define EMA_CORE_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// ---------------- ONNX Runtime sessions ----------------
typedef struct ema_ort_runtime ema_ort_runtime;
typedef struct ema_ort_tensor ema_ort_tensor;
typedef struct ema_ort_run ema_ort_run;

enum { EMA_ORT_OK = 0, EMA_ORT_ERROR = 1, EMA_ORT_CANCELLED = 2, EMA_ORT_BAD_SHAPE = 3 };

typedef struct {
    int32_t intra_op_threads;     // 0 = ORT default
    int32_t enable_cpu_arena;     // 1 = ORT default arena, 0 = release memory between runs
    int32_t enable_mem_pattern;   // 1 = ORT default
    int32_t graph_optimization;   // 0 disable, 1 basic, 2 extended, 99 all
    int32_t execution_provider;   // 0 CPU (production), 1 CoreML, 2 XNNPACK (experimental, benchmark only)
} ema_ort_config;

const char *ema_ort_version(void);
int32_t ema_ort_create(const char *text_model, const char *sound_model, const char *decoder_model,
                       const ema_ort_config *config, ema_ort_runtime **out, char *error, size_t error_len);
void ema_ort_destroy(ema_ort_runtime *runtime);

ema_ort_run *ema_ort_run_create(ema_ort_runtime *runtime);
/// Thread-safe: asks a running inference that uses this handle to stop as soon as possible.
void ema_ort_run_terminate(ema_ort_run *run);
void ema_ort_run_release(ema_ort_run *run);

/// text.onnx: ids[1,L] -> h[1,L,224] (kept as an opaque tensor), dur[1,L] copied into dur_out[L].
int32_t ema_ort_text(ema_ort_runtime *runtime, ema_ort_run *run, const int64_t *ids, int64_t length,
                     float *dur_out, ema_ort_tensor **h_out, char *error, size_t error_len);
/// sound.onnx: h, cg[1,L], fg[1,T], cw[1,L], fw[1,T], noise[1,steps,T,D] -> latents[T*D].
int32_t ema_ort_sound(ema_ort_runtime *runtime, ema_ort_run *run, ema_ort_tensor *h,
                      const float *cg, const int64_t *cw, int64_t length,
                      const float *fg, const int64_t *fw, int64_t frames,
                      const float *noise, int64_t steps, int64_t latent_dim,
                      float *latents_out, char *error, size_t error_len);
/// decoder.onnx: z[1,D,n] -> audio[1,S]; copies min(S, capacity) samples, reports S.
int32_t ema_ort_decode(ema_ort_runtime *runtime, ema_ort_run *run, const float *z, int64_t latent_dim,
                       int64_t frames, float *audio_out, int64_t capacity, int64_t *samples,
                       char *error, size_t error_len);
void ema_ort_tensor_release(ema_ort_tensor *tensor);

// ---------------- Render-safe PCM stream ----------------
/// Single producer (inference worker) / single consumer (render thread) float ring buffer.
/// Positions are monotonically increasing sample counters; generations isolate requests so that
/// late output of a cancelled request can never be heard in a newer one.
typedef struct ema_stream ema_stream;

typedef struct {
    uint64_t rendered_samples;
    uint64_t underrun_frames;      // silent frames emitted after audio started and before the end
    uint64_t dropped_samples;      // samples discarded by cancellation
    uint64_t completed_requests;
} ema_stream_stats;

ema_stream *ema_stream_create(size_t capacity_samples);
void ema_stream_destroy(ema_stream *stream);
size_t ema_stream_capacity(const ema_stream *stream);

/// Control thread: a new request becomes current; earlier audio is silenced immediately.
uint64_t ema_stream_begin(ema_stream *stream);
/// Control thread: silences and drops the current request (cancelSpeechRequest).
void ema_stream_cancel(ema_stream *stream);
/// Producer: true while `generation` is still the current request.
int32_t ema_stream_is_current(const ema_stream *stream, uint64_t generation);
/// Producer: marks the start of this generation's audio (drops anything older). Call once,
/// after the previous producer has stopped writing.
void ema_stream_open(ema_stream *stream, uint64_t generation);
/// Producer: free space in samples.
size_t ema_stream_space(const ema_stream *stream);
/// Producer: copies up to n samples, returns the number written (0 if generation is stale).
size_t ema_stream_write(ema_stream *stream, uint64_t generation, const float *samples, size_t n);
/// Producer: total samples written for the open generation.
uint64_t ema_stream_written(const ema_stream *stream);
/// Producer: no more audio for this generation.
void ema_stream_finish(ema_stream *stream, uint64_t generation);

/// Render thread. Never blocks or allocates. Fills `out` (zero padded) and sets *complete to 1 when
/// the current request has been fully rendered, was cancelled, or no request is active.
/// Returns the number of real (non-padding) samples written.
uint32_t ema_stream_render(ema_stream *stream, float *out, uint32_t frames, int32_t *complete);
void ema_stream_stats_get(const ema_stream *stream, ema_stream_stats *stats);

#ifdef __cplusplus
}
#endif
#endif
