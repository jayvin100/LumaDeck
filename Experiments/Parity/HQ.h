#include <stdbool.h>
#include <stddef.h>

// One process, one serial user, only generated 1920 × 1080 P010 frames.
bool hq_begin(const void *shader, size_t length, bool fixed_peak);
bool hq_frame(void *luma, size_t lumaPitch, void *uv, size_t uvPitch, void *rgba);
void hq_end(void);
