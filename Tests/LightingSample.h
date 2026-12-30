#pragma once
// Diagnostic builds only. Compare the exact stored scene on the two sides
// of one composite draw. No screen pixels, UI, or texture data are saved.
#import <Metal/Metal.h>
#ifdef __cplusplus
extern "C" {
#endif
void GPMMeasureLighting(unsigned stage);
#ifdef __cplusplus
}
#endif
