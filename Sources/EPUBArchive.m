#import "EnginePrivate.h"
#import "Publication.h"
#import "PublicationZIP.h"
#include <sys/stat.h>
#include <unistd.h>
#include <time.h>
static const NSUInteger EPUBBudget = 24000000;
NSData *encodeRaster(CGImageRef bits, BOOL png, CGFloat quality);

@implementation BookEngine (EPUBArchive)
- (void)zipAt:(NSURL *)tmp archive:(NSURL *)zip args:(NSArray *)args {
    [self validateCancelled];
    NSTask *p = [NSTask new];
    p.executableURL = [NSURL fileURLWithPath:@"/usr/bin/zip"];
    p.currentDirectoryURL = tmp;
    p.arguments = args;
    p.environment = @{@"PATH" : @"/usr/bin:/bin"};
    dispatch_semaphore_t exited = dispatch_semaphore_create(0);
    p.terminationHandler = ^(NSTask *task) {
        dispatch_semaphore_signal(exited);
    };
    NSError *e = nil;
    if (![p launchAndReturnError:&e])
        fail(e.localizedDescription);
    self.imageJob.archiver = p;
    @try {
        if (self.imageJob.cancelled)
            [self.imageJob cancel];
        if (dispatch_semaphore_wait(exited,dispatch_time(DISPATCH_TIME_NOW,60*NSEC_PER_SEC))) {
            if (p.running) [p terminate];
            fail(FolioString(@"budget.stop"));
        }
    } @finally {
        self.imageJob.archiver = nil;
    }
    [self validateCancelled];
    if (p.terminationStatus != 0)
        fail(FolioString(@"archive.failed"));
}

// The same immutable snapshot crosses the review sheet and the CLI boundary.
// Always stage on the destination volume, even when TMPDIR is on another disk.
- (BOOL)commitArchive:(NSURL *)url exclusive:(BOOL)exclusive error:(NSError **)error {
    NSData *bytes = self.preparedArchive;
    NSURL *stage = child(url.URLByDeletingLastPathComponent,
                         [@".folio-" stringByAppendingString:NSUUID.UUID.UUIDString]);
    int fd = -1;
    int failure = EINVAL;
    if (bytes && url.isFileURL) {
        fd = open(stage.fileSystemRepresentation,O_WRONLY|O_CREAT|O_EXCL,0600);
        failure = fd < 0 ? errno : 0;
    }
    if (fd >= 0) {
        NSUInteger offset = 0;
        while (!failure && offset < bytes.length) {
            if (self.imageJob.cancelled) { failure = ECANCELED; break; }
            ssize_t n = write(fd,(const Byte *)bytes.bytes+offset,MIN(262144,bytes.length-offset));
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) failure = n ? errno : EIO;
            else offset += n;
#ifdef FOLIO_TEST_TRANSPORT
            if (getenv("FOLIO_TEST_ENOSPC")) failure = ENOSPC;
#endif
        }
        struct stat st;
        if (!failure && (fsync(fd) || fstat(fd,&st))) failure = errno;
        if (!failure && st.st_size != bytes.length) failure = EIO;
        if (close(fd) && !failure) failure = errno;
        if (self.imageJob.cancelled) failure = ECANCELED;
        if (!failure && renamex_np(stage.fileSystemRepresentation,url.fileSystemRepresentation,
                                   exclusive ? RENAME_EXCL : 0)) failure = errno;
        if (failure) unlink(stage.fileSystemRepresentation);
    }
    if (failure && error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:failure userInfo:nil];
    return !failure;
}

static NSUInteger rasterEdge(NSData *data, NSString *mime, BOOL *still) {
    NSString *expected = @{@"image/jpeg":@"public.jpeg", @"image/png":@"public.png",
                           @"image/gif":@"com.compuserve.gif", @"image/webp":@"org.webmproject.webp",
                           @"image/avif":@"public.avif"}[mime];
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data,NULL);
    if (!src) fail(FolioString(@"image.resize"));
    @try {
        size_t count = CGImageSourceGetCount(src);
        if (!count || count > 200 || ![expected isEqual:(__bridge NSString *)CGImageSourceGetType(src)] ||
            CGImageSourceGetStatus(src) != kCGImageStatusComplete) fail(FolioString(@"image.resize"));
        *still = count == 1;
        NSUInteger pixels = 0, edge = 0;
        for (size_t i=0;i<count;i++) @autoreleasepool {
            NSDictionary *p = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src,i,NULL));
            NSUInteger w = [p[(__bridge NSString *)kCGImagePropertyPixelWidth] unsignedIntegerValue];
            NSUInteger h = [p[(__bridge NSString *)kCGImagePropertyPixelHeight] unsignedIntegerValue];
            if (!w || !h || MAX(w,h)>16000 || (pixels += w*h)>50000000)
                fail(FolioString(@"image.bounds"));
            edge = MAX(edge,MAX(w,h));
        }
        return edge;
    } @finally { CFRelease(src); }
}

static NSData *render(NSData *source, BOOL png, NSUInteger edge, CGFloat quality) {
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)source,NULL);
    if (!src) fail(FolioString(@"image.resize"));
    NSDictionary *options = @{(__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
                              (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform:@YES,
                              (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:@(edge)};
    CGImageRef bits = CGImageSourceCreateThumbnailAtIndex(src,0,(__bridge CFDictionaryRef)options);
    CFRelease(src);
    if (!bits) fail(FolioString(@"image.resize"));
    @try {
        NSData *result = encodeRaster(bits,png,quality);
        if (!result) fail(FolioString(@"image.save"));
        return result;
    } @finally { CGImageRelease(bits); }
}

- (void)finishArchive:(NSDictionary *)input original:(NSData *)original to:(NSURL *)url
             exclusive:(BOOL)exclusive {
    self.preparedArchive = nil;
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 120;
    clock_t start = clock();
    __block NSUInteger best = original.length;
    NSString *(^sizeError)(void) = ^{
        return [NSString stringWithFormat:FolioString(@"budget.error"),(unsigned long)EPUBBudget,(unsigned long)best];
    };
    void (^checkpoint)(void) = ^{
        [self validateCancelled];
        if (NSProcessInfo.processInfo.systemUptime > deadline || (clock()-start)/(double)CLOCKS_PER_SEC > 90)
            fail(best > EPUBBudget ? [@[FolioString(@"budget.stop"),sizeError()] componentsJoinedByString:@" "] :
                 FolioString(@"budget.stop"));
    };
    void (^report)(void) = ^{
        if (self.progress) self.progress((FolioProgress){FolioBudget,best,EPUBBudget});
        checkpoint();
    };
    if (best) report();
    else if (self.progress) self.progress((FolioProgress){ .stage = FolioZip });
    checkpoint();
    NSDictionary *types = [Publication inspectFiles:input];
    NSMutableDictionary *files = [input mutableCopy];
    NSMutableDictionary *edges = [NSMutableDictionary dictionary];
    BOOL changed = NO;
    NSUInteger expanded = 0;
    for (NSData *file in input.objectEnumerator) expanded += file.length;
    for (NSString *path in types) @autoreleasepool {
        checkpoint();
        NSString *mime = types[path];
        if (![mime hasPrefix:@"image/"] || [mime isEqual:@"image/svg+xml"]) continue;
        BOOL still;
        NSUInteger edge = rasterEdge(files[path],mime,&still);
        if (edge > FolioImageEdge) {
            expanded -= [files[path] length];
            if (still && [@[@"image/jpeg",@"image/png"] containsObject:mime])
                files[path] = render(files[path],[mime isEqual:@"image/png"],FolioImageEdge,.90);
            else {
                NSString *ext = [mime substringFromIndex:6];
                NSData *scaled = smallerImage(files[path],&ext,NO);
                if (![mimes()[ext] isEqual:mime]) fail(FolioString(@"image.bounds"));
                files[path] = scaled;
            }
            edge = rasterEdge(files[path],mime,&still);
            if (edge > FolioImageEdge) fail(FolioString(@"image.bounds"));
            expanded += [files[path] length];
            if (expanded > 320*1024*1024) fail(FolioString(@"budget.stop"));
            changed = YES;
        }
        if (still && [@[@"image/jpeg",@"image/png"] containsObject:mime] && edge >= 640 &&
            [files[path] length] >= 98304) edges[path] = @(edge);
    }
    NSData *archive = changed ? nil : original;
    if (!archive || archive.length > EPUBBudget) {
        @autoreleasepool {
            NSData *packed = PackPublication(files,checkpoint);
            if (!archive || packed.length < archive.length) archive = packed;
        }
    }
    best = archive.length;
    report();
    if (best > EPUBBudget) {
        NSDictionary *merged = [Publication mergeDuplicates:files types:types];
        if (merged) @autoreleasepool {
            NSData *packed = PackPublication(merged,checkpoint);
            if (packed.length < best) {
                files = [merged mutableCopy];
                archive = packed;
                best = packed.length;
                report();
            }
        }
    }
    NSMutableDictionary *weights = [NSMutableDictionary dictionary];
    if (best > EPUBBudget) for (NSString *path in edges) @autoreleasepool {
        checkpoint();
        if (files[path]) weights[path] = @(PackedLength(files[path]));
    }
    // Per-entry savings guide selection only. Always measure the complete new ZIP.
    const NSUInteger caps[] = {FolioImageEdge,1080,960};
    const CGFloat qualities[] = {.86,.80,.74};
    for (NSUInteger pass=0; pass<3 && best>EPUBBudget; pass++) @autoreleasepool {
        NSArray *order = [weights.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a,NSString *b) {
            NSComparisonResult r = [weights[b] compare:weights[a]];
            return r == NSOrderedSame ? [a compare:b] : r;
        }];
        NSUInteger saved = 0;
        for (NSString *path in order) @autoreleasepool {
            checkpoint();
            BOOL png = [types[path] isEqual:@"image/png"];
            NSUInteger edge = [edges[path] unsignedIntegerValue], weight = [weights[path] unsignedIntegerValue];
            if (weight < 98304 || (png && (pass != 1 || edge <= caps[pass]))) continue;
            NSData *source = self.rasterSources[path] ?: input[path];
            NSData *trial = render(source,png,MIN(edge,caps[pass]),qualities[pass]);
            NSUInteger cost = PackedLength(trial);
            if (cost >= weight || trial.length > [files[path] length]) continue;
            files[path] = trial;
            weights[path] = @(cost);
            saved += weight-cost;
            if (saved >= best-EPUBBudget) break;
        }
        if (!saved) continue;
        NSData *trial = PackPublication(files,checkpoint);
        if (trial.length < best) {
            archive = trial;
            best = trial.length;
            report();
        }
    }
    if (best > EPUBBudget)
        fail(sizeError());
    @autoreleasepool {
#ifdef FOLIO_TEST_TRANSPORT
        if (getenv("FOLIO_TEST_INVALID_ZIP"))
            archive = [archive subdataWithRange:NSMakeRange(0,archive.length-1)];
#endif
        NSDictionary *verified = ReadPublicationZIP(archive);
        if (![verified isEqual:files]) fail(FolioString(@"archive.failed"));
        NSDictionary *finalTypes = [Publication inspectFiles:verified];
        for (NSString *path in finalTypes) @autoreleasepool {
            checkpoint();
            NSString *mime = finalTypes[path];
            if (![mime hasPrefix:@"image/"] || [mime isEqual:@"image/svg+xml"]) continue;
            BOOL still;
            if (rasterEdge(verified[path],mime,&still) > FolioImageEdge)
                fail(FolioString(@"image.bounds"));
        }
    }
    checkpoint();
    self.preparedArchive = [archive copy];
    [self.journal outputBytes:best];
    [self.journal stage:self.previewOnly ? FPreview : FSave];
    NSError *error = nil;
    if (!self.previewOnly && ![self commitArchive:url exclusive:exclusive error:&error])
        fail([NSString stringWithFormat:FolioString(@"engine.save"), strerror((int)error.code)]);
}
@end
