// Floor probe: what the same syscalls cost with no Swift objects.
// Walks a tree exactly as DiskScanner does (open one directory, getattrlistbulk it, recurse)
// and prints the wall time. Comparing it with the full scanner says how much of the scan is
// kernel time and how much is object creation on top.
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define BUF (128 * 1024)

static char *root_path;
static int nthreads = 10;
static atomic_long files_seen;
static atomic_long dirs_seen;
static atomic_ulong bytes_seen;

// Very small lock-free stack of pending directories.
typedef struct Job { char *path; struct Job *next; } Job;
static Job *stack_top;
static pthread_mutex_t stack_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t stack_cond = PTHREAD_COND_INITIALIZER;
static int active, done;

static void push(const char *path) {
    Job *j = malloc(sizeof(Job));
    j->path = strdup(path);
    pthread_mutex_lock(&stack_lock);
    j->next = stack_top;
    stack_top = j;
    pthread_cond_signal(&stack_cond);
    pthread_mutex_unlock(&stack_lock);
}

static char *take(void) {
    pthread_mutex_lock(&stack_lock);
    while (!stack_top && active > 0) pthread_cond_wait(&stack_cond, &stack_lock);
    if (!stack_top) { pthread_mutex_unlock(&stack_lock); return NULL; }
    Job *j = stack_top;
    stack_top = j->next;
    active++;
    pthread_mutex_unlock(&stack_lock);
    char *p = j->path;
    free(j);
    return p;
}

static void finish(void) {
    pthread_mutex_lock(&stack_lock);
    active--;
    if (active == 0 && !stack_top) pthread_cond_broadcast(&stack_cond);
    pthread_mutex_unlock(&stack_lock);
}

typedef struct {
    uint32_t length;
    attribute_set_t returned;
    uint32_t error;
    attrreference_t name;
    dev_t dev;
    fsobj_type_t type;
    uint32_t flags;
    uint64_t fileid;
    uint32_t linkcount;
} __attribute__((aligned(4), packed)) Entry;

static void *worker(void *ignored) {
    (void)ignored;
    char buf[BUF];
    struct attrlist req = {0};
    req.bitmapcount = ATTR_BIT_MAP_COUNT;
    req.commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE |
                     ATTR_CMN_MODTIME | ATTR_CMN_FLAGS | ATTR_CMN_FILEID | ATTR_CMN_ERROR;
    req.fileattr = ATTR_FILE_LINKCOUNT | ATTR_FILE_TOTALSIZE | ATTR_FILE_ALLOCSIZE;
    req.forkattr = ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_CLONE_REFCNT;
    while (1) {
        char *path = take();
        if (!path) break;
        int fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        long files = 0; unsigned long bytes = 0;
        if (fd >= 0) {
            for (;;) {
                int n = getattrlistbulk(fd, &req, buf, sizeof(buf), FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED);
                if (n <= 0) break;
                char *entry = buf;
                for (int i = 0; i < n; i++) {
                    uint32_t len;
                    memcpy(&len, entry, 4);
                    char *cur = entry + 4;
                    attribute_set_t returned;
                    memcpy(&returned, cur, sizeof(returned)); cur += sizeof(returned);
                    uint32_t error = 0;
                    if (returned.commonattr & ATTR_CMN_ERROR) { memcpy(&error, cur, 4); cur += 4; }
                    char name[256] = {0};
                    if (returned.commonattr & ATTR_CMN_NAME) {
                        char *refstart = cur;
                        attrreference_t ref;
                        memcpy(&ref, cur, sizeof(ref)); cur += sizeof(ref);
                        size_t nlen = ref.attr_length > 0 ? ref.attr_length - 1 : 0;
                        if (nlen > 255) nlen = 255;
                        memcpy(name, refstart + ref.attr_dataoffset, nlen);
                    }
                    dev_t dev = 0; fsobj_type_t type = 0; uint32_t flags = 0;
                    if (returned.commonattr & ATTR_CMN_DEVID) { memcpy(&dev, cur, sizeof(dev)); cur += sizeof(dev); }
                    if (returned.commonattr & ATTR_CMN_OBJTYPE) { memcpy(&type, cur, sizeof(type)); cur += sizeof(type); }
                    if (returned.commonattr & ATTR_CMN_MODTIME) cur += sizeof(struct timespec);
                    if (returned.commonattr & ATTR_CMN_FLAGS) { memcpy(&flags, cur, 4); cur += 4; }
                    if (returned.commonattr & ATTR_CMN_FILEID) cur += 8;
                    if (returned.fileattr & ATTR_FILE_LINKCOUNT) cur += 4;
                    if (returned.fileattr & ATTR_FILE_TOTALSIZE) cur += 8;
                    off_t alloc = 0;
                    if (returned.fileattr & ATTR_FILE_ALLOCSIZE) { memcpy(&alloc, cur, sizeof(alloc)); cur += sizeof(alloc); }
                    if (returned.forkattr & ATTR_CMNEXT_PRIVATESIZE) cur += 8;
                    if (returned.forkattr & ATTR_CMNEXT_CLONEID) cur += 8;
                    if (returned.forkattr & ATTR_CMNEXT_CLONE_REFCNT) cur += 4;
                    if (error) continue;
                    if (type == 2) {
                        size_t need = strlen(path) + 1 + strlen(name) + 1;
                        char *child = malloc(need);
                        snprintf(child, need, "%s/%s", path, name);
                        push(child);
                        free(child);
                    } else {
                        files++;
                        bytes += (unsigned long)alloc;
                    }
                    entry += len;
                }
            }
            close(fd);
        }
        atomic_fetch_add(&files_seen, files);
        atomic_fetch_add(&bytes_seen, bytes);
        atomic_fetch_add(&dirs_seen, 1);
        free(path);
        finish();
    }
    return NULL;
}

static double now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: floor <tree> [threads] [runs]\n"); return 64; }
    root_path = argv[1];
    if (argc > 2) nthreads = atoi(argv[2]);
    int runs = argc > 3 ? atoi(argv[3]) : 5;
    double best = 1e9, samples[64];
    for (int r = 0; r < runs; r++) {
        atomic_store(&files_seen, 0); atomic_store(&dirs_seen, 0); atomic_store(&bytes_seen, 0);
        pthread_mutex_lock(&stack_lock); stack_top = NULL; active = 0; pthread_mutex_unlock(&stack_lock);
        double t0 = now_ms();
        push(root_path);
        pthread_t t[64];
        for (int i = 0; i < nthreads; i++) pthread_create(&t[i], NULL, worker, NULL);
        for (int i = 0; i < nthreads; i++) pthread_join(t[i], NULL);
        double ms = now_ms() - t0;
        samples[r] = ms;
    }
    for (int i = 1; i < runs; i++) for (int j = i; j > 0 && samples[j] < samples[j-1]; j--) {
        double tmp = samples[j]; samples[j] = samples[j-1]; samples[j-1] = tmp;
    }
    best = samples[runs / 2];
    printf("FLOOR median %.2f ms  files %ld dirs %ld bytes %lu threads %d\n", best,
           atomic_load(&files_seen), atomic_load(&dirs_seen), atomic_load(&bytes_seen), nthreads);
    return 0;
}
