#import "UpdateBuild.h"
int main(void) {
    @autoreleasepool {
        for (NSString *invalid in @[@"0", @"016", @"1000000000000000000", @"18446744073709551632",
                                    @"999999999999999999999999", @"16\n", @"1a"]) {
            assert(!FolioNewerBuild(invalid, @"15"));
            assert(!FolioNewerBuild(@"16", invalid));
        }
        assert(!FolioNewerBuild(@"14", @"15"));
        assert(!FolioNewerBuild(@"15", @"15"));
        assert(FolioNewerBuild(@"16", @"15"));
        assert(FolioNewerBuild(@"999999999999999999", @"999999999999999998"));
        NSString *base = @"https://github.com/example/fixture/releases";
        NSString *asset = @"Folio-1.10.0-16-universal";
        NSString *beta = FolioUpdateURL(@"app.folio.htmltoepub.beta", base, @"1.10.0", @"16", asset);
        NSString *stable = FolioUpdateURL(@"app.folio.htmltoepub", base, @"1.10.0", @"16", asset);
        assert([beta isEqual:@"https://github.com/example/fixture/releases/download/beta-v1.10.0-16/Folio-1.10.0-16-universal-BETA-ADHOC-NOT-NOTARIZED.zip"]);
        assert([stable isEqual:@"https://github.com/example/fixture/releases/download/v1.10.0-16/Folio-1.10.0-16-universal.zip"]);
        puts("Separate beta and stable update URLs OK");
        puts("Client build range and ordering OK");
    }
}
