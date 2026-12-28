#import "Feedback.h"
#import "Diagnostics.h"
#import <assert.h>

#import "MockRelay.h"

static NSURL *submit(FolioFeedback *draft, BOOL consent, int status) {
    expectedBody = draft.body;
    statusCode = status;
    __block BOOL done = NO;
    __block NSURL *issue;
    [draft confirm:consent completion:^(NSURL *url) { issue = url; done = YES; }];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
    while (!done && deadline.timeIntervalSinceNow > 0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    assert(done);
    return issue;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        assert(argc == 2 && getenv("CFFIXED_USER_HOME"));
        NSUUID *operation = [[NSUUID alloc] initWithUUIDString:@(argv[1])];
        NSString *summary = [FolioLog feedbackSummary:operation];
        assert(summary && ![summary containsString:operation.UUIDString]);
        assert([[FolioLog feedbackSummary:nil] isEqual:summary]);
        assert(![[FolioMail alloc] initWithCategory:@"Other" message:@" \t\n " log:nil]);
        NSURL *home = [NSURL fileURLWithPath:@(getenv("CFFIXED_USER_HOME"))];
        for (NSString *category in @[@"Bug report", @"Feature request", @"Other"]) {
            BOOL attach = [category isEqual:@"Bug report"];
            FolioMail *mail = [[FolioMail alloc] initWithCategory:category message:@"Тест + café\n東京"
                                                            log:attach ? summary : nil];
            NSArray *items = [mail itemsInDirectory:home];
            assert([mail.recipient isEqual:@"paul.vin.95+folio@gmail.com"]);
            assert(items.count == (attach ? 2 : 1) && [items.firstObject isEqual:mail.body]);
            if (attach) {
                assert([[NSString stringWithContentsOfURL:items.lastObject encoding:NSUTF8StringEncoding error:NULL]
                        isEqual:summary]);
                assert(![mail itemsInDirectory:items.lastObject]);
            }
            assert([mail.eml writeToURL:[home URLByAppendingPathComponent:category] atomically:YES]);
        }
        issues = [NSMutableDictionary dictionary];
        NSMutableDictionary *config = [@{@"Repository":@"test/folio", @"Enabled":@NO,
            @"BugURL":@"https://github.com/test/folio/issues/new?template=bug.yml",
            @"FeatureURL":@"https://github.com/test/folio/issues/new?template=feature.yml",
            @"RelayURL":@"https://relay.invalid/v1/issues"} mutableCopy];
        NSArray *fields = @[@"Открыть файл", @"Preview", @"Error"];
        FolioFeedback *(^bug)(void) = ^{
            return [[FolioFeedback alloc] initWithConfig:config feature:NO fields:fields summary:summary];
        };
        kind = @"bug";
        assert(bug().form && !submit(bug(), YES, 201));
        config[@"Enabled"] = @YES;
        config[@"Repository"] = @"test/elsewhere";
        assert(!bug().form && !bug().enabled);
        config[@"Repository"] = @"test/folio";
        FolioFeedback *draft = bug();
        assert([draft.body containsString:summary] && [draft.form.absoluteString isEqual:config[@"BugURL"]]);
        assert(!submit(draft, NO, 201) && !requests);
        puts("OK disabled, wrong target, cancel without network");
        for (NSString *bad in @[@"@everyone", @"<script>", @"https://private.invalid", @"a\nb", @"\u202e",
             [@"x" stringByPaddingToLength:501 withString:@"x" startingAtIndex:0]]) {
            FolioFeedback *invalid = [[FolioFeedback alloc] initWithConfig:config feature:NO
                fields:@[bad,@"A",@"B"] summary:nil];
            assert(!invalid);
        }
        assert(![[FolioFeedback alloc] initWithConfig:config feature:NO fields:fields summary:@"книга X"]);
        puts("OK unsafe, oversized and forged diagnostic fields rejected");
        for (NSNumber *code in @[@0,@401,@403,@429,@500,@503,@200]) {
            assert(!submit(draft, YES, code.intValue) && draft.form && [draft.body containsString:summary]);
            printf("OK manual fallback %d\n",code.intValue);
        }
        assert(!submit(draft, YES, -1) && issues.count == 1);
        assert([submit(draft, YES, 201).absoluteString isEqual:issueLink] && issues.count == 1);
        int before = requests;
        assert([submit(draft, YES, 201).absoluteString isEqual:issueLink] && requests == before);
        puts("OK private fixture, preview = sent, lost acknowledgment + retry = one issue, #42 URL");
        kind = @"feature";
        FolioFeedback *feature = [[FolioFeedback alloc] initWithConfig:config feature:YES
            fields:@[@"Export", @"Fewer clicks"] summary:summary];
        assert([feature.form.absoluteString isEqual:config[@"FeatureURL"]]);
        assert([submit(feature, YES, 201).absoluteString isEqual:issueLink] && issues.count == 2);
        puts("OK feature without journal, success 201");
    }
}
