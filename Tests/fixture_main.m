#import "EnginePrivate.h"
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
@end
@implementation TestEngine
- (void)validateCancelled {
    if (self.abortBody && self.visits % 512 == 0)
        [self.imageJob cancel];
    [super validateCancelled];
}
@end
int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 5)
            return 2;
        NSURL *i = [NSURL fileURLWithPath:@(argv[1])];
        NSString *base = @(argv[2]);
        int rounds = atoi(argv[3]);
        NSString *mode = @(argv[4]);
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
