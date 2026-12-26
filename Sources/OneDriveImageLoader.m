#import "EnginePrivate.h"
// Closed anonymous native route for the verified Microsoft OneDrive image hosts.
// HTTP(S) on all other hosts stays on the pinned generic route.
// Foundation has no public per-request address pinning; validate approved host and public DNS
// before starting each request, and verify direct public peer addresses before using the bytes.
#include <netdb.h>

BOOL oneDrivePublicAddress(NSString *value) {
    if (!value.length)
        return NO;
    struct in_addr a4;
    struct in6_addr a6;
    if (inet_pton(AF_INET, value.UTF8String, &a4) == 1) {
        uint32_t n = ntohl(a4.s_addr);
        unsigned b = n >> 24, c = (n >> 16) & 255, d = (n >> 8) & 255;
        return !(b == 0 || b == 10 || b == 127 || b >= 224 || (b == 100 && c >= 64 && c <= 127) ||
                 (b == 169 && c == 254) || (b == 172 && c >= 16 && c <= 31) ||
                 (b == 192 && (c == 168 || c == 0 || (c == 88 && d == 99))) ||
                 (b == 198 && (c == 18 || c == 19 || (c == 51 && d == 100))) ||
                 (b == 203 && c == 0 && d == 113));
    }
    if (inet_pton(AF_INET6, value.UTF8String, &a6) == 1) {
        const uint8_t *b = a6.s6_addr;
        return (b[0] & 0xe0) == 0x20 &&
               !(b[0] == 0x20 &&
                 ((b[1] == 0x01 && (b[2] < 2 || (b[2] == 0x0d && b[3] == 0xb8))) || b[1] == 0x02)) &&
               !(b[0] == 0x3f && b[1] == 0xff && b[2] < 0x10);
    }
    return NO;
}
BOOL oneDriveKnownHost(NSString *h) {
    return [h isEqualToString:@"1drv.ms"] || [h isEqualToString:@"onedrive.live.com"] ||
           (h.length &&
            [h rangeOfString:@"^[a-z0-9-]+-mediap[.]svc[.]ms$" options:NSRegularExpressionSearch].location !=
                NSNotFound);
}
static BOOL oneDriveHopsPermitted(NSString *from, NSString *to) {
    if (!oneDriveKnownHost(from) || !oneDriveKnownHost(to))
        return NO;
    if ([from isEqualToString:@"1drv.ms"])
        return YES;
    if ([from isEqualToString:@"onedrive.live.com"])
        return ![to isEqualToString:@"1drv.ms"];
    return [from isEqualToString:to];
}
static NSInteger oneDriveResolvePublicHost(NSURL *u) {
    NSURLComponents *c = [NSURLComponents componentsWithURL:u resolvingAgainstBaseURL:YES];
    if (!initialHTTPImage(c) || !oneDriveKnownHost(c.host.lowercaseString))
        return -1;
    struct addrinfo hints = {0}, *res = NULL;
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(c.host.UTF8String, "443", &hints, &res) != 0 || !res)
        return 0;
    NSInteger ok = 1;
    for (struct addrinfo *a = res; a; a = a->ai_next) {
        char address[INET6_ADDRSTRLEN];
        const void *p = NULL;
        if (a->ai_family == AF_INET)
            p = &((struct sockaddr_in *)a->ai_addr)->sin_addr;
        else if (a->ai_family == AF_INET6)
            p = &((struct sockaddr_in6 *)a->ai_addr)->sin6_addr;
        if (!p || !inet_ntop(a->ai_family, p, address, sizeof address) ||
            !oneDrivePublicAddress(@(address))) {
            ok = -1;
            break;
        }
    }
    freeaddrinfo(res);
    return ok;
}
static NSInteger oneDrivePublicHost(NSURL *u, NSTimeInterval timeout) {
    if (timeout <= 0)
        return 0;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSInteger ok = 0;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        ok = oneDriveResolvePublicHost(u);
        dispatch_semaphore_signal(done);
    });
    if (dispatch_semaphore_wait(
            done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MIN(3.0, timeout) * NSEC_PER_SEC))) != 0)
        return 0;
    return ok;
}
// One native request per hop. The permit starts before connection setup and ends
// exactly once after termination. Waiting for the next host does not consume HTTP idle time.
@interface FolioOneDriveSession : NSObject <NSURLSessionDataDelegate>
@property NSMutableData *bytes;
@property dispatch_semaphore_t done;
@property NSURLSessionTaskMetrics *metrics;
@property NSError *error;
@property NSString *denialReason;
@property NSInteger status;
@property NSTimeInterval retryAfter;
@property NSURL *redirect;
@property NSUInteger received;
@property FolioWave *wave;
@property NSString *lease;
- (void)releaseOnce;
@end
@implementation FolioOneDriveSession
- (void)releaseOnce {
    NSString *host = nil;
    @synchronized(self) {
        host = _lease;
        _lease = nil;
    }
    if (host.length)
        [self.wave releaseHost:host];
}
- (void)URLSession:(NSURLSession *)s
                          task:(NSURLSessionTask *)t
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response
                    newRequest:(NSURLRequest *)r
             completionHandler:(void (^)(NSURLRequest *))c {
    self.status = response.statusCode;
    self.redirect = r.URL;
    c(nil);
}
- (void)URLSession:(NSURLSession *)s
    didReceiveChallenge:(NSURLAuthenticationChallenge *)h
      completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))c {
    if ([h.protectionSpace.authenticationMethod isEqualToString:NSURLAuthenticationMethodServerTrust])
        c(NSURLSessionAuthChallengePerformDefaultHandling, nil);
    else {
        self.denialReason = @"download.auth";
        c(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
    }
}
- (void)URLSession:(NSURLSession *)s
                   task:(NSURLSessionTask *)t
    didReceiveChallenge:(NSURLAuthenticationChallenge *)h
      completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))c {
    [self URLSession:s didReceiveChallenge:h completionHandler:c];
}
- (void)URLSession:(NSURLSession *)s
              dataTask:(NSURLSessionDataTask *)t
    didReceiveResponse:(NSURLResponse *)response
     completionHandler:(void (^)(NSURLSessionResponseDisposition))c {
    if (![response isKindOfClass:NSHTTPURLResponse.class]) {
        self.denialReason = @"download.invalid";
        c(NSURLSessionResponseCancel);
        return;
    }
    self.status = [(NSHTTPURLResponse *)response statusCode];
    self.retryAfter = retryAfterValue([(NSHTTPURLResponse *)response valueForHTTPHeaderField:@"Retry-After"]);
    if (self.status != 200) {
        c(NSURLSessionResponseCancel);
        return;
    }
    if (response.expectedContentLength > (int64_t)FolioDownloadLimit) {
        self.denialReason = @"download.size";
        c(NSURLSessionResponseCancel);
        return;
    }
    c(NSURLSessionResponseAllow);
}
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveData:(NSData *)d {
    if (self.denialReason)
        return;
    NSUInteger limit = self.status == 200 ? FolioDownloadLimit : 65536;
    if (d.length > limit || self.received > limit - d.length) {
        self.denialReason = self.status == 200 ? @"download.size" : @"download.control";
        [t cancel];
        return;
    }
    self.received += d.length;
    if (self.status == 200)
        [self.bytes appendData:d];
}
- (void)URLSession:(NSURLSession *)s
                          task:(NSURLSessionTask *)t
    didFinishCollectingMetrics:(NSURLSessionTaskMetrics *)m {
    self.metrics = m;
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)error {
    self.error = error;
    [self releaseOnce];
    dispatch_semaphore_signal(self.done);
}
@end

// Serial callbacks, independent per-task response buffers. No cross-host pooling.
@interface FolioSessionRouter : NSObject <NSURLSessionDataDelegate>
@property NSMutableDictionary<NSNumber *, FolioOneDriveSession *> *handlers;
@end
@implementation FolioSessionRouter
- (instancetype)init {
    if ((self = [super init]))
        _handlers = [NSMutableDictionary dictionary];
    return self;
}
- (FolioOneDriveSession *)handler:(NSURLSessionTask *)t {
    @synchronized(self) {
        return _handlers[@(t.taskIdentifier)];
    }
}
- (void)bind:(NSURLSessionTask *)t state:(FolioOneDriveSession *)d {
    @synchronized(self) {
        _handlers[@(t.taskIdentifier)] = d;
    }
}
- (void)URLSession:(NSURLSession *)s
    didReceiveChallenge:(NSURLAuthenticationChallenge *)h
      completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))c {
    c([h.protectionSpace.authenticationMethod isEqual:NSURLAuthenticationMethodServerTrust]
          ? NSURLSessionAuthChallengePerformDefaultHandling
          : NSURLSessionAuthChallengeCancelAuthenticationChallenge,
      nil);
}
- (void)URLSession:(NSURLSession *)s
                   task:(NSURLSessionTask *)t
    didReceiveChallenge:(NSURLAuthenticationChallenge *)h
      completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))c {
    [[self handler:t] URLSession:s task:t didReceiveChallenge:h completionHandler:c];
}
- (void)URLSession:(NSURLSession *)s
                          task:(NSURLSessionTask *)t
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response
                    newRequest:(NSURLRequest *)r
             completionHandler:(void (^)(NSURLRequest *))c {
    [[self handler:t] URLSession:s
                              task:t
        willPerformHTTPRedirection:response
                        newRequest:r
                 completionHandler:c];
}
- (void)URLSession:(NSURLSession *)s
              dataTask:(NSURLSessionDataTask *)t
    didReceiveResponse:(NSURLResponse *)response
     completionHandler:(void (^)(NSURLSessionResponseDisposition))c {
    [[self handler:t] URLSession:s dataTask:t didReceiveResponse:response completionHandler:c];
}
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveData:(NSData *)data {
    [[self handler:t] URLSession:s dataTask:t didReceiveData:data];
}
- (void)URLSession:(NSURLSession *)s
                          task:(NSURLSessionTask *)t
    didFinishCollectingMetrics:(NSURLSessionTaskMetrics *)m {
    [[self handler:t] URLSession:s task:t didFinishCollectingMetrics:m];
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)error {
    FolioOneDriveSession *d = [self handler:t];
    @synchronized(self) {
        [_handlers removeObjectForKey:@(t.taskIdentifier)];
    }
    [d URLSession:s task:t didCompleteWithError:error];
}
@end
NSData *oneDriveImage(NSURL *u, NSString **format, NSInteger *http, NSString **why, BOOL *blocked,
                      BOOL *transient, NSTimeInterval *retryAfter, FolioWave *wave) {
    NSTimeInterval active = 0;
    for (NSUInteger hop = 0; hop < 5; hop++) {
        NSTimeInterval left = wave.deadline - monotonic();
        if (left <= 0 || wave.cancelled) {
            *transient = YES;
            *why = @"download.deadline";
            return nil;
        }
        NSInteger trust = oneDrivePublicHost(u, left);
        if (trust <= 0) {
            *blocked = trust < 0;
            *transient = trust == 0;
            *why = trust < 0 ? @"drive.address" : @"drive.resolve";
            return nil;
        }
        NSString *host = u.host.lowercaseString;
        FolioOneDriveSession *d = [FolioOneDriveSession new];
        d.done = dispatch_semaphore_create(0);
        d.bytes = [NSMutableData data];
        d.wave = wave;
        d.retryAfter = -1;
        if (![wave acquireHost:host until:wave.deadline]) {
            *transient = YES;
            *why = @"download.wait";
            return nil;
        }
        d.lease = host;
        NSURLSession *s = nil;
        NSURLSessionDataTask *t = nil;
        BOOL resumed = NO, done = NO;
        NSTimeInterval began = monotonic();
        @try {
            NSTimeInterval timeout = MIN(42.0 - active, wave.deadline - began);
            if (timeout <= 0 || wave.cancelled) {
                *transient = YES;
                *why = @"download.timeout";
                return nil;
            }
            @synchronized(wave) {
                s = wave.sessions[host];
                if (!s) {
                    NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
                    c.HTTPShouldSetCookies = NO;
                    c.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyNever;
                    c.HTTPCookieStorage = nil;
                    c.URLCredentialStorage = nil;
                    c.URLCache = nil;
                    c.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
                    c.timeoutIntervalForRequest = 14;
                    c.timeoutIntervalForResource = 42;
                    c.waitsForConnectivity = NO;
                    s = [NSURLSession sessionWithConfiguration:c
                                                      delegate:[FolioSessionRouter new]
                                                 delegateQueue:nil];
                    wave.sessions[host] = s;
                }
            }
            NSMutableURLRequest *r = [NSURLRequest requestWithURL:u
                                                      cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                  timeoutInterval:MIN(14.0, timeout)]
                                         .mutableCopy;
            r.HTTPShouldHandleCookies = NO;
            t = [s dataTaskWithRequest:r];
            [(FolioSessionRouter *)s.delegate bind:t state:d];
            [t resume];
            resumed = YES;
            NSTimeInterval cutoff = began + timeout;
            for (;;) {
                if (wave.cancelled)
                    break;
                NSTimeInterval wait = cutoff - monotonic();
                if (wait <= 0)
                    break;
                if (dispatch_semaphore_wait(
                        d.done,
                        dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MIN(0.10, wait) * NSEC_PER_SEC))) == 0) {
                    done = YES;
                    break;
                }
            }
            if (!done) {
                *transient = YES;
                *why = @"drive.timeout";
                return nil;
            }
            if (http)
                *http = d.status;
            *retryAfter = d.retryAfter;
            BOOL peerSafe = d.metrics.transactionMetrics.count > 0;
            for (NSURLSessionTaskTransactionMetrics *m in d.metrics.transactionMetrics) {
                if (m.proxyConnection ||
                    m.resourceFetchType != NSURLSessionTaskMetricsResourceFetchTypeNetworkLoad ||
                    ![m.request.URL.host.lowercaseString isEqual:host] ||
                    !oneDrivePublicAddress(m.remoteAddress))
                    peerSafe = NO;
            }
            if (d.denialReason) {
                *why = d.denialReason;
                return nil;
            }
#ifdef FOLIO_DIAGNOSTIC
            fprintf(stderr, "Native hop %lu HTTP %ld redirected=%d metrics=%lu err=%ld\n",
                    (unsigned long)hop + 1, (long)d.status, d.redirect != nil,
                    (unsigned long)d.metrics.transactionMetrics.count, (long)d.error.code);
#endif
            BOOL headersOnly = d.status > 0 && d.status != 200 && d.error.code == NSURLErrorCancelled;
            if (d.error && !headersOnly) {
                *transient = [@[
                    @(NSURLErrorTimedOut), @(NSURLErrorNetworkConnectionLost),
                    @(NSURLErrorCannotConnectToHost), @(NSURLErrorNotConnectedToInternet),
                    @(NSURLErrorCannotFindHost), @(NSURLErrorDNSLookupFailed)
                ] containsObject:@(d.error.code)];
                *why = d.error.code == NSURLErrorTimedOut
                           ? @"drive.wait"
                           : @"drive.read";
                return nil;
            }
            if (!peerSafe) {
                *blocked = YES;
                *why = @"drive.connection";
                return nil;
            }
            if (d.status >= 300 && d.status < 400 && d.redirect) {
                NSURL *next = d.redirect;
                if (!oneDriveHopsPermitted(host, next.host.lowercaseString)) {
                    *blocked = YES;
                    *why = @"drive.redirect";
                    return nil;
                }
                u = next;
                continue;
            }
            if (d.status != 200) {
                if (!d.status)
                    *why = @"drive.empty";
                return nil;
            }
            NSString *ext = validatedRaster(d.bytes);
            if (!ext) {
                *why = @"download.notImage";
                return nil;
            }
            *format = ext;
            return d.bytes;
        } @catch (NSException *e) {
#ifdef FOLIO_DIAGNOSTIC
            fprintf(stderr, "Native setup exception class=%s resume=%d done=%d\n", e.name.UTF8String, resumed,
                    done);
#endif
            *why = @"download.start";
            return nil;
        } @finally {
            active += monotonic() - began;
            if (!done)
                [t cancel];
            if (!resumed || done)
                [d releaseOnce];
        }
    }
    *blocked = YES;
    *why = @"drive.redirects";
    return nil;
}
