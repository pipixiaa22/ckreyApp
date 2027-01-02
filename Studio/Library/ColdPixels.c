#include "../../ArchiveBridge.h"
#include "src/webp/encode.h"
#include "src/webp/decode.h"
#include <stdlib.h>

// Work with straight PNG samples, including RGB underneath transparent pixels.
// Never route them through a premultiplied display surface.
static int valid(int w, int h, int c, size_t n) {
    return w > 0 && h > 0 && w <= 16383 && h <= 16383 &&
           (c == 3 || c == 4) && n == (size_t)(w*c + 1)*h && n <= (64u<<20);
}

static int predict(int filter, int a, int b, int leftUp) {
    switch (filter) {
        case 0: return 0;
        case 1: return a;
        case 2: return b;
        case 3: return (a + b) / 2;
        default: {
            int p = a + b - leftUp;
            int x = abs(p - a), y = abs(p - b), z = abs(p - leftUp);
            return x <= y && x <= z ? a : y <= z ? b : leftUp;
        }
    }
}

static int scanlines(uint8_t *pixels, const uint8_t *input, uint8_t *output, int w, int h, int c,
                     const uint8_t *filters, uint8_t *saved) {
    const int stride = w*c;
    for (int y = 0; y < h; y++) {
        const int start = y*(stride+1);
        const int f = input ? input[start] : filters[y];
        if (f > 4) return 0;
        if (input) saved[y] = f; else output[start] = f;
        uint8_t *row = pixels + y*stride;
        for (int i = 0; i < stride; i++) {
            int v = predict(f, i >= c ? row[i-c] : 0, y ? row[i-stride] : 0,
                            y && i >= c ? row[i-stride-c] : 0);
            if (input) row[i] = (uint8_t)(input[start+1+i] + v);
            else output[start+1+i] = (uint8_t)(row[i] - v);
        }
    }
    return 1;
}

size_t studio_pack_rows(const uint8_t *rows, size_t length, int w, int h, int c,
                        uint8_t *filters, uint8_t **result) {
    if (!valid(w,h,c,length)) return 0;
    WebPConfig config;
    WebPPicture image;
    if (!WebPConfigInit(&config) || !WebPConfigLosslessPreset(&config, 5) || !WebPPictureInit(&image)) return 0;
    config.exact = 1;
    image.use_argb = 1;
    image.width = w;
    image.height = h;
    uint8_t *pixels = malloc((size_t)w*h*c);
    if (!pixels) return 0;
    int ok = scanlines(pixels, rows, NULL, w,h,c,NULL,filters) &&
        (c == 4 ? WebPPictureImportRGBA(&image,pixels,w*c) : WebPPictureImportRGB(&image,pixels,w*c));
    free(pixels);
    WebPMemoryWriter writer;
    WebPMemoryWriterInit(&writer);
    image.writer = WebPMemoryWrite;
    image.custom_ptr = &writer;
    ok = ok && WebPEncode(&config, &image);
    WebPPictureFree(&image);
    if (!ok) { WebPMemoryWriterClear(&writer); return 0; }
    *result = writer.mem;
    return writer.size;
}

int studio_unpack_rows(const uint8_t *encoded, size_t size, int w, int h, int c,
                       const uint8_t *filters, uint8_t *rows, size_t length) {
    WebPBitstreamFeatures info;
    if (!valid(w,h,c,length) || WebPGetFeatures(encoded,size,&info) != VP8_STATUS_OK ||
        info.width != w || info.height != h || info.format != 2 || info.has_animation) return 0;
    size_t count = (size_t)w*h*c;
    uint8_t *pixels = malloc(count);
    if (!pixels) return 0;
    int ok = (c == 4 ? WebPDecodeRGBAInto(encoded,size,pixels,count,w*c)
                     : WebPDecodeRGBInto(encoded,size,pixels,count,w*c)) != NULL;
    if (ok) ok = scanlines(pixels, NULL, rows, w,h,c,filters,NULL);
    free(pixels);
    return ok;
}

void studio_free_webp(void *p) { WebPFree(p); }
