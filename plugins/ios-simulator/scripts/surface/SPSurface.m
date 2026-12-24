#import "SPSurface.h"
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurfaceObjC.h>
#import <dlfcn.h>

// Host-side CoreSimulator selectors, verified on Xcode 27.3. No SDK headers are
// shipped for these protocols. Keep all private calls behind the C boundary.
@protocol SPSurfaceDisplayState
- (NSUInteger)displayClass;
@end

@protocol SPSurfaceDisplay <NSObject>
- (id<SPSurfaceDisplayState>)state;
- (IOSurface *)framebufferSurface;
@end

@protocol SPSurfacePort
- (id<SPSurfaceDisplay>)descriptor;
@end

@protocol SPSurfaceDeviceIO
- (void)updateIOPorts;
- (NSArray<id<SPSurfacePort>> *)ioPorts;
@end

@protocol SPSurfaceDevice
- (NSUInteger)state;
- (id<SPSurfaceDeviceIO>)io;
@end

@protocol SPSurfaceDeviceSet
- (NSDictionary<NSUUID *, id<SPSurfaceDevice>> *)devicesByUDID;
@end

@protocol SPSurfaceService
+ (instancetype)sharedServiceContextForDeveloperDir:(NSString *)path error:(NSError **)error;
- (id<SPSurfaceDeviceSet>)defaultDeviceSetWithError:(NSError **)error;
@end

@interface SPSurfaceClient : NSObject
@property(nonatomic, strong) id<SPSurfaceDeviceIO> io;
@property(nonatomic, strong) id<SPSurfaceDisplay> display;
@end

@implementation SPSurfaceClient
@end

static NSString *SPDeveloperDirectory(void) {
    NSTask *select = [NSTask new];
    select.executableURL = [NSURL fileURLWithPath:@"/usr/bin/xcode-select"];
    select.arguments = @[@"-p"];
    NSPipe *output = [NSPipe pipe];
    select.standardOutput = output;
    if (![select launchAndReturnError:NULL]) return nil;
    [select waitUntilExit];
    if (select.terminationStatus != 0) return nil;
    NSData *data = output.fileHandleForReading.readDataToEndOfFile;
    NSString *path = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    return [path stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

void *SPSurfaceCreate(const char *udid) {
    if (!udid) return NULL;
    @autoreleasepool {
        @try {
            NSString *text = [NSString stringWithUTF8String:udid];
            NSUUID *uuid = text ? [[NSUUID alloc] initWithUUIDString:text] : nil;
            if (!uuid) return NULL;

            // CoreSimulator registers ObjC classes and owns background queues. Never unload it.
            static dispatch_once_t once;
            dispatch_once(&once, ^{
                dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator",
                       RTLD_NOW | RTLD_LOCAL);
            });
            Class<SPSurfaceService> service = NSClassFromString(@"SimServiceContext");
            NSString *developer = SPDeveloperDirectory();
            if (!service || !developer.length) return NULL;
            id<SPSurfaceService> context = [service sharedServiceContextForDeveloperDir:developer error:NULL];
            id<SPSurfaceDeviceSet> set = [context defaultDeviceSetWithError:NULL];
            id<SPSurfaceDevice> device = [set devicesByUDID][uuid];
            if (device.state != 3) return NULL; // SimDeviceStateBooted

            SPSurfaceClient *client = [SPSurfaceClient new];
            client.io = device.io;
            [client.io updateIOPorts];
            for (id<SPSurfacePort> port in client.io.ioPorts) {
                id<SPSurfaceDisplay> display = port.descriptor;
                if (![display respondsToSelector:@selector(framebufferSurface)]) continue;
                // The state is a remote proxy. Only class zero is the primary LCD.
                id<SPSurfaceDisplayState> state = display.state;
                if (!state || state.displayClass != 0) continue;
                client.display = display;
                return (__bridge_retained void *)client;
            }
        } @catch (NSException *exception) {
            // The service may go away during enumeration or change in a future Xcode.
            return NULL;
        }
        return NULL;
    }
}

IOSurfaceRef SPSurfaceCopy(void *client) {
    if (!client) return NULL;
    @autoreleasepool {
        @try {
            SPSurfaceClient *source = (__bridge SPSurfaceClient *)client;
            IOSurface *surface = source.display.framebufferSurface;
            if (![surface isKindOfClass:IOSurface.class]) return NULL;
            return (__bridge_retained IOSurfaceRef)surface;
        } @catch (NSException *exception) {
            return NULL;
        }
    }
}

void SPSurfaceClose(void *client) {
    (void)(__bridge_transfer SPSurfaceClient *)client;
}
