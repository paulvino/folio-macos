#import "EnginePrivate.h"
#import "Publication.h"
#import "PublicationZIP.h"
#include <sys/resource.h>
int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc!=4) return 2;
        NSProcessInfo *info=NSProcessInfo.processInfo;
        NSURL *input=[NSURL fileURLWithPath:@(argv[1])], *output=[NSURL fileURLWithPath:@(argv[2])];
        NSError *error=nil;
        double a=info.systemUptime;
        Publication *book=[Publication open:input gallery:NO operation:nil error:&error];
        double b=info.systemUptime;
        if (!book || ![book saveCopy:output cover:nil remove:NO error:&error]) { NSLog(@"%@",error); return 1; }
        double c=info.systemUptime;
        struct rusage usage;getrusage(RUSAGE_SELF,&usage);
        double repeated=0;
        // Benchmark structure checking separately so it doesn't contaminate
        // the peak RSS for the actual open/save operation.
        if (!strcmp(argv[3],"inspect")) {
            NSDictionary *files=ReadPublicationZIP([NSData dataWithContentsOfURL:input]);
            double start=info.systemUptime;
            for (int i=0;i<2;i++) @autoreleasepool { [Publication inspectFiles:files]; }
            repeated=info.systemUptime-start;
        }
        printf("{\"open\":%.6f,\"save\":%.6f,\"rss_mib\":%.6f,\"twice_inspect\":%.6f}\n",b-a,c-b,usage.ru_maxrss/1048576.0,repeated);
    }
}
