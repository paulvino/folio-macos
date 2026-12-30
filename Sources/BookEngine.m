#include <sys/stat.h>
#include <errno.h>
#include <limits.h>
#import "EnginePrivate.h"
#import "PublicationZIP.h"
#include <fcntl.h>
#include <unistd.h>

NSString *FolioOutputName(NSURL *source, BOOL epub) {
    NSString *name = source.lastPathComponent;
    if (epub && name.length) return name;
    NSString *stem = name.stringByDeletingPathExtension;
    return [(stem.length ? stem : FolioString(@"save.defaultName")) stringByAppendingString:@".epub"];
}

BOOL FolioSameFile(NSURL *source, NSURL *target) {
    if (!source.isFileURL || !target.isFileURL) return NO;
    struct stat a, b;
    return !stat(source.fileSystemRepresentation, &a) && !stat(target.fileSystemRepresentation, &b)
        && a.st_dev == b.st_dev && a.st_ino == b.st_ino;
}

// Read exactly one bounded regular-file revision into owned, immutable bytes.
// The descriptor protects against atomic replacement; size/timestamps detect
// in-place edits during the read. O_NONBLOCK prevents waiting on a FIFO.
NSData *FolioCaptureFile(NSURL *url, NSUInteger limit, NSOperation *operation) {
    if (!url.isFileURL || operation.cancelled) return nil;
    int fd = open(url.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return nil;
    void *bytes = NULL;
    @try {
        struct stat before, after;
        if (fstat(fd,&before) || !S_ISREG(before.st_mode) || before.st_size <= 0 ||
            (uint64_t)before.st_size > limit) return nil;
        NSUInteger size = (NSUInteger)before.st_size;
        bytes = malloc(size);
        if (!bytes) return nil;
        for (NSUInteger offset=0; offset<size;) {
            if (operation.cancelled) return nil;
            ssize_t n=read(fd,(uint8_t *)bytes+offset,MIN(size-offset,256*1024));
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) return nil;
            offset+=(NSUInteger)n;
        }
        if (operation.cancelled || fstat(fd,&after) || after.st_size!=before.st_size ||
            before.st_mtimespec.tv_sec!=after.st_mtimespec.tv_sec ||
            before.st_mtimespec.tv_nsec!=after.st_mtimespec.tv_nsec ||
            before.st_ctimespec.tv_sec!=after.st_ctimespec.tv_sec ||
            before.st_ctimespec.tv_nsec!=after.st_ctimespec.tv_nsec) return nil;
        NSData *snapshot=[NSData dataWithBytesNoCopy:bytes length:size freeWhenDone:YES];
        bytes=NULL;
        return snapshot;
    } @finally {
        free(bytes);
        close(fd);
    }
}
static NSData *sourceDigest(NSData *bytes) {
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, hash);
    return [NSData dataWithBytes:hash length:sizeof hash];
}
@interface FolioHTMLSnapshot ()
@property(readwrite, copy) NSURL *url;
@property(readwrite, copy) NSData *bytes, *digest;
@end
@implementation FolioHTMLSnapshot
@end
@interface FolioCoverSnapshot ()
@property(readwrite, copy) NSURL *url;
@property(readwrite, copy) NSData *bytes;
@end
@implementation FolioCoverSnapshot
+ (instancetype)capture:(NSURL *)url {
    if (!oneOf(url.pathExtension.lowercaseString,@[@"jpg",@"jpeg",@"png",@"gif",@"webp",@"avif"])) return nil;
    // Keep the existing supported cover type/size restrictions.
    NSDictionary *attrs=[NSFileManager.defaultManager attributesOfItemAtPath:url.path error:NULL];
    if (![attrs.fileType isEqual:NSFileTypeRegular]) return nil;
    NSData *bytes=FolioCaptureFile(url,30*1024*1024,nil);
    if (!bytes) return nil;
    FolioCoverSnapshot *result=[FolioCoverSnapshot new];
    result.url=url;
    result.bytes=bytes;
    return result;
}
@end

@implementation FolioExportOptions
+ (instancetype)optionsFromDictionary:(NSDictionary *)values {
    FolioExportOptions *options = [FolioExportOptions new];
    options.network = [values[@"_network"] boolValue];
    options.allowPlaceholders = [values[@"_allowPlaceholders"] boolValue];
    if ([values[@"_replacements"] length])
        options.replacementDirectory = [NSURL fileURLWithPath:values[@"_replacements"] isDirectory:YES];
    NSMutableDictionary *m = [values mutableCopy];
    [m removeObjectsForKeys:@[ @"_network", @"_allowPlaceholders", @"_replacements" ]];
    options.metadata = m;
    return options;
}
@end
static NSUInteger chapterCount(NSArray *parts) {
    NSUInteger count = 0;
    for (FolioPart *part in parts)
        if ([part.role isEqual:@"chapter"])
            count++;
    return count;
}
@implementation BookEngine
+ (NSDictionary *)suggestMetadata:(NSURL *)u {
    return [self suggestMetadata:u operation:nil];
}
+ (NSDictionary *)suggestMetadata:(NSURL *)u operation:(NSOperation *)op {
    return [self suggestMetadata:u operation:op journal:[FolioLog new]];
}
+ (NSDictionary *)suggestMetadata:(NSURL *)u operation:(NSOperation *)op journal:(FolioLog *)log {
    return [self suggestMetadata:u operation:op journal:log snapshot:NULL];
}
+ (NSDictionary *)suggestMetadata:(NSURL *)u operation:(NSOperation *)op journal:(FolioLog *)log
                       snapshot:(FolioHTMLSnapshot **)snapshot {
    if (snapshot) *snapshot=nil;
    [log stage:FRead];
    FResult result = FError;
    @try {
        NSData *d = FolioCaptureFile(u,FolioHTMLLimit,op);
        if (op.cancelled)
            return @{};
        [log inputBytes:d.length];
        [log stage:FParse];
        xmlDocPtr x = parseHTML(d, u);
        @try {
            if (op.cancelled)
                return @{};
            [log chapters:chapterCount(planAO3(x, op)[@"parts"])];
            NSDictionary *metadata = op.cancelled ? @{} : metaFrom(x);
            if (op.cancelled) return @{};
            if (snapshot) {
                FolioHTMLSnapshot *source=[FolioHTMLSnapshot new];
                source.url=u;
                source.bytes=d;
                source.digest=sourceDigest(d);
                *snapshot=source;
            }
            result = FSuccess;
            return metadata;
        } @finally {
            xmlFreeDoc(x);
        }
    } @catch (NSException *e) {
        return @{@"_ao3Error" : e.reason ?: FolioString(@"ao3.instructions")};
    } @finally {
        [log finish:op.cancelled ? FCancel : result];
    }
}
- (NSData *)dataForCover:(NSURL *)cover {
    if (self.coverSnapshot) {
        if (![self.coverSnapshot.url isEqual:cover]) fail(FolioString(@"cover.corrupt"));
        return self.coverSnapshot.bytes;
    }
    return [FolioCoverSnapshot capture:cover].bytes;
}
- (void)note:(NSString *)msg {
    [self.notes addObject:msg];
}
// Use one physical path namespace for the selection and its children. In
// particular, Foundation may spell existing /tmp as /private/tmp, but leave
// a missing child lexical. Do not treat a dangling symlink as a missing file.
static NSString *physicalFile(NSString *path) {
    char resolved[PATH_MAX];
    if (!realpath(path.fileSystemRepresentation,resolved)) return nil;
    return [NSFileManager.defaultManager stringWithFileSystemRepresentation:resolved length:strlen(resolved)];
}
- (NSURL *)local:(NSString *)ref at:(NSURL *)from {
    NSString *p = ref.stringByRemovingPercentEncoding ?: ref;
    if ([p hasPrefix:@"/"] || [p hasPrefix:@"~"] || [p containsString:@"\\"] ||
        [p rangeOfString:@"\0"].location != NSNotFound)
        fail(fmt(FolioString(@"link.local"), ref));
    NSString *base = physicalFile(self.base.path);
    NSString *path = physicalFile(from.URLByDeletingLastPathComponent.path);
    NSString *prefix = [base hasSuffix:@"/"] ? base : [base stringByAppendingString:@"/"];
    if (!base || !path || (![path isEqual:base] && ![path hasPrefix:prefix]))
        fail(fmt(FolioString(@"link.outside"), ref));
    for (NSString *component in p.pathComponents) {
        if ([component isEqual:@"."] || [component isEqual:@"/"]) continue;
        if ([component isEqual:@".."])
            path = path.stringByDeletingLastPathComponent;
        else {
            path = [path stringByAppendingPathComponent:component];
            struct stat st;
            if (lstat(path.fileSystemRepresentation,&st) == 0) {
                if (S_ISLNK(st.st_mode)) path = physicalFile(path);
            } else if (errno != ENOENT) path = nil;
        }
        if (!path || (![path isEqual:base] && ![path hasPrefix:prefix]))
            fail(fmt(FolioString(@"link.outside"), ref));
    }
    if ([path isEqual:base]) fail(fmt(FolioString(@"link.outside"), ref));
    return [NSURL fileURLWithPath:path];
}
- (BOOL)reservedSlotWarning {
    FolioImageJob *job = self.imageJob;
    return job.coverReferences.count &&
           (self.manualCover || job.coverReferences.count > 1 || job.reserveChangedOrder ||
            job.slots.count > job.ordered.count);
}
- (void)resetRender {
    self.assets = [NSMutableDictionary dictionary];self.imageDigests=[NSMutableDictionary dictionary];
    self.media = [NSMutableDictionary dictionary];
    self.props = [NSMutableDictionary dictionary];
    self.notes = [NSMutableOrderedSet orderedSet];
    self.missingIDs = [NSMutableDictionary dictionary];
    self.renderedIds = [NSMutableDictionary dictionary];
    self.links = [NSMutableArray array];
    self.nassets = 0;
    self.total = 0;
    self.remoteFailures = 0;
    self.remote403 = 0;
    self.skippedImages = 0;
    self.imageCount = 0;
    self.resolvingLinks = NO;
    self.automaticCover = NULL;
    self.automaticAsset = nil;
    self.sourceCover = nil;
    self.sourceCoverVisible = NO;
    self.localApplied = 0;
    for (FolioPart *p in self.parts)
        self.props[p.file] = [NSMutableSet set];
}
- (void)validateCancelled {
    if (self.imageJob.cancelled)
        fail(FolioString(@"engine.cancelled"));
}
- (NSArray *)convert:(NSURL *)input to:(NSURL *)out metadata:(NSDictionary *)user cover:(NSURL *)cover {
    return [self build:input to:out options:[FolioExportOptions optionsFromDictionary:user] cover:cover];
}
- (NSArray *)exportBook:(NSURL *)input
                     to:(NSURL *)out
                options:(FolioExportOptions *)options
                  cover:(NSURL *)cover
                  error:(NSError **)error {
    @try {
        return [self build:input to:out options:options cover:cover];
    } @catch (NSException *e) {
        if (error)
            *error = [NSError errorWithDomain:@"app.folio.export"
                                         code:self.imageJob.cancelled ? NSUserCancelledError : 1
                                     userInfo:@{NSLocalizedDescriptionKey : e.reason ?: FolioString(@"engine.exportError")}];
        return nil;
    }
}
- (void)reuseDownloads:(FolioImageJob *)previous {
    self.previousDownloads = previous;
}
- (NSArray<FolioPicture *> *)preparePictures:(NSURL *)input options:(FolioExportOptions *)options
                                      error:(NSError **)error {
    self.collectingPictures = NO;
    self.pictures = [NSMutableArray array];
    self.pictureHashes = [NSMutableSet set];
    @try {
        return [self build:input to:nil options:options cover:nil];
    } @catch (NSException *exception) {
        if (error)
            *error = [NSError errorWithDomain:@"app.folio.pictures" code:1
                                     userInfo:@{NSLocalizedDescriptionKey:exception.reason ?: FolioString(@"engine.readError")}];
        return nil;
    } @finally {
        self.pictures = nil;
        self.pictureHashes = nil;
    }
}
- (NSArray *)build:(NSURL *)input to:(NSURL *)out options:(FolioExportOptions *)options cover:(NSURL *)cover {
    FolioLog *log = self.journal = [FolioLog new];
    [log stage:self.pictures ? FGallery : FExport];
    FolioCoverSnapshot *priorCover=self.coverSnapshot;
    @try {
        if (cover) {
            [log stage:FSelect];
            // CLI callers, which don't preview a cover in AppKit, still bind
            // the selected file before any expensive rendering/downloads.
            if (!self.coverSnapshot) self.coverSnapshot=[FolioCoverSnapshot capture:cover];
            if (!self.coverSnapshot || ![self.coverSnapshot.url isEqual:cover])
                fail(FolioString(@"cover.read"));
        }
        [log stage:FRead];
        NSArray *items = [self assemble:input to:out options:options cover:cover];
        if (self.pictures) {
            [self validateCancelled];
            if (!items.count && self.imageCount)
                log.partial = YES;
            [log stage:FPrepared];
            [log finish:items.count || log.partial ? FSuccess : FSkip];
        } else if (!self.previewOnly) {
            if (log.checked)
                [log stage:FWritten];
            [log finish:FSuccess];
        }
        return items;
    } @catch (NSException *exception) {
        [log finish:self.imageJob.cancelled ? FCancel : FError];
        @throw;
    } @finally {
        self.coverSnapshot=priorCover;
    }
}
- (NSArray *)assemble:(NSURL *)input to:(NSURL *)out options:(FolioExportOptions *)options cover:(NSURL *)cover {
    FolioLog *log = self.journal;
    NSDictionary *user = options.metadata ?: @{};
    if (self.progress)
        self.progress((FolioProgress){ .stage = FolioRead });
    if (FolioSameFile(input, out)) fail(FolioString(@"epub.new"));
    if (!extBook(input))
        fail(FolioString(@"ao3.instructions"));
    if (!self.pictures && ![out.pathExtension.lowercaseString isEqual:@"epub"])
        fail(FolioString(@"engine.extension"));
    if (!self.imageJob)
        self.imageJob = [FolioImageJob new];
    [self validateCancelled];
    self.reviewed = NO;
    self.mayHaveAssets = NO;
    self.replacementNames = nil;
    self.original = input;
    self.base = input.URLByDeletingLastPathComponent;
    self.network = options.network;
    self.allowPlaceholders = options.allowPlaceholders;
    self.manualCover = cover != nil;
    self.replacementDir = options.replacementDirectory;
    self.referenceTypography = YES;
    if (self.replacementDir) {
        self.replacementDir = self.replacementDir.URLByResolvingSymlinksInPath;
        NSMutableDictionary *index = [NSMutableDictionary dictionary];
        for (NSString *file in [[NSFileManager.defaultManager
                 contentsOfDirectoryAtPath:self.replacementDir.path
                                     error:NULL] sortedArrayUsingSelector:@selector(compare:)]) {
            if ([@[ @"jpg", @"jpeg", @"png" ] containsObject:file.pathExtension.lowercaseString])
                index[file.lowercaseString] = file;
        }
        self.replacementNames = index;
    }
    FolioHTMLSnapshot *source=options.sourceSnapshot;
    if (source && ![source.url isEqual:input]) fail(FolioString(@"engine.changed"));
    NSData *d = source ? source.bytes : FolioCaptureFile(input,FolioHTMLLimit,nil);
    [self validateCancelled];
    [log inputBytes:d.length];
    [log stage:FParse];
    xmlDocPtr xml = parseHTML(d, input);
    NSURL *tmp = nil;
    @try {
        NSData *hash = source ? source.digest : sourceDigest(d);
        if (self.imageJob.sourceHash && ![self.imageJob.sourceHash isEqual:hash])
            fail(FolioString(@"engine.changed"));
        self.imageJob.sourceHash = hash;
        NSMutableDictionary *m = [metaFrom(xml) mutableCopy];
        [m addEntriesFromDictionary:user];
        NSString *lang = FolioBookLanguage(m[@"language"]) ?: @"und";
        m[@"language"] = lang;
        self.bookLanguage = lang;
        NSDictionary *edition = planAO3WithLanguage(xml, nil, lang);
        self.parts = edition[@"parts"];
        [log chapters:chapterCount(self.parts)];
        [log stage:FScan];
        self.posted = edition[@"url"];

        materialize(self.parts);
        [self indexParts];
        if (!trim(m[@"title"]).length)
            m[@"title"] = edition[@"rootTitle"];
        NSString *uuid = [@"urn:uuid:" stringByAppendingString:NSUUID.UUID.UUIDString.lowercaseString];
        xmlNodePtr root = xmlDocGetRootElement(xml);
        xmlNodePtr head = directTag(root, @"head", nil);
        FOR_ELEMENTS (el, head ? head->children : NULL) {
            if (oneOf(tag(el), @[ @"style", @"link", @"meta" ])) {
                if (![tag(el) isEqual:@"meta"] ||
                    oneOf(get(el, @"name").lowercaseString, @[ @"cover", @"cover-image", @"epub:cover" ]))
                    self.mayHaveAssets = YES;
            }
        }
        if ((!self.imageJob.planned || self.imageJob.plannedWithManualCover != self.manualCover) &&
            (self.pictures || self.network || self.reviewImages) &&
            (self.mayHaveAssets || get(root, @"style").length)) {
            if (self.progress)
                self.progress((FolioProgress){ .stage = FolioScan });
            self.dry = YES;
            [self resetRender];
            self.total = d.length;
            [self emitParts:root meta:m];
            self.imageJob.emptyImages = self.skippedImages;
            self.imageJob.planned = YES;
            self.imageJob.plannedWithManualCover = self.manualCover;
        }
        // Folder changes remap local replacements, keeping successful downloads for unchanged URLs.
        if (self.previousDownloads && [self.previousDownloads.sourceHash isEqual:hash]) {
            // Previous jobs contribute successful network files only, never
            // retry/deny state or bytes supplied for another local slot.
            NSMutableDictionary<NSString *,FolioRemoteImage *> *priorRequests=[NSMutableDictionary dictionary];
            NSMutableDictionary<NSString *,FolioRemoteImage *> *reused=[NSMutableDictionary dictionary];
            for (FolioRemoteImage *prior in self.previousDownloads.ordered) {
                if (prior.requestKey.length && prior.saved && !prior.offered && !priorRequests[prior.requestKey])
                    priorRequests[prior.requestKey]=prior;
            }
            for (FolioRemoteImage *item in self.imageJob.ordered) {
                [self validateCancelled];
                if (!item.requestKey.length || item.offered || item.saved) continue;
                FolioRemoteImage *existing=reused[item.requestKey];
                if (existing) {
                    item.saved=existing.saved; item.ext=existing.ext;
                    item.optimized=existing.optimized; item.optimizedType=existing.optimizedType;
                    continue;
                }
                FolioRemoteImage *prior=priorRequests[item.requestKey];
                if (!prior) continue;
                [self ensureImageCache];
                // Use the new job's representative slot, not a prior filename:
                // a group may have different active aliases after cover selection.
                NSURL *file=child(self.imageJob.cacheRoot,[NSString stringWithFormat:@"source-%05lu",
                                                                          (unsigned long)item.slot]);
                if (![NSFileManager.defaultManager linkItemAtURL:prior.saved toURL:file error:NULL])
                    continue;
                item.saved=file; item.ext=prior.ext;
                self.imageJob.downloaded += [[[NSFileManager defaultManager] attributesOfItemAtPath:file.path
                                                                                               error:NULL] fileSize];
                NSURL *optimized=[file URLByAppendingPathExtension:@"optimized"];
                if (prior.optimized && [NSFileManager.defaultManager linkItemAtURL:prior.optimized
                                                                             toURL:optimized error:NULL]) {
                    item.optimized=optimized; item.optimizedType=prior.optimizedType;
                }
                reused[item.requestKey]=item;
            }
        }
        self.previousDownloads = nil;
        [log stage:FDownload];
        [self resolveImages];
        if (self.pictures) {
            if (!self.collectingPictures) {
                self.collectingPictures = YES;
                [log stage:FCollect];
            }
            for (FolioRemoteImage *item in self.imageJob.ordered)
                if (!item.saved && !item.offered)
                    log.partial = YES;
            self.imageJob.preparedForExport = YES;
            for (FolioRemoteImage *item in self.imageJob.ordered) {
                [self validateCancelled];
                NSURL *file = item.replacement ?: item.saved;
                if (file)
                    @autoreleasepool {
                        [self collectPicture:FolioCaptureFile(file,30*1024*1024,nil) file:file];
                    }
            }
            return [self.pictures sortedArrayUsingComparator:^NSComparisonResult(FolioPicture *a, FolioPicture *b) {
                if (a.recommended != b.recommended)
                    return a.recommended ? NSOrderedAscending : NSOrderedDescending;
                double x = a.width * a.height * (a.height > a.width ? 2.0 : 1.0);
                double y = b.width * b.height * (b.height > b.width ? 2.0 : 1.0);
                return x > y ? NSOrderedAscending : x < y ? NSOrderedDescending : NSOrderedSame;
            }];
        }
        [self validateCancelled];
        if (self.progress)
            self.progress((FolioProgress){ .stage = FolioRender });
        [log stage:FRender];
        self.dry = NO;
        [self resetRender];
        self.rasterSources = [NSMutableDictionary dictionary];
        self.total = d.length;
        tmp = child([NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES],
                    fmt(@"Folio-%@", NSUUID.UUID.UUIDString));
        mkdirp(tmp);
        self.epub = child(tmp, @"EPUB");
        mkdirp(self.epub);
        mkdirp(child(tmp, @"META-INF"));
        [self emitParts:root meta:m];
        if (self.replacementNames.count && [self reservedSlotWarning])
            [self note:FolioString(@"report.imageSlots")];
        if (self.skippedImages && (!self.reviewed || self.skippedImages != self.imageJob.emptyImages))
            [self note:skippedImageReport(self.skippedImages)];
        if (self.remoteFailures || self.skippedImages)
            log.partial = YES;
        [log stage:FPackage];
        [self writePackage:m cover:cover folder:tmp uuid:uuid];
        [self validateCancelled];
        if (self.progress)
            self.progress((FolioProgress){ .stage = FolioZip });
        [log stage:FZip];
        writeText(@"application/epub+zip", child(tmp, @"mimetype"));
        NSURL *z = child(tmp, @"result.epub");
        [self zipAt:tmp archive:z args:@[ @"-X", @"-q", @"-0", z.path, @"mimetype" ]];
        [self zipAt:tmp
            archive:z
               args:@[
                   @"-X", @"-q", @"-6", @"-n", @".jpg:.jpeg:.png:.gif:.webp", @"-r", z.path, @"META-INF",
                   @"EPUB"
               ]];
        [self validateCancelled];
        NSData *archive = [NSData dataWithContentsOfURL:z options:NSDataReadingMappedIfSafe error:NULL];
        [self finishArchive:ReadPublicationZIPChecked(archive, ^{ [self validateCancelled]; })
                   original:archive to:out exclusive:NO];
        if (self.remoteFailures && !self.reviewed)
            [self.notes
                insertObject:
                    [NSString stringWithFormat:FolioString(@"report.missing"),
                                               (unsigned long)self.remoteFailures,
                                               self.remote403
                                                   ? [NSString stringWithFormat:FolioString(@"report.forbidden"),
                                                                                (unsigned long)self.remote403]
                                                   : @""]
                     atIndex:0];
        return self.notes.array;
    } @finally {
        self.rasterSources = nil;
        self.parts = nil;
        xmlFreeDoc(xml);
        if (tmp)
            [NSFileManager.defaultManager removeItemAtURL:tmp error:NULL];
    }
}
@end
