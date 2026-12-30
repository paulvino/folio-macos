#import "BookEngine.h"

static NSString *const preference = @"FolioUILanguage";
static NSString *language;

NSString *FolioLanguage(void) {
    @synchronized (NSBundle.mainBundle) {
        if (!language) {
            // Previous builds had no language setting. Ignore registration, arguments,
            // global AppleLanguages and any book language, even on a Russian Mac.
            NSString *domain = NSBundle.mainBundle.bundleIdentifier;
            id saved = domain ? [NSUserDefaults.standardUserDefaults persistentDomainForName:domain][preference] : nil;
            language = [saved isEqual:@"ru"] ? @"ru" : @"en";
        }
        return language;
    }
}

void FolioChooseLanguage(NSString *code) {
    if (![code isEqual:@"ru"] && ![code isEqual:@"en"])
        return;
    @synchronized (NSBundle.mainBundle) {
        language = [code copy];
        [NSUserDefaults.standardUserDefaults setObject:language forKey:preference];
    }
}

static NSDictionary *table(NSString *code) {
    // Resolve the exact lproj. NSBundle's automatic locale selection belongs to macOS.
    NSURL *url = [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:
                  [code stringByAppendingString:@".lproj/Localizable.strings"]];
    return [NSDictionary dictionaryWithContentsOfURL:url];
}

static NSString *localized(NSString *key, NSString *language) {
    if (!key)
        return nil;
    static NSDictionary *english, *russian;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        english = table(@"en");
        russian = table(@"ru");
    });
    NSDictionary *selected = [language isEqual:@"ru"] ? russian : english;
    return selected[key] ?: english[key] ?: key;
}

NSString *FolioString(NSString *key) { return localized(key,FolioLanguage()); }

NSString *FolioBookString(NSString *key, NSString *language) {
    NSString *primary=[language.lowercaseString componentsSeparatedByString:@"-"].firstObject;
    return localized(key,[primary isEqual:@"ru"] ? @"ru" : @"en");
}

NSString *FolioProgressText(FolioProgress e) {
    switch (e.stage) {
        case FolioRead: return FolioString(@"stage.read");
        case FolioScan: return FolioString(@"stage.scan");
        case FolioRender: return FolioString(@"stage.render");
        case FolioContents: return FolioString(@"stage.toc");
        case FolioBudget: return [NSString stringWithFormat:FolioString(@"stage.budget"),
            (unsigned long)e.current, (unsigned long)e.total];
        case FolioZip: return FolioString(@"stage.zip");
        case FolioImages:
        case FolioRenderPart:
            return [NSString stringWithFormat:FolioString(e.stage == FolioImages ? @"stage.images" : @"stage.part"),
                             (unsigned long)e.current, (unsigned long)e.total];
        case FolioBatch:
            return [NSString stringWithFormat:FolioString(@"stage.batch"), (unsigned long)e.current,
                             (unsigned long)e.total, (unsigned long)e.batchCurrent, (unsigned long)e.batchTotal];
    }
}

@implementation FolioMissingImage
- (NSString *)reasonText {
    return FolioString(self.reasonKey) ?: [NSString stringWithFormat:@"HTTP %ld", (long)self.httpStatus];
}
@end

@implementation FolioImageReview
- (NSArray<NSString *> *)localizedLines {
    NSMutableArray *lines = [NSMutableArray array];
    [lines addObject:[NSString stringWithFormat:FolioString(@"report.counts"),
        (unsigned long)(self.total - self.missing.count), (unsigned long)self.total,
        (unsigned long)(self.missing.count - self.pending), (unsigned long)self.pending]];
    for (FolioMissingImage *image in self.missing)
        [lines addObject:[NSString stringWithFormat:FolioString(@"report.row"), (unsigned long)image.slot,
                          image.host ?: FolioString(@"download.unknown"), image.reasonText]];
    if (self.slotWarning) [lines addObject:FolioString(@"report.imageSlots")];
    if (self.skipped)
        [lines addObject:[NSString stringWithFormat:FolioString(@"report.empty"), (unsigned long)self.skipped]];
    return lines;
}
@end
