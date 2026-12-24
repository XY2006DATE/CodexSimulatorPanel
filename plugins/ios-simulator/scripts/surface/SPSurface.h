#pragma once

#include <IOSurface/IOSurfaceRef.h>

#ifdef __cplusplus
extern "C" {
#endif

// Use a serial queue. Create can block while connecting to CoreSimulator.
void * _Nullable SPSurfaceCreate(const char * _Nullable udid);
// Returns a retained live surface. The pixels may change while the surface ID stays the same.
IOSurfaceRef _Nullable SPSurfaceCopy(void * _Nullable client) CF_RETURNS_RETAINED;
// Close exactly once after the last copy. Previously copied surfaces remain retained.
void SPSurfaceClose(void * _Nullable client);

#ifdef __cplusplus
}
#endif
