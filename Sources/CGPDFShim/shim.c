#include "CGPDFShim.h"

#include <CoreGraphics/CGPDFArray.h>
#include <CoreGraphics/CGPDFContentStream.h>
#include <CoreGraphics/CGPDFDictionary.h>
#include <CoreGraphics/CGPDFObject.h>
#include <CoreGraphics/CGPDFOperatorTable.h>
#include <CoreGraphics/CGPDFScanner.h>
#include <CoreGraphics/CGPDFStream.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdlib.h>
#include <string.h>

// Per-page budgets. Forms may draw other forms many times over, so depth alone doesn't bound the
// work: a form drawing its child twice per level is 2^16 scans at depth 16.
enum {
    kMaxFormDepth = 16,
    kMaxFormCalls = 2048,
    kMaxImageDraws = 2048,
    kMaxBoxes = 100000,
    /// Calls of any one form: a big form drawn over and over is re-parsed every time.
    kMaxCallsPerForm = 32,
    kMaxDistinctForms = 256,
    kMaxFailedImages = 64,
};
/// Image bytes copied per page (each distinct stream once): a decompression bomb stops here.
static const long kMaxBlobBytes = 256L * 1024 * 1024;

// Collects the scan results shared by a page's whole stream tree (page stream + nested form
// XObjects). Owned by a single page scan on one thread.
typedef struct {
    NokrenImagePlacement *images;
    /// The image stream behind each placement: a stream drawn again reuses its bytes in the blob.
    CGPDFStreamRef *image_streams;
    int image_count, image_capacity;
    NokrenVectorBox *boxes;
    int box_count, box_capacity;
    unsigned char *blob;
    long blob_length, blob_capacity;
    int form_calls;
    /// Forms currently being scanned, outermost first: a form drawing itself is skipped.
    CGPDFStreamRef form_chain[kMaxFormDepth + 1];
    int form_chain_length;
    CGPDFStreamRef forms_seen[kMaxDistinctForms];
    int form_seen_calls[kMaxDistinctForms];
    int forms_seen_count;
    /// Image streams that couldn't be read: not decoded again on the next draw.
    CGPDFStreamRef failed_images[kMaxFailedImages];
    int failed_image_count;
    int truncated;
} ScanOutput;

// One content stream (page or form) with its own graphics state, contributing to shared output.
typedef struct {
    ScanOutput *out;
    CGPDFContentStreamRef stream;
    CGAffineTransform ctm[128];
    int depth;
    /// Remaining form nesting; forms deeper than this are not followed.
    int form_depth;
    CGPoint *points;
    int point_count, point_capacity;
} ScanState;

static CGAffineTransform current_ctm(const ScanState *s) {
    return s->depth > 0 ? s->ctm[s->depth - 1] : CGAffineTransformIdentity;
}

static void push_ctm(ScanState *s) {
    if (s->depth < 128) {
        s->ctm[s->depth] = current_ctm(s);
        s->depth++;
    }
}

static void pop_ctm(ScanState *s) {
    if (s->depth > 1) s->depth--;
}

static NokrenImagePlacement *next_image(ScanOutput *out, CGPDFStreamRef stream) {
    if (out->image_count >= kMaxImageDraws) {
        out->truncated = 1;
        return NULL;
    }
    if (out->image_count == out->image_capacity) {
        int capacity = out->image_capacity ? out->image_capacity * 2 : 8;
        NokrenImagePlacement *grown = realloc(out->images, sizeof(NokrenImagePlacement) * capacity);
        if (!grown) return NULL;
        out->images = grown;
        CGPDFStreamRef *streams = realloc(out->image_streams, sizeof(CGPDFStreamRef) * capacity);
        if (!streams) return NULL;
        out->image_streams = streams;
        out->image_capacity = capacity;
    }
    memset(&out->images[out->image_count], 0, sizeof(NokrenImagePlacement));
    out->image_streams[out->image_count] = stream;
    return &out->images[out->image_count++];
}

static NokrenVectorBox *next_box(ScanOutput *out) {
    if (out->box_count >= kMaxBoxes) {
        out->truncated = 1;
        return NULL;
    }
    if (out->box_count == out->box_capacity) {
        int capacity = out->box_capacity ? out->box_capacity * 2 : 16;
        NokrenVectorBox *grown = realloc(out->boxes, sizeof(NokrenVectorBox) * capacity);
        if (!grown) return NULL;
        out->boxes = grown;
        out->box_capacity = capacity;
    }
    memset(&out->boxes[out->box_count], 0, sizeof(NokrenVectorBox));
    return &out->boxes[out->box_count++];
}

/// Copies stream bytes into the shared blob and returns the offset.
static long append_blob(ScanOutput *out, const void *bytes, long length) {
    if (out->blob_length + length > kMaxBlobBytes) {
        out->truncated = 1;
        return -1;
    }
    if (out->blob_length + length > out->blob_capacity) {
        long capacity = out->blob_capacity ? out->blob_capacity : 4096;
        while (capacity < out->blob_length + length) capacity *= 2;
        unsigned char *grown = realloc(out->blob, capacity);
        if (!grown) return -1;
        out->blob = grown;
        out->blob_capacity = capacity;
    }
    memcpy(out->blob + out->blob_length, bytes, length);
    long offset = out->blob_length;
    out->blob_length += length;
    return offset;
}

static void add_path_point(ScanState *s, double x, double y) {
    if (s->point_count == s->point_capacity) {
        int capacity = s->point_capacity ? s->point_capacity * 2 : 64;
        CGPoint *grown = realloc(s->points, sizeof(CGPoint) * capacity);
        if (!grown) return;
        s->points = grown;
        s->point_capacity = capacity;
    }
    s->points[s->point_count++] = CGPointMake(x, y);
}

static void op_push(CGPDFScannerRef scanner, void *info) { push_ctm(info); }
static void op_pop(CGPDFScannerRef scanner, void *info) { pop_ctm(info); }

static void place_unit_square(const ScanState *s, NokrenImagePlacement *placement);

/// Forward: `Do` on a form recurses into the form's own content stream.
static void scan_stream_with_base(CGPDFContentStreamRef content, ScanOutput *out, CGAffineTransform base, int depth);

static void op_cm(CGPDFScannerRef scanner, void *info) {
    ScanState *s = info;
    CGFloat f, e, d, c, b, a;
    if (!CGPDFScannerPopNumber(scanner, &f) || !CGPDFScannerPopNumber(scanner, &e) ||
        !CGPDFScannerPopNumber(scanner, &d) || !CGPDFScannerPopNumber(scanner, &c) ||
        !CGPDFScannerPopNumber(scanner, &b) || !CGPDFScannerPopNumber(scanner, &a)) return;
    CGAffineTransform m = CGAffineTransformMake(a, b, c, d, e, f);
    if (s->depth > 0) s->ctm[s->depth - 1] = CGAffineTransformConcat(m, current_ctm(s));
}

static void op_do(CGPDFScannerRef scanner, void *info) {
    ScanState *s = info;
    const char *name = NULL;
    if (!CGPDFScannerPopName(scanner, &name) || !name) return;
    CGPDFObjectRef object = CGPDFContentStreamGetResource(s->stream, "XObject", name);
    if (!object) return;
    CGPDFStreamRef stream = NULL;
    if (!CGPDFObjectGetValue(object, kCGPDFObjectTypeStream, &stream) || !stream) return;
    CGPDFDictionaryRef dict = CGPDFStreamGetDictionary(stream);
    if (!dict) return;

    const char *subtype = NULL;
    if (!CGPDFDictionaryGetName(dict, "Subtype", &subtype) || !subtype) return;

    if (strcmp(subtype, "Form") == 0) {
        // A form is a nested content stream; its content draws in the caller's coordinate space,
        // premultiplied by the form's /Matrix (identity by default). Quartz wraps image draws in
        // forms, so recursing is the common case, not an exception.
        ScanOutput *out = s->out;
        if (s->form_depth <= 0 || out->form_chain_length > kMaxFormDepth) return;
        for (int i = 0; i < out->form_chain_length; i++) {
            if (out->form_chain[i] == stream) return;
        }
        int seen = 0;
        while (seen < out->forms_seen_count && out->forms_seen[seen] != stream) seen++;
        if (seen == out->forms_seen_count) {
            if (seen == kMaxDistinctForms) {
                out->truncated = 1;
                return;
            }
            out->forms_seen[seen] = stream;
            out->form_seen_calls[seen] = 0;
            out->forms_seen_count++;
        }
        if (out->form_calls >= kMaxFormCalls || out->form_seen_calls[seen] >= kMaxCallsPerForm) {
            out->truncated = 1;
            return;
        }
        out->form_calls++;
        out->form_seen_calls[seen]++;
        CGAffineTransform base = current_ctm(s);
        CGPDFArrayRef matrix = NULL;
        if (CGPDFDictionaryGetArray(dict, "Matrix", &matrix) && matrix) {
            CGFloat values[6] = {1, 0, 0, 1, 0, 0};
            for (int i = 0; i < 6; i++) CGPDFArrayGetNumber(matrix, i, &values[i]);
            base = CGAffineTransformConcat(CGAffineTransformMake(values[0], values[1], values[2], values[3], values[4], values[5]), base);
        }
        // The nested stream's own /Resources; NULL falls back to the parent chain.
        CGPDFDictionaryRef form_resources = NULL;
        CGPDFDictionaryGetDictionary(dict, "Resources", &form_resources);
        CGPDFContentStreamRef nested = CGPDFContentStreamCreateWithStream(stream, form_resources, s->stream);
        if (nested) {
            out->form_chain[out->form_chain_length++] = stream;
            scan_stream_with_base(nested, out, base, s->form_depth - 1);
            out->form_chain_length--;
            CGPDFContentStreamRelease(nested);
        }
        return;
    }

    if (strcmp(subtype, "Image") != 0) return;

    CGPDFInteger width = 0, height = 0;
    CGPDFDictionaryGetInteger(dict, "Width", &width);
    CGPDFDictionaryGetInteger(dict, "Height", &height);
    if (width <= 0 || height <= 0 || width > 100000 || height > 100000) return;

    // Drawn before on this page (a tiled pattern, a repeated logo): same bytes, new placement.
    for (int i = 0; i < s->out->image_count; i++) {
        if (s->out->image_streams[i] != stream) continue;
        NokrenImagePlacement previous = s->out->images[i];
        NokrenImagePlacement *placement = next_image(s->out, stream);
        if (!placement) return;
        *placement = previous;
        place_unit_square(s, placement);
        return;
    }

    for (int i = 0; i < s->out->failed_image_count; i++) {
        if (s->out->failed_images[i] == stream) return;
    }
    CGPDFDataFormat format = CGPDFDataFormatRaw;
    CFDataRef data = CGPDFStreamCopyData(stream, &format);
    CFIndex length = data ? CFDataGetLength(data) : 0;
    // An empty stream would share its blob offset with the next image.
    if (length <= 0) {
        if (data) CFRelease(data);
        if (s->out->failed_image_count < kMaxFailedImages) s->out->failed_images[s->out->failed_image_count++] = stream;
        return;
    }
    const UInt8 *bytes = CFDataGetBytePtr(data);

    // Only an untouched DCT stream is passed through byte for byte; masks, stencils and Decode
    // arrays change what the pixels mean, and any other filter re-encodes through the renderer.
    int passthrough = format == CGPDFDataFormatJPEGEncoded;
    CGPDFStreamRef ignored_stream = NULL;
    CGPDFArrayRef ignored_array = NULL;
    CGPDFBoolean stencil = 0;
    if (passthrough && (CGPDFDictionaryGetStream(dict, "SMask", &ignored_stream) ||
                        CGPDFDictionaryGetStream(dict, "Mask", &ignored_stream) ||
                        CGPDFDictionaryGetArray(dict, "Mask", &ignored_array) ||
                        CGPDFDictionaryGetArray(dict, "Decode", &ignored_array) ||
                        CGPDFDictionaryGetBoolean(dict, "ImageMask", &stencil))) {
        passthrough = 0;
    }

    NokrenImagePlacement *placement = next_image(s->out, stream);
    long offset = placement ? append_blob(s->out, bytes, length) : -1;
    if (!placement || offset < 0) {
        if (placement) s->out->image_count--;
        CFRelease(data);
        return;
    }
    placement->pixel_width = (int)width;
    placement->pixel_height = (int)height;
    placement->jpeg_passthrough = passthrough;
    placement->data_offset = offset;
    placement->data_length = length;
    place_unit_square(s, placement);
    CFRelease(data);
}

/// The image occupies the unit square in user space; its placement is that square under the CTM.
static void place_unit_square(const ScanState *s, NokrenImagePlacement *placement) {
    CGAffineTransform ctm = current_ctm(s);
    CGPoint corners[4] = {
        CGPointApplyAffineTransform(CGPointMake(0, 0), ctm),
        CGPointApplyAffineTransform(CGPointMake(1, 0), ctm),
        CGPointApplyAffineTransform(CGPointMake(0, 1), ctm),
        CGPointApplyAffineTransform(CGPointMake(1, 1), ctm),
    };
    double min_x = corners[0].x, max_x = corners[0].x, min_y = corners[0].y, max_y = corners[0].y;
    for (int i = 1; i < 4; i++) {
        if (corners[i].x < min_x) min_x = corners[i].x;
        if (corners[i].x > max_x) max_x = corners[i].x;
        if (corners[i].y < min_y) min_y = corners[i].y;
        if (corners[i].y > max_y) max_y = corners[i].y;
    }
    placement->x = min_x;
    placement->y = min_y;
    placement->width = max_x - min_x;
    placement->height = max_y - min_y;
}

static void op_point(CGPDFScannerRef scanner, void *info) {
    ScanState *s = info;
    CGFloat y, x;
    if (!CGPDFScannerPopNumber(scanner, &y) || !CGPDFScannerPopNumber(scanner, &x)) return;
    add_path_point(s, x, y);
}

static void op_curve(CGPDFScannerRef scanner, void *info, int points) {
    ScanState *s = info;
    CGFloat operands[6];
    for (int i = points * 2 - 1; i >= 0; i--) {
        if (!CGPDFScannerPopNumber(scanner, &operands[i])) return;
    }
    for (int i = 0; i < points * 2; i += 2) add_path_point(s, operands[i], operands[i + 1]);
}

static void op_m(CGPDFScannerRef scanner, void *info) { op_point(scanner, info); }
static void op_l(CGPDFScannerRef scanner, void *info) { op_point(scanner, info); }
static void op_c(CGPDFScannerRef scanner, void *info) { op_curve(scanner, info, 3); }
static void op_v(CGPDFScannerRef scanner, void *info) { op_curve(scanner, info, 2); }
static void op_y(CGPDFScannerRef scanner, void *info) { op_curve(scanner, info, 2); }

static void op_re(CGPDFScannerRef scanner, void *info) {
    ScanState *s = info;
    CGFloat h, w, y, x;
    if (!CGPDFScannerPopNumber(scanner, &h) || !CGPDFScannerPopNumber(scanner, &w) ||
        !CGPDFScannerPopNumber(scanner, &y) || !CGPDFScannerPopNumber(scanner, &x)) return;
    add_path_point(s, x, y);
    add_path_point(s, x + w, y);
    add_path_point(s, x, y + h);
    add_path_point(s, x + w, y + h);
}

static void op_paint(CGPDFScannerRef scanner, void *info) {
    ScanState *s = info;
    if (s->point_count == 0) return;
    CGAffineTransform ctm = current_ctm(s);
    double min_x = 1e300, max_x = -1e300, min_y = 1e300, max_y = -1e300;
    for (int i = 0; i < s->point_count; i++) {
        CGPoint mapped = CGPointApplyAffineTransform(s->points[i], ctm);
        if (mapped.x < min_x) min_x = mapped.x;
        if (mapped.x > max_x) max_x = mapped.x;
        if (mapped.y < min_y) min_y = mapped.y;
        if (mapped.y > max_y) max_y = mapped.y;
    }
    NokrenVectorBox *box = next_box(s->out);
    if (box) {
        box->x = min_x;
        box->y = min_y;
        box->width = max_x - min_x;
        box->height = max_y - min_y;
    }
    s->point_count = 0;
}

static void op_nop_path(CGPDFScannerRef scanner, void *info) {
    ScanState *s = info;
    s->point_count = 0;
}

static void op_sh(CGPDFScannerRef scanner, void *info) {
    ScanState *s = info;
    const char *name = NULL;
    if (!CGPDFScannerPopName(scanner, &name) || !name) return;
    CGPDFObjectRef object = CGPDFContentStreamGetResource(s->stream, "Shading", name);
    CGPDFDictionaryRef shading = NULL;
    if (!object || !CGPDFObjectGetValue(object, kCGPDFObjectTypeDictionary, &shading) || !shading) return;
    // A shading paints its own BBox; without one the painted area is unknowable here and the
    // operator is skipped rather than guessed.
    CGPDFArrayRef bbox = NULL;
    if (!CGPDFDictionaryGetArray(shading, "BBox", &bbox) || !bbox) return;
    CGFloat x, y, w, h;
    if (!CGPDFArrayGetNumber(bbox, 0, &x) || !CGPDFArrayGetNumber(bbox, 1, &y) ||
        !CGPDFArrayGetNumber(bbox, 2, &w) || !CGPDFArrayGetNumber(bbox, 3, &h)) return;
    s->point_count = 0;
    add_path_point(s, x, y);
    add_path_point(s, x + w, y + h);
    op_paint(scanner, info);
}

/// Scans one content stream (a page or a form) into the shared output, starting from `base` as the
/// initial CTM. Forms nested deeper than `depth` are not followed.
static void scan_stream_with_base(CGPDFContentStreamRef content, ScanOutput *out, CGAffineTransform base, int depth) {
    if (!content || depth < 0) return;
    ScanState state;
    memset(&state, 0, sizeof(state));
    state.out = out;
    state.stream = content;
    state.ctm[0] = base;
    state.depth = 1;
    state.form_depth = depth;

    CGPDFOperatorTableRef table = CGPDFOperatorTableCreate();
    CGPDFScannerRef scanner = NULL;
    if (table) {
        CGPDFOperatorTableSetCallback(table, "q", op_push);
        CGPDFOperatorTableSetCallback(table, "Q", op_pop);
        CGPDFOperatorTableSetCallback(table, "cm", op_cm);
        CGPDFOperatorTableSetCallback(table, "Do", op_do);
        CGPDFOperatorTableSetCallback(table, "m", op_m);
        CGPDFOperatorTableSetCallback(table, "l", op_l);
        CGPDFOperatorTableSetCallback(table, "c", op_c);
        CGPDFOperatorTableSetCallback(table, "v", op_v);
        CGPDFOperatorTableSetCallback(table, "y", op_y);
        CGPDFOperatorTableSetCallback(table, "re", op_re);
        CGPDFOperatorTableSetCallback(table, "S", op_paint);
        CGPDFOperatorTableSetCallback(table, "s", op_paint);
        CGPDFOperatorTableSetCallback(table, "f", op_paint);
        CGPDFOperatorTableSetCallback(table, "F", op_paint);
        CGPDFOperatorTableSetCallback(table, "f*", op_paint);
        CGPDFOperatorTableSetCallback(table, "B", op_paint);
        CGPDFOperatorTableSetCallback(table, "B*", op_paint);
        CGPDFOperatorTableSetCallback(table, "b", op_paint);
        CGPDFOperatorTableSetCallback(table, "b*", op_paint);
        CGPDFOperatorTableSetCallback(table, "n", op_nop_path);
        CGPDFOperatorTableSetCallback(table, "sh", op_sh);
        scanner = CGPDFScannerCreate(content, table, &state);
    }
    if (scanner) CGPDFScannerScan(scanner);

    free(state.points);
    if (scanner) CGPDFScannerRelease(scanner);
    if (table) CGPDFOperatorTableRelease(table);
}

void nokren_scan_pdf_page(CGPDFPageRef page, NokrenPageScan *out_scan) {
    memset(out_scan, 0, sizeof(NokrenPageScan));
    if (!page) return;
    ScanOutput out;
    memset(&out, 0, sizeof(out));
    CGPDFContentStreamRef content = CGPDFContentStreamCreateWithPage(page);
    if (content) {
        scan_stream_with_base(content, &out, CGAffineTransformIdentity, kMaxFormDepth);
        CGPDFContentStreamRelease(content);
    }
    free(out.image_streams);
    out_scan->truncated = out.truncated;
    out_scan->images = out.images;
    out_scan->image_count = out.image_count;
    out_scan->boxes = out.boxes;
    out_scan->box_count = out.box_count;
    out_scan->blob = out.blob;
    out_scan->blob_length = out.blob_length;
}

void nokren_scan_free(NokrenPageScan *scan) {
    if (!scan) return;
    free(scan->images);
    free(scan->boxes);
    free(scan->blob);
    memset(scan, 0, sizeof(NokrenPageScan));
}
