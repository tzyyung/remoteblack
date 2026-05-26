// Bridge to private IOKit symbols used for DDC/CI communication on Apple
// Silicon. These functions live inside IOKit.framework but aren't exposed
// in the public Swift overlay — declaring them here gives Swift access.
//
// Lifted from MonitorControl (MIT License) — see reference/MonitorControl.

#ifndef CDDCBRIDGE_H
#define CDDCBRIDGE_H

#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <CoreGraphics/CoreGraphics.h>

typedef CFTypeRef IOAVService;

extern IOAVService IOAVServiceCreate(CFAllocatorRef allocator);
extern IOAVService IOAVServiceCreateWithService(CFAllocatorRef allocator, io_service_t service);
extern IOReturn IOAVServiceReadI2C(IOAVService service, uint32_t chipAddress, uint32_t offset, void *outputBuffer, uint32_t outputBufferSize);
extern IOReturn IOAVServiceWriteI2C(IOAVService service, uint32_t chipAddress, uint32_t dataAddress, void *inputBuffer, uint32_t inputBufferSize);

// DisplayServices.framework (PrivateFrameworks) — brightness control for
// Apple-controlled panels (built-in MacBook displays, Studio Display, etc.)
// that don't speak DDC/CI. Returns 0 on success.
extern int DisplayServicesGetBrightness(CGDirectDisplayID display, float *brightness);
extern int DisplayServicesSetBrightness(CGDirectDisplayID display, float brightness);
extern int DisplayServicesCanChangeBrightness(CGDirectDisplayID display);

#endif
