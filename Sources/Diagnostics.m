#import "Localization.h"
#import "Diagnostics.h"
#import <AppKit/AppKit.h>
#import <sys/file.h>
#import <sys/stat.h>
#import <unistd.h>

// Fixed-width local format v1. No pointers, strings, arbitrary dictionaries or padding.
// 10 full records use less than 500 kB. mtime is used only for eviction.
typedef struct {
    uint32_t stage, elapsed, slot, attempts, failure;
} Event;
typedef struct {
    uint32_t schema, major, minor, patch, build, osMajor, osMinor, osPatch, arm;
    uint32_t result, duration, input, output, chapters, images, count, omitted;
    Event events[2048];
} Record;
static const NSUInteger headerSize = offsetof(Record, events);
static dispatch_queue_t writer(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("app.folio.history", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}
static NSURL *directory(void) {
    NSURL *base = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                       inDomains:NSUserDomainMask]
                      .firstObject;
    NSString *domain = NSBundle.mainBundle.bundleIdentifier;
    if (![domain hasPrefix:@"app.folio.htmltoepub.beta"] && ![domain hasPrefix:@"app.folio.uitest."])
        domain = @"app.folio.htmltoepub";
    return [base URLByAppendingPathComponent:[domain stringByAppendingPathComponent:@"Operations"] isDirectory:YES];
}
static BOOL locked(void (^body)(NSURL *, NSArray<NSURL *> *)) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *root = directory();
    if (!root || ![fm createDirectoryAtURL:root
                     withIntermediateDirectories:YES
                                      attributes:@{
                                          NSFilePosixPermissions : @0700
                                      }
                                           error:NULL])
        return NO;
    int fd = open(root.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0)
        return NO;
    @try {
        for (int attempt = 0; flock(fd, LOCK_EX | LOCK_NB); attempt++) {
            if (errno != EWOULDBLOCK || attempt >= 20)
                return NO;
            usleep(2000);
        }
        NSArray *files = [fm contentsOfDirectoryAtURL:root
                           includingPropertiesForKeys:@[
                               NSURLContentModificationDateKey, NSURLFileSizeKey, NSURLIsRegularFileKey,
                               NSURLIsSymbolicLinkKey
                           ]
                                              options:0
                                                error:NULL];
        if (!files)
            return NO;
        NSMutableArray *kept = [NSMutableArray array];
        NSMutableDictionary *dates = [NSMutableDictionary dictionary];
        for (NSURL *url in files) {
            if (![url.pathExtension isEqual:@"f1"] ||
                ![[NSUUID alloc] initWithUUIDString:url.lastPathComponent.stringByDeletingPathExtension])
                continue;
            NSDictionary *v = [url resourceValuesForKeys:@[
                NSURLContentModificationDateKey, NSURLFileSizeKey, NSURLIsRegularFileKey,
                NSURLIsSymbolicLinkKey
            ]
                                                   error:NULL];
            NSDate *date = v[NSURLContentModificationDateKey];
            if (![v[NSURLIsRegularFileKey] boolValue] || [v[NSURLIsSymbolicLinkKey] boolValue])
                continue;
            if (!date || date.timeIntervalSinceNow < -604800 ||
                [v[NSURLFileSizeKey] unsignedLongLongValue] > sizeof(Record)) {
                if (![fm removeItemAtURL:url error:NULL])
                    return NO;
                continue;
            }
            dates[url] = date;
            [kept addObject:url];
        }
        [kept sortUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
            return [dates[b] compare:dates[a]];
        }];
        while (kept.count > 10) {
            if (![fm removeItemAtURL:kept.lastObject error:NULL])
                return NO;
            [kept removeLastObject];
        }
        body(root, kept);
        return YES;
    } @catch (NSException *exception) {
        return NO;
    } @finally {
        close(fd);
    }
}

static NSString *summary(NSUUID *identifier, NSData *data) {
    if (data.length < headerSize || data.length > sizeof(Record))
        return nil;
    const Record *r = data.bytes;
    NSArray *stages = @[
        FolioString(@"log.read"),
        FolioString(@"log.parse"),
        FolioString(@"log.gallery"),
        FolioString(@"log.export"),
        FolioString(@"log.selected"),
        FolioString(@"log.search"),
        FolioString(@"log.download"),
        FolioString(@"log.empty"),
        FolioString(@"log.temporary"),
        FolioString(@"log.denied"),
        FolioString(@"log.received"),
        FolioString(@"log.retry"),
        FolioString(@"log.links"),
        FolioString(@"log.text"),
        FolioString(@"log.restored"),
        FolioString(@"log.chapters"),
        FolioString(@"log.package"),
        FolioString(@"log.verify"),
        FolioString(@"log.checked"),
        FolioString(@"log.zip"),
        FolioString(@"log.preview"),
        FolioString(@"log.save"),
        FolioString(@"log.written"),
        FolioString(@"log.prepared"),
        FolioString(@"log.choose"),
        FolioString(@"log.collect"),
        FolioString(@"log.unavailable"),
        FolioString(@"log.epubOpen"),
        FolioString(@"log.epubOptimize"),
        FolioString(@"log.removeCover")
    ];
    NSArray *results =
        @[ FolioString(@"log.interrupted"), FolioString(@"log.success"), FolioString(@"log.skip"), FolioString(@"log.partial"), FolioString(@"action.cancel"), FolioString(@"log.error") ];
    NSArray *failures = @[
        @"", FolioString(@"log.transport"), @"HTTP 4xx", @"HTTP 5xx", FolioString(@"log.policy"), FolioString(@"log.resource"), FolioString(@"log.limit"),
        @"HTTP 429", FolioString(@"log.disabled")
    ];
    if (stages.count != FStageCount || r->schema != 1 || !r->count || r->count > 2048 ||
        headerSize + r->count * sizeof(Event) != data.length || r->result >= results.count || r->arm > 1)
        return nil;
    // Validate the entire record, even when only the last 32 KiB is
    // displayed or the brief numeric feedback summary is requested.
    for (NSUInteger i=0;i<r->count;i++)
        if (r->events[i].stage>=stages.count || r->events[i].failure>=failures.count)
            return nil;
    NSMutableString *s = [NSMutableString
        stringWithFormat:FolioString(@"log.header"),
                         stages[MIN(r->events[0].stage, FStageCount - 1)], identifier.UUIDString,
                         results[r->result], r->duration, r->major, r->minor, r->patch, r->build, r->osMajor,
                         r->osMinor, r->osPatch, r->arm ? @"arm64" : @"x86_64"];
    if (r->input) {
        FStage operation=r->events[0].stage;
        BOOL epub=operation==FEpubOpen || operation==FEpubOptimize;
        [s appendFormat:FolioString(epub ? @"log.epubInput" : @"log.input"),r->input];
    }
    if (r->chapters) {
        [s appendFormat:FolioString(@"log.chapterCount"), r->chapters];
        if (r->events[0].stage != FRead)
            [s appendFormat:FolioString(@"log.imageCount"), r->images];
        [s appendString:@"\n"];
    }
    if (r->output)
        [s appendFormat:FolioString(@"log.output"), r->output];
    // Keep the final checkpoints even for very large books. Drop only whole event rows.
    NSMutableArray *rows = [NSMutableArray array];
    NSUInteger size = [s lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + 100;
    BOOL omitted = r->omitted != 0;
    for (NSInteger i = r->count - 1; i >= 0; i--) {
        Event e = r->events[i];
        if (e.stage >= stages.count || e.failure >= failures.count)
            return nil;
        NSMutableString *line = [NSMutableString stringWithFormat:FolioString(@"log.event"), e.elapsed, stages[e.stage]];
        if (e.slot)
            [line appendFormat:e.stage == FEmpty ? FolioString(@"log.img") : FolioString(@"log.slot"), e.slot];
        if (e.attempts)
            [line appendFormat:FolioString(@"log.attempts"), e.attempts];
        if (e.failure)
            [line appendFormat:@" · %@", failures[e.failure]];
        [line appendString:@"\n"];
        size += [line lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        if (size > 32768) {
            omitted = YES;
            break;
        }
        [rows addObject:line];
    }
    if (omitted)
        [s appendString:FolioString(@"log.omitted")];
    for (NSString *row in rows.reverseObjectEnumerator)
        [s appendString:row];
    return s;
}

@implementation FolioLog {
    Record _record;
    NSTimeInterval _start;
    BOOL _persisted;
}
- (instancetype)init {
    if ((self = [super init])) {
        _identifier = NSUUID.UUID;
        _start = NSProcessInfo.processInfo.systemUptime;
        NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
        _record.schema = 1;
        NSBundle *bundle = NSBundle.mainBundle;
        NSString *version = [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"1.10.0";
        NSArray *parts = [version componentsSeparatedByString:@"."];
        _record.major = [parts[0] intValue];
        _record.minor = parts.count > 1 ? [parts[1] intValue] : 0;
        _record.patch = parts.count > 2 ? [parts[2] intValue] : 0;
        _record.build = [[bundle objectForInfoDictionaryKey:@"CFBundleVersion"] intValue] ?: 11;
        _record.osMajor = v.majorVersion;
        _record.osMinor = v.minorVersion;
        _record.osPatch = v.patchVersion;
#ifdef __arm64__
        _record.arm = 1;
#endif
    }
    return self;
}
- (void)inputBytes:(NSUInteger)value {
    _record.input = (uint32_t)MIN(value, UINT32_MAX);
}
- (void)outputBytes:(NSUInteger)value {
    _record.output = (uint32_t)MIN(value, UINT32_MAX);
}
- (void)chapters:(NSUInteger)value {
    _record.chapters = (uint32_t)value;
}
- (void)images:(NSUInteger)value {
    _record.images = (uint32_t)value;
}
- (uint32_t)elapsed {
    return (uint32_t)MIN(UINT32_MAX, (NSProcessInfo.processInfo.systemUptime - _start) * 1000);
}
- (void)append:(Event)e {
    if (_record.count == 2048) {
        _record.omitted = 1;
        // The operation header is never evicted. At the tail retain a
        // meaningful failure (or last attempt, if there was no failure)
        // even when a newer packaging/saving checkpoint arrives.
        Event last=_record.events[_record.count-1];
        if ((last.failure && !e.failure) ||
            (!last.failure && !e.failure && last.attempts && !e.attempts &&
             !_record.events[_record.count-2].failure))
            _record.events[_record.count-2]=last;
        _record.count--;
    }
    _record.events[_record.count++] = e;
}
- (void)event:(FStage)stage slot:(NSUInteger)slot attempts:(NSUInteger)attempts failure:(FFailure)failure {
    @synchronized(self) {
        if (_record.count >= 2000) {
            _record.omitted = 1;
            // Do not discard late diagnostics solely because a large book
            // filled the usual event quota. Reserve the tail for actionable
            // events and final checkpoints. Fixed-width retention is unchanged.
            if (!failure && !attempts) return;
        }
        [self append:(Event){stage, self.elapsed, (uint32_t)slot, (uint32_t)attempts, failure}];
    }
}
- (void)checkpoint {
    _record.duration = self.elapsed;
    NSData *snapshot = [NSData dataWithBytes:&_record length:headerSize + _record.count * sizeof(Event)];
    void (^save)(void) = ^{
        locked(^(NSURL *root, NSArray *files) {
            NSURL *url = [root
                URLByAppendingPathComponent:[self.identifier.UUIDString stringByAppendingString:@".f1"]];
            BOOL existing = [[files valueForKey:@"lastPathComponent"] containsObject:url.lastPathComponent];
            if (self->_persisted && !existing)
                return; // Cleared or evicted while running.
            if (!existing && files.count >= 10 &&
                ![NSFileManager.defaultManager removeItemAtURL:files.lastObject error:NULL])
                return;
            if ([snapshot writeToURL:url options:NSDataWritingAtomic error:NULL])
                self->_persisted = YES;
        });
    };
    if (NSThread.isMainThread && NSApp)
        dispatch_async(writer(), save);
    else
        dispatch_sync(writer(), save);
}
- (void)stage:(FStage)stage {
    @synchronized(self) {
        [self append:(Event){stage, self.elapsed, 0, 0, FNone}];
        [self checkpoint];
    }
}
- (void)finish:(FResult)result {
    @synchronized(self) {
        _record.result = result == FSuccess && self.partial ? FPartial : result;
        [self checkpoint];
    }
}
+ (void)flush {
    dispatch_sync(writer(), ^{
                  });
}
+ (BOOL)clear {
    __block BOOL ok = YES;
    return locked(^(NSURL *root, NSArray *files) {
               for (NSURL *file in files)
                   if (![NSFileManager.defaultManager removeItemAtURL:file error:NULL])
                       ok = NO;
           }) &&
           ok;
}
// Never attach the history export, its UUID, raw errors or book metadata.
+ (NSString *)feedbackSummary:(NSUUID *)identifier {
    [self flush];
    __block NSString *summaryText;
    locked(^(NSURL *root, NSArray *files) {
        for (NSURL *url in files) {
            NSUUID *key = [[NSUUID alloc] initWithUUIDString:url.lastPathComponent.stringByDeletingPathExtension];
            if (identifier && ![identifier isEqual:key]) continue;
            NSData *data = [NSData dataWithContentsOfURL:url];
            if (!summary(key, data)) break;
            const Record *r = data.bytes;
            Event last = r->events[r->count - 1], relevant=last;
            // Successful packaging does not explain an earlier failed
            // download. Keep final stage and most recent failure independent.
            BOOL foundAttempt=last.attempts!=0;
            for (NSInteger i=r->count-1;i>=0;i--) {
                Event e=r->events[i];
                if (e.failure) { relevant=e; break; }
                if (!foundAttempt && e.attempts) { relevant=e; foundAttempt=YES; }
            }
            summaryText = [NSString stringWithFormat:@"Operation %u, result %u, last stage %u, failure %u, attempts %u",
                           r->events[0].stage, r->result, last.stage, relevant.failure, relevant.attempts];
            break;
        }
    });
    return summaryText;
}
+ (NSArray *)reports:(NSUUID *)identifier {
    NSMutableArray *reports = [NSMutableArray array];
    BOOL ok = locked(^(NSURL *root, NSArray *files) {
        for (NSURL *url in files) {
            NSUUID *key =
                [[NSUUID alloc] initWithUUIDString:url.lastPathComponent.stringByDeletingPathExtension];
            if (identifier && ![key isEqual:identifier])
                continue;
            NSString *text = summary(key, [NSData dataWithContentsOfURL:url]);
            if (text)
                [reports addObject:text];
        }
    });
    return ok ? reports : nil;
}
@end
