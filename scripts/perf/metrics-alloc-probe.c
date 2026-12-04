// Counts malloc/calloc/realloc/free calls made by the process, so a sampler round can be
// compared on allocations as well as CPU time.
//
// Build and load it with scripts/perf/metrics-bench.sh; `mhprobe bench` reads the counters
// through metrics_alloc_probe_read and prints them only while this library is loaded.
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    unsigned long long allocations;
    unsigned long long frees;
    unsigned long long reallocs;
    unsigned long long bytes;
} metrics_alloc_counts_t;

static unsigned long long allocations, frees, reallocs, bytes;

void *probe_malloc(size_t n) { allocations++; bytes += n; return malloc(n); }
void *probe_calloc(size_t count, size_t n) { allocations++; bytes += count * n; return calloc(count, n); }
void *probe_realloc(void *pointer, size_t n) { reallocs++; bytes += n; return realloc(pointer, n); }
void probe_free(void *pointer) { if (pointer) frees++; free(pointer); }

void metrics_alloc_probe_read(void *out) {
    metrics_alloc_counts_t counts = { allocations, frees, reallocs, bytes };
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
