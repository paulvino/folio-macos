#import "EnginePrivate.h"

@implementation BookEngine (CSSProcessor)
- (NSString *)css:(NSString *)input from:(NSURL *)u {
    // Remove the complete external @import (including media conditions), not just its URL.
    NSString *ip =
        @"(?is)/\\*.*?\\*/"
        @"|@import\\s+(?:url\\(\\s*(?:\"([^\"]*)\"|'([^']*)'|([^)]*?))\\s*\\)|\"([^\"]*)\"|'([^']*)')[^;]*;";
    static NSRegularExpression *imports;
    static dispatch_once_t initImports;
    dispatch_once(&initImports, ^{
        imports = [NSRegularExpression regularExpressionWithPattern:ip options:0 error:NULL];
    });
    NSMutableString *filtered = [input mutableCopy];
    for (NSTextCheckingResult *m in
         [[imports matchesInString:input options:0
                             range:NSMakeRange(0, input.length)] reverseObjectEnumerator]) {
        if ([[input substringWithRange:m.range] hasPrefix:@"/*"])
            continue;
        NSString *r = nil;
        for (NSUInteger i = 1; i <= 5; i++)
            if ([m rangeAtIndex:i].location != NSNotFound) {
                r = trim([input substringWithRange:[m rangeAtIndex:i]]);
                break;
            }
        if (!r)
            continue;
        if ([r hasPrefix:@"//"] || ([NSURLComponents componentsWithString:r].scheme.length &&
                                    ![r.lowercaseString hasPrefix:@"data:text/css"])) {
            [filtered replaceCharactersInRange:m.range withString:@"/* Внешний импорт CSS пропущен */"];
            [self note:FolioString(@"css.import")];
        } else if ([m rangeAtIndex:4].location != NSNotFound || [m rangeAtIndex:5].location != NSNotFound) {
            NSRange q = [m rangeAtIndex:4].location != NSNotFound ? [m rangeAtIndex:4] : [m rangeAtIndex:5];
            [filtered replaceCharactersInRange:NSMakeRange(q.location - 1, q.length + 2)
                                    withString:fmt(@"url(\"%@\")", r)];
        }
    }
    input = filtered;
    NSString *pat = @"(?is)/\\*.*?\\*/|url\\(\\s*(?:\"([^\"]*)\"|'([^']*)'|([^)]*?))\\s*\\)";
    static NSRegularExpression *re;
    static dispatch_once_t initURLs;
    dispatch_once(&initURLs, ^{
        re = [NSRegularExpression regularExpressionWithPattern:pat options:0 error:NULL];
    });
    NSMutableString *out = [input mutableCopy];
    for (NSTextCheckingResult *m in
         [[re matchesInString:input options:0 range:NSMakeRange(0, input.length)] reverseObjectEnumerator]) {
        if ([[input substringWithRange:m.range] hasPrefix:@"/*"])
            continue;
        for (NSUInteger i = 1; i <= 3; i++)
            if ([m rangeAtIndex:i].location != NSNotFound) {
                NSString *r = trim([input substringWithRange:[m rangeAtIndex:i]]);
                NSRange delim =
                    [input rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"{;}"]
                                           options:NSBackwardsSearch
                                             range:NSMakeRange(0, m.range.location)];
                NSUInteger start = delim.length ? NSMaxRange(delim) : 0;
                NSString *decl = [input substringWithRange:NSMakeRange(start, m.range.location - start)];
                BOOL remote =
                    [r hasPrefix:@"//"] || ([NSURLComponents componentsWithString:r].scheme.length &&
                                            ![r.lowercaseString hasPrefix:@"data:"]);
                BOOL imageContext =
                    [decl rangeOfString:@"(?i)^\\s*(?:background(?:-image)?|list-style(?:-image)?|border-"
                                        @"image(?:-source)?|mask(?:-image)?)\\s*:"
                                options:NSRegularExpressionSearch]
                        .location != NSNotFound;
                if (remote && !imageContext) {
                    [self note:FolioString(@"css.resource")];
                    [out replaceCharactersInRange:m.range
                                       withString:@"url(\"data:application/octet-stream,\")"];
                    break;
                }
                NSString *n = [self physicalAsset:[self asset:r at:u]];
                [out replaceCharactersInRange:m.range withString:fmt(@"url(\"%@\")", n)];
                break;
            }
    }
    return out;
}

@end
