#ifndef CGPDFSHIM_H
#define CGPDFSHIM_H

#include <CoreGraphics/CGPDFPage.h>

// The macOS 26 SDK no longer exposes CGPDFScanner to Swift, though the C API is public: the scan runs here and
// returns plain data.

#ifdef __cplusplus
extern "C" {
#endif

/// Where the unit square landed under the CTM (unrotated user space), and the stream's bytes in the shared blob.
typedef struct {
    double x, y, width, height;
    int pixel_width, pixel_height;
    /// Non-zero when the stream is DCTDecode data with no SMask, Mask, Decode array or ImageMask
    /// flag: those exact bytes can be written out as a .jpg with nothing lost.
    int jpeg_passthrough;
    long data_offset, data_length;
} NokrenImagePlacement;

typedef struct {
    double x, y, width, height;
} NokrenVectorBox;

typedef struct {
    NokrenImagePlacement *images;
    int image_count;
    NokrenVectorBox *boxes;
    int box_count;
    unsigned char *blob;
    long blob_length;
    /// Non-zero when the page hit a scan budget: the counts above are a prefix of what it draws.
    int truncated;
} NokrenPageScan;

/// Zeroes `out_scan` and returns on any failure.
void nokren_scan_pdf_page(CGPDFPageRef page, NokrenPageScan *out_scan);

/// Safe on a zeroed scan.
void nokren_scan_free(NokrenPageScan *scan);

#ifdef __cplusplus
}
#endif

#endif /* CGPDFSHIM_H */
