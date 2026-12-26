// Exercise delegate routing through Foundation without sending any network requests.
#import "OneDriveImageLoader.m"
@interface OfflineProtocol : NSURLProtocol
@end
@implementation OfflineProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    return YES;
}
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
    return request;
}
- (void)startLoading {
    NSURL *url = self.request.URL;
    NSData *body = [url.lastPathComponent dataUsingEncoding:NSUTF8StringEncoding];
    NSInteger status = [url.lastPathComponent isEqual:@"missing"] ? 404 : 200;
    NSHTTPURLResponse *r =
        [[NSHTTPURLResponse alloc] initWithURL:url
                                    statusCode:status
                                   HTTPVersion:@"HTTP/1.1"
                                  headerFields:@{@"Content-Length" : @(body.length).stringValue}];
    [self.client URLProtocol:self didReceiveResponse:r cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:body];
    [self.client URLProtocolDidFinishLoading:self];
}
- (void)stopLoading {
}
@end
int main(void) {
    @autoreleasepool {
        NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        c.protocolClasses = @[ OfflineProtocol.class ];
        c.URLCache = nil;
        c.HTTPCookieStorage = nil;
        FolioSessionRouter *router = [FolioSessionRouter new];
        NSURLSession *s = [NSURLSession sessionWithConfiguration:c delegate:router delegateQueue:nil];
        NSMutableDictionary *states = [NSMutableDictionary dictionary];
        for (NSString *name in @[ @"one", @"two", @"missing", @"four" ]) {
            FolioOneDriveSession *d = [FolioOneDriveSession new];
            d.done = dispatch_semaphore_create(0);
            d.bytes = [NSMutableData data];
            states[name] = d;
            NSURLSessionDataTask *t =
                [s dataTaskWithURL:[NSURL URLWithString:[@"https://fixture.invalid/"
                                                            stringByAppendingString:name]]];
            [router bind:t state:d];
            [t resume];
        }
        for (NSString *name in states) {
            FolioOneDriveSession *d = states[name];
            if (dispatch_semaphore_wait(d.done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)))
                return 1;
            if ([name isEqual:@"missing"]) {
                if (d.status != 404 || d.bytes.length)
                    return 2;
            } else if (d.status != 200 || ![d.bytes isEqual:[name dataUsingEncoding:NSUTF8StringEncoding]])
                return 3;
        }
        [s invalidateAndCancel];
        if (router.handlers.count)
            return 4;
        puts("Session routing: 4 tasks, independent data and status, no pending handlers.");
    }
    return 0;
}
