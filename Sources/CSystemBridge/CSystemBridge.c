// getattrlistbulk buffer decoding. This is the only code in CSystemBridge: walking a packed,
// variable-length attribute buffer is far clearer in C than with Swift raw pointers.
// See getattrlistbulk(2) for the layout rules followed below.

#include "CSystemBridge.h"
#include <sys/attr.h>
#include <sys/vnode.h>
#include <stdbool.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>

#define MH_BULK_BUFFER (128 * 1024)

// Smallest entry that fits the bulk request below: the 4-byte length, the returned-attribute set,
// one name reference plus a one-character name with its terminator, and the fixed attributes such
// an entry always carries. Rounded down on purpose: with the buffer capped at capacity times this,
// the kernel can never pack more entries into it than `capacity`, so nothing has to be dropped.
#define MH_MIN_ENTRY_BYTES 32

// Copies n bytes from *cursor to dst, then advances. False when the read would leave `end`.
static inline bool take(void *dst, const char **cursor, const char *end, size_t n) {
    if (n > (size_t)(end - *cursor)) return false;
    memcpy(dst, *cursor, n);
    *cursor += n;
    return true;
}

// A negative off_t would turn into a huge unsigned size; report it as "nothing".
static inline uint64_t mh_size(off_t v) { return v < 0 ? 0 : (uint64_t)v; }

int mh_read_dir_entries(int dirfd, MHDirEntry *out, int capacity) {
    if (capacity <= 0) return 0;

    struct attrlist req = {0};
    req.bitmapcount = ATTR_BIT_MAP_COUNT;
    // ATTR_CMNEXT_PRIVATESIZE is left out on purpose: on APFS, asking getattrlistbulk for it
    // roughly doubles the time to list a directory, and only a file whose blocks are shared
    // with another file needs it. The clone identity stays in: it costs a few percent, and it
    // is what says whether a file needs the per-file query at all (mh_read_clone_info).
    req.commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE |
                     ATTR_CMN_MODTIME | ATTR_CMN_FLAGS | ATTR_CMN_FILEID | ATTR_CMN_ERROR;
    req.fileattr = ATTR_FILE_LINKCOUNT | ATTR_FILE_TOTALSIZE | ATTR_FILE_ALLOCSIZE;
    req.forkattr = ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_CLONE_REFCNT;

    // Without FSOPT_PACK_INVAL_ATTRS only valid attributes are packed, and the returned set says
    // which, so every field below is gated on it.
    static _Thread_local _Alignas(8) char buffer[MH_BULK_BUFFER];
    size_t bufsize = (size_t)capacity * MH_MIN_ENTRY_BYTES;
    if (bufsize > MH_BULK_BUFFER) bufsize = MH_BULK_BUFFER;

    int count = getattrlistbulk(dirfd, &req, buffer, bufsize,
                                FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED);
    if (count <= 0) return count;
    // The caller has room for `capacity` entries. Dropping the rest would silently lose files
    // the kernel has already stepped over, so refuse the batch instead and let it be an error.
    if (count > capacity) {
        errno = EOVERFLOW;
        return -1;
    }

    const char *bufEnd = buffer + bufsize;
    const char *entry = buffer;
    int written = 0;
    for (int i = 0; i < count; i++) {
        uint32_t length;
        if (entry + sizeof(length) > bufEnd) goto bad_entry;
        memcpy(&length, entry, sizeof(length));
        if (length < sizeof(uint32_t) || entry + length > bufEnd) goto bad_entry;
        const char *entryEnd = entry + length;
        const char *cur = entry + sizeof(uint32_t);

        MHDirEntry *e = &out[written];
        memset(e, 0, sizeof(*e));

        attribute_set_t returned;
        if (!take(&returned, &cur, entryEnd, sizeof(returned))) goto bad_entry;

        // ATTR_CMN_ERROR comes right after the returned-attributes set.
        if (returned.commonattr & ATTR_CMN_ERROR) {
            if (!take(&e->error, &cur, entryEnd, sizeof(uint32_t))) goto bad_entry;
        }

        if (returned.commonattr & ATTR_CMN_NAME) {
            const char *refStart = cur;
            attrreference_t ref;
            if (!take(&ref, &cur, entryEnd, sizeof(ref))) goto bad_entry;
            // The name itself has to sit inside this entry too.
            if (ref.attr_dataoffset < 0) goto bad_entry;
            if ((size_t)(entryEnd - refStart) < (size_t)ref.attr_dataoffset) goto bad_entry;
            const char *name = refStart + ref.attr_dataoffset;
            if (ref.attr_length == 0 || (size_t)(entryEnd - name) < (size_t)ref.attr_length) goto bad_entry;
            size_t n = ref.attr_length - 1; // includes NUL
            // A name that does not fit must never be truncated into a damaged path:
            // fail the batch so the scanner records this directory as unreadable.
            if (n >= sizeof(e->name)) { errno = ENAMETOOLONG; return -1; }
            memcpy(e->name, name, n);
            e->name[n] = 0;
        }
        if (returned.commonattr & ATTR_CMN_DEVID) {
            if (!take(&e->devID, &cur, entryEnd, sizeof(dev_t))) goto bad_entry;
        }
        if (returned.commonattr & ATTR_CMN_OBJTYPE) {
            if (!take(&e->objType, &cur, entryEnd, sizeof(fsobj_type_t))) goto bad_entry;
        }
        if (returned.commonattr & ATTR_CMN_MODTIME) {
            struct timespec ts;
            if (!take(&ts, &cur, entryEnd, sizeof(ts))) goto bad_entry;
            e->modTime = ts.tv_sec;
        }
        if (returned.commonattr & ATTR_CMN_FLAGS) {
            if (!take(&e->flags, &cur, entryEnd, sizeof(uint32_t))) goto bad_entry;
        }
        if (returned.commonattr & ATTR_CMN_FILEID) {
            if (!take(&e->fileID, &cur, entryEnd, sizeof(uint64_t))) goto bad_entry;
        }

        if (returned.fileattr & ATTR_FILE_LINKCOUNT) {
            if (!take(&e->linkCount, &cur, entryEnd, sizeof(uint32_t))) goto bad_entry;
            e->hasFileAttrs = 1;
        }
        if (returned.fileattr & ATTR_FILE_TOTALSIZE) {
            off_t v;
            if (!take(&v, &cur, entryEnd, sizeof(v))) goto bad_entry;
            e->logicalSize = mh_size(v);
        }
        if (returned.fileattr & ATTR_FILE_ALLOCSIZE) {
            off_t v;
            if (!take(&v, &cur, entryEnd, sizeof(v))) goto bad_entry;
            e->allocSize = mh_size(v);
        }

        if (returned.forkattr & ATTR_CMNEXT_PRIVATESIZE) {
            off_t v;
            if (!take(&v, &cur, entryEnd, sizeof(v))) goto bad_entry;
            e->privateSize = mh_size(v);
        }
        if (returned.forkattr & ATTR_CMNEXT_CLONEID) {
            if (!take(&e->cloneID, &cur, entryEnd, sizeof(uint64_t))) goto bad_entry;
        }
        if (returned.forkattr & ATTR_CMNEXT_CLONE_REFCNT) {
            if (!take(&e->cloneRefCount, &cur, entryEnd, sizeof(uint32_t))) goto bad_entry;
        }

        // Skip "." / ".." should they ever appear.
        if (!(e->name[0] == '.' && (e->name[1] == 0 || (e->name[1] == '.' && e->name[2] == 0)))) written++;
        entry += length;
    }
    return written;

bad_entry:
    errno = EBADMSG;
    return -1;
}

int mh_read_clone_info(int dirfd, const char *name, uint64_t *privateSize, uint64_t *cloneID, uint32_t *cloneRefCount) {
    if (name == NULL || privateSize == NULL || cloneID == NULL || cloneRefCount == NULL) {
        errno = EINVAL;
        return -1;
    }
    *privateSize = 0;
    *cloneID = 0;
    *cloneRefCount = 0;

    struct attrlist req = {0};
    req.bitmapcount = ATTR_BIT_MAP_COUNT;
    req.commonattr = ATTR_CMN_RETURNED_ATTRS;
    req.forkattr = ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_CLONE_REFCNT;

    // u_int32_t total length, then the attributes in request order, each 4-byte aligned.
    // getattrlistat resolves `name` against the directory already open, so no path is built.
    // Aligned so the 8-byte attributes can be read without a misaligned copy on any target.
    _Alignas(8) char buffer[128];
    if (getattrlistat(dirfd, name, &req, buffer, sizeof(buffer), FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED) != 0) {
        return -1;
    }
    uint32_t totalLen;
    memcpy(&totalLen, buffer, sizeof(totalLen));
    if (sizeof(uint32_t) + sizeof(attribute_set_t) > totalLen || totalLen > sizeof(buffer)) {
        errno = EBADMSG;
        return -1;
    }
    const char *cur = buffer + sizeof(uint32_t);
    const char *entryEnd = buffer + totalLen;
    attribute_set_t returned;
    if (!take(&returned, &cur, entryEnd, sizeof(returned))) {
        errno = EBADMSG;
        return -1;
    }
    // A volume that does not track clones reports nothing here; the caller treats zeros as
    // "no clone information", the same as before.
    if (returned.forkattr & ATTR_CMNEXT_PRIVATESIZE) {
        off_t v;
        if (!take(&v, &cur, entryEnd, sizeof(v))) { errno = EBADMSG; return -1; }
        *privateSize = mh_size(v);
    }
    if (returned.forkattr & ATTR_CMNEXT_CLONEID) {
        if (!take(cloneID, &cur, entryEnd, sizeof(uint64_t))) { errno = EBADMSG; return -1; }
    }
    if (returned.forkattr & ATTR_CMNEXT_CLONE_REFCNT) {
        if (!take(cloneRefCount, &cur, entryEnd, sizeof(uint32_t))) { errno = EBADMSG; return -1; }
    }
    return 0;
}
