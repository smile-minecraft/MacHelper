// Interleaved probe: which getattrlistbulk attribute groups actually cost time?
//
// Same directory walk, different attribute requests, executed round-robin (A B C A B C ...) so
// a busy machine shifts every mode equally. Reports the median of each mode.
//
//   cc -O2 -o /tmp/attr-modes attr-modes.c && ./tmp/attr-modes <tree> [rounds]
#define _DARWIN_C_SOURCE
#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define MAXDIRS 20000
#define BUF (128 * 1024)

static char (*dirs)[1024];
static int ndirs;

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
                            char *dst = dirs[ndirs++];
                            snprintf(dst, 1024, "%s/%.*s", dirs[i], (int)nl, rs + ref.attr_dataoffset);
                        }
                    }
                }
                e += len;
            }
        }
        close(fd);
    }
}

typedef struct {
    const char *name;
    uint32_t fileattr;
    uint32_t forkattr;
} Mode;

static long scan(const Mode *m) {
    char buf[BUF];
    struct attrlist q = {0};
    q.bitmapcount = ATTR_BIT_MAP_COUNT;
    q.commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE |
                   ATTR_CMN_MODTIME | ATTR_CMN_FLAGS | ATTR_CMN_FILEID | ATTR_CMN_ERROR;
    q.fileattr = m->fileattr;
    q.forkattr = m->forkattr;
    int opts = FSOPT_NOFOLLOW | (m->forkattr ? FSOPT_ATTR_CMN_EXTENDED : 0);
    long entries = 0;
    for (int i = 0; i < ndirs; i++) {
        int fd = open(dirs[i], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) continue;
        for (;;) {
            int n = getattrlistbulk(fd, &q, buf, sizeof(buf), opts);
            if (n <= 0) break;
            entries += n;
        }
        close(fd);
    }
    return entries;
}

static int cmp(const void *a, const void *b) {
    double x = *(const double *)a, y = *(const double *)b;
    return x < y ? -1 : x > y;
}

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: attr-modes <tree> [rounds]\n"); return 64; }
    int rounds = argc > 2 ? atoi(argv[2]) : 15;
    collect(argv[1]);
    printf("directories %d\n", ndirs);

    Mode modes[] = {
        {"common+file", ATTR_FILE_LINKCOUNT | ATTR_FILE_TOTALSIZE | ATTR_FILE_ALLOCSIZE, 0},
        {"  +PRIVATESIZE", ATTR_FILE_LINKCOUNT | ATTR_FILE_TOTALSIZE | ATTR_FILE_ALLOCSIZE, ATTR_CMNEXT_PRIVATESIZE},
        {"  +CLONEID", ATTR_FILE_LINKCOUNT | ATTR_FILE_TOTALSIZE | ATTR_FILE_ALLOCSIZE, ATTR_CMNEXT_CLONEID},
        {"  +CLONE_REFCNT", ATTR_FILE_LINKCOUNT | ATTR_FILE_TOTALSIZE | ATTR_FILE_ALLOCSIZE, ATTR_CMNEXT_CLONE_REFCNT},
        {"  +ID+REFCNT", ATTR_FILE_LINKCOUNT | ATTR_FILE_TOTALSIZE | ATTR_FILE_ALLOCSIZE, ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_CLONE_REFCNT},
        {"  +all three", ATTR_FILE_LINKCOUNT | ATTR_FILE_TOTALSIZE | ATTR_FILE_ALLOCSIZE, ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_CLONE_REFCNT},
    };
    int nmodes = sizeof(modes) / sizeof(modes[0]);
    double *samples = calloc(nmodes, sizeof(double) * rounds);
    long entries = 0;
    for (int r = 0; r < rounds; r++) {
        for (int m = 0; m < nmodes; m++) {
            double t = now_ms();
            entries = scan(&modes[m]);
            samples[m * rounds + r] = now_ms() - t;
        }
    }
    for (int m = 0; m < nmodes; m++) {
        qsort(samples + m * rounds, rounds, sizeof(double), cmp);
        printf("%-16s median %7.2f ms   min %7.2f   max %7.2f\n", modes[m].name,
               samples[m * rounds + rounds / 2], samples[m * rounds], samples[m * rounds + rounds - 1]);
    }
    printf("entries %ld\n", entries);
    return 0;
}
