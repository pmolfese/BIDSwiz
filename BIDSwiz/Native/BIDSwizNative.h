//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

#ifndef BIDSWIZ_NATIVE_H
#define BIDSWIZ_NATIVE_H
#include <stddef.h>
#include <stdint.h>
#include <zlib.h>
#ifdef __cplusplus
extern "C" {
#endif
/* Archive iteration exposes metadata; Swift owns path validation and decisions. */
void *bw_archive_open(const char *path);
int bw_archive_next(void *reader);
const char *bw_archive_name(void *reader);
int64_t bw_archive_size(void *reader);
int bw_archive_kind(void *reader); /* 1 regular, 2 directory, 3 unsafe/special */
int bw_archive_copy(void *reader, const char *destination, int64_t limit);
const char *bw_archive_error(void *reader);
void bw_archive_close(void *reader);
#ifdef __cplusplus
}
#endif
#endif
