// Counts malloc/calloc/realloc/free calls made by the process, so a sampler round can be
// compared on allocations as well as CPU time.
//
// Build and load it with scripts/perf/metrics-bench.sh; `mhprobe bench` reads the counters
// through metrics_alloc_probe_read and prints them only while this library is loaded.
//
// The interposers are called from every allocation the process makes, including from other
// threads, so the counters are atomic.
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    unsigned long long allocations;
    unsigned long long frees;
    unsigned long long reallocs;
    unsigned long long bytes;
} metrics_alloc_counts_t;

static _Atomic unsigned long long allocations, frees, reallocs, bytes;

static void add(_Atomic unsigned long long *counter, unsigned long long value) {
    atomic_fetch_add_explicit(counter, value, memory_order_relaxed);
}

void *probe_malloc(size_t n) { add(&allocations, 1); add(&bytes, n); return malloc(n); }
void *probe_calloc(size_t count, size_t n) { add(&allocations, 1); add(&bytes, count * n); return calloc(count, n); }
void *probe_realloc(void *pointer, size_t n) { add(&reallocs, 1); add(&bytes, n); return realloc(pointer, n); }
void probe_free(void *pointer) { if (pointer) add(&frees, 1); free(pointer); }

void metrics_alloc_probe_read(void *out) {
    metrics_alloc_counts_t counts = {
        atomic_load_explicit(&allocations, memory_order_relaxed),
        atomic_load_explicit(&frees, memory_order_relaxed),
        atomic_load_explicit(&reallocs, memory_order_relaxed),
        atomic_load_explicit(&bytes, memory_order_relaxed),
    };
    memcpy(out, &counts, sizeof counts);
}

__attribute__((used)) static struct {
    const void *replacement;
    const void *replacee;
} interposers[] __attribute__((section("__DATA,__interpose"))) = {
    { (const void *)probe_malloc, (const void *)malloc },
    { (const void *)probe_calloc, (const void *)calloc },
    { (const void *)probe_realloc, (const void *)realloc },
    { (const void *)probe_free, (const void *)free },
};
