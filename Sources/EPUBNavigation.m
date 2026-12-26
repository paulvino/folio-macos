#import "EnginePrivate.h"
static NSDictionary *navItem(NSString *label, NSString *href) {
    return @{@"label" : label ?: @"", @"href" : href ?: @"", @"children" : @[]};
}

@implementation BookEngine (EPUBNavigation)
- (NSString *)renderNav:(NSArray *)arr ncx:(BOOL)ncx counter:(NSInteger *)counter {
    NSMutableString *r = [NSMutableString string];
    if (!ncx)
        [r appendString:@"<ol>"];
    for (NSDictionary *i in arr) {
        if (ncx) {
            (*counter)++;
            [r appendFormat:@"<navPoint id=\"pt%ld\" "
                            @"playOrder=\"%ld\"><navLabel><text>%@</text></navLabel><content src=\"%@\"/>",
                            (long)*counter, (long)*counter, esc(i[@"label"]), esc(i[@"href"])];
        } else
            [r appendFormat:@"<li><a href=\"%@\">%@</a>", esc(i[@"href"]), esc(i[@"label"])];
        if ([i[@"children"] count])
            [r appendString:[self renderNav:i[@"children"] ncx:ncx counter:counter]];
        [r appendString:ncx ? @"</navPoint>" : @"</li>"];
    }
    if (!ncx)
        [r appendString:@"</ol>"];
    return r;
}
- (NSArray *)toc {
    NSMutableArray *r = [NSMutableArray array];
    for (FolioPart *p in self.parts)
        [r addObject:navItem(p.label, p.file)];
    return r;
}

@end
