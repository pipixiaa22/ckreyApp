// macOS ships libarchive in the SDK without its public C headers.
// Only the ZIP streaming API is used. Never extract paths from an archive.
#include <sys/types.h>
#include <stdint.h>
struct archive;
struct archive_entry;
struct archive *archive_read_new(void);
int archive_read_support_format_zip(struct archive *);
int archive_read_open_filename(struct archive *, const char *, size_t);
int archive_read_next_header(struct archive *, struct archive_entry **);
ssize_t archive_read_data(struct archive *, void *, size_t);
int archive_read_free(struct archive *);
const char *archive_entry_pathname(struct archive_entry *);
int64_t archive_entry_size(struct archive_entry *);
int archive_entry_is_encrypted(struct archive_entry *);
struct archive *archive_write_new(void);
int archive_write_set_format_zip(struct archive *);
int archive_write_set_options(struct archive *, const char *);
int archive_write_open_filename(struct archive *, const char *);
struct archive_entry *archive_entry_new(void);
void archive_entry_set_pathname(struct archive_entry *, const char *);
void archive_entry_set_size(struct archive_entry *, int64_t);
void archive_entry_set_filetype(struct archive_entry *, unsigned int);
void archive_entry_set_perm(struct archive_entry *, mode_t);
void archive_entry_free(struct archive_entry *);
int archive_write_header(struct archive *, struct archive_entry *);
ssize_t archive_write_data(struct archive *, const void *, size_t);
int archive_write_close(struct archive *);
int archive_write_free(struct archive *);

#include <zlib.h>
// MGC v1 stores PNG scanline filters separately from the lossless WebP pixels.
size_t studio_pack_rows(const uint8_t *rows, size_t length, int width, int height, int channels,
                        uint8_t *filters, uint8_t **result);
int studio_unpack_rows(const uint8_t *encoded, size_t size, int width, int height, int channels,
                       const uint8_t *filters, uint8_t *rows, size_t length);
void studio_free_webp(void *p);
