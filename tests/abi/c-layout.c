/*
 * The C half of the ABI layout assertion. The Zig and Swift tests assert the
 * same numbers from their side of the contract.
 */
#include "davinci_client.h"

#include <stddef.h>
#include <stdio.h>

_Static_assert(sizeof(davinci_cell) == 16, "cell is 16 bytes");
_Static_assert(offsetof(davinci_cell, text) == 0, "cell.text first");
_Static_assert(offsetof(davinci_cell, fg) == 4, "cell.fg");
_Static_assert(offsetof(davinci_cell, bg) == 8, "cell.bg");
_Static_assert(offsetof(davinci_cell, style) == 12, "cell.style");
_Static_assert(offsetof(davinci_cell, width) == 14, "cell.width");
_Static_assert(offsetof(davinci_cell, flags) == 15, "cell.flags");

_Static_assert(sizeof(davinci_row_id) == 16, "row id is 128 bits");
_Static_assert(sizeof(davinci_grapheme) == 24, "grapheme side-table entry");
_Static_assert(sizeof(davinci_image) == 48, "image side-table entry");
_Static_assert(sizeof(davinci_view_size) == 16, "view size");
_Static_assert(offsetof(davinci_view_size, cols) == 8, "view size columns");
_Static_assert(sizeof(davinci_key) == 40, "key event");
_Static_assert(sizeof(davinci_mouse) == 24, "mouse event");
_Static_assert(sizeof(davinci_selection) == 32, "selection");
_Static_assert(sizeof(davinci_search_result) == 24, "search result");

_Static_assert(offsetof(davinci_frame, size) == 0, "size is first");
_Static_assert(offsetof(davinci_frame, abi_version) == 8, "abi version");
_Static_assert(offsetof(davinci_frame, cols) == 12, "columns");
_Static_assert(offsetof(davinci_frame, sequence) == 64, "sequence");
_Static_assert(offsetof(davinci_frame, row_ids) == 72, "row ids");
_Static_assert(offsetof(davinci_frame, dirty_rows) == 80, "dirty rows");
_Static_assert(offsetof(davinci_frame, cells) == 88, "cells");
_Static_assert(offsetof(davinci_frame, graphemes) == 104, "graphemes");
_Static_assert(offsetof(davinci_frame, codepoints) == 120, "codepoints");
_Static_assert(offsetof(davinci_frame, images) == 136, "images");
_Static_assert(offsetof(davinci_frame, image_data) == 152, "image data");
_Static_assert(offsetof(davinci_frame, mouse_modes) == 160, "mouse modes");
_Static_assert(sizeof(davinci_frame) == 168, "frame size");

_Static_assert(DAVINCI_MOUSE_MODE_TRACKING_1000 == 1u << 0, "DECSET 1000 bit");
_Static_assert(DAVINCI_MOUSE_MODE_TRACKING_1002 == 1u << 1, "DECSET 1002 bit");
_Static_assert(DAVINCI_MOUSE_MODE_TRACKING_1003 == 1u << 2, "DECSET 1003 bit");
_Static_assert(DAVINCI_MOUSE_MODE_SGR_1006 == 1u << 3, "DECSET 1006 bit");
_Static_assert(DAVINCI_MOUSE_MODES_VALID == 1u << 4, "mouse mode validity bit");

_Static_assert(DAVINCI_CLIENT_ABI_VERSION == 1, "ABI version");
_Static_assert(DAVINCI_OK == 0, "status starts at zero");

int main(void) {
    printf("c-abi-layout ok: cell=%zu frame=%zu\n",
           sizeof(davinci_cell), sizeof(davinci_frame));
    return 0;
}
