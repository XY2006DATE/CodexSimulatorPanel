#import <XCTest/XCTest.h>
#import <UIKit/UIKit.h>
#import <arpa/inet.h>
#import <sys/socket.h>
#import <poll.h>

// Xcode 27's test runner has a screen-coordinate event API. Keep private
// selectors inside the signed test target, never in the app being tested.
@protocol PanelPath
- (instancetype)initForTouchAtPoint:(CGPoint)point offset:(double)offset;
- (void)moveToPoint:(CGPoint)point atOffset:(double)offset;
- (void)liftUpAtOffset:(double)offset;
@end
@protocol PanelRecord
- (instancetype)initWithName:(NSString *)name interfaceOrientation:(NSInteger)orientation;
- (void)addPointerEventPath:(id)path;
@end
@protocol PanelSession
+ (id)sharedSession;
- (id)synthesizeEvent:(id)event completion:(void (^)(BOOL, NSError *))completion;
@end

@interface PanelMouse : XCTestCase
@end

@implementation PanelMouse
// A short run-loop turn allows XCTest to deliver its completion callbacks.
static void pump(void) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
}

static BOOL performStroke(NSDictionary *step) {
    Class pathClass = NSClassFromString(@"XCPointerEventPath");
    Class recordClass = NSClassFromString(@"XCSynthesizedEventRecord");
    Class sessionClass = NSClassFromString(@"XCTRunnerDaemonSession");
    if (![sessionClass respondsToSelector:@selector(sharedSession)] ||
        ![pathClass instancesRespondToSelector:@selector(initForTouchAtPoint:offset:)] ||
        ![recordClass instancesRespondToSelector:@selector(initWithName:interfaceOrientation:)]) return NO;
    id<PanelSession> session = [(Class<PanelSession>)sessionClass sharedSession];
    if (![(id)session respondsToSelector:@selector(synthesizeEvent:completion:)]) return NO;
    double x = [step[@"x"] doubleValue], y = [step[@"y"] doubleValue];
    double ex = [step[@"ex"] doubleValue], ey = [step[@"ey"] doubleValue];
    double seconds = [step[@"duration"] doubleValue];
    if (!(x>=0 && x<=1 && y>=0 && y<=1 && ex>=0 && ex<=1 && ey>=0 && ey<=1 &&
          seconds>=0.02 && seconds<=2)) return NO;
    CGSize size = UIScreen.mainScreen.fixedCoordinateSpace.bounds.size;
    NSInteger orientation = UIInterfaceOrientationPortrait;
    if ([step[@"landscape"] boolValue]) {
        size = CGSizeMake(size.height, size.width);
        orientation = XCUIDevice.sharedDevice.orientation == UIDeviceOrientationLandscapeRight ?
            UIInterfaceOrientationLandscapeLeft : UIInterfaceOrientationLandscapeRight;
    }
    CGPoint from = CGPointMake(x*(size.width-1),y*(size.height-1));
    CGPoint to = CGPointMake(ex*(size.width-1),ey*(size.height-1));
    id<PanelPath> path = [(id<PanelPath>)[pathClass alloc] initForTouchAtPoint:from offset:0];
    if (hypot(to.x-from.x,to.y-from.y) > 3) [path moveToPoint:to atOffset:seconds];
    [path liftUpAtOffset:seconds+0.005];
    id<PanelRecord> record = [(id<PanelRecord>)[recordClass alloc] initWithName:@"Panel mouse" interfaceOrientation:orientation];
    [record addPointerEventPath:path];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block BOOL ok = NO;
    [session synthesizeEvent:record completion:^(BOOL success, NSError *error) {
        ok = success;
        dispatch_semaphore_signal(done);
    }];
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:seconds+2];
    while (dispatch_semaphore_wait(done, DISPATCH_TIME_NOW) != 0) {
        if (limit.timeIntervalSinceNow < 0) return NO;
        pump();
    }
    return ok;
}

- (void)testMouse {
    NSURL *url = [[NSBundle bundleForClass:self.class] URLForResource:@"plan" withExtension:@"json"];
    NSDictionary *plan = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfURL:url] options:0 error:nil];
    NSString *secret = plan[@"secret"];
    int port = [plan[@"port"] intValue];
    if (secret.length < 32 || port < 49152 || port > 65535) return;
    int server = socket(AF_INET, SOCK_STREAM, 0);
    if (server < 0) return;
    struct sockaddr_in address = { .sin_len = sizeof(address), .sin_family = AF_INET, .sin_port = htons(port),
                                  .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    if (bind(server,(struct sockaddr *)&address,sizeof(address)) || listen(server,1)) {
        close(server);
        return;
    }
    struct pollfd p = { .fd = server, .events = POLLIN };
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:30];
    while (poll(&p,1,20) <= 0 && limit.timeIntervalSinceNow > 0) pump();
    int client = (p.revents & POLLIN) ? accept(server,NULL,NULL) : -1;
    close(server);
    if (client < 0) return;
    int one = 1;
    setsockopt(client,SOL_SOCKET,SO_NOSIGPIPE,&one,sizeof(one));
    struct timeval timeout = { .tv_sec = 2 };
    setsockopt(client,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout));
    BOOL authenticated = NO;
    char line[1024];
    p.fd = client;
    limit = [NSDate dateWithTimeIntervalSinceNow:4];
    while (limit.timeIntervalSinceNow > 0) {
        @autoreleasepool {
            pump();
            if (poll(&p,1,15) <= 0) continue;
            size_t len = 0;
            while (len < sizeof(line) && recv(client,line+len,1,0) == 1) {
                if (line[len++] == '\n') break;
            }
            if (!len || line[len-1] != '\n') break;
            id obj = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line length:len] options:0 error:nil];
            if (![obj isKindOfClass:NSDictionary.class]) break;
            if (!authenticated) {
                if (![secret isEqual:obj[@"secret"]]) break;
                authenticated = YES;
            } else if (![obj[@"ping"] boolValue]) {
                if (!performStroke(obj)) { send(client,"E",1,0); break; }
            }
            if (send(client,"K",1,0) != 1) break;
            limit = [NSDate dateWithTimeIntervalSinceNow:16];
        }
    }
    close(client);
}
@end
