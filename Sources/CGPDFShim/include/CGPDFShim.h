#ifndef CGPDFSHIM_H
#define CGPDFSHIM_H

#include <CoreGraphics/CGPDFPage.h>

// The macOS 26 SDK's CoreGraphics Swift module no longer exposes the content-stream scanner API
// (CGPDFScanner and the dictionary accessors), although the C API is still public. This shim runs
// the scan in C and hands Swift plain data: no callbacks, no CFTypes across the boundary.

#ifdef __cplusplus
extern "C" {
#endif

/// An image XObject draw: where the unit square landed under the CTM (unrotated user space) and
/// the stream's bytes, copied into the scan's shared blob.
typedef struct {
    double x, y, width, height;
    int pixel_width, pixel_height;
    /// Non-zero when the stream is DCTDecode data with no SMask, Mask, Decode array or ImageMask
    /// flag: those exact bytes can be written out as a .jpg with nothing lost.
    int jpeg_passthrough;
    long data_offset, data_length;
} NokrenImagePlacement;

/// The bounding box of one painted path or shading, in unrotated user space.
typedef struct {
    double x, y, width, height;
} NokrenVectorBox;

typedef struct {
    NokrenImagePlacement *images;
    int image_count;
    NokrenVectorBox *boxes;
    int box_count;
    /// Concatenated image stream bytes; placements index into it.
    unsigned char *blob;
    long blob_length;
    /// Non-zero when the page hit a scan budget (form calls, image draws, vector boxes): the counts
    /// above are a prefix of what the page draws.
    int truncated;
} NokrenPageScan;

/// Scans one page's content stream: image XObject draws and vector painting bounds. The graphics
/// state (q/Q/cm) is tracked so placements come out in page coordinates. Zeroes `out_scan` and
/// returns on any failure; a page with no images and no drawings yields zero counts.
void nokren_scan_pdf_page(CGPDFPageRef page, NokrenPageScan *out_scan);

/// Releases everything `nokren_scan_pdf_page` allocated. Safe on a zeroed scan.
void nokren_scan_free(NokrenPageScan *scan);

#ifdef __cplusplus
}
#endif

#endif /* CGPDFSHIM_H */
