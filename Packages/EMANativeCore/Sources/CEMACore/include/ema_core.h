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
    int32_t allow_spinning;       // 1 = ORT default: worker threads busy-wait between operations, 0 = they sleep
    int32_t map_weights;          // 1 = weights stay in the model file (mapped, not counted as memory of the process), 0 = copied
    int32_t keep_weights_unpacked; // 1 = no second, rearranged copy of the weights; without it `map_weights` saves little
} ema_ort_config;

const char *ema_ort_version(void);
/// Asked before each session of a load is created; non-zero ends the load with EMA_ORT_CANCELLED. NULL = never stop.
typedef int32_t (*ema_ort_should_stop)(void *context);
int32_t ema_ort_create(const char *text_model, const char *sound_model, const char *decoder_model,
                       const ema_ort_config *config, ema_ort_should_stop should_stop, void *stop_context,
                       ema_ort_runtime **out, char *error, size_t error_len);
void ema_ort_destroy(ema_ort_runtime *runtime);

ema_ort_run *ema_ort_run_create(ema_ort_runtime *runtime);
/// Thread-safe: asks a running inference that uses this handle to stop as soon as possible.
void ema_ort_run_terminate(ema_ort_run *run);
/// For the inferences that follow with this handle: 1 = the session returns its unused working memory when it is done,
/// 0 = it keeps it for the next inference (ORT default). Not while an inference is running.
void ema_ort_run_shrink(ema_ort_run *run, int32_t shrink);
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

// ---------------- Yazgı-TTS-1 (optional downloaded voice) ----------------
/// Four graphs of the "yazgi-tts-1-onnx-split-v1" package: prefix_embed, talker (key/value cache), tail (code
/// predictor with external Gumbel noise) and codec_decoder. Same config rules as ema_ort_create (CPU only).
typedef struct ema_yazgi_runtime ema_yazgi_runtime;
/// The talker's key/value cache for one chunk of text. Not thread-safe; one per generation.
typedef struct ema_yazgi_cache ema_yazgi_cache;

int32_t ema_yazgi_create(const char *prefix_model, const char *talker_model, const char *tail_model, const char *codec_model,
                         const ema_ort_config *config, ema_yazgi_runtime **out, char *error, size_t error_len);
void ema_yazgi_destroy(ema_yazgi_runtime *runtime);
/// Works with runs from ema_ort_run_create of any runtime (only the run options are used).
ema_ort_run *ema_yazgi_run_create(ema_yazgi_runtime *runtime);
/// voice_tokens[4*512], text_ids[length] -> x_out[(length+6)*512] (voice, text, separator, start token).
int32_t ema_yazgi_prefix(ema_yazgi_runtime *runtime, ema_ort_run *run, const float *voice_tokens, const int64_t *text_ids,
                         int64_t length, float *x_out, char *error, size_t error_len);
ema_yazgi_cache *ema_yazgi_cache_create(ema_yazgi_runtime *runtime);
int64_t ema_yazgi_cache_length(const ema_yazgi_cache *cache);
void ema_yazgi_cache_release(ema_yazgi_cache *cache);
/// x[steps*512] appended after the cache -> h_out[512] (last position); the cache grows by `steps`.
int32_t ema_yazgi_talker(ema_yazgi_runtime *runtime, ema_ort_run *run, ema_yazgi_cache *cache, const float *x, int64_t steps,
                         float *h_out, char *error, size_t error_len);
/// h[512], Gumbel noise [2049] and [15*2048] (zeros + inverse temperatures 1 = greedy) -> frame_out[16], eos, next_x_out[512].
int32_t ema_yazgi_tail(ema_yazgi_runtime *runtime, ema_ort_run *run, const float *h, const float *noise_first, const float *noise_rest,
                       float inv_temperature, float inv_pred_temperature, int64_t *frame_out, int32_t *eos_out, float *next_x_out,
                       char *error, size_t error_len);
/// codes laid out [16][frames] (code level major) -> 24 kHz audio, frames*1920 samples; copies min(S, capacity), reports S.
int32_t ema_yazgi_decode(ema_yazgi_runtime *runtime, ema_ort_run *run, const int64_t *codes, int64_t frames,
                         float *audio_out, int64_t capacity, int64_t *samples, char *error, size_t error_len);

// ---------------- Generic sessions (optional voice packs) ----------------
/// One ONNX graph with named inputs and outputs. The EMA functions above are unchanged; the optional voices (Enpe,
/// Antalia) use this instead of a fixed signature per model.
typedef struct ema_onnx_session ema_onnx_session;
enum { EMA_ONNX_FLOAT = 1, EMA_ONNX_INT64 = 7 };
enum { EMA_ONNX_MAX_VALUES = 8, EMA_ONNX_MAX_RANK = 8 };

/// `extra_output` (may be NULL): the name of a 32-bit float value inside the graph that is wanted as an output too.
int32_t ema_onnx_create(const char *model, const char *extra_output, const ema_ort_config *config, ema_onnx_session **out, char *error, size_t error_len);
void ema_onnx_destroy(ema_onnx_session *session);
/// A run handle that belongs to no particular session, so one cancellation covers a multi-model pipeline.
ema_ort_run *ema_onnx_run_create(void);
/// Copies `data` (product of shape elements) into a tensor owned by ONNX Runtime; the caller's buffer may go away at once.
int32_t ema_onnx_tensor_create(int32_t type, const void *data, const int64_t *shape, size_t rank, ema_ort_tensor **out,
                               char *error, size_t error_len);
/// Runs the graph. `outputs[i]` receives a tensor to release with ema_ort_tensor_release; on failure all are NULL.
int32_t ema_onnx_run(ema_onnx_session *session, ema_ort_run *run,
                     const char *const *input_names, ema_ort_tensor *const *inputs, size_t input_count,
                     const char *const *output_names, size_t output_count, ema_ort_tensor **outputs,
                     char *error, size_t error_len);
/// Element type, shape and element count of a tensor. `shape` must have room for EMA_ONNX_MAX_RANK values.
int32_t ema_onnx_tensor_info(const ema_ort_tensor *tensor, int32_t *type, int64_t *shape, size_t *rank, size_t *count);
/// Read-only elements, valid until the tensor is released. NULL on failure.
const void *ema_onnx_tensor_data(const ema_ort_tensor *tensor);

/// The model file `file` (its name is `file_name`) as a small model that finds its large weights in that same file. 1 = `*out` holds
/// `*out_size` bytes to release with free(), 0 = not a readable ONNX model. Any input is safe.
int32_t ema_model_outline(const uint8_t *file, size_t size, const char *file_name, uint8_t **out, size_t *out_size);

/// Asks the allocator to return freed memory to the system. ONNX Runtime frees large blocks, which the allocator would
/// otherwise keep: the process would still count as large, and the check before the next load would see too little memory.
void ema_memory_give_back(void);

// ---------------- Render-safe PCM stream ----------------
/// A small pool of per-request single-producer/single-consumer float rings. Each request owns a
/// slot, so late output of a cancelled request can only ever land in a slot the renderer no
/// longer reads. The render function never blocks, locks or allocates. One slot is enough for one producer thread.
typedef struct ema_stream ema_stream;

typedef struct {
    uint64_t rendered_samples;
    uint64_t underrun_frames;      // silent frames after audio started and before the request ended
    uint64_t dropped_samples;      // samples discarded by cancellation or replacement
    uint64_t completed_requests;
    uint64_t cancelled_requests;
    // How the host pulls, for the diagnostics report.
    uint64_t render_calls, requested_frames;
    uint64_t short_calls;          // got some audio, but less than asked for, before the end of the request
    uint64_t silent_calls;         // got no audio although the request had not ended
    uint64_t completion_calls;     // were told that the request is over
    uint64_t largest_call;         // frames of the largest call
} ema_stream_stats;

ema_stream *ema_stream_create(size_t slot_capacity_samples, uint32_t slot_count);
void ema_stream_destroy(ema_stream *stream);
size_t ema_stream_capacity(const ema_stream *stream);

/// Control thread. Starts a new request (replacing any current one at once). Returns a non-zero
/// generation and the slot to write to, or 0 when every slot is still held by a producer that has
/// not yet noticed it was replaced (retry shortly; not an error).
uint64_t ema_stream_begin(ema_stream *stream, uint32_t *slot);
/// Control thread. Makes a new request current without a slot: never waits and never fails. The previous request is silent at
/// once; render calls wait for the producer to take a slot. Whoever announces must see to it that a producer comes.
uint64_t ema_stream_announce(ema_stream *stream);
/// Producer. Takes a slot for an announced request (1), or returns 0 when other producers still hold every slot.
int32_t ema_stream_acquire(ema_stream *stream, uint64_t generation, uint32_t *slot);
/// Control thread. Silences the current request immediately.
void ema_stream_cancel(ema_stream *stream);
int32_t ema_stream_is_current(const ema_stream *stream, uint64_t generation);
/// Producer. Samples that fit without waiting.
size_t ema_stream_space(const ema_stream *stream, uint32_t slot);
/// Producer. Copies up to n samples; returns how many were written (0 when stale or full).
size_t ema_stream_write(ema_stream *stream, uint32_t slot, uint64_t generation, const float *samples, size_t n);
/// Producer. No more audio will be written for this request.
void ema_stream_finish(ema_stream *stream, uint32_t slot, uint64_t generation);
/// Producer. Must be called exactly once when the producer stops, whatever the reason.
void ema_stream_release(ema_stream *stream, uint32_t slot);
/// Producer or control thread. Samples written so far / still waiting to be rendered.
uint64_t ema_stream_written(const ema_stream *stream, uint32_t slot);
uint64_t ema_stream_pending(const ema_stream *stream, uint32_t slot);

/// Render thread. Fills `out` (zero padded). Sets *complete to 1 when the current request has been
/// rendered to its end, was cancelled, or none is active. Returns real (non-padding) samples.
/// A call belongs to the request that is current when it begins and never returns audio of a later one.
uint32_t ema_stream_render(ema_stream *stream, float *out, uint32_t frames, int32_t *complete);
/// Offline hosts (speech synthesis providers are rendered offline): waits up to timeout_ms for real audio instead of
/// returning silence, so a producer that is momentarily behind never inserts a gap. Returns early when the request
/// finishes or is cancelled (complete = 1). Zero-fills only what is left after completion or a timeout.
uint32_t ema_stream_render_wait(ema_stream *stream, float *out, uint32_t frames, int32_t *complete, uint32_t timeout_ms);
void ema_stream_stats_get(const ema_stream *stream, ema_stream_stats *stats);

#ifdef __cplusplus
}
#endif
#endif
