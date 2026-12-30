// Standalone AppKit smoke test. Run with CFFIXED_USER_HOME set to a new temporary directory.
#import "AppController.h"
#ifndef FOLIO_FEEDBACK_TEST
#error UI tests require the mock transport
#endif
#import "MockRelay.h"
#import "CoverGallery.h"
#import "Publication.h"
#import "PublicationZIP.h"
#import <objc/runtime.h>
// Keep the real image decoder, but hold a synthetic A behind a test gate.
// A queue regression cannot masquerade as progress: main-thread decoding
// asserts immediately instead of blocking the entire AppKit test.
static dispatch_semaphore_t coverStarted, coverRelease;
@interface FolioPicture (AsyncProbe)
- (NSImage *)probeThumbnail;
@end
@implementation FolioPicture (AsyncProbe)
- (NSImage *)probeThumbnail {
    assert(!NSThread.isMainThread);
    if ([self.url.lastPathComponent isEqual:@"cover-blocked.png"]) {
        dispatch_semaphore_signal(coverStarted);
        assert(dispatch_semaphore_wait(coverRelease,dispatch_time(DISPATCH_TIME_NOW,15*NSEC_PER_SEC))==0);
    }
    return [self probeThumbnail];
}
@end
static void installCoverProbe(void) {
    coverStarted=dispatch_semaphore_create(0);
    coverRelease=dispatch_semaphore_create(0);
    method_exchangeImplementations(class_getInstanceMethod(FolioPicture.class,@selector(thumbnail)),
                                   class_getInstanceMethod(FolioPicture.class,@selector(probeThumbnail)));
}
@interface TestComposer : NSObject
@property(copy) NSArray *recipients;
@property(copy) NSString *subject;
@property(weak) id delegate;
@end
static BOOL available;
static NSUInteger composed;
NSSharingService *testComposer(void) {
    return available ? (id)[TestComposer new] : nil;
}
@implementation TestComposer
- (BOOL)canPerformWithItems:(NSArray *)items { return YES; }
- (void)performWithItems:(NSArray *)items {
    assert([self.recipients isEqual:@[@"paul.vin.95+folio@gmail.com"]]);
    assert([items.firstObject hasPrefix:@"Пример + café\n東京"]);
    assert([items.firstObject containsString:@"macOS"]);
    if ([self.subject hasPrefix:@"[Folio] Bug report — "]) {
        assert(items.count == 2);
        NSString *log = [NSString stringWithContentsOfURL:items.lastObject encoding:NSUTF8StringEncoding error:NULL];
        assert([log hasPrefix:@"Operation 1, result 5"]);
        assert(![log containsString:@"книга"] && ![log containsString:@"private.invalid"]);
    } else {
        assert([self.subject hasPrefix:@"[Folio] Feature request — "] && items.count == 1);
    }
    composed++;
    [self.delegate sharingService:(id)self didFailToShareItems:items error:[NSError errorWithDomain:@"test" code:1 userInfo:nil]];
}
@end
@interface TestDrop : NSObject
@property(strong) NSPasteboard *draggingPasteboard;
@end
@implementation TestDrop @end
@interface Controller (Smoke)
- (void)load:(NSURL *)url;
- (BOOL)useCover:(NSURL *)url;
- (void)unassign:(id)sender;
- (void)clearCover:(id)sender;
- (void)resetInput:(id)sender;
- (void)scanPictures:(id)sender;
- (BOOL)updaterShouldRelaunchApplication:(id)sender;
- (void)setWorking:(BOOL)busy;
- (void)runExport:(NSURL *)source to:(NSURL *)dest cover:(NSURL *)cover
          options:(FolioExportOptions *)options job:(FolioImageJob *)job;
- (FolioExportOptions *)exportOptions;
- (void)showReport:(NSArray *)lines retry:(BOOL)retry completion:(void (^)(NSModalResponse))completion;
- (void)alert:(NSString *)title text:(NSString *)msg operation:(NSUUID *)identifier;
- (void)history:(id)sender;
@end
static NSView *findView(NSView *view, NSString *title) {
    if (title && [view isKindOfClass:NSButton.class] && [[(NSButton *)view title] isEqual:title])
        return view;
    if (!title && [view isKindOfClass:NSTextView.class] && ![(NSTextView *)view isFieldEditor])
        return view;
    for (NSView *child in view.subviews) {
        NSView *match = findView(child, title);
        if (match)
            return match;
    }
    return nil;
}
static NSView *waitFor(NSWindow *parent, NSString *title) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
    while (deadline.timeIntervalSinceNow > 0) {
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        NSView *view = findView(parent.attachedSheet.contentView, title);
        if (view)
            return view;
    }
    NSLog(@"Sheet timed out %@ %@", title, parent.attachedSheet.contentView);
    exit(2);
}
static void settle(void) {
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.55]];
}
static void waitForCover(Controller *controller) {
    for (int i=0;i<60 && [[controller valueForKey:@"coverPending"] boolValue];i++)
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    assert(![[controller valueForKey:@"coverPending"] boolValue]);
}
static void waitForCoverWorker(Controller *controller) {
    NSOperationQueue *queue=[controller valueForKey:@"coverQueue"];
    for (int i=0;i<80 && queue.operationCount;i++)
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    assert(!queue.operationCount);
    settle(); // process any completion already enqueued on the main queue
}
static void waitForBlockedCover(void) {
    assert(dispatch_semaphore_wait(coverStarted,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC))==0);
}
// Only the synthetic view, never the desktop or a system panel.
static void capture(NSView *view, NSString *name) {
    settle();
    [view displayIfNeeded];
    NSBitmapImageRep *bitmap = [view bitmapImageRepForCachingDisplayInRect:view.bounds];
    [view cacheDisplayInRect:view.bounds toBitmapImageRep:bitmap];
    // The titlebar and system backdrop are outside the captured view.
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
    [NSColor.whiteColor setFill];
    NSRectFillUsingOperation(NSMakeRect(0, 0, bitmap.pixelsWide, bitmap.pixelsHigh), NSCompositingOperationDestinationOver);
    [NSGraphicsContext restoreGraphicsState];
    NSString *path = [NSString stringWithFormat:@"build/screens/%@-%@.png", FolioLanguage(), name];
    assert([[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES]);
}
static BOOL containsLabel(NSView *view, NSString *value) {
    if ([view isKindOfClass:NSTextField.class] && [[(NSTextField *)view stringValue] containsString:value])
        return YES;
    for (NSView *child in view.subviews)
        if (containsLabel(child, value))
            return YES;
    return NO;
}
static void dropFile(NSView *view, NSURL *url) {
    TestDrop *drag=[TestDrop new]; drag.draggingPasteboard=[NSPasteboard pasteboardWithUniqueName];
    [drag.draggingPasteboard clearContents];
    NSURL *absolute=[NSURL fileURLWithPath:url.path.stringByStandardizingPath].absoluteURL;
    assert([drag.draggingPasteboard setString:absolute.absoluteString forType:NSPasteboardTypeFileURL]);
    if (![[drag.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}] count])
        NSLog(@"Drop readback failed, types=%@ url=%@",drag.draggingPasteboard.types,[drag.draggingPasteboard stringForType:NSPasteboardTypeFileURL]);
    assert([(id<NSDraggingDestination>)view draggingEntered:(id)drag]==NSDragOperationCopy);
    assert([(id<NSDraggingDestination>)view performDragOperation:(id)drag]);
    [drag.draggingPasteboard releaseGlobally];
}
static void closeSheet(NSWindow *win) {
    [(NSButton *)waitFor(win,FolioString(@"action.close")) performClick:nil];
    settle();
}
int main(void) {
    @autoreleasepool {
        NSString *domain = NSBundle.mainBundle.bundleIdentifier;
        if (!getenv("CFFIXED_USER_HOME") || ![domain hasPrefix:@"app.folio.uitest."])
            return 3;
        BOOL ru = [@(getenv("EXPECTED_UI")) isEqual:@"ru"];
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        [defaults registerDefaults:@{@"FolioUILanguage":@"ru"}];
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        installCoverProbe();
        Controller *controller = [Controller new];
        [controller applicationDidFinishLaunching:[NSNotification notificationWithName:NSApplicationDidFinishLaunchingNotification object:NSApp]];
        NSWindow *win = [controller valueForKey:@"win"];
        for (NSString *stem in @[@"Книга.東京.2", @"А - Folio", @"Б – Folio", @"В — Folio"]) {
            NSString *expected = [stem stringByAppendingString:@".epub"];
            NSURL *html = [NSURL fileURLWithPath:[stem stringByAppendingString:@".xhtml"]];
            assert([FolioOutputName(html, NO) isEqual:expected]);
            assert([FolioOutputName([NSURL fileURLWithPath:expected], YES) isEqual:expected]);
        }
        assert([FolioOutputName(nil, NO) isEqual:[FolioString(@"save.defaultName") stringByAppendingString:@".epub"]]);
        assert([FolioLanguage() isEqual:ru ? @"ru" : @"en"]);
        assert([[[defaults arrayForKey:@"AppleLanguages"] firstObject] isEqual:@"ru"]);
        assert(findView(win.contentView, ru ? @"Сохранить EPUB…" : @"Save EPUB…"));
        NSView *advanced=[controller valueForKey:@"advancedBody"];
        NSButton *advancedToggle=[controller valueForKey:@"advanced"];
        assert(advanced.hidden && [[[controller valueForKey:@"fields"] allKeys] count]==2);
        [advancedToggle performClick:nil]; assert(!advanced.hidden); [advancedToggle performClick:nil]; assert(advanced.hidden);
        assert(((NSButton *)[controller valueForKey:@"network"]).state==NSControlStateValueOn);
        NSMenu *app = [NSApp.mainMenu itemAtIndex:0].submenu;
        NSMenu *languages = [app itemWithTitle:FolioString(@"menu.language")].submenu;
        assert([app itemWithTitle:FolioString(@"updates.check")]);
        assert([app itemWithTitle:FolioString(@"updates.auto")]);
        assert([app itemWithTitle:FolioString(@"updates.download")]);
        assert([[languages itemAtIndex:0].title isEqual:@"English"]);
        assert([[languages itemAtIndex:1].title isEqual:@"Русский"]);
        assert([languages itemAtIndex:ru].state == NSControlStateValueOn);
        assert([[app itemAtIndex:0].title isEqual:ru ? @"О Folio" : @"About Folio"]);
        assert([FolioProgressText((FolioProgress){FolioRenderPart,2,9}) isEqual:
            ru ? @"Обрабатываю часть 2 из 9…" : @"Processing part 2 of 9…"]);
        NSMenu *help = NSApp.helpMenu;
        for (NSString *key in @[@"feedback.bug", @"feedback.feature"]) {
            [help update];
            [help performActionForItemAtIndex:[help indexOfItemWithTitle:FolioString(key)]];
            waitFor(win,FolioString(@"feedback.copy"));
            waitFor(win,FolioString(@"feedback.save"));
            NSButton *button = (id)waitFor(win,FolioString(@"mail.compose"));
            NSTextView *input = (id)waitFor(win,nil);
            assert(!button.enabled && input.editable);
            [input insertText:@"Пример + café\n東京" replacementRange:NSMakeRange(0,0)];
            assert(button.enabled);
            available = [key isEqual:@"feedback.feature"];
            [button performClick:nil];
            assert(containsLabel(win.attachedSheet.contentView,FolioString(@"mail.fallback")));
            [(NSButton *)waitFor(win,FolioString(@"action.cancel")) performClick:nil];
            settle();
        }
        capture(win.contentView.superview, @"main");
        [app update];
        [app performActionForItemAtIndex:0];
        waitFor(win, FolioString(@"action.close"));
        NSDictionary *info = NSBundle.mainBundle.infoDictionary;
        NSString *version = [NSString stringWithFormat:FolioString(@"about.version"),
            info[@"CFBundleShortVersionString"], info[@"CFBundleVersion"]];
        assert(containsLabel(win.attachedSheet.contentView, version));
        assert([[(NSTextView *)waitFor(win,nil) string] containsString:@"Daniel Veillard"]);
        capture(win.attachedSheet.contentView, @"about");
        assert([waitFor(win,nil) visibleRect].origin.y < 1);
        closeSheet(win);
        FolioPicture *picture = [FolioPicture new];
        picture.width = 480;
        picture.height = 720;
        picture.recommended = YES;
        picture.url = [NSURL fileURLWithPath:@"build/synthetic.png"];
        CoverGallery *gallery = [CoverGallery new];
        [gallery showPictures:@[picture] on:win completion:^(FolioPicture *p, BOOL browse) {}];
        waitFor(win, ru ? @"Сделать обложкой" : @"Use as Cover");
        capture(win.attachedSheet.contentView, @"gallery");
        closeSheet(win);
        __block BOOL retried = NO;
        FolioMissingImage *image = [FolioMissingImage new];
        image.slot = 2;
        image.host = @"images.invalid";
        image.reasonKey = @"download.timeout";
        FolioImageReview *review = [FolioImageReview new];
        review.total = 2;
        review.missing = @[image];
        assert([review.localizedLines.lastObject containsString:ru ? @"истекло время загрузки" : @"download timed out"]);
        [controller showReport:review.localizedLines
            retry:YES completion:^(NSModalResponse result) { retried = result == NSAlertSecondButtonReturn; }];
        NSButton *retry = (NSButton *)waitFor(win, ru ? @"Повторить недостающие" : @"Retry Missing Images");
        capture(win.attachedSheet.contentView, @"retry");
        [retry performClick:nil];
        settle();
        assert(retried);
        FolioLog *failed = [FolioLog new];
        [failed stage:FParse];
        [failed finish:FError];
        FolioLog *later = [FolioLog new];
        [later stage:FExport];
        [later finish:FSuccess];
        [controller alert:FolioString(@"input.ao3") text:@"книга X https://private.invalid/key" operation:failed.identifier];
        waitFor(win,FolioString(@"action.ok"));
        capture(win.attachedSheet.contentView, @"error");
        [(NSButton *)waitFor(win,FolioString(@"feedback.bug")) performClick:nil];
        NSButton *toggle = (NSButton *)waitFor(win,FolioString(@"feedback.include"));
        assert(toggle.state && containsLabel(win.attachedSheet.contentView, @"Operation 1, result 5"));
        assert(!containsLabel(win.attachedSheet.contentView, @"private.invalid"));
        [toggle performClick:nil];
        assert(!containsLabel(win.attachedSheet.contentView, @"Operation "));
        NSPopUpButton *category = nil;
        for (NSView *child in toggle.superview.subviews)
            if ([child isKindOfClass:NSPopUpButton.class]) category = (id)child;
        assert(category.numberOfItems == 3);
        for (NSNumber *i in @[@2, @1, @0]) {
            [category selectItemAtIndex:i.integerValue];
            [category sendAction:category.action to:category.target];
            assert(!toggle.state);
        }
        [toggle performClick:nil];
        NSTextView *input = (id)waitFor(win,nil);
        [input insertText:@"Пример + café\n東京" replacementRange:NSMakeRange(0,0)];
        capture(win.attachedSheet.contentView, @"feedback");
        [(NSButton *)waitFor(win,FolioString(@"mail.compose")) performClick:nil];
        assert(composed == 2 && requests == 0);
        [(NSButton *)waitFor(win,FolioString(@"action.cancel")) performClick:nil];
        settle();
        [controller alert:FolioString(@"input.ao3") text:FolioString(@"ao3.instructions") operation:failed.identifier];
        [(NSButton *)waitFor(win, ru ? @"Диагностика…" : @"Diagnostics…") performClick:nil];
        waitFor(win, ru ? @"Экспорт…" : @"Export…");
        waitFor(win, ru ? @"Скопировать" : @"Copy");
        NSString *summary = [(NSTextView *)waitFor(win,nil) string];
        if (![summary containsString:failed.identifier.UUIDString] || [summary containsString:FolioString(@"ao3.instructions")])
            return 4;
        [(NSButton *)waitFor(win, ru ? @"Закрыть" : @"Close") performClick:nil];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.65]];
        [controller history:nil];
        waitFor(win, ru ? @"Очистить историю…" : @"Clear History…");
        if (![[(NSTextView *)waitFor(win,nil) string] containsString:later.identifier.UUIDString])
            return 5;
        capture(win.attachedSheet.contentView, @"history");
        closeSheet(win);
        NSTextField *title = [controller valueForKey:@"fields"][@"title"];
        title.stringValue = @"Synthetic title";
        NSButton *network = [controller valueForKey:@"network"];
        network.state = NSControlStateValueOff;
        FolioExportOptions *before = [controller exportOptions];
        [languages update];
        [languages performActionForItemAtIndex:!ru];
        assert([FolioLanguage() isEqual:ru ? @"en" : @"ru"]);
        assert(findView(win.contentView, ru ? @"Save EPUB…" : @"Сохранить EPUB…"));
        assert([title.stringValue isEqual:@"Synthetic title"]);
        assert(!before.metadata[@"language"] && !before.metadata[@"publisher"] && !before.metadata[@"description"]);
        FolioExportOptions *after = [controller exportOptions];
        assert([after.metadata isEqual:before.metadata]);
        assert(!after.network);
        NSURL *source = [NSURL fileURLWithPath:@"build/synthetic.html"];
        NSURL *dest = [NSURL fileURLWithPath:[NSString stringWithFormat:@"build/%@.epub", FolioLanguage()]];
        BookEngine *engine = [BookEngine new];
        NSError *error = nil;
        NSArray *warnings = [engine exportBook:source to:dest options:after cover:nil error:&error];
        assert(warnings && !error);
        assert([[warnings componentsJoinedByString:@" "] containsString:
            ru ? @"Images skipped" : @"Пропущено изображений"]);
        [engine.imageJob discardAfterCompletion];
        dest = [NSURL fileURLWithPath:@"build/limit.epub"];
        [controller load:dest];
        assert([controller useCover:picture.url]);
        NSImageView *thumbnail = [controller valueForKey:@"coverPreview"];
        assert([[controller valueForKey:@"coverPending"] boolValue]);
        waitForCover(controller);
        NSImage *chosen = thumbnail.image;
        for (int i=0; i<10 && ![[controller valueForKey:@"metadataReady"] boolValue]; i++) settle();
        assert([controller valueForKey:@"publication"] && network.hidden && advanced.hidden);
        assert(chosen && chosen == thumbnail.image && [[controller valueForKey:@"cover"] isEqual:picture.url]);
        assert(title.enabled && [title.stringValue isEqual:@"Synthetic title"]);
        // A slow request cannot block selecting B, nor overwrite its
        // accepted image after completion. Reset also invalidates a request.
        NSURL *slow=[NSURL fileURLWithPath:@"build/cover-blocked.png"];
        [NSFileManager.defaultManager removeItemAtURL:slow error:NULL];
        assert([NSFileManager.defaultManager copyItemAtURL:picture.url toURL:slow error:NULL]);
        NSButton *convert=[controller valueForKey:@"convert"];
        assert([controller useCover:slow]);
        waitForBlockedCover();
        assert(!convert.enabled && [[controller valueForKey:@"coverPending"] boolValue]);
        assert([controller useCover:picture.url]);
        waitForCover(controller);
        chosen=thumbnail.image;
        assert(chosen && [[controller valueForKey:@"cover"] isEqual:picture.url] && convert.enabled);
        dispatch_semaphore_signal(coverRelease);
        waitForCoverWorker(controller);
        assert(thumbnail.image==chosen && [[controller valueForKey:@"cover"] isEqual:picture.url]);
        assert([controller useCover:slow]);
        waitForBlockedCover();
        [controller clearCover:nil];
        dispatch_semaphore_signal(coverRelease);
        waitForCoverWorker(controller);
        assert(![controller valueForKey:@"cover"] && convert.enabled);
        assert([controller useCover:picture.url]); waitForCover(controller);
        chosen=thumbnail.image; assert(chosen);
        capture(win.contentView, @"publication");
        NSURL *copy = [NSURL fileURLWithPath:[NSString stringWithFormat:@"build/test-%@.epub",NSUUID.UUID.UUIDString]];
        [controller setWorking:YES];
        FolioImageJob *job = [controller valueForKey:@"prepared"];
        [controller setValue:job forKey:@"job"];
        [controller runExport:dest to:copy cover:picture.url options:[controller exportOptions] job:job];
        assert([controller applicationShouldTerminate:NSApp] == NSTerminateCancel);
        assert(![controller updaterShouldRelaunchApplication:nil] && !job.cancelled);
        assert(chosen == thumbnail.image && [[controller valueForKey:@"cover"] isEqual:picture.url]);
        NSButton *accept = (NSButton *)waitFor(win,FolioString(@"budget.save"));
        assert([controller applicationShouldTerminate:NSApp] == NSTerminateCancel);
        assert(![controller updaterShouldRelaunchApplication:nil]);
        capture(win.attachedSheet.contentView, @"budget");
        [accept performClick:nil];
        for (int i=0; i<10 && [[controller valueForKey:@"busy"] boolValue]; i++) settle();
        assert([[controller valueForKey:@"last"] isEqual:copy] && chosen == thumbnail.image);
        assert(![controller updaterShouldRelaunchApplication:nil]);
        NSUInteger bytes = [[[NSFileManager defaultManager] attributesOfItemAtPath:copy.path error:nil] fileSize];
        assert(bytes > 0 && bytes < 23999999);
        printf("AppKit closed EPUB after cover replacement: %lu bytes\n", (unsigned long)bytes);
        printf("Sparkle restart blocked during export, confirmation and with selected cover. Export saved.\n");
        [controller unassign:nil];
        assert(!thumbnail.image && [[controller valueForKey:@"removeCover"] boolValue]);
        [controller clearCover:nil];
        assert(!thumbnail.image && ![[controller valueForKey:@"removeCover"] boolValue]);
        [controller load:copy];
        assert([controller useCover:slow]); waitForBlockedCover();
        for (int i=0; i<10 && ![[controller valueForKey:@"metadataReady"] boolValue]; i++) settle();
        // Metadata may have cached the original while manual A was blocked.
        // Unsupported B supersedes A and must immediately reveal that original.
        NSImage *original=[controller valueForKey:@"originalThumbnail"];
        assert(original && [[controller valueForKey:@"coverPending"] boolValue] && !thumbnail.image);
        NSURL *unsupported=[NSURL fileURLWithPath:@"build/cover-unsupported.txt"];
        assert(![controller useCover:unsupported]);
        assert(![[controller valueForKey:@"coverPending"] boolValue] && thumbnail.image==original);
        [(NSButton *)waitFor(win,FolioString(@"action.ok")) performClick:nil]; settle();
        dispatch_semaphore_signal(coverRelease); waitForCoverWorker(controller);
        assert(thumbnail.image==original && ![controller valueForKey:@"cover"]);
        assert([[controller valueForKey:@"pictures"] count] == 2 && thumbnail.image);
        assert([controller valueForKey:@"cover"] == nil);
        NSMenuItem *galleryItem=[controller valueForKey:@"galleryButton"]; assert(galleryItem.enabled);
        [NSApp sendAction:galleryItem.action to:galleryItem.target from:galleryItem];
        waitFor(win,FolioString(@"action.close"));
        closeSheet(win);
        assert(thumbnail.image);
        // Changing the input invalidates the outstanding selected cover,
        // including its preview, while preserving the original of the new book.
        assert([controller useCover:slow]);
        waitForBlockedCover();
        [controller resetInput:nil];
        dispatch_semaphore_signal(coverRelease); waitForCoverWorker(controller);
        assert(!thumbnail.image && ![controller valueForKey:@"cover"]);
        [controller load:copy];
        for (int i=0;i<20 && ![[controller valueForKey:@"metadataReady"] boolValue];i++) settle();
        assert(thumbnail.image && ![controller valueForKey:@"cover"]);
        assert([controller useCover:slow]); waitForBlockedCover();
        [controller load:source];
        dispatch_semaphore_signal(coverRelease); waitForCoverWorker(controller);
        for (int i=0;i<20 && (![[controller valueForKey:@"metadataReady"] boolValue] || [[controller valueForKey:@"scanning"] boolValue]);i++) settle();
        assert(!thumbnail.image && ![controller valueForKey:@"cover"]);
        printf("Cover previews: off-main decoder, A→B, clear, reset and input change OK.\n");
        [controller resetInput:nil];
        assert(!network.hidden && !title.enabled && advanced.hidden);
        // Use the real drop destination, not a reconstruction of its selected state.
        NSView *drop=[[controller valueForKey:@"path"] superview];
        NSURL *sample=[NSURL fileURLWithPath:@"build/The Blue Atlas.epub"];
        dropFile(drop,source);
        for (int i=0;i<20 && (![[controller valueForKey:@"metadataReady"] boolValue] || [[controller valueForKey:@"scanning"] boolValue]);i++) settle();
        assert([((NSButton *)[controller valueForKey:@"convert"]).title isEqual:FolioString(@"action.convert")]);
        assert([((NSButton *)[controller valueForKey:@"convert"]) isEnabled]);
        dropFile(drop,sample);
        for (int i=0;i<20 && ![[controller valueForKey:@"metadataReady"] boolValue];i++) settle();
        assert([title.stringValue isEqual:@"The Blue Atlas"] && title.enabled && thumbnail.image);
        assert([((NSTextField *)[controller valueForKey:@"fields"][@"author"]).stringValue isEqual:@"E. Marlow"]);
        assert([((NSButton *)[controller valueForKey:@"convert"]).title isEqual:FolioString(@"action.optimize")]);
        assert(!((NSButton *)[controller valueForKey:@"clearInput"]).hidden && !((NSButton *)[controller valueForKey:@"clearInput"]).title.length);
        capture(win.contentView.superview,@"loaded");
        title.stringValue=@"A & B <3"; ((NSTextField *)[controller valueForKey:@"fields"][@"author"]).stringValue=@"J & M";
        NSURL *edited=[NSURL fileURLWithPath:[NSString stringWithFormat:@"build/redesign-edited-%@.epub",FolioLanguage()]];
        [NSFileManager.defaultManager removeItemAtURL:edited error:NULL];
        [controller setWorking:YES]; job=[controller valueForKey:@"prepared"]; [controller setValue:job forKey:@"job"];
        [controller runExport:sample to:edited cover:nil options:[controller exportOptions] job:job];
        for (int i=0;i<40 && [[controller valueForKey:@"busy"] boolValue];i++) {
            NSButton *accept=(id)findView(win.attachedSheet.contentView,FolioString(@"budget.save"));
            if (accept) [accept performClick:nil]; settle();
        }
        assert([[controller valueForKey:@"last"] isEqual:edited]);
        assert(!((NSButton *)[controller valueForKey:@"reveal"]).hidden);
        [(NSButton *)[controller valueForKey:@"clearInput"] performClick:nil];
        assert(![controller valueForKey:@"input"] && !thumbnail.image);
        assert(!((NSButton *)[controller valueForKey:@"convert"]).enabled);
        assert(network.state == NSControlStateValueOff);
        // Actual Controller path: load an HTML revision, mutate the file
        // after metadata, rescan, and export the same selected revision.
        // Also overwrite the manual cover in-place *after* its accepted
        // preview. The final book must contain the selected old cover bytes.
        NSURL *revisionURL=[NSURL fileURLWithPath:@"build/audit28-selected.html"];
        NSString *revision=[[NSString stringWithContentsOfURL:source encoding:NSUTF8StringEncoding error:NULL]
            stringByReplacingOccurrencesOfString:@"<img alt=\"Sample\">" withString:@""];
        assert(revision.length);
        assert([revision writeToURL:revisionURL atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        [controller load:revisionURL];
        for (int i=0;i<20 && (![[controller valueForKey:@"metadataReady"] boolValue] || [[controller valueForKey:@"scanning"] boolValue]);i++) settle();
        NSString *oldTitle=[title.stringValue copy];
        assert([[controller valueForKey:@"sourceSnapshot"] bytes] && convert.enabled);
        NSString *newRevision=[revision stringByReplacingOccurrencesOfString:@"Synthetic text" withString:@"Changed revision after selection."];
        assert(![newRevision isEqual:revision]);
        assert([newRevision writeToURL:revisionURL atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
        [controller scanPictures:nil];
        for(int i=0;i<20 && [[controller valueForKey:@"scanning"] boolValue];i++) settle();
        assert(convert.enabled && [title.stringValue isEqual:oldTitle]);
        NSURL *manualURL=[NSURL fileURLWithPath:@"build/audit28-manual.png"];
        assert([[NSData dataWithContentsOfURL:picture.url] writeToURL:manualURL atomically:YES]);
        assert([controller useCover:manualURL]);waitForCover(controller);
        FolioCoverSnapshot *snapshot=[controller valueForKey:@"coverSnapshot"];
        assert(snapshot && thumbnail.image && convert.enabled);
        assert([[NSData dataWithContentsOfURL:picture.url] isEqual:snapshot.bytes]);
        // Replace the source with invalid image data: the selected bytes
        // are independently owned and already validated.
        assert([[@"not the selected picture" dataUsingEncoding:NSUTF8StringEncoding] writeToURL:manualURL atomically:NO]);
        NSURL *stable=[NSURL fileURLWithPath:[NSString stringWithFormat:@"build/audit28-ui-%@.epub",FolioLanguage()]];
        [NSFileManager.defaultManager removeItemAtURL:stable error:NULL];
        [controller setWorking:YES];job=[controller valueForKey:@"prepared"];[controller setValue:job forKey:@"job"];
        [controller runExport:revisionURL to:stable cover:manualURL options:[controller exportOptions] job:job];
        for (int i=0;i<40 && [[controller valueForKey:@"busy"] boolValue];i++) {
            NSButton *accept=(id)findView(win.attachedSheet.contentView,FolioString(@"report.save"));
            if (accept) [accept performClick:nil]; settle();
        }
        assert([[controller valueForKey:@"last"] isEqual:stable]);
        NSDictionary *stableFiles=ReadPublicationZIP([NSData dataWithContentsOfURL:stable]);
        NSString *chapter=[[NSString alloc] initWithData:stableFiles[@"EPUB/chapter-0001.xhtml"] encoding:NSUTF8StringEncoding];
        assert([chapter containsString:@"Synthetic text"] && ![chapter containsString:@"Changed revision"]);
        Publication *stableBook=[Publication open:stable gallery:YES operation:nil error:NULL];
        assert(stableBook.current.width==480 && stableBook.current.height==720 && [stableBook.metadata[@"title"] isEqual:oldTitle]);
        [controller load:revisionURL];
        for (int i=0;i<20 && (![[controller valueForKey:@"metadataReady"] boolValue] || [[controller valueForKey:@"scanning"] boolValue]);i++) settle();
        FolioHTMLSnapshot *reselected=[controller valueForKey:@"sourceSnapshot"];
        assert([reselected.bytes isEqual:[NSData dataWithContentsOfURL:revisionURL]]);
        assert(![controller valueForKey:@"coverSnapshot"] && ![controller valueForKey:@"cover"]);
        [controller resetInput:nil];
        printf("AppKit immutable source rescan, cover in-place overwrite, export and fresh selection OK.\n");
        // Mandatory data stays intact when the additional layout cannot fit.
        // Confirm that the real preview reports this before writing a file.
        NSURL *near=[NSURL fileURLWithPath:@"build/audit28-layout-budget.epub"];
        NSURL *nearResult=[NSURL fileURLWithPath:[NSString stringWithFormat:@"build/audit28-layout-%@.epub",FolioLanguage()]];
        NSData *nearBytes=[NSData dataWithContentsOfURL:near];
        assert(nearBytes.length==24000000);
        [NSFileManager.defaultManager removeItemAtURL:nearResult error:NULL];
        [controller load:near];
        for (int i=0;i<20 && ![[controller valueForKey:@"metadataReady"] boolValue];i++) settle();
        assert(convert.enabled);
        [controller setWorking:YES];job=[controller valueForKey:@"prepared"];[controller setValue:job forKey:@"job"];
        [controller runExport:near to:nearResult cover:nil options:[controller exportOptions] job:job];
        NSButton *acceptFallback=(id)waitFor(win,FolioString(@"budget.save"));
        assert(containsLabel(win.attachedSheet.contentView,FolioString(@"epub.layoutBudgetFallback")));
        assert(![NSFileManager.defaultManager fileExistsAtPath:nearResult.path]);
        [acceptFallback performClick:nil];
        for (int i=0;i<20 && [[controller valueForKey:@"busy"] boolValue];i++) settle();
        assert([[controller valueForKey:@"last"] isEqual:nearResult]);
        assert([[NSData dataWithContentsOfURL:nearResult] isEqual:nearBytes] &&
               [[NSData dataWithContentsOfURL:near] isEqual:nearBytes]);
        [controller resetInput:nil];
        printf("AppKit near-cap layout retention: localized warning before approval, byte-identical save OK.\n");
        assert([[[defaults arrayForKey:@"AppleLanguages"] firstObject] isEqual:@"ru"]);
        assert([[defaults persistentDomainForName:domain][@"FolioUILanguage"] isEqual:FolioLanguage()]);
        if (ru)
            [defaults removePersistentDomainForName:domain];
        [defaults synchronize];
        printf("AppKit %s: main, About, gallery, retry, error, history, live switch, EPUB save/reopen, gallery and cover state OK\n", ru ? "RU":"EN");
    }
    return 0;
}
