#import "EnginePrivate.h"
#import "Feedback.h"
#import "Publication.h"
#import "PublicationZIP.h"
@interface TestJob : FolioImageJob
@property BOOL abortZip;
@end
@implementation TestJob
- (void)setArchiver:(NSTask *)task {
    [super setArchiver:task];
    if (task && self.abortZip)
        [self cancel];
}
@end
@interface TestEngine : BookEngine
@property BOOL abortBody;
@property NSInteger checksUntilCancel;
@end
@implementation TestEngine
- (void)validateCancelled {
    if (self.abortBody && self.visits % 512 == 0)
        [self.imageJob cancel];
    if (self.checksUntilCancel>0 && --self.checksUntilCancel==0)
        [self.imageJob cancel];
    [super validateCancelled];
}
@end
@interface CancelOnCheck : NSOperation
@property NSUInteger remaining;
@end
@implementation CancelOnCheck
- (BOOL)isCancelled {
    if (self.remaining && --self.remaining==0) [self cancel];
    return super.cancelled;
}
@end
static BOOL stopsWhenChecked(void (^operation)(void (^checkpoint)(void)),NSUInteger after) {
    __block NSUInteger count=0;
    @try {
        operation(^{ if (++count==after) fail(@"Synthetic cancellation checkpoint"); });
    } @catch (NSException *exception) {
        return count==after && [exception.reason isEqual:@"Synthetic cancellation checkpoint"];
    }
    return NO;
}
int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 5)
            return 2;
        NSURL *i = [NSURL fileURLWithPath:@(argv[1])];
        NSString *base = @(argv[2]);
        int rounds = atoi(argv[3]);
        NSString *mode = @(argv[4]);
        if ([mode isEqual:@"metadata-only"]) {
            NSDictionary *metadata = [BookEngine suggestMetadata:i];
            if (metadata[@"_ao3Error"]) {
                fprintf(stderr,"%s\n",[metadata[@"_ao3Error"] UTF8String]);
                return 1;
            }
            return 0;
        }
        if ([mode isEqual:@"summary-only"]) {
            NSString *summary=[FolioLog feedbackSummary:nil];
            if (!summary) return 1;
            puts(summary.UTF8String);
            return 0;
        }
        if ([mode isEqual:@"journal-audit"]) {
            FolioLog *log=[FolioLog new];
            [log stage:FExport];
            for (NSUInteger j=0;j<2100;j++)
                [log event:FEmpty slot:j+1 attempts:0 failure:FNone];
            // Failure occurs after the usual event quota, then successful
            // attempts and packaging fill the complete fixed-width record.
            [log event:FDenied slot:2101 attempts:4 failure:FClient];
            for (NSUInteger j=0;j<80;j++)
                [log event:FReceived slot:2102+j attempts:1 failure:FNone];
            [log stage:FPackage];
            [log stage:FZip];
            [log stage:FSave];
            [log finish:FSuccess];
            NSString *summary=[FolioLog feedbackSummary:log.identifier];
            FolioMail *mail=[[FolioMail alloc] initWithCategory:@"Bug report"
                                                       message:@"Synthetic feedback" log:summary];
            if (!summary || ![mail.eml writeToFile:base atomically:YES]) return 1;
            puts(summary.UTF8String);
            return 0;
        }
        if ([mode isEqual:@"epub-open-cancel"]) {
            NSOperation *op=[NSBlockOperation new];
            [op cancel];
            FolioLog *log=[FolioLog new];
            return [Publication open:i gallery:YES operation:op journal:log error:NULL] ? 1 : 0;
        }
        if ([mode isEqual:@"epub-preview"]) {
            Publication *book=[Publication open:i gallery:NO operation:nil error:NULL];
            BookEngine *engine=[BookEngine new];
            engine.previewOnly=YES;
            NSURL *dest=[NSURL fileURLWithPath:base];
            if (!book || ![book saveCopy:dest engine:engine cover:nil remove:NO error:NULL]) return 1;
            NSString *summary=[FolioLog feedbackSummary:engine.journal.identifier];
            if (!summary || ![summary containsString:@"result 0"]) return 1;
            [engine.journal finish:FCancel];
            return 0;
        }
        if ([mode isEqual:@"zip-cancel-audit"]) {
            NSData *source=[NSData dataWithContentsOfURL:i];
            NSDictionary *files=ReadPublicationZIP(source);
            NSData *large=files[@"META-INF/pad.bin"];
            if (large.length<4*1024*1024) return 1;
            if (!stopsWhenChecked(^(void (^checkpoint)(void)){
                ReadPublicationZIPChecked(source,checkpoint);
            },12)) return 2;
            if (!stopsWhenChecked(^(void (^checkpoint)(void)){
                PackPublication(files,checkpoint);
            },12)) return 3;
            if (!stopsWhenChecked(^(void (^checkpoint)(void)){
                PackedLengthChecked(large,checkpoint);
            },5)) return 4;
            NSData *old=PackPublication(files,nil);
            NSData *checked=PackPublication(files,^{});
            if (![old isEqual:checked] ||
                ![ReadPublicationZIPChecked(checked,^{}) isEqualToDictionary:files] ||
                PackedLength(large)!=PackedLengthChecked(large,^{})) return 5;
            return 0;
        }
        if ([mode isEqual:@"epub-target-cancel"]) {
            NSDictionary *files=ReadPublicationZIP([NSData dataWithContentsOfURL:i]);
            __block NSUInteger total=0;
            [Publication inspectFiles:files checkpoint:^{ total++; }];
            // Force cancellation late, after the initial XML/manifest pass,
            // while collecting and checking the large chapter's link targets.
            if (total<400) return 1;
            return stopsWhenChecked(^(void (^checkpoint)(void)){
                [Publication inspectFiles:files checkpoint:checkpoint];
            },total-100) ? 0 : 1;
        }
        if ([mode isEqual:@"epub-open-during-cancel"]) {
            CancelOnCheck *op=[CancelOnCheck new];
            op.remaining=12;
            FolioLog *log=[FolioLog new]; NSError *error=nil;
            Publication *book=[Publication open:i gallery:NO operation:op journal:log error:&error];
            return !book && op.cancelled &&
                [error.localizedDescription isEqual:FolioString(@"engine.cancelled")] ? 0 : 1;
        }
        if ([mode isEqual:@"epub-optimize-during-cancel"]) {
            Publication *book=[Publication open:i gallery:NO operation:nil error:NULL];
            TestEngine *engine=[TestEngine new];
            engine.imageJob=[FolioImageJob new];
            __weak TestEngine *weak=engine;
            engine.progress=^(FolioProgress event){
                if ((event.stage==FolioBudget || event.stage==FolioZip) && !weak.checksUntilCancel)
                    weak.checksUntilCancel=30;
            };
            NSURL *dest=[NSURL fileURLWithPath:base];
            NSError *error=nil;
            BOOL success=[book saveCopy:dest engine:engine cover:nil remove:NO error:&error];
            return book && !success && engine.imageJob.cancelled &&
                [error.localizedDescription isEqual:FolioString(@"engine.cancelled")] ? 0 : 1;
        }
        if ([mode hasPrefix:@"epub-edit-"]) {
            NSDictionary *changes=nil;
            if ([mode isEqual:@"epub-edit-author"]) changes=@{@"author":@"New & Name"};
            else if ([mode isEqual:@"epub-edit-title"]) changes=@{@"title":@"New title & story"};
            else if ([mode isEqual:@"epub-edit-both"])
                changes=@{@"title":@"New title & story",@"author":@"New & Name"};
            else if ([mode isEqual:@"epub-edit-blank"]) changes=@{@"author":@"   "};
            else return 2;
            Publication *book=[Publication open:i gallery:NO operation:nil error:NULL];
            BookEngine *engine=[BookEngine new];
            NSError *error=nil;
            if (book && [book saveCopy:[NSURL fileURLWithPath:base] engine:engine
                                cover:nil remove:NO metadata:changes error:&error]) return 0;
            if (error) fprintf(stderr,"%s\n",error.localizedDescription.UTF8String);
            return 1;
        }
        if ([mode isEqual:@"interrupt"]) {
            FolioLog *log = [FolioLog new];
            [log stage:FExport];
            [log stage:FZip];
            _Exit(17);
        }
        TestJob *job = [TestJob new];
        job.abortZip = [mode isEqual:@"archive"];
        if ([mode isEqual:@"cancel"])
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 130 * NSEC_PER_MSEC),
                           dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
                               [job cancel];
                           });
        @try {
            for (int n = 1; n <= rounds; n++) {
                TestEngine *e = [TestEngine new];
                e.imageJob = job;
                __block NSUInteger reviews = 0, archives = 0;
                __weak TestEngine *weakEngine = e;
                e.progress = ^(FolioProgress event) {
                    if (event.stage == FolioRenderPart && event.current == 2 && [mode isEqual:@"render"])
                        weakEngine.abortBody = YES;
                    if (event.stage == FolioBudget && [mode isEqual:@"cancel-budget"])
                        [job cancel];
                    if (event.stage == FolioZip)
                        archives++;
                };
                if ([mode isEqual:@"review"])
                    e.reviewImages = ^BOOL(FolioImageReview *review) {
                        reviews++;
                        return review.retryAvailable && reviews <= 2;
                    };
                NSURL *out = [NSURL fileURLWithPath:[NSString stringWithFormat:@"%@-%d.epub", base, n]];
                NSURL *chosen = nil;
                if ([mode isEqual:@"gallery"] || [mode isEqual:@"cancel-gallery"]) {
                    if ([mode isEqual:@"cancel-gallery"])
                        [job cancel];
                    FolioExportOptions *options = [FolioExportOptions new];
                    options.network = YES;
                    NSError *error = nil;
                    NSArray<FolioPicture *> *pictures = [e preparePictures:i options:options error:&error];
                    if (!pictures)
                        fail(error.localizedDescription);
                    for (FolioPicture *picture in pictures) {
                        if (![picture thumbnail])
                            fail(@"Thumbnail failed");
                        fprintf(stderr, "picture %lu %lu %d\n", (unsigned long)picture.width,
                                (unsigned long)picture.height, picture.recommended);
                    }
                    chosen = pictures.firstObject.url;
                    if (!chosen)
                        fail(@"Missing cover");
                }
                // Drive the same gallery / review / export entry points as the controller.
                if ([mode isEqual:@"slot-disk"])
                    chosen = [i.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"disk.png"];
                if ([mode isEqual:@"slot-cycle"]) {
                    NSURL *parent = i.URLByDeletingLastPathComponent;
                    FolioExportOptions *options = [FolioExportOptions new];
                    options.replacementDirectory = [parent URLByAppendingPathComponent:@"local"];
                    options.network = YES;
                    options.allowPlaceholders = YES;
                    NSError *error = nil;
                    if (n == 1) {
                        NSArray<FolioPicture *> *pictures = [e preparePictures:i options:options error:&error];
                        if (!pictures.count) fail(error.localizedDescription ?: @"Missing gallery");
                        chosen = pictures.firstObject.url;
                    } else if (n == 2) {
                        chosen = [parent URLByAppendingPathComponent:@"disk.png"];
                    }
                    e.reviewImages = ^BOOL(FolioImageReview *review) {
                        NSMutableString *line = [NSMutableString string];
                        for (FolioMissingImage *image in review.missing)
                            [line appendFormat:@" %lu", (unsigned long)image.slot];
                        fprintf(stderr,"missing %d%s\n", n, line.UTF8String);
                        return ++reviews <= 2 && review.retryAvailable;
                    };
                    if (![e exportBook:i to:out options:options cover:chosen error:&error])
                        fail(error.localizedDescription);
                    continue;
                }
                if ([mode isEqual:@"fetch-local"] || [mode isEqual:@"fetch-cover-cycle"] ||
                    [mode isEqual:@"fetch-reuse"] || [mode isEqual:@"fetch-cover-shared"] ||
                    [mode isEqual:@"fetch-reuse-failure"]) {
                    FolioExportOptions *options=[FolioExportOptions new];
                    options.network=YES; options.allowPlaceholders=YES;
                    NSURL *parent=i.URLByDeletingLastPathComponent;
                    NSError *error=nil;
                    if ([mode isEqual:@"fetch-local"])
                        options.replacementDirectory=[parent URLByAppendingPathComponent:@"local"];
                    else {
                        // Gallery on the same job, or a fresh job inheriting
                        // only actual downloaded files from that gallery.
                        BOOL fresh=[mode isEqual:@"fetch-reuse"] || [mode isEqual:@"fetch-reuse-failure"];
                        FolioImageJob *previous=fresh ? [FolioImageJob new] : job;
                        BookEngine *gallery=[BookEngine new]; gallery.imageJob=previous;
                        if (![gallery preparePictures:i options:options error:&error])
                            fail(error.localizedDescription);
                        if (fresh) [e reuseDownloads:previous];
                        if ([mode isEqual:@"fetch-cover-cycle"] || [mode isEqual:@"fetch-cover-shared"])
                            chosen=[parent URLByAppendingPathComponent:@"disk.png"];
                        if (![mode isEqual:@"fetch-reuse-failure"])
                            e.reviewImages= ^BOOL(FolioImageReview *review) {
                                if (![mode isEqual:@"fetch-cover-shared"]) fail(@"unexpected review");
                                if (review.total!=1 || review.missing.count!=1 || review.missing.firstObject.slot!=2)
                                    fail(@"wrong active cover/body slots");
                                fprintf(stderr,"review slots %lu\n",(unsigned long)review.missing.firstObject.slot);
                                return ++reviews<=2;
                            };
                    }
                    if (![e exportBook:i to:out options:options cover:chosen error:&error])
                        fail(error.localizedDescription);
                    continue;
                }
                NSArray *notes = [e convert:i
                                         to:out
                                   metadata:@{
                                       @"_network" : @(![mode isEqual:@"offline"]),
                                       @"_allowPlaceholders" : @YES
                                   }
                                      cover:chosen];
                fprintf(stderr, "reviews=%lu archives=%lu\n", (unsigned long)reviews,
                        (unsigned long)archives);
                printf("wave %d %d %lu\n", n, job.retryAvailable, (unsigned long)notes.count);
                fflush(stdout);
            }
        } @catch (NSException *e) {
            fprintf(stderr, "%s\n", e.reason.UTF8String);
            return job.cancelled ? 3 : 1;
        } @finally {
            NSURL *root = [job valueForKey:@"cacheRoot"];
            [job discardAfterCompletion];
            if (root && [NSFileManager.defaultManager fileExistsAtPath:root.path]) {
                fprintf(stderr, "cache not cleaned\n");
                exit(4);
            }
        }
    }
    return 0;
}
