// Is getattrlistbulk parallel on this machine, or does the kernel serialize it?
//
// Walks the same directories twice: once with all workers pulling from one shared stack
// (lock contention included), and once with a fixed, pre-split share per thread (no shared
// state at all). If the split walk is much faster, the scanner's queue is the limiter; if both
// are the same, the kernel is.
//
//   cc -O2 -o /tmp/scaling scaling.c && ./tmp/scaling <tree> [threads]
#define _DARWIN_C_SOURCE
#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define MAXDIRS 40000
#define BUF (128 * 1024)

static char (*dirs)[1024];
static int ndirs;
static int share_start[MAXDIRS];
static int tcount;

static double now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000.0 + t.tv_nsec / 1e6;
}

static void collect(const char *root) {
    dirs = calloc(MAXDIRS, 1024);
    char buf[BUF];
    struct attrlist r = {0};
    r.bitmapcount = ATTR_BIT_MAP_COUNT;
    r.commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME | ATTR_CMN_OBJTYPE;
    snprintf(dirs[ndirs++], 1024, "%s", root);
    for (int i = 0; i < ndirs; i++) {
        int fd = open(dirs[i], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) continue;
        for (;;) {
            int n = getattrlistbulk(fd, &r, buf, sizeof(buf), FSOPT_NOFOLLOW);
            if (n <= 0) break;
            char *e = buf;
            for (int j = 0; j < n; j++) {
                uint32_t len;
                memcpy(&len, e, 4);
                char *c = e + 4;
                attribute_set_t a;
                memcpy(&a, c, sizeof(a));
                c += sizeof(a);
                if (a.commonattr & ATTR_CMN_NAME) {
                    char *rs = c;
                    attrreference_t ref;
                    memcpy(&ref, c, sizeof(ref));
                    c += sizeof(ref);
                    size_t nl = ref.attr_length > 0 ? ref.attr_length - 1 : 0;
                    if (nl >= 900) nl = 899;
                    if (a.commonattr & ATTR_CMN_OBJTYPE) {
                        fsobj_type_t t;
                        memcpy(&t, c, sizeof(t));
                        if (t == 2 && ndirs < MAXDIRS) {
                            snprintf(dirs[ndirs++], 1024, "%s/%.*s", dirs[i], (int)nl, rs + ref.attr_dataoffset);
                        }
                    }
                }
                e += len;
            }
        }
        close(fd);
    }
}

// The production attribute set, including the fork attributes.
static long read_range(int from, int to) {
    char buf[BUF];
    struct attrlist q = {0};
    q.bitmapcount = ATTR_BIT_MAP_COUNT;
    q.commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE |
                   ATTR_CMN_MODTIME | ATTR_CMN_FLAGS | ATTR_CMN_FILEID | ATTR_CMN_ERROR;
    q.fileattr = ATTR_FILE_LINKCOUNT | ATTR_FILE_TOTALSIZE | ATTR_FILE_ALLOCSIZE;
    q.forkattr = ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_CLONE_REFCNT;
    long entries = 0;
    for (int i = from; i < to; i++) {
        int fd = open(dirs[i], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) continue;
        for (;;) {
            int n = getattrlistbulk(fd, &q, buf, sizeof(buf), FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED);
            if (n <= 0) break;
            entries += n;
        }
        close(fd);
    }
    return entries;
}

static void *split_worker(void *arg) {
    int index = (int)(long)arg;
    read_range(share_start[index], share_start[index + 1]);
    return NULL;
}

static double run_split(void) {
    pthread_t t[64];
    double t0 = now_ms();
    for (int i = 0; i < tcount; i++) pthread_create(&t[i], NULL, split_worker, (void *)(long)i);
    for (int i = 0; i < tcount; i++) pthread_join(t[i], NULL);
    return now_ms() - t0;
}

static double run_single(void) {
    double t0 = now_ms();
    read_range(0, ndirs);
    return now_ms() - t0;
}

static int cmp(const void *a, const void *b) {
    double x = *(const double *)a, y = *(const double *)b;
    return x < y ? -1 : x > y;
}

int main(int argc, char **argv) {
    if (argc < 2) return 64;
    collect(argv[1]);
    printf("directories %d\n", ndirs);
    for (tcount = 1; tcount <= 16; tcount *= 2) {
        for (int i = 0; i <= tcount; i++) share_start[i] = ndirs * i / tcount;
        double split[7], single[7];
        for (int r = 0; r < 7; r++) { split[r] = run_split(); single[r] = run_single(); }
        qsort(split, 7, sizeof(double), cmp);
        qsort(single, 7, sizeof(double), cmp);
        printf("threads %2d   split-share median %7.2f ms   single-thread median %7.2f ms\n",
               tcount, split[3], single[3]);
    }
    return 0;
}
