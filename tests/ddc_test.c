// cc tests/ddc_test.c -o /tmp/ddc_test && /tmp/ddc_test
#include <assert.h>
#include <stdio.h>
#include "../ddc.h"
int main(void) {
    uint8_t p[8]; int v, m;
    assert(ddc_set(p, DDC_BRIGHT, 50) == 6 && !memcmp(p, (uint8_t[]){ 0x84, 0x03, 0x10, 0x00, 0x32, 0x9A }, 6));   // the well known "brightness 50"
    assert(ddc_get(p, DDC_BRIGHT) == 4 && !memcmp(p, (uint8_t[]){ 0x82, 0x01, 0x10, 0xFD }, 4));
    uint8_t r[11] = { 0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x4B, 0 }; r[10] = ddc_sum(0x50, r, 10);
    assert(ddc_parse(r, DDC_BRIGHT, &v, &m) && v == 75 && m == 100);
    assert(!ddc_parse(r, DDC_VOLUME, &v, &m));                                                   // answer to another question
    for (int i = 0; i < 11; i++) for (int b = 0; b < 8; b++) { r[i] ^= 1 << b; assert(!ddc_parse(r, DDC_BRIGHT, &v, &m)); r[i] ^= 1 << b; }   // any damaged bit
    uint8_t zero[11] = { 0 }; assert(!ddc_parse(zero, DDC_BRIGHT, &v, &m));                       // silence
    uint8_t no[11] = { 0x6E, 0x88, 0x02, 0x01, 0x62, 0, 0, 0, 0, 0, 0 }; no[10] = ddc_sum(0x50, no, 10); assert(!ddc_parse(no, DDC_VOLUME, &v, &m));   // "not supported"
    uint8_t e[128] = { 0, 255, 255, 255, 255, 255, 255, 0, 0x10, 0xAC, 0x34, 0x12, 1, 2, 3, 0x84 }; uint32_t a, b, c;
    assert(edid_ids(e, 128, &a, &b, &c) && a == 0x10AC && b == 0x1234 && c == 0x84030201u); e[1] = 0; assert(!edid_ids(e, 128, &a, &b, &c));
    puts("DDC OK"); return 0;
}
