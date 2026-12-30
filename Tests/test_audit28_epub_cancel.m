#import "EnginePrivate.h"
#import "Publication.h"

// Test-only observation of the exact native entry point, not a simulator of
// its pipeline. Measure successful save checkpoint gaps; cancel specifically
// during the path-changing remapper rather than before rendering begins.
@interface RemapTestEngine : BookEngine
@property BOOL cancelInRemap;
@property NSUInteger remapVisits;
@property NSTimeInterval last, gap;
@end
@implementation RemapTestEngine
- (void)validateCancelled {
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    if (self.last) self.gap=MAX(self.gap,now-self.last);
    self.last=now;
    if (self.cancelInRemap) {
        for (NSString *frame in NSThread.callStackSymbols) {
            if ([frame containsString:@"remapRasters:"]) {
                if (++self.remapVisits>=12) [self.imageJob cancel];
                break;
            }
        }
    }
    [super validateCancelled];
}
@end
int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc!=4) return 2;
        NSError *error=nil;
        Publication *book=[Publication open:[NSURL fileURLWithPath:@(argv[1])] gallery:NO operation:nil error:&error];
        if (!book) return 2;
        RemapTestEngine *engine=[RemapTestEngine new];
        engine.imageJob=[FolioImageJob new];
        engine.cancelInRemap=!strcmp(argv[3],"cancel");
        NSTimeInterval start=NSProcessInfo.processInfo.systemUptime;
        BOOL success=[book saveCopy:[NSURL fileURLWithPath:@(argv[2])] engine:engine cover:nil remove:NO error:&error];
        printf("success=%d cancelled=%d visits=%lu gap=%.6f elapsed=%.6f\n",success,engine.imageJob.cancelled,
               (unsigned long)engine.remapVisits,engine.gap,NSProcessInfo.processInfo.systemUptime-start);
        if (!engine.cancelInRemap) return success ? 0 : 1;
        return !success && engine.imageJob.cancelled && engine.remapVisits>=12 &&
            [error.localizedDescription isEqual:FolioString(@"engine.cancelled")] ? 0 : 1;
    }
}
