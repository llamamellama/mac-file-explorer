#ifndef CFILESCAN_H
#define CFILESCAN_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Object types returned by the scanner.
enum {
    CFS_TYPE_OTHER = 0,
    CFS_TYPE_FILE = 1,
    CFS_TYPE_DIR = 2,
    CFS_TYPE_SYMLINK = 3,
};

/// Flags returned by the scanner.
enum {
    CFS_FLAG_HIDDEN = 1 << 0,      // UF_HIDDEN set or name starts with "."
    CFS_FLAG_MOUNTPOINT = 1 << 1,  // a directory that is the root of another volume
};

typedef struct {
    uint32_t name_off;  // offset of the name in cfs_listing.names (NUL-terminated)
    uint16_t name_len;  // length in bytes, without the NUL
    uint8_t type;       // CFS_TYPE_*
    uint8_t flags;      // CFS_FLAG_*
    uint64_t size;      // logical size of the data fork (files only)
    int64_t mtime;      // modification time, seconds since 1970
    int64_t crtime;     // creation time, seconds since 1970
} cfs_entry;

/// A reusable buffer for the contents of one directory.
typedef struct {
    cfs_entry *entries;
    size_t count;
    size_t capacity;
    char *names;
    size_t names_len;
    size_t names_capacity;
    char *attr_buf;      // scratch buffer for getattrlistbulk
    size_t attr_buf_size;
} cfs_listing;

void cfs_listing_init(cfs_listing *listing);
void cfs_listing_free(cfs_listing *listing);

/// Lists one directory (not recursive). Replaces the listing's contents.
/// Does not follow a symbolic link at `path`.
/// Returns 0 on success or an errno value.
int cfs_list_dir(const char *path, cfs_listing *listing);

/// Stops this thread from downloading cloud ("dataless") folders and files
/// when it lists them. Listing such a folder then fails instead of blocking.
/// Pass 1 to disable materialization, 0 to restore the default.
void cfs_set_thread_skip_dataless(int skip);

/// Returns 1 if the process can read a file that only Full Disk Access unlocks.
int cfs_has_full_disk_access(void);

#ifdef __cplusplus
}
#endif

#endif
