#import "EnginePrivate.h"
// Private progress, scheduling, and in-job cache; all URLs remain local except their approved GET.

@implementation FolioWave {
    NSCondition *_condition;
    NSMutableDictionary<NSString *, NSNumber *> *_hosts;
    NSMutableDictionary<NSUUID *, void (^)(void)> *_watches;
    BOOL _cancelled;
}
- (instancetype)init {
    if ((self = [super init])) {
        _connections = [NSMutableDictionary dictionary];
        _sessions = [NSMutableDictionary dictionary];
        _condition = [NSCondition new];
        _hosts = [NSMutableDictionary dictionary];
        _watches = [NSMutableDictionary dictionary];
    }
    return self;
}
- (BOOL)cancelled {
    [_condition lock];
    BOOL answer = _cancelled;
    [_condition unlock];
    return answer;
}
- (BOOL)acquireHost:(NSString *)host until:(NSTimeInterval)cutoff {
    if (!host.length)
        return NO;
    [_condition lock];
    BOOL ok = NO;
    while (!_cancelled) {
        NSTimeInterval left = MIN(cutoff, self.deadline) - NSProcessInfo.processInfo.systemUptime;
        if (left <= 0)
            break;
        NSUInteger count = [_hosts[host] unsignedIntegerValue];
        if (count < 2) {
            _hosts[host] = @(count + 1);
            ok = YES;
            break;
        }
        [_condition waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:MIN(0.1, left)]];
    }
    [_condition unlock];
    return ok;
}
- (void)releaseHost:(NSString *)host {
    if (!host.length)
        return;
    [_condition lock];
    NSUInteger n = [_hosts[host] unsignedIntegerValue];
    if (n > 1)
        _hosts[host] = @(n - 1);
    else
        [_hosts removeObjectForKey:host];
    [_condition broadcast];
    [_condition unlock];
}
- (NSUUID *)watchCancellation:(void (^)(void))block {
    NSUUID *key = [NSUUID UUID];
    [_condition lock];
    BOOL run = _cancelled;
    if (!run)
        _watches[key] = [block copy];
    [_condition unlock];
    if (run && block)
        block();
    return key;
}
- (void)unwatch:(NSUUID *)token {
    if (!token)
        return;
    [_condition lock];
    [_watches removeObjectForKey:token];
    [_condition unlock];
}
- (void)cancel {
    [_condition lock];
    _cancelled = YES;
    NSArray *a = _watches.allValues;
    [_watches removeAllObjects];
    [_condition broadcast];
    [_condition unlock];
    for (void (^b)(void) in a)
        b();
}
- (BOOL)pauseFor:(NSTimeInterval)delay {
    NSTimeInterval earliest = NSProcessInfo.processInfo.systemUptime + delay;
    [_condition lock];
    while (!_cancelled && NSProcessInfo.processInfo.systemUptime < earliest && earliest < self.deadline)
        [_condition
            waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:MIN(0.1,
                                                                   MAX(0, earliest - NSProcessInfo.processInfo
                                                                                         .systemUptime))]];
    BOOL go =
        !_cancelled && earliest < self.deadline && NSProcessInfo.processInfo.systemUptime < self.deadline;
    [_condition unlock];
    return go;
}
@end

@implementation FolioRemoteImage
- (FolioMissingImage *)missingImageWithNetwork:(BOOL)network {
    FolioMissingImage *image = [FolioMissingImage new];
    image.slot = self.slot;
    image.host = [NSURLComponents componentsWithString:self.ref].host;
    image.httpStatus = self.status;
    image.reasonKey = network && self.eligible && !self.lastWave ? @"download.waiting" : self.reasonKey;
    if (!image.reasonKey && !image.httpStatus)
        image.reasonKey = network ? @"download.unavailable" : @"download.offline";
    return image;
}
@end

@implementation FolioImageJob
- (instancetype)init {
    if ((self = [super init])) {
        _slots = [NSMutableDictionary dictionary];
        _coverReferences = [NSMutableSet set];
        _items = [NSMutableDictionary dictionary];
        _ordered = [NSMutableArray array];
    }
    return self;
}
- (void)cancel {
    self.cancelled = YES;
    [self.wave cancel];
    NSTask *t = self.archiver;
    @try {
        if (t.running)
            [t terminate];
    } @catch (NSException *e) {
    }
}
- (void)resetCancellationAfterCompletion {
    NSAssert(!self.wave && !self.archiver.running, @"Worker must have finished");
    self.cancelled = NO;
}
- (void)discardAfterCompletion {
    // A manual wave owns its files until the worker has joined the transfer queue.
    if (self.wave) {
        [self cancel];
        return;
    }
    self.sourceHash = nil;
    self.planned = NO;
    self.preparedForExport = NO;
    self.downloaded = 0;
    self.overBudget = NO;
    [self.slots removeAllObjects];
    [self.coverReferences removeAllObjects];
    self.reserveChangedOrder = NO;
    [self.items removeAllObjects];
    [self.ordered removeAllObjects];
    NSURL *root = self.cacheRoot;
    self.cacheRoot = nil;
    if (root)
        [NSFileManager.defaultManager removeItemAtURL:root error:nil];
}
- (void)dealloc {
    if (_cacheRoot)
        [NSFileManager.defaultManager removeItemAtURL:_cacheRoot error:nil];
}
@end

// Only rewrite recognized public file links. Leave signed CDN queries byte-for-byte intact.
NSURL *imageRequestURL(NSString *ref) {
    NSString *absolute = [ref hasPrefix:@"//"] ? [@"https:" stringByAppendingString:ref] : ref;
    NSURLComponents *c = [NSURLComponents componentsWithString:absolute];
    if ([c.scheme.lowercaseString isEqual:@"http"] && !c.port)
        c.scheme = @"https";
    if (!initialHTTPImage(c))
        return nil;
    c.fragment = nil;
    NSString *h = c.host.lowercaseString;
    if (([h isEqual:@"www.dropbox.com"] || [h isEqual:@"dropbox.com"]) &&
        ([c.path hasPrefix:@"/s/"] || [c.path hasPrefix:@"/scl/fi/"])) {
        NSMutableArray *query = [NSMutableArray array];
        for (NSString *pair in [c.percentEncodedQuery componentsSeparatedByString:@"&"]) {
            NSString *k = [pair componentsSeparatedByString:@"="].firstObject;
            if (pair.length && ![k isEqual:@"dl"] && ![k isEqual:@"raw"])
                [query addObject:pair];
        }
        [query addObject:@"raw=1"];
        c.percentEncodedQuery = [query componentsJoinedByString:@"&"];
    } else if ([h isEqual:@"drive.google.com"] &&
               [c.path rangeOfString:@"^/file/d/[A-Za-z0-9_-]+/(view|preview)/?$"
                             options:NSRegularExpressionSearch]
                       .location != NSNotFound) {
        NSString *identifier = [c.path componentsSeparatedByString:@"/"][3];
        NSMutableArray *q =
            [NSMutableArray arrayWithObjects:[NSURLQueryItem queryItemWithName:@"export" value:@"download"],
                                             [NSURLQueryItem queryItemWithName:@"id" value:identifier], nil];
        for (NSURLQueryItem *item in c.queryItems)
            if ([item.name isEqual:@"resourcekey"])
                [q addObject:item];
        c.path = @"/uc";
        c.queryItems = q;
    } else if ([h isEqual:@"github.com"] &&
               [c.path rangeOfString:@"^/[^/]+/[^/]+/blob/.+" options:NSRegularExpressionSearch].location !=
                   NSNotFound) {
        if ([@[ @"jpg", @"jpeg", @"png", @"gif", @"webp", @"avif" ]
                containsObject:c.path.pathExtension.lowercaseString])
            c.percentEncodedQuery = @"raw=true";
    }
    return c.URL;
}
BOOL initialHTTPImage(NSURLComponents *u) {
    return
        [u.scheme.lowercaseString isEqual:@"https"] && !u.user && !u.password &&
        (!u.port || u.port.integerValue == 443) && u.host.length && u.host.length <= 253 &&
        [u.host containsString:@"."] &&
        [u.host rangeOfString:@"^[A-Za-z0-9.-]+$" options:NSRegularExpressionSearch].location != NSNotFound;
}
NSTimeInterval monotonic(void) { return NSProcessInfo.processInfo.systemUptime; }
NSTimeInterval retryAfterValue(NSString *s) {
    if (!s.length)
        return -1;
    NSScanner *scan = [NSScanner scannerWithString:s];
    double delay = 0;
    if ([scan scanDouble:&delay] && scan.isAtEnd && delay >= 0)
        return delay;
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    f.dateFormat = @"EEE, dd MMM yyyy HH:mm:ss 'GMT'";
    NSDate *d = [f dateFromString:s];
    return d ? MAX(0, d.timeIntervalSinceNow) : -1;
}
