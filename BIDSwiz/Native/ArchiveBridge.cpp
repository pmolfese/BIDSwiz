//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

#include "ArchiveBridge.h"
#include <archive.h>
#include <archive_entry.h>
#include <string>
#include <fcntl.h>
#include <unistd.h>
namespace {
struct Archive { struct archive *handle = nullptr; struct archive_entry *entry = nullptr; std::string error; };
}

extern "C" void *bw_archive_open(const char *path) {
    auto result = new Archive();
    result->handle = archive_read_new();
    archive_read_support_filter_gzip(result->handle);
    archive_read_support_format_tar(result->handle);
    archive_read_support_format_zip(result->handle);
    if (archive_read_open_filename(result->handle, path, 65536) != ARCHIVE_OK) {
        archive_read_free(result->handle); delete result; return nullptr;
    }
    return result;
}
extern "C" int bw_archive_next(void *pointer) {
    auto a = static_cast<Archive *>(pointer);
    int result = archive_read_next_header(a->handle, &a->entry);
    return result == ARCHIVE_OK ? 1 : result == ARCHIVE_EOF ? 0 : -1;
}
extern "C" const char *bw_archive_name(void *pointer) {
    auto a = static_cast<Archive *>(pointer);
    const char *name = archive_entry_pathname_utf8(a->entry);
    return name ? name : archive_entry_pathname(a->entry);
}
extern "C" int64_t bw_archive_size(void *pointer) { return archive_entry_size(static_cast<Archive *>(pointer)->entry); }
extern "C" int bw_archive_kind(void *pointer) {
    auto entry = static_cast<Archive *>(pointer)->entry;
    if (archive_entry_symlink(entry) || archive_entry_hardlink(entry)) return 3;
    auto type = archive_entry_filetype(entry);
    return type == AE_IFREG ? 1 : type == AE_IFDIR ? 2 : 3;
}
extern "C" int bw_archive_copy(void *pointer, const char *destination, int64_t limit) {
    auto a = static_cast<Archive *>(pointer);
    int fd = open(destination, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd < 0) { a->error = "Cannot create archive destination (it may already exist)."; return -1; }
    char buffer[65536]; int status = 0; int64_t total = 0;
    while (true) {
        la_ssize_t count = archive_read_data(a->handle, buffer, sizeof(buffer));
        if (count == 0) break;
        if (count < 0 || total > limit - count) { a->error = "Corrupt archive or expanded-size limit exceeded."; status = -1; break; }
        total += count;
        la_ssize_t offset = 0;
        while (offset < count) {
            ssize_t written = write(fd, buffer + offset, count - offset);
            if (written <= 0) { a->error = "Cannot write extracted file."; status = -1; break; }
            offset += written;
        }
        if (status) break;
    }
    if (close(fd) != 0) status = -1;
    if (status) unlink(destination);
    return status;
}
extern "C" const char *bw_archive_error(void *pointer) {
    auto a = static_cast<Archive *>(pointer);
    if (!a->error.empty()) return a->error.c_str();
    const char *error = archive_error_string(a->handle);
    return error ? error : "Archive could not be read.";
}
extern "C" void bw_archive_close(void *pointer) {
    auto a = static_cast<Archive *>(pointer); archive_read_free(a->handle); delete a;
}
