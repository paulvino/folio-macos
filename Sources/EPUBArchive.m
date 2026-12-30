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
    [self finishArchive:input original:original alternateLayout:nil originalBeforeLayout:nil to:url exclusive:exclusive];
}
// Returns 0 (normal), 1 (compact typography), or 2 (source typography).
// Every candidate is evaluated using the same raster limits and budget clock.
- (NSUInteger)finishArchive:(NSDictionary *)input original:(NSData *)original
          alternateLayout:(NSDictionary *(^)(BOOL compact))alternateLayout
          originalBeforeLayout:(NSData *)originalBeforeLayout to:(NSURL *)url exclusive:(BOOL)exclusive {
    self.preparedArchive = nil;
    NSUInteger layoutChoice=0;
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
    NSDictionary *types = [Publication inspectFiles:input checkpoint:checkpoint];
    // Safe reuse only for the exact same immutable byte map, never for a
    // merely similar publication or a map with a changed OPF or resource.
    NSDictionary *initialTypes=types;
    NSMutableDictionary *files = [input mutableCopy];
    NSMutableDictionary *edges = [NSMutableDictionary dictionary];
    NSMutableDictionary *paths=[NSMutableDictionary dictionary], *newMedia=[NSMutableDictionary dictionary];
    NSMutableSet *reservedNames=[NSMutableSet set];
    for (NSString *p in files) {
        [reservedNames addObject:p.precomposedStringWithCanonicalMapping.lowercaseString];
        for (NSString *parent=p.stringByDeletingLastPathComponent;parent.length;
             parent=parent.stringByDeletingLastPathComponent)
            [reservedNames addObject:parent.precomposedStringWithCanonicalMapping.lowercaseString];
    }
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
                NSString *converted=mimes()[ext];
                if (![converted isEqual:mime]) {
                    if (![@[@"image/jpeg",@"image/png"] containsObject:converted])
                        fail(FolioString(@"image.bounds"));
                    NSString *stem=path.stringByDeletingPathExtension;
                    NSString *target=[stem stringByAppendingPathExtension:ext];
                    NSUInteger serial=0;
                    NSString *originalKey=path.precomposedStringWithCanonicalMapping.lowercaseString;
                    while ([reservedNames containsObject:target.precomposedStringWithCanonicalMapping.lowercaseString] &&
                           ![target.precomposedStringWithCanonicalMapping.lowercaseString isEqual:originalKey])
                        target=[[stem stringByAppendingFormat:@"-folio-%lu",(unsigned long)++serial] stringByAppendingPathExtension:ext];
                    [reservedNames addObject:target.precomposedStringWithCanonicalMapping.lowercaseString];
                    paths[path]=target; newMedia[path]=converted;
                    self.rasterSources[target]=input[path];
                    mime=converted;
                }
                files[path] = scaled;
            }
            edge = rasterEdge(files[path],mime,&still);
            if (edge > FolioImageEdge) fail(FolioString(@"image.bounds"));
            expanded += [files[path] length];
            if (expanded > 320*1024*1024) fail(FolioString(@"budget.stop"));
            changed = YES;
        }
        if (still && [@[@"image/jpeg",@"image/png"] containsObject:mime] && edge >= 640 &&
            [files[path] length] >= 98304) edges[paths[path] ?: path] = @(edge);
    }
    NSDictionary *scaledImages=nil;
    if (alternateLayout && changed) {
        NSMutableDictionary *scaled=[NSMutableDictionary dictionary];
        for (NSString *path in types) if (files[path]!=input[path]) scaled[path]=files[path];
        scaledImages=scaled;
    }
    if (paths.count) {
        checkpoint();
        files=[[Publication remapRasters:files types:types paths:paths media:newMedia
                             checkpoint:checkpoint resultTypes:&types] mutableCopy];
        checkpoint();
    }
    // Metadata belongs to the same candidate as the compressed archive.
    // A real content change can add a few bytes to the OPF; stamp it before
    // choosing by the complete ZIP length, not after the budget decision.
    NSMutableDictionary *(^ready)(NSDictionary *)=^NSMutableDictionary *(NSDictionary *candidate) {
        NSMutableDictionary *prepared=[candidate mutableCopy];
        if (self.finalizePublicationMetadata) self.finalizePublicationMetadata(prepared);
        return prepared;
    };
    NSData *archive = changed ? nil : original;
    if (!archive || archive.length > EPUBBudget) {
        @autoreleasepool {
            NSMutableDictionary *candidate=ready(files);
            NSData *packed = PackPublication(candidate,checkpoint);
            if (!archive || packed.length < archive.length) {
                files=candidate;
                archive=packed;
            }
        }
    }
    best = archive.length;
    report();
    if (best > EPUBBudget) {
        NSDictionary *merged = [Publication mergeDuplicates:files types:types checkpoint:checkpoint];
        if (merged) @autoreleasepool {
            NSMutableDictionary *candidate=ready(merged);
            NSData *packed = PackPublication(candidate,checkpoint);
            if (packed.length < best) {
                files=candidate;
                archive=packed;
                best=packed.length;
                report();
            }
        }
    }
    // Before sacrificing image quality, try the same mandatory edits with
    // more compact typography, then with the original paragraph layout. The
    // alternatives share the already resized rasters and never undo a cover
    // edit or a metadata change. Avoid reopening or mutating the source file.
    if (best>EPUBBudget && alternateLayout) for (NSUInteger choice=1;choice<=2 && best>EPUBBudget;choice++) @autoreleasepool {
        checkpoint();
        NSDictionary *base=alternateLayout(choice==1);
        NSMutableDictionary *candidate=[base mutableCopy];
        [candidate addEntriesFromDictionary:scaledImages ?: @{}];
        NSDictionary *candidateTypes=[Publication inspectFiles:base checkpoint:checkpoint];
        if (paths.count) {
            candidate=[[Publication remapRasters:candidate types:candidateTypes paths:paths media:newMedia
                                  checkpoint:checkpoint resultTypes:&candidateTypes] mutableCopy];
        }
        // Byte-identical to an already admissible source when no mandatory
        // resize or user edits were needed. The final verifier still runs.
        NSData *packed=choice==2 && !changed ? originalBeforeLayout : nil;
        if (!packed || packed.length>EPUBBudget) {
            candidate=ready(candidate);
            NSData *trial=PackPublication(candidate,checkpoint);
            if (!packed || trial.length<packed.length) packed=trial;
            if (packed.length>EPUBBudget) {
                NSDictionary *merged=[Publication mergeDuplicates:candidate types:candidateTypes checkpoint:checkpoint];
                if (merged) {
                    NSMutableDictionary *dedup=ready(merged);
                    NSData *trial=PackPublication(dedup,checkpoint);
                    if (trial.length<packed.length) { candidate=dedup; packed=trial; }
                }
            }
        }
        if (packed.length<best) {
            files=candidate; types=candidateTypes; archive=packed; best=packed.length;
            layoutChoice=choice; report();
        }
    }
    NSMutableDictionary *weights = [NSMutableDictionary dictionary];
    if (best > EPUBBudget) for (NSString *path in edges) @autoreleasepool {
        checkpoint();
        if (files[path]) weights[path] = @(PackedLengthChecked(files[path],checkpoint));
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
        // Keep the accepted file map/weights until the complete new archive
        // is actually smaller. Images share NSData objects until replaced.
        NSMutableDictionary *candidate=[files mutableCopy], *candidateWeights=[weights mutableCopy];
        for (NSString *path in order) @autoreleasepool {
            checkpoint();
            BOOL png = [types[path] isEqual:@"image/png"];
            NSUInteger edge = [edges[path] unsignedIntegerValue], weight = [weights[path] unsignedIntegerValue];
            if (weight < 98304 || (png && (pass != 1 || edge <= caps[pass]))) continue;
            NSData *source = self.rasterSources[path] ?: input[path];
            NSData *trial = render(source,png,MIN(edge,caps[pass]),qualities[pass]);
            NSUInteger cost = PackedLengthChecked(trial,checkpoint);
            if (cost >= weight || trial.length > [candidate[path] length]) continue;
            candidate[path] = trial;
            candidateWeights[path] = @(cost);
            saved += weight-cost;
            if (saved >= best-EPUBBudget) break;
        }
        if (!saved) continue;
        if (self.finalizePublicationMetadata) self.finalizePublicationMetadata(candidate);
        NSData *trial = PackPublication(candidate,checkpoint);
        if (trial.length < best) {
            files=candidate;
            weights=candidateWeights;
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
        VerifyPublicationZIP(archive,files,checkpoint);
        // ZIP verification proves every entry is byte-identical to files.
        // The map was already inspected at the beginning if still unchanged.
        NSDictionary *finalTypes=[files isEqualToDictionary:input] ? initialTypes :
            [Publication inspectFiles:files checkpoint:checkpoint];
        for (NSString *path in finalTypes) @autoreleasepool {
            checkpoint();
            NSString *mime = finalTypes[path];
            if (![mime hasPrefix:@"image/"] || [mime isEqual:@"image/svg+xml"]) continue;
            BOOL still;
            if (rasterEdge(files[path],mime,&still) > FolioImageEdge)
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
    return layoutChoice;
}
@end
