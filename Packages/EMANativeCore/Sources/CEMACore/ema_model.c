// SPDX-License-Identifier: Apache-2.0
// Creates sessions whose weights stay in the model file. ONNX Runtime reads a model file completely into private memory. iOS counts that
// against the limit of the process; pages of a mapped file it does not, and it can drop and re-read them at any time.
//
// The weights lie inside the .onnx file, so no second copy on disk is needed: this code reads the file's protobuf structure and gives ONNX
// Runtime a small copy of the model in which every large initializer says "external data: this same file, from byte x, y bytes". ONNX Runtime
// maps external data. The file itself is never changed. A file that is replaced or deleted meanwhile stays mapped until the session is
// released, because packs are replaced by renaming, never by writing into a file.
//
// The copy can also name one more result of the network as an output (`extra_output`), for a value the publisher computes but does not give out.
#include "ema_internal.h"
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

enum { WIRE_VARINT = 0, WIRE_64 = 1, WIRE_BYTES = 2, WIRE_32 = 5 };
enum { MODEL_GRAPH = 7, GRAPH_INITIALIZER = 5, GRAPH_OUTPUT = 12, VALUE_NAME = 1, TENSOR_RAW_DATA = 9, TENSOR_EXTERNAL_DATA = 13, TENSOR_DATA_LOCATION = 14, ENTRY_KEY = 1, ENTRY_VALUE = 2 };
/// Smaller weights are copied as usual; naming them would cost about as much as it saves.
static const size_t smallest_mapped = 4096;

typedef struct { const uint8_t *data; size_t size; } bytes;
typedef struct { uint8_t *data; size_t size, capacity; int failed; } buffer;
typedef struct { uint32_t number, wire; bytes whole, value; } field;

static void put(buffer *b, const void *data, size_t n) {
    if (b->failed) return;
    if (b->size + n > b->capacity) {
        size_t capacity = (b->size + n) * 2;
        uint8_t *grown = realloc(b->data, capacity);
        if (!grown) { b->failed = 1; return; }
        b->data = grown; b->capacity = capacity;
    }
    if (n) memcpy(b->data + b->size, data, n);
    b->size += n;
}
static void put_varint(buffer *b, uint64_t v) {
    uint8_t out[10]; size_t n = 0;
    do { out[n] = (uint8_t)(v & 127) | (v > 127 ? 128 : 0); v >>= 7; n++; } while (v);
    put(b, out, n);
}
static void put_bytes(buffer *b, uint32_t number, const void *data, size_t n) {
    put_varint(b, (uint64_t)number << 3 | WIRE_BYTES); put_varint(b, n); put(b, data, n);
}
static void put_entry(buffer *b, const char *key, const char *value) {
    buffer entry = {0};
    put_bytes(&entry, ENTRY_KEY, key, strlen(key)); put_bytes(&entry, ENTRY_VALUE, value, strlen(value));
    if (entry.failed) b->failed = 1; else put_bytes(b, TENSOR_EXTERNAL_DATA, entry.data, entry.size);
    free(entry.data);
}

static int take_varint(bytes *in, uint64_t *out) {
    *out = 0;
    for (int shift = 0; shift < 64 && in->size; shift += 7) {
        uint8_t c = *in->data++; in->size--;
        *out |= (uint64_t)(c & 127) << shift;
        if (c < 128) return 1;
    }
    return 0;
}
/// Next field of a message: 1 = read, 0 = end, -1 = not a valid message.
static int next(bytes *in, field *f) {
    if (!in->size) return 0;
    const uint8_t *start = in->data;
    uint64_t tag, n = 0;
    if (!take_varint(in, &tag) || tag >> 3 == 0 || tag >> 3 > UINT32_MAX) return -1;
    f->number = (uint32_t)(tag >> 3); f->wire = tag & 7;
    f->value.data = in->data;
    switch (f->wire) {
    case WIRE_VARINT: if (!take_varint(in, &n)) return -1; n = 0; break;
    case WIRE_64: n = 8; break;
    case WIRE_32: n = 4; break;
    case WIRE_BYTES: if (!take_varint(in, &n)) return -1; f->value.data = in->data; break;
    default: return -1;      // groups do not occur in ONNX
    }
    if (n > in->size) return -1;
    in->data += n; in->size -= n;
    f->value.size = (size_t)n;
    f->whole.data = start; f->whole.size = (size_t)(in->data - start);
    return 1;
}

/// Copies an initializer; a large one keeps its name, type and shape and points into the file.
static int copy_tensor(buffer *out, bytes tensor, const uint8_t *file, const char *file_name) {
    bytes rest = tensor, raw = {0};
    field f; int r, is_external = 0;
    while ((r = next(&rest, &f)) > 0) {
        if (f.number == TENSOR_RAW_DATA && f.wire == WIRE_BYTES) raw = f.value;
        if (f.number == TENSOR_DATA_LOCATION || f.number == TENSOR_EXTERNAL_DATA) is_external = 1;
    }
    if (r < 0) return 0;
    if (raw.size < smallest_mapped || is_external) { put_bytes(out, GRAPH_INITIALIZER, tensor.data, tensor.size); return !out->failed; }
    buffer t = {0}; char number[32];
    rest = tensor;
    while (next(&rest, &f) > 0) if (f.number != TENSOR_RAW_DATA) put(&t, f.whole.data, f.whole.size);
    put_entry(&t, "location", file_name);
    snprintf(number, sizeof number, "%zu", (size_t)(raw.data - file)); put_entry(&t, "offset", number);
    snprintf(number, sizeof number, "%zu", raw.size); put_entry(&t, "length", number);
    put_varint(&t, TENSOR_DATA_LOCATION << 3 | WIRE_VARINT); put_varint(&t, 1);      // EXTERNAL
    if (t.failed) out->failed = 1; else put_bytes(out, GRAPH_INITIALIZER, t.data, t.size);
    free(t.data);
    return !out->failed;
}

static int32_t outline(const uint8_t *file, size_t size, const char *file_name, const char *extra_output, uint8_t **out, size_t *out_size) {
    *out = NULL; *out_size = 0;
    buffer model = {0}; bytes rest = {file, size};
    field f; int r, ok = 1, graphs = 0;
    while (ok && (r = next(&rest, &f)) != 0) {
        if (r < 0) { ok = 0; break; }
        if (f.number != MODEL_GRAPH || f.wire != WIRE_BYTES) { put(&model, f.whole.data, f.whole.size); continue; }
        graphs++;
        buffer graph = {0}; bytes inner = f.value; field g;
        while (ok && (r = next(&inner, &g)) != 0) {
            if (r < 0) { ok = 0; break; }
            if (g.number == GRAPH_INITIALIZER && g.wire == WIRE_BYTES) ok = copy_tensor(&graph, g.value, file, file_name);
            else put(&graph, g.whole.data, g.whole.size);
        }
        if (ok && extra_output) {
            static const uint8_t is_float[] = {0x12, 4, 0x0A, 2, 0x08, 1};      // type: a tensor of 32-bit numbers
            buffer value = {0};
            put_bytes(&value, VALUE_NAME, extra_output, strlen(extra_output)); put(&value, is_float, sizeof is_float);
            if (value.failed) ok = 0; else put_bytes(&graph, GRAPH_OUTPUT, value.data, value.size);
            free(value.data);
        }
        if (graph.failed) ok = 0;
        if (ok) put_bytes(&model, MODEL_GRAPH, graph.data, graph.size);
        free(graph.data);
    }
    if (!ok || model.failed || graphs != 1) { free(model.data); return 0; }
    *out = model.data; *out_size = model.size;
    return 1;
}

int32_t ema_model_outline(const uint8_t *file, size_t size, const char *file_name, uint8_t **out, size_t *out_size) {
    return outline(file, size, file_name, NULL, out, out_size);
}

/// The outline of a model file, or 0 when the file cannot be read as one.
static int32_t outline_of_file(const char *path, const char *name, const char *extra_output, uint8_t **out, size_t *out_size) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;
    struct stat info; int32_t ok = 0;
    if (fstat(fd, &info) == 0 && info.st_size > 0) {
        void *file = mmap(NULL, (size_t)info.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
        if (file != MAP_FAILED) { ok = outline(file, (size_t)info.st_size, name, extra_output, out, out_size); munmap(file, (size_t)info.st_size); }
    }
    close(fd);
    return ok;
}

OrtStatus *ema_create_session(const OrtApi *api, const OrtEnv *env, const char *model, const char *extra_output, const ema_ort_config *config, OrtSessionOptions *options, OrtSession **out) {
    *out = NULL;
    const char *slash = strrchr(model, '/');
    char folder[PATH_MAX]; uint8_t *small = NULL; size_t size = 0;
    if (((config && config->map_weights) || extra_output) && slash && slash != model && (size_t)(slash - model) < sizeof folder && outline_of_file(model, slash + 1, extra_output, &small, &size)) {
        memcpy(folder, model, (size_t)(slash - model)); folder[slash - model] = 0;
        OrtStatus *s = api->AddSessionConfigEntry(options, "session.model_external_initializers_file_folder_path", folder);
        if (!s) s = api->CreateSessionFromArray(env, small, size, options, out);
        free(small);
        if (!s) return NULL;
        if (extra_output) return s;              // the file as it is does not give this output
        api->ReleaseStatus(s); *out = NULL;      // more memory is better than no voice; a damaged file fails again below
    }
    return api->CreateSession(env, model, options, out);
}
