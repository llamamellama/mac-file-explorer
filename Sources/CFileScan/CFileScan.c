#include "CFileScan.h"

#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/vnode.h>
#include <unistd.h>

#define CFS_ATTR_BUF_SIZE (256 * 1024)

void cfs_listing_init(cfs_listing *l) {
    memset(l, 0, sizeof(*l));
}

void cfs_listing_free(cfs_listing *l) {
    free(l->entries);
    free(l->names);
    free(l->attr_buf);
    memset(l, 0, sizeof(*l));
}

static int cfs_reserve(cfs_listing *l, size_t name_bytes) {
    if (l->count == l->capacity) {
        size_t cap = l->capacity ? l->capacity * 2 : 256;
        cfs_entry *e = realloc(l->entries, cap * sizeof(cfs_entry));
        if (!e) return ENOMEM;
        l->entries = e;
        l->capacity = cap;
    }
    if (l->names_len + name_bytes > l->names_capacity) {
        size_t cap = l->names_capacity ? l->names_capacity * 2 : 8192;
        while (cap < l->names_len + name_bytes) cap *= 2;
        char *n = realloc(l->names, cap);
        if (!n) return ENOMEM;
        l->names = n;
        l->names_capacity = cap;
    }
    return 0;
}

/* Opens a folder by absolute path without following a symlink in any part of
   the path, so swapping a folder for a link can't redirect a listing. A path
   longer than PATH_MAX is opened one folder at a time. */
static int open_dir_nofollow(const char *path) {
    /* O_NOFOLLOW_ANY also refuses a link as the last part; it can't be combined with O_NOFOLLOW. */
    int fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
    if (fd >= 0 || errno != ENAMETOOLONG || path[0] != '/') return fd;
    fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    const char *p = path;
    char comp[1024];
    while (fd >= 0) {
        while (*p == '/') p++;
        if (!*p) return fd;
        const char *end = strchr(p, '/');
        size_t n = end ? (size_t)(end - p) : strlen(p);
        if (n >= sizeof comp) { close(fd); errno = ENAMETOOLONG; return -1; }
        memcpy(comp, p, n);
        comp[n] = 0;
        if ((n == 1 && comp[0] == '.') || (n == 2 && comp[0] == '.' && comp[1] == '.')) {
            close(fd);
            errno = EINVAL;
            return -1;
        }
        int next = openat(fd, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        int err = errno;
        close(fd);
        if (next < 0) { errno = err; return -1; }
        fd = next;
        p += n;
    }
    return fd;
}

int cfs_list_dir(const char *path, cfs_listing *l) {
    l->count = 0;
    l->names_len = 0;
    if (!l->attr_buf) {
        l->attr_buf = malloc(CFS_ATTR_BUF_SIZE);
        if (!l->attr_buf) return ENOMEM;
        l->attr_buf_size = CFS_ATTR_BUF_SIZE;
    }

    int fd = open_dir_nofollow(path);
    if (fd < 0) return errno;

    struct attrlist al;
    memset(&al, 0, sizeof(al));
    al.bitmapcount = ATTR_BIT_MAP_COUNT;
    al.commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME | ATTR_CMN_ERROR |
                    ATTR_CMN_OBJTYPE | ATTR_CMN_CRTIME | ATTR_CMN_MODTIME | ATTR_CMN_FLAGS;
    al.dirattr = ATTR_DIR_MOUNTSTATUS;
    al.fileattr = ATTR_FILE_DATALENGTH;

    int result = 0;
    for (;;) {
        int n = getattrlistbulk(fd, &al, l->attr_buf, l->attr_buf_size, 0);
        if (n < 0) {
            result = errno;
            break;
        }
        if (n == 0) break;

        char *cur = l->attr_buf;
        for (int i = 0; i < n; i++) {
            char *entry_start = cur;
            uint32_t entry_len;
            memcpy(&entry_len, cur, sizeof(entry_len));
            char *p = cur + sizeof(uint32_t);
            cur = entry_start + entry_len;

            attribute_set_t returned;
            memcpy(&returned, p, sizeof(returned));
            p += sizeof(returned);

            uint32_t err = 0;
            if (returned.commonattr & ATTR_CMN_ERROR) {
                memcpy(&err, p, sizeof(err));
                p += sizeof(err);
            }

            const char *name = NULL;
            uint32_t name_len = 0;
            if (returned.commonattr & ATTR_CMN_NAME) {
                attrreference_t ref;
                memcpy(&ref, p, sizeof(ref));
                name = p + ref.attr_dataoffset;
                name_len = ref.attr_length;  // includes the NUL
                p += sizeof(attrreference_t);
            }

            uint32_t objtype = VNON;
            if (returned.commonattr & ATTR_CMN_OBJTYPE) {
                memcpy(&objtype, p, sizeof(objtype));
                p += sizeof(uint32_t);
            }

            // Attributes come back in bit order: creation before modification.
            struct timespec crtime = {0, 0};
            if (returned.commonattr & ATTR_CMN_CRTIME) {
                memcpy(&crtime, p, sizeof(crtime));
                p += sizeof(struct timespec);
            }

            struct timespec mtime = {0, 0};
            if (returned.commonattr & ATTR_CMN_MODTIME) {
                memcpy(&mtime, p, sizeof(mtime));
                p += sizeof(struct timespec);
            }

            uint32_t bsd_flags = 0;
            if (returned.commonattr & ATTR_CMN_FLAGS) {
                memcpy(&bsd_flags, p, sizeof(bsd_flags));
                p += sizeof(uint32_t);
            }

            uint32_t mount_status = 0;
            if (returned.dirattr & ATTR_DIR_MOUNTSTATUS) {
                memcpy(&mount_status, p, sizeof(mount_status));
                p += sizeof(uint32_t);
            }

            off_t data_len = 0;
            if (returned.fileattr & ATTR_FILE_DATALENGTH) {
                memcpy(&data_len, p, sizeof(data_len));
                p += sizeof(off_t);
            }

            if (!name || name_len <= 1) continue;
            size_t len = strnlen(name, name_len);
            if (len == 0 || len > 0xFFFF) continue;

            if (cfs_reserve(l, len + 1) != 0) {
                result = ENOMEM;
                goto done;
            }

            cfs_entry *e = &l->entries[l->count++];
            e->name_off = (uint32_t)l->names_len;
            e->name_len = (uint16_t)len;
            memcpy(l->names + l->names_len, name, len);
            l->names[l->names_len + len] = 0;
            l->names_len += len + 1;

            switch (objtype) {
                case VREG: e->type = CFS_TYPE_FILE; break;
                case VDIR: e->type = CFS_TYPE_DIR; break;
                case VLNK: e->type = CFS_TYPE_SYMLINK; break;
                default: e->type = CFS_TYPE_OTHER; break;
            }
            e->flags = 0;
            if ((bsd_flags & UF_HIDDEN) || name[0] == '.') e->flags |= CFS_FLAG_HIDDEN;
            if (e->type == CFS_TYPE_DIR && (mount_status & DIR_MNTSTATUS_MNTPOINT))
                e->flags |= CFS_FLAG_MOUNTPOINT;
            e->size = (e->type == CFS_TYPE_FILE && data_len > 0) ? (uint64_t)data_len : 0;
            e->mtime = (int64_t)mtime.tv_sec;
            e->crtime = (int64_t)crtime.tv_sec;
            (void)err;
        }
    }

done:
    close(fd);
    return result;
}

int cfs_has_full_disk_access(void) {
    int fd = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY | O_CLOEXEC);
    if (fd >= 0) {
        close(fd);
        return 1;
    }
    return 0;
}

void cfs_set_thread_skip_dataless(int skip) {
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
                   skip ? IOPOL_MATERIALIZE_DATALESS_FILES_OFF : IOPOL_MATERIALIZE_DATALESS_FILES_DEFAULT);
}
