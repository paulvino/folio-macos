#import "EnginePrivate.h"
#import "FolioCSSTokens.h"

@implementation BookEngine (CSSProcessor)
- (NSString *)css:(NSString *)input from:(NSURL *)u {
    return [self rewriteCSS:input from:u stylesheet:NO];
}
- (NSString *)styleSheet:(NSString *)input from:(NSURL *)u {
    NSString *rewritten=FolioCSSRewriteIDSelectors(input,self.selectorIDs,self.selectorVariants,self.generatedSelectorIDs);
    if (!rewritten) fail(FolioString(@"css.anchor"));
    return [self rewriteCSS:rewritten from:u stylesheet:YES];
}
- (NSString *)rewriteCSS:(NSString *)input from:(NSURL *)u stylesheet:(BOOL)stylesheet {
    NSMutableString *out=[input mutableCopy];
    for (FolioCSSReference *ref in FolioCSSReferences(input).reverseObjectEnumerator) {
        NSString *r=ref.value;
        BOOL network=[r hasPrefix:@"//"] || [NSURLComponents componentsWithString:r].scheme.length;
        if (ref.isImport && network && ![r.lowercaseString hasPrefix:@"data:text/css"]) {
            [out replaceCharactersInRange:ref.statementRange withString:@"/* Внешний импорт CSS пропущен */"];
            [self note:FolioString(@"css.import")]; continue;
        }
        if (network && ![r.lowercaseString hasPrefix:@"data:"]) {
            NSString *decl=[input substringWithRange:NSMakeRange(ref.declarationStart,
                ref.tokenRange.location-ref.declarationStart)];
            BOOL imageContext=[decl rangeOfString:@"(?i)^\\s*(?:background(?:-image)?|list-style(?:-image)?|border-"
                                                   "image(?:-source)?|mask(?:-image)?)\\s*:"
                                        options:NSRegularExpressionSearch].location!=NSNotFound;
            if (!imageContext) {
                [self note:FolioString(@"css.resource")];
                [out replaceCharactersInRange:ref.tokenRange withString:@"url(\"data:application/octet-stream,\")"];
                continue;
            }
        }
        NSString *asset=nil;
        if (stylesheet && [r hasPrefix:@"#"]) {
            NSString *fragment=[r substringFromIndex:1];
            NSString *raw=fragment.stringByRemovingPercentEncoding ?: fragment;
            NSString *mapped=raw ? self.selectorIDs[raw] : nil;
            if (mapped) asset=[@"#" stringByAppendingString:mapped];
        }
        if (!asset) asset=[self physicalAsset:[self asset:r at:u]];
        [out replaceCharactersInRange:ref.tokenRange withString:FolioCSSURL(asset)];
    }
    return out;
}
@end
