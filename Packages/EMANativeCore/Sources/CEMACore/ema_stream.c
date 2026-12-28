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
    _Atomic uint32_t readers;     // render calls inside this slot: the producer waits for them, never the other way round
    _Atomic uint64_t generation;  // request that owns the slot, 0 = none
} ema_slot;

struct ema_stream {
    size_t capacity;
    uint32_t slot_count;
    ema_slot slots[EMA_MAX_SLOTS];
    _Atomic uint64_t next_generation;
    _Atomic uint64_t current_generation;     // the request the listener should hear, 0 = none
    _Atomic uint64_t cancelled_generation;   // newest request ended by ema_stream_cancel
    _Atomic uint64_t rendered, underruns, dropped, completed, cancelled;
    _Atomic uint64_t calls, requested, short_calls, silent_calls, completion_calls, largest_call;
};

ema_stream *ema_stream_create(size_t capacity, uint32_t slot_count) {
    if (capacity < 1024 || slot_count < 1 || slot_count > EMA_MAX_SLOTS) return NULL;
    ema_stream *s = calloc(1, sizeof *s);
    if (!s) return NULL;
    s->capacity = capacity; s->slot_count = slot_count;
    for (uint32_t i = 0; i < slot_count; i++) {
        s->slots[i].buffer = calloc(capacity, sizeof(float));
        if (!s->slots[i].buffer) { ema_stream_destroy(s); return NULL; }
    }
    return s;
}

void ema_stream_destroy(ema_stream *s) {
    if (!s) return;
    for (uint32_t i = 0; i < s->slot_count; i++) free(s->slots[i].buffer);
    free(s);
}

size_t ema_stream_capacity(const ema_stream *s) { return s->capacity; }

static ema_slot *find(ema_stream *s, uint64_t generation) {
    for (uint32_t i = 0; i < s->slot_count; i++) if (atomic_load(&s->slots[i].generation) == generation) return &s->slots[i];
    return NULL;
}

/* Counts what a request that is no longer current leaves behind. */
static void retire(ema_stream *s, uint64_t generation, int explicit_cancel) {
    if (!generation) return;
    ema_slot *old = find(s, generation);
    if (!old) { atomic_fetch_add(&s->cancelled, 1); return; }                     // replaced before the producer reached it
    uint64_t pending = atomic_load(&old->write_pos) - atomic_load(&old->read_pos);
    if (!explicit_cancel && atomic_load(&old->finished) && !pending) return;      // it had been heard to its end
    if (pending) atomic_fetch_add(&s->dropped, pending);
    if (!atomic_exchange(&old->counted, 1)) atomic_fetch_add(&s->cancelled, 1);
}

uint64_t ema_stream_announce(ema_stream *s) {
    uint64_t generation = atomic_fetch_add(&s->next_generation, 1) + 1;
    retire(s, atomic_exchange(&s->current_generation, generation), 0);
    return generation;
}

/* Hazard protocol with take(): the producer clears `generation` and then looks at `readers`; a render call raises `readers`
   and then looks at `generation`. Both pairs are sequentially consistent, so at least one side sees the other: either the
   call finds a foreign generation and leaves without reading, or the producer waits until the copy is done. */
int32_t ema_stream_acquire(ema_stream *s, uint64_t generation, uint32_t *slot_out) {
    for (uint32_t i = 0; i < s->slot_count; i++) {
        ema_slot *slot = &s->slots[i];
        uint64_t owner = atomic_load(&slot->generation);
        if (owner && owner == atomic_load(&s->current_generation)) continue;       // still being heard
        uint32_t expected = 0;
        if (!atomic_compare_exchange_strong(&slot->producer_busy, &expected, 1)) continue;
        atomic_store(&slot->generation, 0);
        while (atomic_load(&slot->readers)) usleep(50);                           // at most the memcpy of one render call
        atomic_store(&slot->write_pos, 0); atomic_store(&slot->read_pos, 0);
        atomic_store(&slot->finished, 0); atomic_store(&slot->counted, 0); atomic_store(&slot->started, 0);
        atomic_store(&slot->generation, generation);
        *slot_out = i;
        return 1;
    }
    return 0;
}

uint64_t ema_stream_begin(ema_stream *s, uint32_t *slot_out) {
    uint64_t generation = ema_stream_announce(s);
    return ema_stream_acquire(s, generation, slot_out) ? generation : 0;
}

void ema_stream_cancel(ema_stream *s) {
    uint64_t previous = atomic_exchange(&s->current_generation, 0);
    uint64_t seen = atomic_load(&s->cancelled_generation);
    while (previous > seen && !atomic_compare_exchange_weak(&s->cancelled_generation, &seen, previous)) { }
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

/* Copies audio of `generation` only. Wait-free: no lock, no allocation, no loop that depends on another thread. */
static uint32_t take(ema_stream *s, uint64_t generation, float *out, uint32_t frames, int32_t *complete) {
    *complete = 0;
    ema_slot *sl = find(s, generation);
    if (!sl) return 0;                                                            // announced; the producer has not started yet
    atomic_fetch_add(&sl->readers, 1);
    uint32_t n = 0;
    if (atomic_load(&sl->generation) == generation) {                             // see ema_stream_acquire
        uint32_t finished = atomic_load_explicit(&sl->finished, memory_order_acquire);
        uint64_t w = atomic_load_explicit(&sl->write_pos, memory_order_acquire);
        uint64_t r = atomic_load_explicit(&sl->read_pos, memory_order_relaxed);
        uint64_t avail = w - r;
        n = avail < frames ? (uint32_t)avail : frames;
        if (n) {
            size_t offset = (size_t)(r % s->capacity), first = s->capacity - offset;
            if (first > n) first = n;
            memcpy(out, sl->buffer + offset, first * sizeof(float));
            if (n > first) memcpy(out + first, sl->buffer, (n - first) * sizeof(float));
            atomic_store_explicit(&sl->read_pos, r + n, memory_order_release);
            atomic_store_explicit(&sl->started, 1, memory_order_relaxed);
            atomic_fetch_add_explicit(&s->rendered, n, memory_order_relaxed);
        }
        if (finished && r + n == w) {
            *complete = 1;
            if (!atomic_exchange_explicit(&sl->counted, 1, memory_order_relaxed)) atomic_fetch_add_explicit(&s->completed, 1, memory_order_relaxed);
        }
    }
    atomic_fetch_sub_explicit(&sl->readers, 1, memory_order_release);
    return n;
}

/* A render call belongs to the request that was current when it began: it never returns audio of a later one. When that
   request was cancelled the call reports completion, even if the next request has already been announced. */
static uint32_t render_bound(ema_stream *s, float *out, uint32_t frames, int32_t *complete, uint32_t timeout_ms) {
    uint32_t filled = 0;
    uint64_t waited_us = 0, limit_us = (uint64_t)timeout_ms * 1000;
    const uint64_t generation = atomic_load(&s->current_generation);
    *complete = !generation;
    while (generation) {
        if (atomic_load(&s->current_generation) != generation) { *complete = atomic_load(&s->cancelled_generation) >= generation; break; }
        int32_t done = 0;
        filled += take(s, generation, out + filled, frames - filled, &done);
        if (done) { *complete = 1; break; }
        if (filled == frames) break;
        if (waited_us >= limit_us) {
            ema_slot *sl = find(s, generation);
            if (timeout_ms || (sl && atomic_load_explicit(&sl->started, memory_order_relaxed)))
                atomic_fetch_add_explicit(&s->underruns, frames - filled, memory_order_relaxed);
            break;
        }
        usleep(1000); waited_us += 1000;
    }
    if (filled < frames) memset(out + filled, 0, (frames - filled) * sizeof(float));
    atomic_fetch_add_explicit(&s->calls, 1, memory_order_relaxed);
    atomic_fetch_add_explicit(&s->requested, frames, memory_order_relaxed);
    if (*complete) atomic_fetch_add_explicit(&s->completion_calls, 1, memory_order_relaxed);
    else if (!filled) atomic_fetch_add_explicit(&s->silent_calls, 1, memory_order_relaxed);
    else if (filled < frames) atomic_fetch_add_explicit(&s->short_calls, 1, memory_order_relaxed);
    if (frames > atomic_load_explicit(&s->largest_call, memory_order_relaxed)) atomic_store_explicit(&s->largest_call, frames, memory_order_relaxed);
    return filled;
}

uint32_t ema_stream_render(ema_stream *s, float *out, uint32_t frames, int32_t *complete) { return render_bound(s, out, frames, complete, 0); }

uint32_t ema_stream_render_wait(ema_stream *s, float *out, uint32_t frames, int32_t *complete, uint32_t timeout_ms) {
    return render_bound(s, out, frames, complete, timeout_ms);
}

void ema_stream_stats_get(const ema_stream *s, ema_stream_stats *o) {
    o->rendered_samples = atomic_load(&s->rendered); o->underrun_frames = atomic_load(&s->underruns);
    o->dropped_samples = atomic_load(&s->dropped); o->completed_requests = atomic_load(&s->completed);
    o->cancelled_requests = atomic_load(&s->cancelled);
    o->render_calls = atomic_load(&s->calls); o->requested_frames = atomic_load(&s->requested);
    o->short_calls = atomic_load(&s->short_calls); o->silent_calls = atomic_load(&s->silent_calls);
    o->completion_calls = atomic_load(&s->completion_calls); o->largest_call = atomic_load(&s->largest_call);
}
