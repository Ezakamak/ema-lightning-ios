// SPDX-License-Identifier: Apache-2.0
// Yazgı-TTS-1 (Erkam Kavak, Apache-2.0) on the ONNX Runtime C API: the four graphs of the
// "yazgi-tts-1-onnx-split-v1" package (scripts/research/yazgi/modules.py). CPU provider only.
// The talker's key/value cache stays inside ORT values between steps; nothing is copied per frame
// except the 512-float state and the 16 codes of a frame.
#include "ema_core.h"
#include "onnxruntime_c_api.h"
#include "ema_internal.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { YZ_DIM = 512, YZ_LAYERS = 12, YZ_HEADS = 8, YZ_HEAD_DIM = 64, YZ_CODES = 16, YZ_FIRST = 2049, YZ_REST = 2048 };

struct ema_yazgi_runtime {
    const OrtApi *api;
    OrtEnv *env;
    OrtSessionOptions *options;
    OrtSession *prefix, *talker, *tail, *codec;
    OrtMemoryInfo *memory;
};
struct ema_yazgi_cache { const OrtApi *api; OrtValue *k, *v; int64_t length; };

static int32_t yz_fail(const OrtApi *api, OrtStatus *status, char *error, size_t error_len) {
    int32_t code = EMA_ORT_ERROR;
    if (status) {
        if (error && error_len) snprintf(error, error_len, "%s", api->GetErrorMessage(status));
        if (error && strstr(error, "terminate")) code = EMA_ORT_CANCELLED;
        api->ReleaseStatus(status);
    }
    return code;
}

void ema_yazgi_destroy(ema_yazgi_runtime *rt) {
    if (!rt) return;
    const OrtApi *api = rt->api;
    if (rt->prefix) api->ReleaseSession(rt->prefix);
    if (rt->talker) api->ReleaseSession(rt->talker);
    if (rt->tail) api->ReleaseSession(rt->tail);
    if (rt->codec) api->ReleaseSession(rt->codec);
    if (rt->memory) api->ReleaseMemoryInfo(rt->memory);
    if (rt->options) api->ReleaseSessionOptions(rt->options);
    if (rt->env) api->ReleaseEnv(rt->env);
    free(rt);
}

int32_t ema_yazgi_create(const char *prefix_model, const char *talker_model, const char *tail_model, const char *codec_model,
                         const ema_ort_config *config, ema_yazgi_runtime **out, char *error, size_t error_len) {
    *out = NULL;
    const OrtApi *api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
    if (!api) { if (error) snprintf(error, error_len, "ONNX Runtime API %d unavailable", ORT_API_VERSION); return EMA_ORT_ERROR; }
    if (config && config->execution_provider != 0) {
        if (error) snprintf(error, error_len, "Only the CPU execution provider is enabled in this build");
        return EMA_ORT_ERROR;
    }
    ema_yazgi_runtime *rt = calloc(1, sizeof *rt);
    if (!rt) return EMA_ORT_ERROR;
    rt->api = api;
    OrtStatus *s;
#define STEP(call) do { s = (call); if (s) { int32_t c = yz_fail(api, s, error, error_len); ema_yazgi_destroy(rt); return c; } } while (0)
    STEP(api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "yazgi", &rt->env));
    STEP(api->CreateSessionOptions(&rt->options));
    int32_t threads = config ? config->intra_op_threads : 0;
    if (threads > 0) STEP(api->SetIntraOpNumThreads(rt->options, threads));
    STEP(api->SetInterOpNumThreads(rt->options, 1));
    int32_t level = config ? config->graph_optimization : 99;
    GraphOptimizationLevel opt = level == 0 ? ORT_DISABLE_ALL : level == 1 ? ORT_ENABLE_BASIC : level == 2 ? ORT_ENABLE_EXTENDED : ORT_ENABLE_ALL;
    STEP(api->SetSessionGraphOptimizationLevel(rt->options, opt));
    if (config && !config->enable_cpu_arena) STEP(api->DisableCpuMemArena(rt->options));
    if (config && !config->enable_mem_pattern) STEP(api->DisableMemPattern(rt->options));
    STEP(api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &rt->memory));
    STEP(api->CreateSession(rt->env, prefix_model, rt->options, &rt->prefix));
    STEP(api->CreateSession(rt->env, talker_model, rt->options, &rt->talker));
    STEP(api->CreateSession(rt->env, tail_model, rt->options, &rt->tail));
    STEP(api->CreateSession(rt->env, codec_model, rt->options, &rt->codec));
#undef STEP
    *out = rt;
    return EMA_ORT_OK;
}

static OrtStatus *yz_wrap(ema_yazgi_runtime *rt, const void *data, size_t bytes, const int64_t *shape, size_t rank,
                          ONNXTensorElementDataType type, OrtValue **out) {
    static float empty;   // zero-element tensors (the first talker call has an empty cache) still need a valid pointer
    return rt->api->CreateTensorWithDataAsOrtValue(rt->memory, data ? (void *)data : (void *)&empty, bytes, shape, rank, type, out);
}
static OrtStatus *yz_copy(const OrtApi *api, OrtValue *value, void *dst, size_t bytes) {
    void *data = NULL;
    OrtStatus *s = api->GetTensorMutableData(value, &data);
    if (!s) memcpy(dst, data, bytes);
    return s;
}

int32_t ema_yazgi_prefix(ema_yazgi_runtime *rt, ema_ort_run *run, const float *voice_tokens, const int64_t *text_ids,
                         int64_t length, float *x_out, char *error, size_t error_len) {
    const OrtApi *api = rt->api;
    if (length <= 0) return EMA_ORT_BAD_SHAPE;
    int64_t sv[3] = {1, 4, YZ_DIM}, st[2] = {1, length};
    OrtValue *in[2] = {NULL, NULL}, *outv = NULL;
    OrtStatus *s = yz_wrap(rt, voice_tokens, 4 * YZ_DIM * sizeof(float), sv, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in[0]);
    if (!s) s = yz_wrap(rt, text_ids, (size_t)length * sizeof(int64_t), st, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &in[1]);
    if (!s) {
        const char *names[] = {"voice_tokens", "text_ids"}, *out_names[] = {"x"};
        s = api->Run(rt->prefix, run ? run->options : NULL, names, (const OrtValue *const *)in, 2, out_names, 1, &outv);
    }
    for (int i = 0; i < 2; i++) if (in[i]) api->ReleaseValue(in[i]);
    if (s) return yz_fail(api, s, error, error_len);
    s = yz_copy(api, outv, x_out, (size_t)(length + 6) * YZ_DIM * sizeof(float));
    api->ReleaseValue(outv);
    return s ? yz_fail(api, s, error, error_len) : EMA_ORT_OK;
}

ema_yazgi_cache *ema_yazgi_cache_create(ema_yazgi_runtime *rt) {
    ema_yazgi_cache *c = calloc(1, sizeof *c);
    if (c) c->api = rt->api;
    return c;
}
int64_t ema_yazgi_cache_length(const ema_yazgi_cache *c) { return c ? c->length : 0; }
void ema_yazgi_cache_release(ema_yazgi_cache *c) {
    if (!c) return;
    if (c->k) c->api->ReleaseValue(c->k);
    if (c->v) c->api->ReleaseValue(c->v);
    free(c);
}

int32_t ema_yazgi_talker(ema_yazgi_runtime *rt, ema_ort_run *run, ema_yazgi_cache *cache, const float *x, int64_t steps,
                         float *h_out, char *error, size_t error_len) {
    const OrtApi *api = rt->api;
    if (steps <= 0 || !cache) return EMA_ORT_BAD_SHAPE;
    int64_t sx[3] = {1, steps, YZ_DIM}, empty[5] = {YZ_LAYERS, 1, YZ_HEADS, 0, YZ_HEAD_DIM};
    OrtValue *xin = NULL, *ek = NULL, *ev = NULL, *outs[3] = {NULL, NULL, NULL};
    OrtStatus *s = yz_wrap(rt, x, (size_t)steps * YZ_DIM * sizeof(float), sx, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &xin);
    if (!s && !cache->k) s = yz_wrap(rt, NULL, 0, empty, 5, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &ek);
    if (!s && !cache->v) s = yz_wrap(rt, NULL, 0, empty, 5, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &ev);
    if (!s) {
        const OrtValue *in[3] = {xin, cache->k ? cache->k : ek, cache->v ? cache->v : ev};
        const char *names[] = {"x", "past_k", "past_v"}, *out_names[] = {"h", "present_k", "present_v"};
        s = api->Run(rt->talker, run ? run->options : NULL, names, in, 3, out_names, 3, outs);
    }
    if (xin) api->ReleaseValue(xin);
    if (ek) api->ReleaseValue(ek);
    if (ev) api->ReleaseValue(ev);
    if (s) return yz_fail(api, s, error, error_len);
    s = yz_copy(api, outs[0], h_out, YZ_DIM * sizeof(float));
    api->ReleaseValue(outs[0]);
    if (s) { api->ReleaseValue(outs[1]); api->ReleaseValue(outs[2]); return yz_fail(api, s, error, error_len); }
    if (cache->k) api->ReleaseValue(cache->k);
    if (cache->v) api->ReleaseValue(cache->v);
    cache->k = outs[1]; cache->v = outs[2]; cache->length += steps;
    return EMA_ORT_OK;
}

int32_t ema_yazgi_tail(ema_yazgi_runtime *rt, ema_ort_run *run, const float *h, const float *noise_first, const float *noise_rest,
                       float inv_temperature, float inv_pred_temperature, int64_t *frame_out, int32_t *eos_out, float *next_x_out,
                       char *error, size_t error_len) {
    const OrtApi *api = rt->api;
    int64_t sh[2] = {1, YZ_DIM}, sf[2] = {1, YZ_FIRST}, sr[2] = {YZ_CODES - 1, YZ_REST};
    OrtValue *in[5] = {NULL, NULL, NULL, NULL, NULL}, *outs[3] = {NULL, NULL, NULL};
    OrtStatus *s = NULL;
    if (!(s = yz_wrap(rt, h, YZ_DIM * sizeof(float), sh, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in[0])))
    if (!(s = yz_wrap(rt, noise_first, YZ_FIRST * sizeof(float), sf, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in[1])))
    if (!(s = yz_wrap(rt, noise_rest, (YZ_CODES - 1) * YZ_REST * sizeof(float), sr, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in[2])))
    if (!(s = yz_wrap(rt, &inv_temperature, sizeof(float), NULL, 0, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in[3])))
    if (!(s = yz_wrap(rt, &inv_pred_temperature, sizeof(float), NULL, 0, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in[4]))) {
        const char *names[] = {"h", "noise_first", "noise_rest", "inv_t", "inv_tp"}, *out_names[] = {"frame", "eos", "next_x"};
        s = api->Run(rt->tail, run ? run->options : NULL, names, (const OrtValue *const *)in, 5, out_names, 3, outs);
    }
    for (int i = 0; i < 5; i++) if (in[i]) api->ReleaseValue(in[i]);
    if (s) return yz_fail(api, s, error, error_len);
    uint8_t eos = 0;
    s = yz_copy(api, outs[0], frame_out, YZ_CODES * sizeof(int64_t));
    if (!s) s = yz_copy(api, outs[1], &eos, 1);
    if (!s) s = yz_copy(api, outs[2], next_x_out, YZ_DIM * sizeof(float));
    for (int i = 0; i < 3; i++) api->ReleaseValue(outs[i]);
    if (s) return yz_fail(api, s, error, error_len);
    *eos_out = eos ? 1 : 0;
    return EMA_ORT_OK;
}

int32_t ema_yazgi_decode(ema_yazgi_runtime *rt, ema_ort_run *run, const int64_t *codes, int64_t frames,
                         float *audio_out, int64_t capacity, int64_t *samples, char *error, size_t error_len) {
    const OrtApi *api = rt->api;
    if (frames <= 0) return EMA_ORT_BAD_SHAPE;
    int64_t shape[3] = {1, YZ_CODES, frames};
    OrtValue *input = NULL, *output = NULL;
    OrtStatus *s = yz_wrap(rt, codes, (size_t)(YZ_CODES * frames) * sizeof(int64_t), shape, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &input);
    if (s) return yz_fail(api, s, error, error_len);
    const char *in_names[] = {"codes"}, *out_names[] = {"audio"};
    s = api->Run(rt->codec, run ? run->options : NULL, in_names, (const OrtValue *const *)&input, 1, out_names, 1, &output);
    api->ReleaseValue(input);
    if (s) return yz_fail(api, s, error, error_len);
    OrtTensorTypeAndShapeInfo *info = NULL;
    size_t count = 0; void *data = NULL;
    s = api->GetTensorTypeAndShape(output, &info);
    if (!s) { s = api->GetTensorShapeElementCount(info, &count); api->ReleaseTensorTypeAndShapeInfo(info); }
    if (!s) s = api->GetTensorMutableData(output, &data);
    if (!s) {
        *samples = (int64_t)count;
        memcpy(audio_out, data, (count < (size_t)capacity ? count : (size_t)capacity) * sizeof(float));
    }
    api->ReleaseValue(output);
    return s ? yz_fail(api, s, error, error_len) : EMA_ORT_OK;
}

ema_ort_run *ema_yazgi_run_create(ema_yazgi_runtime *rt) {
    ema_ort_run *run = calloc(1, sizeof *run);
    if (!run) return NULL;
    run->api = rt->api;
    OrtStatus *s = rt->api->CreateRunOptions(&run->options);
    if (s) { rt->api->ReleaseStatus(s); free(run); return NULL; }
    return run;
}
