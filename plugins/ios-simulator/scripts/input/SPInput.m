#import "SPInput.h"
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/hid/IOHIDUsageTables.h>
#import <dlfcn.h>
#import <math.h>

// Use the active Xcode's own message builder. Its payload size can change
// independently of the macOS SDK (e.g. SimulatorKit 1020 uses 0xa0, not 0x90).
typedef void *(*SPMouseMessage)(CGPoint *, CGPoint *, uint32_t, NSUInteger, CGSize, uint32_t);
typedef void *(*SPButtonMessage)(uint32_t, uint32_t, uint32_t);
static SPButtonMessage buildButton;
typedef void *(*SPUsageMessage)(uint32_t, uint32_t, uint32_t, uint32_t);
static SPUsageMessage buildUsage;
enum { SPTouchTarget = 0x32, SPHardwareTarget = 0x33, SPHomeButton = 0, SPContact = 1, SPRelease = 2, SPBooted = 3 };

@protocol SPDevice <NSObject>
- (NSUInteger)state;
@end

@protocol SPDeviceSet <NSObject>
- (NSDictionary<NSUUID *, id<SPDevice>> *)devicesByUDID;
@end

@protocol SPContext <NSObject>
+ (instancetype)sharedServiceContextForDeveloperDir:(NSString *)path error:(NSError **)error;
- (id<SPDeviceSet>)defaultDeviceSetWithError:(NSError **)error;
@end

@protocol SPHIDClient <NSObject>
- (instancetype)initWithDevice:(id<SPDevice>)device error:(NSError **)error;
- (void)sendWithMessage:(void *)message freeWhenDone:(BOOL)freeWhenDone
        completionQueue:(dispatch_queue_t)queue completion:(void (^)(NSError *))completion;
@end

@interface SPInputSession : NSObject
@property(nonatomic, strong) id<SPHIDClient> hid;
@property(nonatomic) SPMouseMessage build;
@property(nonatomic) BOOL touching;
@property(nonatomic) CGPoint lastPoint;
@end
@implementation SPInputSession
@end

static SPMouseMessage SPResolveBuilder(NSString *developer) {
    static SPMouseMessage build;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *path = [developer.stringByDeletingLastPathComponent
                          stringByAppendingPathComponent:@"SharedFrameworks/SimulatorKit.framework/SimulatorKit"];
        // Keep the Swift and Objective-C classes loaded for the process lifetime.
        void *kit = dlopen(path.fileSystemRepresentation, RTLD_LAZY | RTLD_LOCAL);
        if (kit) {
            build = (SPMouseMessage)dlsym(kit, "IndigoHIDMessageForMouseNSEvent");
            buildButton = (SPButtonMessage)dlsym(kit, "IndigoHIDMessageForButton");
            buildUsage = (SPUsageMessage)dlsym(kit, "IndigoHIDMessageForHIDArbitrary");
        }
    });
    return build;
}

void *SPInputCreate(const char *udid) {
    NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:[NSString stringWithUTF8String:udid]];
    if (!uuid) return NULL;
    NSString *developer = NSProcessInfo.processInfo.environment[@"DEVELOPER_DIR"];
    if (!developer.length) developer = @"/Applications/Xcode.app/Contents/Developer";
    if ([developer.pathExtension isEqualToString:@"app"])
        developer = [developer stringByAppendingPathComponent:@"Contents/Developer"];
    SPMouseMessage build = SPResolveBuilder(developer);
    Class<SPContext> contextClass = NSClassFromString(@"SimServiceContext");
    Class hidClass = NSClassFromString(@"SimulatorKit.SimDeviceLegacyHIDClient");
    if (!build || ![contextClass respondsToSelector:@selector(sharedServiceContextForDeveloperDir:error:)] ||
        ![hidClass instancesRespondToSelector:@selector(initWithDevice:error:)] ||
        ![hidClass instancesRespondToSelector:@selector(sendWithMessage:freeWhenDone:completionQueue:completion:)])
        return NULL;

    NSError *error = nil;
    id<SPContext> context = [contextClass sharedServiceContextForDeveloperDir:developer error:&error];
    if (![context respondsToSelector:@selector(defaultDeviceSetWithError:)]) return NULL;
    id<SPDeviceSet> devices = [context defaultDeviceSetWithError:&error];
    if (![devices respondsToSelector:@selector(devicesByUDID)]) return NULL;
    id<SPDevice> device = devices.devicesByUDID[uuid];
    if (![device respondsToSelector:@selector(state)] || device.state != SPBooted) return NULL;

    id<SPHIDClient> hid = [(id<SPHIDClient>)[hidClass alloc] initWithDevice:device error:&error];
    if (!hid) return NULL;
    SPInputSession *session = [SPInputSession new];
    session.hid = hid;
    session.build = build;
    return (__bridge_retained void *)session;
}

static void SPDeliver(SPInputSession *session, void *message) {
    id<SPHIDClient> hid = session.hid;
    [hid sendWithMessage:message freeWhenDone:YES completionQueue:dispatch_get_main_queue()
              completion:^(NSError *error) {
        // Keep the client alive through the asynchronous release on close.
        (void)hid;
        if (error) NSLog(@"Simulator input failed (%@ %ld)", error.domain, (long)error.code);
    }];
}

void SPInputSend(void *client, double x, double y, int phase) {
    SPInputSession *session = (__bridge SPInputSession *)client;
    if (!session || phase < 0 || phase > 2) return;
    if (phase == 0 ? session.touching : !session.touching) return;
    CGPoint point = CGPointMake(x, y);
    if (!isfinite(x) || !isfinite(y) || x < 0 || x > 1 || y < 0 || y > 1) {
        if (phase != 2) return;
        point = session.lastPoint; // Mouse released outside the view.
    }

    // An updated contact at a new location represents a drag. The builder
    // expects contact/release, not AppKit's mouseDragged event number.
    void *message = session.build(&point, NULL, SPTouchTarget,
                                  phase == 2 ? SPRelease : SPContact, CGSizeMake(1, 1), 0);
    if (!message) return;
    session.lastPoint = point;
    session.touching = phase != 2;
    SPDeliver(session, message);
}

int SPInputPress(void *client, SPKey key) {
    SPInputSession *session = (__bridge SPInputSession *)client;
    if (!session) return 0;
    if (session.touching) SPInputSend(client, session.lastPoint.x, session.lastPoint.y, 2);
    void *down, *up;
    if (key == SPKeyHome || key == SPKeyLock) {
        if (!buildButton) return 0;
        uint32_t button = key == SPKeyHome ? SPHomeButton : 1;
        down = buildButton(button, SPContact, SPHardwareTarget);
        up = buildButton(button, SPRelease, SPHardwareTarget);
    } else if (key == SPKeyVolumeUp || key == SPKeyVolumeDown) {
        if (!buildUsage) return 0;
        uint32_t usage = key == SPKeyVolumeUp ? kHIDUsage_Csmr_VolumeIncrement : kHIDUsage_Csmr_VolumeDecrement;
        down = buildUsage(SPTouchTarget, kHIDPage_Consumer, usage, SPContact);
        up = buildUsage(SPTouchTarget, kHIDPage_Consumer, usage, SPRelease);
    } else {
        return 0;
    }
    if (!down || !up) {
        free(down);
        free(up);
        return 0;
    }
    SPDeliver(session, down);
    SPDeliver(session, up);
    return 1;
}

void SPInputHome(void *client) {
    SPInputPress(client, SPKeyHome);
}

void SPInputClose(void *client) {
    SPInputSession *session = (__bridge_transfer SPInputSession *)client;
    if (session.touching) SPInputSend((__bridge void *)session, session.lastPoint.x, session.lastPoint.y, 2);
}
