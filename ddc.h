// DDC/CI: the small messages a monitor's own buttons and apps use to change its backlight, contrast and volume.
// Plain C with no macOS parts, so it can be tested anywhere (tests/ddc_test.c).
#ifndef HUSH_DDC_H
#define HUSH_DDC_H
#include <stdint.h>
#include <string.h>

enum { DDC_CHIP = 0x37, DDC_ADDR = 0x51, DDC_BRIGHT = 0x10, DDC_CONTRAST = 0x12, DDC_VOLUME = 0x62 };   // the only three controls Hush ever touches

static uint8_t ddc_sum(uint8_t start, const uint8_t *p, int n) { while (n--) start ^= *p++; return start; }

// "set control to value", 6 bytes. The two address bytes are sent by the system but count towards the checksum.
static int ddc_set(uint8_t *p, uint8_t code, uint16_t value) {
    p[0] = 0x84; p[1] = 0x03; p[2] = code; p[3] = value >> 8; p[4] = value & 0xFF;
    p[5] = ddc_sum((DDC_CHIP << 1) ^ DDC_ADDR, p, 5); return 6;
}
// "what is control set to", 4 bytes
static int ddc_get(uint8_t *p, uint8_t code) { p[0] = 0x82; p[1] = 0x01; p[2] = code; p[3] = ddc_sum(DDC_CHIP << 1, p, 3); return 4; }

// 11 byte answer. Returns 1 only for a complete, undamaged answer to the question that was asked.
static int ddc_parse(const uint8_t *r, uint8_t code, int *value, int *max) {
    if (ddc_sum(0x50, r, 10) != r[10] || r[2] != 0x02 || r[3] != 0 || r[4] != code) return 0;
    *max = r[6] << 8 | r[7]; *value = r[8] << 8 | r[9];
    return *max > 0 && *value <= *max;
}
// maker, model and serial number from a monitor's identity block
static int edid_ids(const uint8_t *e, int n, uint32_t *vendor, uint32_t *model, uint32_t *serial) {
    static const uint8_t head[8] = { 0, 255, 255, 255, 255, 255, 255, 0 };
    if (n < 128 || memcmp(e, head, 8)) return 0;
    *vendor = e[8] << 8 | e[9]; *model = e[10] | e[11] << 8; *serial = e[12] | e[13] << 8 | e[14] << 16 | (uint32_t)e[15] << 24; return 1;
}
#endif
