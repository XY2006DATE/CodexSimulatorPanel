#import "AndroidRPC.h"
#import <curl/curl.h>

static const size_t maximumMessage = 32 * 1024 * 1024;

@interface SPAndroidRecords ()
- (BOOL)consume:(const uint8_t *)bytes length:(size_t)length;
@end

@implementation SPAndroidRecords {
    void (^_receiver)(NSData *);
    uint8_t _header[5];
    size_t _headerUsed, _expected, _used;
    uint8_t *_buffer;
}
- (instancetype)initWithReceiver:(void (^)(NSData *))receiver {
    if ((self = [super init])) _receiver = [receiver copy];
    return self;
}
- (void)dealloc { free(_buffer); }
- (BOOL)append:(NSData *)data { return [self consume:data.bytes length:data.length]; }

- (BOOL)consume:(const uint8_t *)bytes length:(size_t)length {
    if (_headerUsed == sizeof(_header) && !_buffer) return NO;
    while (length) {
        if (_headerUsed < sizeof(_header)) {
            size_t n = MIN(sizeof(_header) - _headerUsed, length);
            memcpy(_header + _headerUsed, bytes, n);
            _headerUsed += n;
            bytes += n;
            length -= n;
            if (_headerUsed < sizeof(_header)) continue;
            _expected = ((uint32_t)_header[1] << 24) | (_header[2] << 16) | (_header[3] << 8) | _header[4];
            if (_header[0] || !_expected || _expected > maximumMessage) return NO;
            _buffer = malloc(_expected);
            if (!_buffer) return NO;
        }
        size_t n = MIN(_expected - _used, length);
        memcpy(_buffer + _used, bytes, n);
        _used += n;
        bytes += n;
        length -= n;
        if (_used == _expected) {
            @autoreleasepool {
                NSData *record = [[NSData alloc] initWithBytesNoCopy:_buffer length:_used freeWhenDone:YES];
                _buffer = NULL;
                _used = _headerUsed = 0;
                _receiver(record);
            }
        }
    }
    return YES;
}
@end

static size_t receiveRecord(char *bytes, size_t size, size_t count, void *context) {
    SPAndroidRecords *parser = (__bridge SPAndroidRecords *)context;
    size_t length = size * count;
    return [parser consume:(const uint8_t *)bytes length:length] ? length : 0;
}

static size_t receiveBytes(char *bytes, size_t size, size_t count, void *context) {
    NSMutableData *body = (__bridge NSMutableData *)context;
    size_t length = size * count;
    if (length > maximumMessage - body.length) return 0;
    [body appendBytes:bytes length:length];
    return length;
}

@implementation SPAndroidChannel {
    CURL *_curl;
    struct curl_slist *_headers;
    NSString *_base;
}

- (nullable instancetype)initWithPort:(int)port token:(NSString *)token {
    if (port < 1 || port > 65535 || !token.length || [token rangeOfCharacterFromSet:
        NSCharacterSet.controlCharacterSet].location != NSNotFound) return nil;
    if (!(self = [super init])) return nil;
    _curl = curl_easy_init();
    if (!_curl) return nil;
    _base = [NSString stringWithFormat:@"http://127.0.0.1:%d/android.emulation.control.EmulatorController/", port];
    _headers = curl_slist_append(NULL, "Content-Type: application/grpc");
    _headers = curl_slist_append(_headers, "TE: trailers");
    _headers = curl_slist_append(_headers, [@"authorization: Bearer " stringByAppendingString:token].UTF8String);
    curl_easy_setopt(_curl, CURLOPT_PROXY, "");
    curl_easy_setopt(_curl, CURLOPT_HTTP_VERSION, CURL_HTTP_VERSION_2_PRIOR_KNOWLEDGE);
    curl_easy_setopt(_curl, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(_curl, CURLOPT_HTTPHEADER, _headers);
    curl_easy_setopt(_curl, CURLOPT_BUFFERSIZE, 256L * 1024);
    return self;
}
- (void)dealloc {
    if (_curl) curl_easy_cleanup(_curl);
    curl_slist_free_all(_headers);
}
- (void)prepare:(NSString *)method request:(NSData *)request {
    curl_easy_setopt(_curl, CURLOPT_URL, [_base stringByAppendingString:method].UTF8String);
    curl_easy_setopt(_curl, CURLOPT_POSTFIELDSIZE, (long)request.length);
    curl_easy_setopt(_curl, CURLOPT_COPYPOSTFIELDS, request.bytes);
}

- (nullable NSData *)call:(NSData *)request touch:(BOOL)touch {
    [self prepare:touch ? @"sendTouch" : @"getScreenshot" request:request];
    NSMutableData *reply = [NSMutableData data];
    curl_easy_setopt(_curl, CURLOPT_TIMEOUT_MS, touch ? 300L : 1500L);
    curl_easy_setopt(_curl, CURLOPT_WRITEFUNCTION, receiveBytes);
    curl_easy_setopt(_curl, CURLOPT_WRITEDATA, (__bridge void *)reply);
    CURLcode result = curl_easy_perform(_curl);
    long code = 0;
    curl_easy_getinfo(_curl, CURLINFO_RESPONSE_CODE, &code);
    return result == CURLE_OK && code == 200 ? reply : nil;
}

// The poll deadline bounds shutdown latency even when the display is static.
// A dedicated handle keeps the stream independent of one-shot screenshots.
- (void)stream:(NSData *)request receive:(void (^)(NSData *))receive continueWhile:(BOOL (^)(void))active {
    CURLM *multi = curl_multi_init();
    if (!multi) return;
    [self prepare:@"streamScreenshot" request:request];
    __attribute__((objc_precise_lifetime)) SPAndroidRecords *parser = [[SPAndroidRecords alloc] initWithReceiver:receive];
    curl_easy_setopt(_curl, CURLOPT_WRITEFUNCTION, receiveRecord);
    curl_easy_setopt(_curl, CURLOPT_WRITEDATA, (__bridge void *)parser);
    if (curl_multi_add_handle(multi, _curl) == CURLM_OK) {
        int running = 1;
        while (active() && running) {
            if (curl_multi_perform(multi, &running) != CURLM_OK || !running) break;
            if (curl_multi_poll(multi, NULL, 0, 80, NULL) != CURLM_OK) break;
        }
        curl_multi_remove_handle(multi, _curl);
    }
    curl_multi_cleanup(multi);
}
@end
