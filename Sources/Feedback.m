#import <sys/sysctl.h>
#import "Feedback.h"

static BOOL matches(id value, NSString *pattern) {
    return [value isKindOfClass:NSString.class] &&
        [[NSPredicate predicateWithFormat:@"SELF MATCHES %@", pattern] evaluateWithObject:value];
}

// Single-line prose only. Reject markup, mentions, paths, links and invisible controls.
static BOOL validField(NSString *value) {
    return [value isKindOfClass:NSString.class] && value.length <= 500 &&
        matches(value, @"[\\p{L}\\p{M}\\p{N} ,.!?():+'’“”\"«»–—…%=-]*") &&
        [value rangeOfString:@"[\\p{L}\\p{N}]\\.[\\p{L}]{2,}" options:NSRegularExpressionSearch].location == NSNotFound;
}

@interface FolioFeedback () <NSURLSessionTaskDelegate>
@end

@implementation FolioFeedback {
    NSURL *_endpoint;
    NSString *_key, *_kind;
    BOOL _sending;
    NSURL *_created;
}
- (instancetype)initWithConfig:(NSDictionary *)config feature:(BOOL)feature
                        fields:(NSArray<NSString *> *)fields summary:(NSString *)summary {
    if (!(self = [super init])) return nil;
    NSArray *labels = feature ? @[@"Scenario", @"Desired effect"] : @[@"Steps", @"Expected", @"Actual"];
    if (fields.count != labels.count) return nil;
    NSMutableArray *lines = [NSMutableArray array];
    if (!feature) {
        NSBundle *bundle = NSBundle.mainBundle;
        NSString *version = [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
        NSString *build = [bundle objectForInfoDictionaryKey:@"CFBundleVersion"];
        NSOperatingSystemVersion os = NSProcessInfo.processInfo.operatingSystemVersion;
#if __arm64__
        NSString *arch = @"arm64";
#else
        NSString *arch = @"x86_64";
#endif
        [lines addObject:[NSString stringWithFormat:@"Folio %@ (%@), macOS %ld.%ld.%ld, %@",
            matches(version, @"[0-9.]{1,32}") ? version : @"unknown",
            matches(build, @"[0-9]{1,10}") ? build : @"unknown",
            (long)os.majorVersion, (long)os.minorVersion, (long)os.patchVersion, arch]];
    }
    for (NSUInteger i = 0; i < fields.count; i++) {
        if (!validField(fields[i])) return nil;
        [lines addObject:[NSString stringWithFormat:@"%@: %@", labels[i], fields[i]]];
    }
    if (!feature && summary) {
        if (!matches(summary, @"Operation [0-9]{1,2}, result [0-5], last stage [0-9]{1,2}, failure [0-8], attempts [0-9]{1,10}"))
            return nil;
        [lines addObject:summary];
    }
    _body = [lines componentsJoinedByString:@"\n\n"];
    if ([_body lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 4096) return nil;
    _kind = feature ? @"feature" : @"bug";
    _key = NSUUID.UUID.UUIDString;
    if (!matches(config[@"Repository"], @"[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9][A-Za-z0-9_.-]{0,99}"))
        return self;
    _repository = [config[@"Repository"] copy];
    NSString *expected = [NSString stringWithFormat:@"https://github.com/%@/issues/new?template=%@.yml", _repository, _kind];
    if ([expected isEqual:config[feature ? @"FeatureURL" : @"BugURL"]])
        _form = [NSURL URLWithString:expected];
    NSString *relay = config[@"RelayURL"];
    if (_form && config[@"Enabled"] == (__bridge id)kCFBooleanTrue &&
        matches(relay, @"https://[a-z0-9.-]+[.][a-z]{2,}/v1/issues")) {
        _endpoint = [NSURL URLWithString:relay];
        _enabled = _endpoint.host.length > 0;
    }
    return self;
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
    completionHandler:(void (^)(NSURLRequest *))completionHandler {
    completionHandler(nil);
}

- (void)confirm:(BOOL)confirmed completion:(void (^)(NSURL *))completion {
    NSAssert(NSThread.isMainThread, @"Main thread only");
    if (!confirmed || !_enabled || _sending || _created) {
        completion(confirmed ? _created : nil);
        return;
    }
    _sending = YES;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:_endpoint];
    request.HTTPMethod = @"POST";
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:_key forHTTPHeaderField:@"Idempotency-Key"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"kind":_kind, @"body":_body} options:0 error:nil];
    NSURLSessionConfiguration *options = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    options.HTTPShouldSetCookies = NO;
    options.URLCache = nil;
    options.URLCredentialStorage = nil;
    options.timeoutIntervalForResource = 25;
#ifdef FOLIO_FEEDBACK_TEST
    options.protocolClasses = @[NSClassFromString(@"MockRelay")];
#endif
    NSURLSession *session = [NSURLSession sessionWithConfiguration:options delegate:self delegateQueue:NSOperationQueue.mainQueue];
    [[session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        self->_sending = NO;
        NSInteger status = [(NSHTTPURLResponse *)response statusCode];
        if (!error && (status == 201 || status == 200) && data.length && data.length <= 2048) {
            id result = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([result isKindOfClass:NSDictionary.class] && [result count] == 2) {
                id n = result[@"number"];
                if ([n isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)n) != CFBooleanGetTypeID()
                    && matches([n stringValue], @"[1-9][0-9]{0,14}")) {
                    NSString *url = [NSString stringWithFormat:@"https://github.com/%@/issues/%@", self.repository, n];
                    if ([url isEqual:result[@"html_url"]]) self->_created = [NSURL URLWithString:url];
                }
            }
        }
        completion(self->_created);
    }] resume];
    [session finishTasksAndInvalidate];
}
@end


static NSString *encoded(NSString *text, BOOL wrap) {
    return [[text dataUsingEncoding:NSUTF8StringEncoding]
        base64EncodedStringWithOptions:wrap ? NSDataBase64Encoding76CharacterLineLength : 0];
}

@implementation FolioMail
- (instancetype)initWithCategory:(NSString *)category message:(NSString *)message log:(NSString *)log {
    if (!(self = [super init])) return nil;
    if (![message stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length)
        return nil;
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    NSString *version = [NSString stringWithFormat:@"%@/%@", info[@"CFBundleShortVersionString"] ?: @"?",
                         info[@"CFBundleVersion"] ?: @"?"];
    NSOperatingSystemVersion os = NSProcessInfo.processInfo.operatingSystemVersion;
    int arm = 0;
    size_t size = sizeof(arm);
    sysctlbyname("hw.optional.arm64", &arm, &size, NULL, 0);
    _recipient = @"paul.vin.95+folio@gmail.com";
    _subject = [NSString stringWithFormat:@"[Folio] %@ — %@", category, version];
    _body = [NSString stringWithFormat:@"%@\n\nFolio %@ · macOS %ld.%ld.%ld · Mac (%@)", message, version,
             (long)os.majorVersion, (long)os.minorVersion, (long)os.patchVersion, arm ? @"Apple silicon" : @"Intel"];
    _log = [log copy];
    return self;
}
- (NSArray *)itemsInDirectory:(NSURL *)directory {
    if (!_log.length) return @[_body];
    NSURL *file = [directory URLByAppendingPathComponent:@"Folio.txt"];
    if (![_log writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]) return nil;
    return @[_body, file];
}
- (NSData *)eml {
    NSString *boundary = NSUUID.UUID.UUIDString;
    NSMutableString *mail = [NSMutableString stringWithFormat:
        @"X-Unsent: 1\r\nTo: %@\r\nSubject: =?UTF-8?B?%@?=\r\nMIME-Version: 1.0\r\n"
         "Content-Type: multipart/mixed; boundary=\"%@\"\r\n\r\n"
         "--%@\r\nContent-Type: text/plain; charset=UTF-8\r\nContent-Transfer-Encoding: base64\r\n\r\n%@\r\n",
         _recipient, encoded(_subject, NO), boundary, boundary, encoded(_body, YES)];
    if (_log.length)
        [mail appendFormat:@"--%@\r\nContent-Type: text/plain; charset=UTF-8\r\n"
            "Content-Disposition: attachment; filename=\"Folio.txt\"\r\nContent-Transfer-Encoding: base64\r\n\r\n%@\r\n",
            boundary, encoded(_log, YES)];
    [mail appendFormat:@"--%@--\r\n", boundary];
    return [mail dataUsingEncoding:NSUTF8StringEncoding];
}
@end
