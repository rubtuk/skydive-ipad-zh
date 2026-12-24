// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
#pragma once
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

// A bounded half second of mono PCM. The RemoteIO producer never waits,
// allocates, or calls Speech. If the reader falls behind, drop caption audio.
enum { CaptionCapacity = 24000 };
typedef struct {
    atomic_bool enabled, busy;
    size_t count;
    int16_t samples[CaptionCapacity];
} CaptionPCM;

static inline void captionAppend(CaptionPCM *p, const int16_t *samples, size_t count) {
    if (!atomic_load(&p->enabled) || atomic_exchange(&p->busy, true)) return;
    if (atomic_load(&p->enabled) && count <= CaptionCapacity - p->count) {
        memcpy(p->samples + p->count, samples, count * sizeof(*samples));
        p->count += count;
    }
    atomic_store(&p->busy, false);
}

static inline size_t captionRead(CaptionPCM *p, int16_t *out, size_t capacity) {
    if (atomic_exchange(&p->busy, true)) return 0;
    size_t n = p->count < capacity ? p->count : capacity;
    if (n) memcpy(out, p->samples, n * sizeof(*out));
    memset(p->samples, 0, p->count * sizeof(*out));
    p->count = 0;
    atomic_store(&p->busy, false);
    return n;
}

// Called only by the consumer, never on RemoteIO's callback thread.
static inline void captionEnable(CaptionPCM *p, bool enabled) {
    atomic_store(&p->enabled, false);
    while (atomic_exchange(&p->busy, true)) {}
    memset(p->samples, 0, sizeof(p->samples));
    p->count = 0;
    atomic_store(&p->busy, false);
    atomic_store(&p->enabled, enabled);
}
