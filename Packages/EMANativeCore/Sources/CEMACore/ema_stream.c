// SPDX-License-Identifier: Apache-2.0
#ifndef _DEFAULT_SOURCE
#define _DEFAULT_SOURCE   /* usleep on glibc */
#endif
#include "ema_core.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define EMA_MAX_SLOTS 8

typedef struct {
    float *buffer;
    _Atomic uint64_t write_pos;   // producer
    _Atomic uint64_t read_pos;    // consumer (render thread)
    _Atomic uint32_t finished;
    _Atomic uint32_t producer_busy;
    _Atomic uint32_t counted;     // completion/cancel already recorded
    _Atomic uint32_t started;     // renderer has consumed at least one sample
    _Atomic uint64_t generation;
} ema_slot;

struct ema_stream {
    size_t capacity;
    uint32_t slot_count;
    ema_slot slots[EMA_MAX_SLOTS];
    _Atomic uint64_t next_generation;
    _Atomic uint64_t current_generation;   // 0 = none
    _Atomic int32_t current_slot;          // -1 = none
    _Atomic uint64_t rendered, underruns, dropped, completed, cancelled;
};

ema_stream *ema_stream_create(size_t capacity, uint32_t slot_count) {
    if (capacity < 1024 || slot_count < 2 || slot_count > EMA_MAX_SLOTS) return NULL;
    ema_stream *s = calloc(1, sizeof *s);
    if (!s) return NULL;
    s->capacity = capacity; s->slot_count = slot_count;
    for (uint32_t i = 0; i < slot_count; i++) {
        s->slots[i].buffer = calloc(capacity, sizeof(float));
        if (!s->slots[i].buffer) { ema_stream_destroy(s); return NULL; }
    }
    atomic_store(&s->current_slot, -1);
    return s;
}

void ema_stream_destroy(ema_stream *s) {
    if (!s) return;
    for (uint32_t i = 0; i < s->slot_count; i++) free(s->slots[i].buffer);
    free(s);
}

size_t ema_stream_capacity(const ema_stream *s) { return s->capacity; }

static void retire(ema_stream *s, int32_t slot, int cancelled) {
    if (slot < 0) return;
    ema_slot *old = &s->slots[slot];
    uint64_t pending = atomic_load(&old->write_pos) - atomic_load(&old->read_pos);
    if (cancelled && pending) atomic_fetch_add(&s->dropped, pending);
    if (cancelled && !atomic_exchange(&old->counted, 1)) atomic_fetch_add(&s->cancelled, 1);
}

uint64_t ema_stream_begin(ema_stream *s, uint32_t *slot_out) {
    int32_t previous = atomic_load(&s->current_slot);
    for (uint32_t i = 0; i < s->slot_count; i++) {
        if ((int32_t)i == previous) continue;
        uint32_t expected = 0;
        if (!atomic_compare_exchange_strong(&s->slots[i].producer_busy, &expected, 1)) continue;
        ema_slot *slot = &s->slots[i];
        atomic_store(&slot->write_pos, 0); atomic_store(&slot->read_pos, 0);
        atomic_store(&slot->finished, 0); atomic_store(&slot->counted, 0); atomic_store(&slot->started, 0);
        uint64_t generation = atomic_fetch_add(&s->next_generation, 1) + 1;
        atomic_store(&slot->generation, generation);
        // Publish: from here the renderer reads the new slot and the old one is silent.
        atomic_store(&s->current_generation, generation);
        atomic_store_explicit(&s->current_slot, (int32_t)i, memory_order_release);
        if (previous >= 0 && !atomic_load(&s->slots[previous].finished) ) retire(s, previous, 1);
        else if (previous >= 0 && atomic_load(&s->slots[previous].read_pos) != atomic_load(&s->slots[previous].write_pos)) retire(s, previous, 1);
        *slot_out = i;
        return generation;
    }
    return 0;
}

void ema_stream_cancel(ema_stream *s) {
    int32_t previous = atomic_exchange(&s->current_slot, -1);
    atomic_store(&s->current_generation, 0);
    retire(s, previous, 1);
}

int32_t ema_stream_is_current(const ema_stream *s, uint64_t generation) {
    return generation != 0 && atomic_load(&s->current_generation) == generation;
}

size_t ema_stream_space(const ema_stream *s, uint32_t slot) {
    const ema_slot *sl = &s->slots[slot];
    return s->capacity - (size_t)(atomic_load(&sl->write_pos) - atomic_load_explicit(&sl->read_pos, memory_order_acquire));
}

size_t ema_stream_write(ema_stream *s, uint32_t slot, uint64_t generation, const float *samples, size_t n) {
    if (!ema_stream_is_current(s, generation)) return 0;
    ema_slot *sl = &s->slots[slot];
    if (atomic_load(&sl->generation) != generation || atomic_load(&sl->finished)) return 0;
    size_t space = ema_stream_space(s, slot);
    if (n > space) n = space;
    if (!n) return 0;
    uint64_t w = atomic_load_explicit(&sl->write_pos, memory_order_relaxed);
    size_t offset = (size_t)(w % s->capacity), first = s->capacity - offset;
    if (first > n) first = n;
    memcpy(sl->buffer + offset, samples, first * sizeof(float));
    if (n > first) memcpy(sl->buffer, samples + first, (n - first) * sizeof(float));
    atomic_store_explicit(&sl->write_pos, w + n, memory_order_release);
    return n;
}

void ema_stream_finish(ema_stream *s, uint32_t slot, uint64_t generation) {
    if (atomic_load(&s->slots[slot].generation) == generation) atomic_store_explicit(&s->slots[slot].finished, 1, memory_order_release);
}

void ema_stream_release(ema_stream *s, uint32_t slot) { atomic_store_explicit(&s->slots[slot].producer_busy, 0, memory_order_release); }
uint64_t ema_stream_written(const ema_stream *s, uint32_t slot) { return atomic_load(&s->slots[slot].write_pos); }
uint64_t ema_stream_pending(const ema_stream *s, uint32_t slot) { return atomic_load(&s->slots[slot].write_pos) - atomic_load(&s->slots[slot].read_pos); }

static uint32_t take(ema_stream *s, float *out, uint32_t frames, int32_t *complete, int fill_and_count) {
    *complete = 0;
    int32_t cur = atomic_load_explicit(&s->current_slot, memory_order_acquire);
    if (cur < 0) { memset(out, 0, frames * sizeof(float)); *complete = 1; return 0; }
    ema_slot *sl = &s->slots[cur];
    uint32_t finished = atomic_load_explicit(&sl->finished, memory_order_acquire);
    uint64_t w = atomic_load_explicit(&sl->write_pos, memory_order_acquire);
    uint64_t r = atomic_load_explicit(&sl->read_pos, memory_order_relaxed);
    uint64_t avail = w - r;
    uint32_t n = avail < frames ? (uint32_t)avail : frames;
    if (n) {
        size_t offset = (size_t)(r % s->capacity), first = s->capacity - offset;
        if (first > n) first = n;
        memcpy(out, sl->buffer + offset, first * sizeof(float));
        if (n > first) memcpy(out + first, sl->buffer, (n - first) * sizeof(float));
        atomic_store_explicit(&sl->read_pos, r + n, memory_order_release);
        atomic_store_explicit(&sl->started, 1, memory_order_relaxed);
        atomic_fetch_add_explicit(&s->rendered, n, memory_order_relaxed);
    }
    if (fill_and_count && n < frames) memset(out + n, 0, (frames - n) * sizeof(float));
    if (finished && r + n == w) {
        *complete = 1;
        if (!atomic_exchange_explicit(&sl->counted, 1, memory_order_relaxed)) atomic_fetch_add_explicit(&s->completed, 1, memory_order_relaxed);
    } else if (fill_and_count && n < frames && atomic_load_explicit(&sl->started, memory_order_relaxed)) {
        atomic_fetch_add_explicit(&s->underruns, frames - n, memory_order_relaxed);
    }
    return n;
}

uint32_t ema_stream_render(ema_stream *s, float *out, uint32_t frames, int32_t *complete) {
    return take(s, out, frames, complete, 1);
}

uint32_t ema_stream_render_wait(ema_stream *s, float *out, uint32_t frames, int32_t *complete, uint32_t timeout_ms) {
    uint32_t filled = 0;
    uint64_t waited_us = 0, limit_us = (uint64_t)timeout_ms * 1000;
    *complete = 0;
    for (;;) {
        int32_t done = 0;
        filled += take(s, out + filled, frames - filled, &done, 0);
        if (done) { *complete = 1; break; }
        if (filled == frames || waited_us >= limit_us) break;
        usleep(1000); waited_us += 1000;
    }
    if (filled < frames) {
        memset(out + filled, 0, (frames - filled) * sizeof(float));
        if (!*complete) atomic_fetch_add_explicit(&s->underruns, frames - filled, memory_order_relaxed);   // timed out
    }
    return filled;
}

void ema_stream_stats_get(const ema_stream *s, ema_stream_stats *o) {
    o->rendered_samples = atomic_load(&s->rendered); o->underrun_frames = atomic_load(&s->underruns);
    o->dropped_samples = atomic_load(&s->dropped); o->completed_requests = atomic_load(&s->completed);
    o->cancelled_requests = atomic_load(&s->cancelled);
}
