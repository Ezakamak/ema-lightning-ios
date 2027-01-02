// SPDX-License-Identifier: Apache-2.0
// Thin wrapper over the official ONNX Runtime C API (MIT, Microsoft). CPU Execution Provider only
// in production; other providers are benchmark experiments and rejected here.
#include "ema_core.h"
#include "onnxruntime_c_api.h"
#include "ema_internal.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct ema_ort_runtime {
    const OrtApi *api;
    OrtEnv *env;
    OrtSessionOptions *options;
    OrtSession *text, *sound, *decoder;
    OrtMemoryInfo *memory;
};
struct ema_ort_tensor { OrtValue *value; const OrtApi *api; };

const char *ema_ort_version(void) { return OrtGetApiBase()->GetVersionString(); }

static int32_t fail(const OrtApi *api, OrtStatus *status, char *error, size_t error_len) {
    int32_t code = EMA_ORT_ERROR;
    if (status) {
        if (api->GetErrorCode(status) == ORT_RUNTIME_EXCEPTION) { /* may be a termination request */ }
        if (error && error_len) snprintf(error, error_len, "%s", api->GetErrorMessage(status));
        if (error && strstr(error, "terminate")) code = EMA_ORT_CANCELLED;
        api->ReleaseStatus(status);
    }
    return code;
}
#define CHECK(call) do { OrtStatus *_s = (call); if (_s) return fail(api, _s, error, error_len); } while (0)

OrtStatus *ema_session_options(const OrtApi *api, const ema_ort_config *config, OrtSessionOptions **out) {
    const int32_t level = config ? config->graph_optimization : 99;
    OrtStatus *s = api->CreateSessionOptions(out);
    if (s) { *out = NULL; return s; }
    if (config && config->intra_op_threads > 0) s = api->SetIntraOpNumThreads(*out, config->intra_op_threads);
    if (!s) s = api->SetInterOpNumThreads(*out, 1);
    if (!s) s = api->SetSessionGraphOptimizationLevel(*out, level == 0 ? ORT_DISABLE_ALL : level == 1 ? ORT_ENABLE_BASIC
                                                                : level == 2 ? ORT_ENABLE_EXTENDED : ORT_ENABLE_ALL);
    if (!s && config && !config->enable_cpu_arena) s = api->DisableCpuMemArena(*out);
    if (!s && config && !config->enable_mem_pattern) s = api->DisableMemPattern(*out);
    if (!s && config && !config->allow_spinning) s = api->AddSessionConfigEntry(*out, "session.intra_op.allow_spinning", "0");
    if (!s && config && config->keep_weights_unpacked) s = api->AddSessionConfigEntry(*out, "session.disable_prepacking", "1");
    if (s) { api->ReleaseSessionOptions(*out); *out = NULL; }
    return s;
}

void ema_ort_destroy(ema_ort_runtime *rt) {
    if (!rt) return;
    const OrtApi *api = rt->api;
    if (rt->text) api->ReleaseSession(rt->text);
    if (rt->sound) api->ReleaseSession(rt->sound);
    if (rt->decoder) api->ReleaseSession(rt->decoder);
    if (rt->memory) api->ReleaseMemoryInfo(rt->memory);
    if (rt->options) api->ReleaseSessionOptions(rt->options);
    if (rt->env) api->ReleaseEnv(rt->env);
    free(rt);
}

int32_t ema_ort_create(const char *text_model, const char *sound_model, const char *decoder_model,
                       const ema_ort_config *config, ema_ort_should_stop should_stop, void *stop_context,
                       ema_ort_runtime **out, char *error, size_t error_len) {
    *out = NULL;
    const OrtApi *api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
    if (!api) { if (error) snprintf(error, error_len, "ONNX Runtime API %d unavailable", ORT_API_VERSION); return EMA_ORT_ERROR; }
    if (config && config->execution_provider != 0) {
        if (error) snprintf(error, error_len, "Only the CPU execution provider is enabled in this build");
        return EMA_ORT_ERROR;
    }
    ema_ort_runtime *rt = calloc(1, sizeof *rt);
    if (!rt) return EMA_ORT_ERROR;
    rt->api = api;
    OrtStatus *s;
#define STEP(call) do { s = (call); if (s) { int32_t c = fail(api, s, error, error_len); ema_ort_destroy(rt); return c; } } while (0)
    STEP(api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "ema", &rt->env));
    STEP(ema_session_options(api, config, &rt->options));
    STEP(api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &rt->memory));
    const char *models[3] = {text_model, sound_model, decoder_model};
    OrtSession **sessions[3] = {&rt->text, &rt->sound, &rt->decoder};
    for (int i = 0; i < 3; i++) {
        if (should_stop && should_stop(stop_context)) { ema_ort_destroy(rt); return EMA_ORT_CANCELLED; }
        STEP(ema_create_session(api, rt->env, models[i], NULL, config, rt->options, sessions[i]));
    }
#undef STEP
    *out = rt;
    return EMA_ORT_OK;
}

ema_ort_run *ema_ort_run_create(ema_ort_runtime *rt) {
    ema_ort_run *run = calloc(1, sizeof *run);
    if (!run) return NULL;
    run->api = rt->api;
    OrtStatus *s = rt->api->CreateRunOptions(&run->options);
    if (s) { rt->api->ReleaseStatus(s); free(run); return NULL; }
    return run;
}
void ema_ort_run_terminate(ema_ort_run *run) {
    if (!run) return;
    OrtStatus *s = run->api->RunOptionsSetTerminate(run->options);
    if (s) run->api->ReleaseStatus(s);
}
void ema_ort_run_shrink(ema_ort_run *run, int32_t shrink) {
    OrtStatus *s = run->api->AddRunConfigEntry(run->options, "memory.enable_memory_arena_shrinkage", shrink ? "cpu:0" : "");
    if (s) run->api->ReleaseStatus(s);      // a session without an arena has nothing to give back
}
void ema_ort_run_release(ema_ort_run *run) {
    if (!run) return;
    run->api->ReleaseRunOptions(run->options);
    free(run);
}
void ema_ort_tensor_release(ema_ort_tensor *t) {
    if (!t) return;
    if (t->value) t->api->ReleaseValue(t->value);
    free(t);
}

static OrtStatus *wrap(const OrtApi *api, const OrtMemoryInfo *mem, void *data, size_t bytes, const int64_t *shape,
                       size_t rank, ONNXTensorElementDataType type, OrtValue **out) {
    return api->CreateTensorWithDataAsOrtValue(mem, data, bytes, shape, rank, type, out);
}

int32_t ema_ort_text(ema_ort_runtime *rt, ema_ort_run *run, const int64_t *ids, int64_t length,
                     float *dur_out, ema_ort_tensor **h_out, char *error, size_t error_len) {
    const OrtApi *api = rt->api;
    *h_out = NULL;
    if (length <= 0) return EMA_ORT_BAD_SHAPE;
    int64_t shape[2] = {1, length};
    OrtValue *input = NULL, *outputs[2] = {NULL, NULL};
    OrtStatus *s = wrap(api, rt->memory, (void *)ids, (size_t)length * sizeof(int64_t), shape, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &input);
    if (s) return fail(api, s, error, error_len);
    const char *in_names[] = {"ids"}, *out_names[] = {"h", "dur"};
    s = api->Run(rt->text, run ? run->options : NULL, in_names, (const OrtValue *const *)&input, 1, out_names, 2, outputs);
    api->ReleaseValue(input);
    if (s) return fail(api, s, error, error_len);
    void *dur = NULL;
    s = api->GetTensorMutableData(outputs[1], &dur);
    if (s) { api->ReleaseValue(outputs[0]); api->ReleaseValue(outputs[1]); return fail(api, s, error, error_len); }
    memcpy(dur_out, dur, (size_t)length * sizeof(float));
    api->ReleaseValue(outputs[1]);
    ema_ort_tensor *t = calloc(1, sizeof *t);
    if (!t) { api->ReleaseValue(outputs[0]); return EMA_ORT_ERROR; }
    t->value = outputs[0]; t->api = api; *h_out = t;
    return EMA_ORT_OK;
}

int32_t ema_ort_sound(ema_ort_runtime *rt, ema_ort_run *run, ema_ort_tensor *h,
                      const float *cg, const int64_t *cw, int64_t length,
                      const float *fg, const int64_t *fw, int64_t frames,
                      const float *noise, int64_t steps, int64_t latent_dim,
                      float *latents_out, char *error, size_t error_len) {
    const OrtApi *api = rt->api;
    if (length <= 0 || frames <= 0) return EMA_ORT_BAD_SHAPE;
    int64_t sl[2] = {1, length}, sf[2] = {1, frames}, sn[4] = {1, steps, frames, latent_dim};
    OrtValue *in[6] = {h->value, NULL, NULL, NULL, NULL, NULL}, *outv = NULL;
    OrtStatus *s = NULL;
    if (!(s = wrap(api, rt->memory, (void *)cg, (size_t)length * 4, sl, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in[1])))
    if (!(s = wrap(api, rt->memory, (void *)fg, (size_t)frames * 4, sf, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in[2])))
    if (!(s = wrap(api, rt->memory, (void *)cw, (size_t)length * 8, sl, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &in[3])))
    if (!(s = wrap(api, rt->memory, (void *)fw, (size_t)frames * 8, sf, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &in[4])))
    if (!(s = wrap(api, rt->memory, (void *)noise, (size_t)(steps * frames * latent_dim) * 4, sn, 4, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in[5]))) {
        const char *names[] = {"h", "cg", "fg", "cw", "fw", "noise"}, *out_names[] = {"latents"};
        s = api->Run(rt->sound, run ? run->options : NULL, names, (const OrtValue *const *)in, 6, out_names, 1, &outv);
    }
    for (int i = 1; i < 6; i++) if (in[i]) api->ReleaseValue(in[i]);
    if (s) return fail(api, s, error, error_len);
    void *data = NULL;
    s = api->GetTensorMutableData(outv, &data);
    if (!s) memcpy(latents_out, data, (size_t)(frames * latent_dim) * sizeof(float));
    api->ReleaseValue(outv);
    return s ? fail(api, s, error, error_len) : EMA_ORT_OK;
}

int32_t ema_ort_decode(ema_ort_runtime *rt, ema_ort_run *run, const float *z, int64_t latent_dim, int64_t frames,
                       float *audio_out, int64_t capacity, int64_t *samples, char *error, size_t error_len) {
    const OrtApi *api = rt->api;
    int64_t shape[3] = {1, latent_dim, frames};
    OrtValue *input = NULL, *output = NULL;
    OrtStatus *s = wrap(api, rt->memory, (void *)z, (size_t)(latent_dim * frames) * 4, shape, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &input);
    if (s) return fail(api, s, error, error_len);
    const char *in_names[] = {"z"}, *out_names[] = {"audio"};
    s = api->Run(rt->decoder, run ? run->options : NULL, in_names, (const OrtValue *const *)&input, 1, out_names, 1, &output);
    api->ReleaseValue(input);
    if (s) return fail(api, s, error, error_len);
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
    return s ? fail(api, s, error, error_len) : EMA_ORT_OK;
}

// ---------------- Generic sessions (optional voice packs) ----------------
struct ema_onnx_session { const OrtApi *api; OrtEnv *env; OrtSession *session; };

static const OrtApi *current_api(void) { return OrtGetApiBase()->GetApi(ORT_API_VERSION); }

void ema_onnx_destroy(ema_onnx_session *s) {
    if (!s) return;
    if (s->session) s->api->ReleaseSession(s->session);
    if (s->env) s->api->ReleaseEnv(s->env);
    free(s);
}

int32_t ema_onnx_create(const char *model, const char *extra_output, const ema_ort_config *config, ema_onnx_session **out, char *error, size_t error_len) {
    *out = NULL;
    const OrtApi *api = current_api();
    if (!api) { if (error) snprintf(error, error_len, "ONNX Runtime API %d unavailable", ORT_API_VERSION); return EMA_ORT_ERROR; }
    if (config && config->execution_provider != 0) {
        if (error) snprintf(error, error_len, "Only the CPU execution provider is enabled in this build");
        return EMA_ORT_ERROR;
    }
    ema_onnx_session *session = calloc(1, sizeof *session);
    if (!session) return EMA_ORT_ERROR;
    session->api = api;
    OrtSessionOptions *options = NULL;
    OrtStatus *s = api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "ema", &session->env);
    if (!s) s = ema_session_options(api, config, &options);
    if (!s) s = ema_create_session(api, session->env, model, extra_output, config, options, &session->session);
    if (options) api->ReleaseSessionOptions(options);
    if (s) { int32_t code = fail(api, s, error, error_len); ema_onnx_destroy(session); return code; }
    *out = session;
    return EMA_ORT_OK;
}

ema_ort_run *ema_onnx_run_create(void) {
    const OrtApi *api = current_api();
    if (!api) return NULL;
    ema_ort_runtime shim = {0};
    shim.api = api;
    return ema_ort_run_create(&shim);   // reads only `api`
}

int32_t ema_onnx_tensor_create(int32_t type, const void *data, const int64_t *shape, size_t rank, ema_ort_tensor **out,
                               char *error, size_t error_len) {
    *out = NULL;
    const OrtApi *api = current_api();
    if (!api) return EMA_ORT_ERROR;
    if (!data || !shape || rank == 0 || rank > EMA_ONNX_MAX_RANK || (type != EMA_ONNX_FLOAT && type != EMA_ONNX_INT64)) return EMA_ORT_BAD_SHAPE;
    size_t count = 1;
    for (size_t i = 0; i < rank; i++) {
        if (shape[i] <= 0 || count > SIZE_MAX / 8 / (size_t)shape[i]) return EMA_ORT_BAD_SHAPE;
        count *= (size_t)shape[i];
    }
    OrtAllocator *allocator = NULL;
    OrtValue *value = NULL;
    void *target = NULL;
    OrtStatus *s = api->GetAllocatorWithDefaultOptions(&allocator);
    if (!s) s = api->CreateTensorAsOrtValue(allocator, shape, rank, (ONNXTensorElementDataType)type, &value);
    if (!s) s = api->GetTensorMutableData(value, &target);
    if (s) { if (value) api->ReleaseValue(value); return fail(api, s, error, error_len); }
    memcpy(target, data, count * (type == EMA_ONNX_INT64 ? sizeof(int64_t) : sizeof(float)));
    ema_ort_tensor *t = calloc(1, sizeof *t);
    if (!t) { api->ReleaseValue(value); return EMA_ORT_ERROR; }
    t->value = value; t->api = api; *out = t;
    return EMA_ORT_OK;
}

int32_t ema_onnx_run(ema_onnx_session *session, ema_ort_run *run,
                     const char *const *input_names, ema_ort_tensor *const *inputs, size_t input_count,
                     const char *const *output_names, size_t output_count, ema_ort_tensor **outputs,
                     char *error, size_t error_len) {
    if (input_count == 0 || input_count > EMA_ONNX_MAX_VALUES || output_count == 0 || output_count > EMA_ONNX_MAX_VALUES) return EMA_ORT_BAD_SHAPE;
    const OrtApi *api = session->api;
    const OrtValue *in[EMA_ONNX_MAX_VALUES];
    OrtValue *produced[EMA_ONNX_MAX_VALUES] = {NULL};
    for (size_t i = 0; i < input_count; i++) in[i] = inputs[i]->value;
    for (size_t i = 0; i < output_count; i++) outputs[i] = NULL;
    OrtStatus *s = api->Run(session->session, run ? run->options : NULL, input_names, in, input_count, output_names, output_count, produced);
    if (s) {
        for (size_t i = 0; i < output_count; i++) if (produced[i]) api->ReleaseValue(produced[i]);
        return fail(api, s, error, error_len);
    }
    for (size_t i = 0; i < output_count; i++) {
        ema_ort_tensor *t = calloc(1, sizeof *t);
        if (!t) {
            for (size_t j = 0; j < i; j++) { ema_ort_tensor_release(outputs[j]); outputs[j] = NULL; }
            for (size_t j = i; j < output_count; j++) api->ReleaseValue(produced[j]);
            return EMA_ORT_ERROR;
        }
        t->value = produced[i]; t->api = api; outputs[i] = t;
    }
    return EMA_ORT_OK;
}

int32_t ema_onnx_tensor_info(const ema_ort_tensor *tensor, int32_t *type, int64_t *shape, size_t *rank, size_t *count) {
    const OrtApi *api = tensor->api;
    OrtTensorTypeAndShapeInfo *info = NULL;
    ONNXTensorElementDataType element = ONNX_TENSOR_ELEMENT_DATA_TYPE_UNDEFINED;
    OrtStatus *s = api->GetTensorTypeAndShape(tensor->value, &info);
    if (!s) s = api->GetTensorElementType(info, &element);
    if (!s) s = api->GetTensorShapeElementCount(info, count);
    if (!s) s = api->GetDimensionsCount(info, rank);
    int too_deep = !s && *rank > EMA_ONNX_MAX_RANK;
    if (!s && !too_deep) s = api->GetDimensions(info, shape, *rank);
    if (info) api->ReleaseTensorTypeAndShapeInfo(info);
    if (s) return fail(api, s, NULL, 0);
    *type = (int32_t)element;
    return too_deep ? EMA_ORT_BAD_SHAPE : EMA_ORT_OK;
}

const void *ema_onnx_tensor_data(const ema_ort_tensor *tensor) {
    void *data = NULL;
    OrtStatus *s = tensor->api->GetTensorMutableData(tensor->value, &data);
    if (s) { tensor->api->ReleaseStatus(s); return NULL; }
    return data;
}
