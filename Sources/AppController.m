#import "Feedback.h"
#import "Publication.h"
#import "EnginePrivate.h"
#import "CoverGallery.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSColor *blue(void) { return [NSColor colorWithRed:.31 green:.60 blue:.85 alpha:1]; }
static NSColor *ink(void) { return [NSColor colorWithRed:.12 green:.18 blue:.24 alpha:1]; }
// Solid primary action stays legible even when the window is not key; no glass materials.
@interface ExportButton : NSButton @end
@implementation ExportButton
- (void)drawRect:(NSRect)dirty {
    NSRect rect=NSInsetRect(self.bounds,3,3);
    NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:rect xRadius:7 yRadius:7];
    NSColor *fill=self.enabled?[NSColor colorWithRed:.25 green:.49 blue:.68 alpha:1]:[NSColor colorWithWhite:.90 alpha:1];
    if (self.enabled && self.highlighted) fill=[fill blendedColorWithFraction:.15 ofColor:NSColor.blackColor];
    [fill setFill]; [path fill];
    NSDictionary *attrs=@{NSFontAttributeName:[NSFont systemFontOfSize:14 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName:self.enabled?NSColor.whiteColor:NSColor.secondaryLabelColor};
    NSSize size=[self.title sizeWithAttributes:attrs];
    [self.title drawAtPoint:NSMakePoint(floor(NSMidX(rect)-size.width/2),floor(NSMidY(rect)-size.height/2)) withAttributes:attrs];
}
- (void)setEnabled:(BOOL)enabled { [super setEnabled:enabled]; [self setNeedsDisplay:YES]; }
- (void)setTitle:(NSString *)title { [super setTitle:title]; [self setNeedsDisplay:YES]; }
@end
@class Controller;
@interface Paper : NSView
@end
@implementation Paper
- (BOOL)isFlipped {
    return YES;
}
@end
@interface DropCard : Paper
@property BOOL dashed;
@property BOOL hovering;
@property(copy) void (^dropped)(NSURL *);
@end
@implementation DropCard
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    if (!self.dashed) return;
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds,1.2,1.2) xRadius:12 yRadius:12];
    CGFloat dash[] = {5,4}; [path setLineDash:dash count:2 phase:0]; path.lineWidth = self.hovering ? 2 : 1.2;
    [[NSColor colorWithRed:.45 green:.68 blue:.9 alpha:1] setStroke]; [path stroke];
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)s {
    NSArray *urls = [s.draggingPasteboard readObjectsForClasses:@[NSURL.class]
        options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
    self.hovering = urls.count == 1;
    [self setNeedsDisplay:YES];
    return self.hovering ? NSDragOperationCopy : NSDragOperationNone;
}
- (void)draggingExited:(id<NSDraggingInfo>)s { self.hovering=NO; [self setNeedsDisplay:YES]; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)s {
    NSArray *a = [s.draggingPasteboard readObjectsForClasses:@[ NSURL.class ]
                                                     options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}];
    self.hovering=NO; [self setNeedsDisplay:YES];
    if (a.count != 1)
        return NO;
    if (self.dropped)
        self.dropped(a.firstObject);
    return YES;
}
@end
static NSTextField *label(NSView *v, NSString *s, CGFloat size, CGFloat weight, NSRect f) {
    NSTextField *l = [NSTextField labelWithString:FolioString(s)];
    l.identifier = s;
    l.frame = f;
    l.font = [NSFont systemFontOfSize:size weight:weight];
    l.textColor = ink();
    l.lineBreakMode = NSLineBreakByTruncatingTail;
    [v addSubview:l];
    return l;
}
static NSButton *button(NSView *v, NSString *s, id target, SEL action, NSRect f) {
    NSButton *b = [NSButton buttonWithTitle:FolioString(s) target:target action:action];
    b.identifier = s;
    b.frame = f;
    b.bezelStyle = NSBezelStyleRounded;
    b.controlSize = NSControlSizeRegular;
    [v addSubview:b];
    return b;
}
static NSTextField *field(NSView *v, NSString *name, CGFloat x, CGFloat y, CGFloat w) {
    label(v, name, 12, NSFontWeightSemibold, NSMakeRect(x, y, w, 18));
    NSTextField *f = [[NSTextField alloc] initWithFrame:NSMakeRect(x, y + 21, w, 27)];
    f.font = [NSFont systemFontOfSize:14];
    f.lineBreakMode = NSLineBreakByTruncatingTail;
    f.bezelStyle = NSTextFieldRoundedBezel;
    f.focusRingType = NSFocusRingTypeExterior;
    f.identifier = name;
    [f setAccessibilityLabel:FolioString(name)];
    [v addSubview:f];
    return f;
}
static void refreshLabels(NSView *parent) {
    for (NSView *view in parent.subviews) {
        if ([view isKindOfClass:Paper.class])
            refreshLabels(view);
        else if (view.identifier && [view isKindOfClass:NSTextField.class]) {
            NSTextField *field = (NSTextField *)view;
            if (field.editable)
                field.accessibilityLabel = FolioString(view.identifier);
            else
                field.stringValue = FolioString(view.identifier);
        } else if (view.identifier && [view isKindOfClass:NSButton.class])
            [(NSButton *)view setTitle:FolioString(view.identifier)];
    }
}

static void paint(NSView *v, NSColor *c, CGFloat radius) {
    v.wantsLayer = YES;
    v.layer.backgroundColor = c.CGColor;
    v.layer.cornerRadius = radius;
}
#import "AppController.h"
#import <Sparkle/Sparkle.h>
#import "UpdateBuild.h"
#import <Security/Security.h>
@interface Controller () <SPUUpdaterDelegate, NSOpenSavePanelDelegate>
#ifdef FOLIO_UPDATE_TEST
@property(strong) SPUUpdater *testUpdater;
#endif
@property(strong) SPUStandardUpdaterController *updates;
@property(strong) NSWindow *win;
@property(strong) NSImageView *coverPreview;
@property(strong) NSURL *input, *cover, *last;
@property FolioHTMLSnapshot *sourceSnapshot;
@property FolioCoverSnapshot *coverSnapshot;
@property(strong) NSTextField *path, *coverLabel, *status;
@property(strong) NSDictionary<NSString *, NSTextField *> *fields;
@property(strong) NSButton *convert, *choose, *selectCover, *reveal, *advanced;
@property(strong) Paper *advancedBody, *footer;
@property(strong) NSTextField *fileInfo, *coverTitle, *optionalLabel;
@property(strong) NSImageView *coverGlyph, *statusGlyph, *bookCheck;
@property(strong) DropCard *coverThumb;
@property(strong) NSMenu *coverMenu;
@property(strong) NSMenuItem *clear;
@property long long sourceBytes;
@property long long savedBytes;
@property NSOperationQueue *metadataQueue, *coverQueue;
// Main-thread generation controls the user selection; decoding itself never
// runs on the AppKit thread. A queued cover does not become an export choice
// until its matching decode succeeds.
@property NSUInteger coverSeq;
@property BOOL coverPending;
@property NSImage *originalThumbnail;
@property FolioLog *pendingCoverLog;
@property BOOL busy, scanning, metadataReady;
@property FolioImageJob *prepared, *coverOwner;
@property NSArray<FolioPicture *> *pictures;
@property NSMenuItem *galleryButton, *noCover;
@property Publication *publication;
@property BOOL epubInput, removeCover;
@property NSUInteger loadSeq, exportSeq;
@property(strong) NSProgressIndicator *conversionProgress;
@property(strong) NSButton *clearInput, *network, *replacementButton, *cancelExport;
@property(strong) NSURL *replacementDir;
@property(strong) FolioImageJob *job;
@property NSTextField *networkHint;
@property NSSize selectedSize;
@property BOOL closeWhenDone, writeAccepted;
@end
static NSScrollView *reportView(NSString *value) {
    NSScrollView *scroll = NSTextView.scrollableTextView;
    scroll.frame = NSMakeRect(0, 0, 410, 220);
    scroll.borderType = NSBezelBorder;
    NSTextView *text = scroll.documentView;
    text.editable = NO;
    text.selectable = YES;
    text.richText = NO;
    text.font = [NSFont systemFontOfSize:12];
    text.textContainerInset = NSMakeSize(4, 6);
    text.string = value;
    [text setSelectedRange:NSMakeRange(0, 0)];
    [text.layoutManager ensureLayoutForTextContainer:text.textContainer];
    [text scrollRangeToVisible:NSMakeRange(0, 0)];
    return scroll;
}
@interface FeedbackSheet : NSObject <NSTextViewDelegate, NSSharingServiceDelegate>
@end
@implementation FeedbackSheet {
    NSAlert *_alert;
    NSPopUpButton *_category;
    NSTextView *_message;
    NSButton *_include, *_compose, *_copyButton, *_save, *_file;
    NSTextField *_status, *_preview;
    NSString *_summary;
    BOOL _declined;
    NSSharingService *_service;
    NSURL *_directory;
}
- (FolioMail *)draft {
    return [[FolioMail alloc] initWithCategory:_category.selectedItem.representedObject
                                      message:_message.string log:_include.state ? _summary : nil];
}
- (void)update {
    BOOL ready = [_message.string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length > 0;
    _compose.enabled = _save.enabled = _copyButton.enabled = ready;
    _file.enabled = ready && _include.state == NSControlStateValueOn;
    _preview.stringValue = _include.state ? _summary : FolioString(@"mail.none");
    _status.stringValue = @"";
}
- (void)textDidChange:(NSNotification *)note { [self update]; }
- (void)change:(id)sender {
    if (sender == _include)
        _declined = _include.state == NSControlStateValueOff;
    if (sender == _category)
        _include.state = !_declined && _category.indexOfSelectedItem == 0 && _summary.length;
    [self update];
}
- (void)copyReport:(id)sender {
    FolioMail *mail = self.draft;
    if (!mail) return;
    NSPasteboard *board = NSPasteboard.generalPasteboard;
    [board clearContents];
    [board setString:[NSString stringWithFormat:@"%@\n%@\n\n%@", mail.recipient, mail.subject, mail.body]
             forType:NSPasteboardTypeString];
}
- (void)saveReport:(id)sender {
    BOOL file = sender == _file;
    NSData *data = file ? [self.draft.log dataUsingEncoding:NSUTF8StringEncoding] : self.draft.eml;
    if (!data) return;
    NSSavePanel *panel = NSSavePanel.savePanel;
    panel.nameFieldStringValue = file ? @"Folio.txt" : @"Folio.eml";
    [panel beginSheetModalForWindow:_alert.window completionHandler:^(NSModalResponse result) {
        if (result == NSModalResponseOK && ![data writeToURL:panel.URL options:NSDataWritingAtomic error:NULL])
            self->_status.stringValue = FolioString(@"mail.error");
    }];
}
- (void)clearAttachment {
    if (_directory) [NSFileManager.defaultManager removeItemAtURL:_directory error:NULL];
    _directory = nil;
    _service.delegate = nil;
    _service = nil;
}
- (void)compose:(id)sender {
    FolioMail *mail = self.draft;
    if (!mail) return;
    [self clearAttachment];
    if (mail.log.length) {
        _directory = [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
        if (![NSFileManager.defaultManager createDirectoryAtURL:_directory withIntermediateDirectories:NO
                                                    attributes:@{NSFilePosixPermissions:@0700} error:NULL]) {
            _directory = nil;
            _status.stringValue = FolioString(@"mail.error");
            return;
        }
    }
    NSArray *items = [mail itemsInDirectory:_directory];
    if (!items) {
        [self clearAttachment];
        _status.stringValue = FolioString(@"mail.error");
        return;
    }
#ifdef FOLIO_FEEDBACK_TEST
    extern NSSharingService *testComposer(void);
    _service = testComposer();
#else
    _service = [NSSharingService sharingServiceNamed:NSSharingServiceNameComposeEmail];
#endif
    if (![_service canPerformWithItems:items]) {
        [self clearAttachment];
        _status.stringValue = FolioString(@"mail.fallback");
        return;
    }
    _service.delegate = self;
    _service.recipients = @[mail.recipient];
    _service.subject = mail.subject;
    _status.stringValue = FolioString(@"mail.check");
    [_service performWithItems:items];
}
- (void)sharingService:(NSSharingService *)service didFailToShareItems:(NSArray *)items error:(NSError *)error {
    if (_service != service) return;
    [self clearAttachment];
    _status.stringValue = FolioString(@"mail.fallback");
}
- (void)sharingService:(NSSharingService *)service didShareItems:(NSArray *)items {
    if (_service == service) [self clearAttachment];
}
- (void)present:(NSWindow *)window feature:(BOOL)feature summary:(NSString *)summary {
    _summary = summary;
    _alert = [NSAlert new];
    _alert.messageText = FolioString(@"mail.title");
    _alert.informativeText = FolioString(@"mail.notice");
    [_alert addButtonWithTitle:FolioString(@"action.cancel")].keyEquivalent = @"\033";
    NSView *box = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 490, 363)];
    _category = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 332, 490, 28) pullsDown:NO];
    for (NSString *key in @[@"mail.bug", @"mail.feature", @"mail.other"])
        [_category addItemWithTitle:FolioString(key)];
    for (NSUInteger i = 0; i < 3; i++)
        [_category itemAtIndex:i].representedObject = @[@"Bug report", @"Feature request", @"Other"][i];
    [_category selectItemAtIndex:feature ? 1 : 0];
    _category.target = self;
    _category.action = @selector(change:);
    [box addSubview:_category];
    NSTextField *label = [NSTextField labelWithString:FolioString(@"mail.message")];
    label.frame = NSMakeRect(0, 308, 490, 20);
    [box addSubview:label];
    NSScrollView *scroll = reportView(@"");
    scroll.frame = NSMakeRect(0, 202, 490, 104);
    _message = scroll.documentView;
    _message.editable = YES;
    _message.delegate = self;
    [box addSubview:scroll];
    _include = [NSButton checkboxWithTitle:FolioString(@"feedback.include") target:self action:@selector(change:)];
    _include.frame = NSMakeRect(0, 174, 490, 24);
    _include.enabled = _summary.length > 0;
    if (!_include.enabled) _include.title = FolioString(@"mail.unavailable");
    [box addSubview:_include];
    _preview = [NSTextField wrappingLabelWithString:@""];
    _preview.frame = NSMakeRect(0, 134, 490, 38);
    _preview.selectable = YES;
    [box addSubview:_preview];
    _compose = [NSButton buttonWithTitle:FolioString(@"mail.compose") target:self action:@selector(compose:)];
    _copyButton = [NSButton buttonWithTitle:FolioString(@"feedback.copy") target:self action:@selector(copyReport:)];
    _save = [NSButton buttonWithTitle:FolioString(@"feedback.save") target:self action:@selector(saveReport:)];
    _file = [NSButton buttonWithTitle:FolioString(@"mail.file") target:self action:@selector(saveReport:)];
    NSUInteger i = 0;
    for (NSButton *button in @[_compose, _copyButton, _save, _file]) {
        button.frame = NSMakeRect(246 * (i % 2), 99 - 33 * (i / 2), 242, 32);
        [box addSubview:button];
        i++;
    }
    _status = [NSTextField wrappingLabelWithString:@""];
    _status.frame = NSMakeRect(0, 0, 490, 60);
    [box addSubview:_status];
    [self change:_category];
    _alert.accessoryView = box;
    _alert.window.initialFirstResponder = _message;
    [_alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse result) {
        [self clearAttachment];
        self->_alert = nil;
    }];
}
@end
@implementation Controller
#ifdef FOLIO_UPDATE_TEST
#include "UpdateDriver.h"
#endif
- (BOOL)updateLocationWritable {
    NSURL *url = NSBundle.mainBundle.bundleURL.URLByResolvingSymlinksInPath;
    NSNumber *readOnly = nil;
    [url getResourceValue:&readOnly forKey:NSURLVolumeIsReadOnlyKey error:nil];
    NSFileManager *fm = NSFileManager.defaultManager;
    return readOnly && !readOnly.boolValue && ![url.path containsString:@"/AppTranslocation/"] &&
           [fm isWritableFileAtPath:url.path] && [fm isWritableFileAtPath:url.URLByDeletingLastPathComponent.path] &&
           [fm isDeletableFileAtPath:url.path];
}

- (BOOL)hasBookSelection {
    if (self.input || self.cover || self.coverPending || self.removeCover || self.replacementDir)
        return YES;
    for (NSTextField *field in self.fields.allValues)
        if (field.stringValue.length || field.currentEditor.string.length)
            return YES;
    return NO;
}

- (BOOL)canRestartForUpdate {
    return !self.busy && !self.scanning && !self.win.attachedSheet && !NSApp.modalWindow &&
           !self.hasBookSelection && self.updateLocationWritable;
}

- (BOOL)updaterShouldRelaunchApplication:(SPUUpdater *)updater {
    return self.canRestartForUpdate;
}

- (NSString *)feedURLStringForUpdater:(SPUUpdater *)updater {
    return NSBundle.mainBundle.infoDictionary[@"SUFeedURL"];
}

- (BOOL)updater:(SPUUpdater *)updater mayPerformUpdateCheck:(SPUUpdateCheck)check error:(NSError **)error {
    if (self.updateLocationWritable && !self.busy && !self.scanning)
        return YES;
    if (error)
        *error = [NSError errorWithDomain:@"app.folio.updates" code:1 userInfo:@{
            NSLocalizedDescriptionKey: FolioString(self.updateLocationWritable ? @"updates.wait" : @"updates.move")}];
    return NO;
}

// The signed architecture approval is issued only for a checked final ZIP.
// Sparkle itself verifies the corresponding EdDSA signature over the downloaded bytes.
- (BOOL)hasUniversalApproval:(SUAppcastItem *)item {
    if (item.signingValidationStatus != SPUAppcastSigningValidationStatusSucceeded ||
        item.deltaUpdate || item.deltaUpdates.count) return NO;
    NSDictionary *entry = item.propertiesDictionary[@"enclosure"];
    if (![entry isKindOfClass:NSDictionary.class]) return NO;
    NSString *signature = entry[@"sparkle:edSignature"];
    NSString *approval = entry[@"folioUniversal"];
    if (![signature isKindOfClass:NSString.class] || signature.length != 88 ||
        ![approval isKindOfClass:NSString.class] || approval.length > 100) return NO;
    NSString *encoded = NSBundle.mainBundle.infoDictionary[@"FolioArchitectureKey"];
    if (![encoded isKindOfClass:NSString.class]) return NO;
    NSData *keyData = [[NSData alloc] initWithBase64EncodedString:encoded options:0];
    NSData *proof = [[NSData alloc] initWithBase64EncodedString:approval options:0];
    if (keyData.length != 65 || !proof.length) return NO;
    NSDictionary *attrs = @{(__bridge id)kSecAttrKeyType:(__bridge id)kSecAttrKeyTypeECSECPrimeRandom,
                            (__bridge id)kSecAttrKeyClass:(__bridge id)kSecAttrKeyClassPublic,
                            (__bridge id)kSecAttrKeySizeInBits:@256};
    SecKeyRef key = SecKeyCreateWithData((__bridge CFDataRef)keyData, (__bridge CFDictionaryRef)attrs, NULL);
    if (!key) return NO;
    NSString *message = [NSString stringWithFormat:@"Folio universal v1\n%@\n%@\n%@\n%@\n%@\n",
                         NSBundle.mainBundle.bundleIdentifier, item.versionString, item.displayVersionString,
                         item.fileURL.absoluteString, signature];
    NSData *data = [message dataUsingEncoding:NSUTF8StringEncoding];
    BOOL valid = SecKeyVerifySignature(key, kSecKeyAlgorithmECDSASignatureMessageX962SHA256,
                                       (__bridge CFDataRef)data, (__bridge CFDataRef)proof, NULL);
    CFRelease(key);
    return valid;
}

- (BOOL)updater:(SPUUpdater *)updater shouldProceedWithUpdate:(SUAppcastItem *)item
    updateCheck:(SPUUpdateCheck)check error:(NSError **)error {
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    NSString *base = info[@"FolioReleases"];
    NSString *version = item.displayVersionString;
    NSString *build = item.versionString;
    NSString *asset = [NSString stringWithFormat:@"Folio-%@-%@-universal", version, build];
    NSString *expected = FolioUpdateURL(info[@"CFBundleIdentifier"], base, version, build, asset);
#ifdef FOLIO_UPDATE_TEST
    expected = [[NSURL URLWithString:info[@"SUFeedURL"]].URLByDeletingLastPathComponent
                 URLByAppendingPathComponent:[asset stringByAppendingString:@"-PRIVATE-ADHOC.zip"]].absoluteString;
#endif
    if ([item.fileURL.absoluteString isEqual:expected] && self.updateLocationWritable &&
        FolioNewerBuild(build, info[@"CFBundleVersion"]) &&
        [[NSPredicate predicateWithFormat:@"SELF MATCHES %@", @"[0-9]+[.][0-9]+[.][0-9]+"] evaluateWithObject:version] &&
        [self hasUniversalApproval:item])
        return YES;
    if (error)
        *error = [NSError errorWithDomain:@"app.folio.updates" code:2 userInfo:@{
            NSLocalizedDescriptionKey: FolioString(self.updateLocationWritable ? @"updates.invalid" : @"updates.move")}];
    return NO;
}

- (void)checkUpdates:(id)sender {
    if (!self.updateLocationWritable || !self.updates) {
        [self alert:FolioString(@"updates.check") text:FolioString(self.updateLocationWritable ? @"updates.off" : @"updates.move")];
        return;
    }
    [self.updates checkForUpdates:sender];
}

- (void)toggleChecks:(id)sender {
    SPUUpdater *u = self.updates.updater;
    if (u.automaticallyChecksForUpdates)
        u.automaticallyDownloadsUpdates = NO;
    u.automaticallyChecksForUpdates = !u.automaticallyChecksForUpdates;
}

- (void)toggleDownloads:(id)sender {
    SPUUpdater *u = self.updates.updater;
    if (u.automaticallyChecksForUpdates)
        u.automaticallyDownloadsUpdates = !u.automaticallyDownloadsUpdates;
}

- (void)openReleases:(id)sender {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:NSBundle.mainBundle.infoDictionary[@"FolioReleases"]]];
}


- (void)reportProblem:(id)sender {
    [[FeedbackSheet new] present:self.win feature:NO summary:[FolioLog feedbackSummary:nil]];
}
- (void)suggestFeature:(id)sender {
    [[FeedbackSheet new] present:self.win feature:YES summary:[FolioLog feedbackSummary:nil]];
}
- (void)about:(id)sender {
    NSBundle *bundle = NSBundle.mainBundle;
    NSDictionary *config = [NSDictionary dictionaryWithContentsOfURL:[bundle URLForResource:@"About" withExtension:@"plist"]];
    NSAlert *panel = [NSAlert new];
    panel.messageText = FolioString(@"menu.about");
    NSMutableArray *lines = [NSMutableArray arrayWithObjects:FolioString(@"about.purpose"),
        [NSString stringWithFormat:FolioString(@"about.version"), bundle.infoDictionary[@"CFBundleShortVersionString"],
                          bundle.infoDictionary[@"CFBundleVersion"]], nil];
    NSString *author = config[@"PublicAuthor"];
    if (author.length)
        [lines addObject:[NSString stringWithFormat:FolioString(@"about.author"), author]];
    [lines addObject:FolioString(@"about.credits")];
    [lines addObject:FolioString(@"about.components")];
    panel.informativeText = [lines componentsJoinedByString:@"\n\n"];
    NSString *notices = [NSString stringWithContentsOfURL:[bundle URLForResource:@"Acknowledgments" withExtension:@"txt"]
                                               encoding:NSUTF8StringEncoding error:nil];
    NSScrollView *credits = reportView(notices);
    // Keep keyboard focus on the Close button when AppKit presents the sheet.
    [(NSTextView *)credits.documentView setSelectable:NO];
    panel.accessoryView = credits;
    [panel addButtonWithTitle:FolioString(@"action.close")];
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    NSDictionary *links = config[@"Links"];
    for (NSString *name in [links.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSURL *url = [NSURL URLWithString:links[name]];
        if (name.length && [url.scheme isEqual:@"https"] && url.host.length && !url.user && !url.password) {
            [panel addButtonWithTitle:name];
            [urls addObject:url];
        }
    }
    panel.window.initialFirstResponder = panel.buttons.firstObject;
    [panel beginSheetModalForWindow:self.win completionHandler:^(NSModalResponse result) {
        NSInteger index = result - NSAlertSecondButtonReturn;
        if (index >= 0 && index < (NSInteger)urls.count)
            [NSWorkspace.sharedWorkspace openURL:urls[index]];
    }];
}

- (BOOL)canChangeLanguage {
    return !self.busy && !self.scanning && (!self.input || self.metadataReady) && !self.win.attachedSheet;
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SPUUpdater *u = self.updates.updater;
    if (item.action == @selector(toggleChecks:) || item.action == @selector(toggleDownloads:)) {
        BOOL downloads = item.action == @selector(toggleDownloads:);
        item.state = (downloads ? u.automaticallyDownloadsUpdates : u.automaticallyChecksForUpdates)
                     ? NSControlStateValueOn : NSControlStateValueOff;
        return u && self.updateLocationWritable && (!downloads || u.automaticallyChecksForUpdates);
    }
    if (item.action == @selector(checkUpdates:))
        return !self.busy && !self.scanning && !self.win.attachedSheet && (!u || u.canCheckForUpdates);
    if (item.action == @selector(changeLanguage:))
        return self.canChangeLanguage;
    return !self.busy && !self.win.attachedSheet;
}

- (void)changeLanguage:(NSMenuItem *)item {
    if (!self.canChangeLanguage)
        return;
    FolioChooseLanguage(item.representedObject);
    [self installMenus];
    // Update existing controls in place, including the field editor's underlying
    // controls. Never reload the book, restart a scan or select another language.
    refreshLabels(self.win.contentView);
    [self refreshBookCard];
    [self syncCoverActions];
    [self updateAdvanced];
    self.conversionProgress.accessibilityLabel = FolioString(@"progress.label");
    self.network.title = FolioString(@"network.label");
    self.networkHint.toolTip = self.network.toolTip = FolioString(@"network.help");
    [self refreshFolderLabel];
    if (self.input)
        self.path.stringValue = self.input.lastPathComponent;
    if (self.pictures.count)
        self.galleryButton.title = [NSString stringWithFormat:FolioString(@"cover.galleryCount"),
                                    (unsigned long)self.pictures.count];
    if (self.coverOwner)
        self.coverLabel.stringValue = [NSString stringWithFormat:FolioString(@"cover.dimensions"),
            (unsigned long)self.selectedSize.width, (unsigned long)self.selectedSize.height];
    else if (self.cover)
        self.coverLabel.stringValue = self.cover.lastPathComponent;
    if (self.epubInput) {
        if (!self.cover) [self showOriginalCover];
        self.networkHint.stringValue = FolioString(@"epub.offline");
        self.networkHint.toolTip = nil;
    }
    self.status.toolTip = nil;
    if (!self.reveal.hidden) {
        [self showSaved];
        self.status.toolTip = self.last.path;
    }
}

- (void)installMenus {
    NSMenu *bar = [NSMenu new];
    NSMenuItem *app = [bar addItemWithTitle:@"" action:NULL keyEquivalent:@""];
    app.submenu = [[NSMenu alloc] initWithTitle:@"Folio"];
    [[app.submenu addItemWithTitle:FolioString(@"menu.about") action:@selector(about:) keyEquivalent:@""] setTarget:self];
    [app.submenu addItem:NSMenuItem.separatorItem];
    [[app.submenu addItemWithTitle:FolioString(@"updates.check") action:@selector(checkUpdates:) keyEquivalent:@""] setTarget:self];
    [[app.submenu addItemWithTitle:FolioString(@"updates.auto") action:@selector(toggleChecks:) keyEquivalent:@""] setTarget:self];
    [[app.submenu addItemWithTitle:FolioString(@"updates.download") action:@selector(toggleDownloads:) keyEquivalent:@""] setTarget:self];
    if (NSBundle.mainBundle.infoDictionary[@"FolioReleases"])
        [[app.submenu addItemWithTitle:FolioString(@"updates.releases") action:@selector(openReleases:) keyEquivalent:@""] setTarget:self];
    [app.submenu addItem:NSMenuItem.separatorItem];
    NSMenuItem *settings = [app.submenu addItemWithTitle:FolioString(@"menu.language") action:NULL keyEquivalent:@""];
    settings.submenu = [[NSMenu alloc] initWithTitle:settings.title];
    for (NSString *code in @[@"en", @"ru"]) {
        NSString *title = FolioString([code isEqual:@"en"] ? @"ui.english" : @"ui.russian");
        NSMenuItem *option = [settings.submenu addItemWithTitle:title action:@selector(changeLanguage:) keyEquivalent:@""];
        option.target = self;
        option.representedObject = code;
        option.state = [code isEqual:FolioLanguage()] ? NSControlStateValueOn : NSControlStateValueOff;
    }
    [app.submenu addItem:NSMenuItem.separatorItem];

    [app.submenu addItemWithTitle:FolioString(@"menu.quit") action:@selector(terminate:) keyEquivalent:@"q"];
    NSMenuItem *file = [bar addItemWithTitle:FolioString(@"menu.file") action:NULL keyEquivalent:@""];
    file.submenu = [[NSMenu alloc] initWithTitle:FolioString(@"menu.file")];
    [[file.submenu addItemWithTitle:FolioString(@"menu.open") action:@selector(open:)
                      keyEquivalent:@"o"] setTarget:self];
    [[file.submenu addItemWithTitle:FolioString(@"menu.history") action:@selector(history:)
                      keyEquivalent:@""] setTarget:self];
    NSMenuItem *edit = [bar addItemWithTitle:FolioString(@"menu.edit") action:NULL keyEquivalent:@""];
    edit.submenu = [[NSMenu alloc] initWithTitle:FolioString(@"menu.edit")];
    [edit.submenu addItemWithTitle:FolioString(@"menu.undo") action:@selector(undo:) keyEquivalent:@"z"];
    [edit.submenu addItemWithTitle:FolioString(@"menu.cut") action:@selector(cut:) keyEquivalent:@"x"];
    [edit.submenu addItemWithTitle:FolioString(@"action.copy") action:@selector(copy:) keyEquivalent:@"c"];
    [edit.submenu addItemWithTitle:FolioString(@"menu.paste") action:@selector(paste:) keyEquivalent:@"v"];
    [edit.submenu addItemWithTitle:FolioString(@"menu.selectAll") action:@selector(selectAll:) keyEquivalent:@"a"];
    NSMenuItem *help = [bar addItemWithTitle:FolioString(@"menu.help") action:NULL keyEquivalent:@""];
    help.submenu = [[NSMenu alloc] initWithTitle:help.title];
    [[help.submenu addItemWithTitle:FolioString(@"feedback.bug") action:@selector(reportProblem:) keyEquivalent:@""] setTarget:self];
    [[help.submenu addItemWithTitle:FolioString(@"feedback.feature") action:@selector(suggestFeature:) keyEquivalent:@""] setTarget:self];
    NSApp.mainMenu = bar;
    NSApp.helpMenu = help.submenu;
}
- (void)applicationDidFinishLaunching:(NSNotification *)n {
#ifdef FOLIO_UPDATE_TEST
    if (getenv("FOLIO_UPDATE_SCENARIO")) { [self runUpdateTest]; return; }
#endif
    if (NSBundle.mainBundle.infoDictionary[@"SUFeedURL"] && self.updateLocationWritable)
        self.updates = [[SPUStandardUpdaterController alloc] initWithStartingUpdater:YES updaterDelegate:self userDriverDelegate:nil];
    NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    [self installMenus];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [FolioLog reports:nil]; // Apply retention even on launches without conversion.
    });
    const CGFloat width = 762, height = 560;
    self.win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,width,height)
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable
        backing:NSBackingStoreBuffered defer:NO];
    self.win.title = @"Folio"; self.win.delegate = self; self.win.releasedWhenClosed = NO;
    self.win.appearance = NSApp.appearance;
    Paper *v = [[Paper alloc] initWithFrame:NSMakeRect(0,0,width,height)];
    self.win.contentView = v; paint(v,[NSColor colorWithWhite:.992 alpha:1],0);
    label(v, @"home.title", 24, NSFontWeightSemibold, NSMakeRect(30,18,700,34));
    DropCard *drop = [[DropCard alloc] initWithFrame:NSMakeRect(30,65,702,193)];
    drop.dashed=YES; paint(drop,[NSColor colorWithRed:.954 green:.977 blue:1 alpha:1],12);
    [v addSubview:drop]; [drop registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    __weak Controller *weak=self;
    drop.dropped=^(NSURL *u){ [weak load:u]; };
    Paper *tile=[[Paper alloc] initWithFrame:NSMakeRect(323,20,56,52)];
    paint(tile,[NSColor colorWithRed:.885 green:.941 blue:.984 alpha:1],12); [drop addSubview:tile];
    NSImageView *bookIcon=[[NSImageView alloc] initWithFrame:NSMakeRect(9,8,38,36)];
    bookIcon.image=[NSImage imageWithSystemSymbolName:@"book" accessibilityDescription:nil];
    bookIcon.symbolConfiguration=[NSImageSymbolConfiguration configurationWithPointSize:35 weight:NSFontWeightRegular];
    bookIcon.contentTintColor=blue(); [tile addSubview:bookIcon];
    self.bookCheck=[[NSImageView alloc] initWithFrame:NSMakeRect(38,33,16,16)]; self.bookCheck.image=[NSImage imageWithSystemSymbolName:@"checkmark.circle.fill" accessibilityDescription:nil]; self.bookCheck.contentTintColor=blue(); [tile addSubview:self.bookCheck];
    self.path=label(drop,@"input.hint",20,NSFontWeightSemibold,NSMakeRect(50,74,602,28));
    self.path.alignment=NSTextAlignmentCenter;
    self.fileInfo=label(drop,@"input.formats",13,NSFontWeightRegular,NSMakeRect(45,105,612,21));
    self.fileInfo.alignment=NSTextAlignmentCenter; self.fileInfo.textColor=NSColor.secondaryLabelColor;
    self.choose=button(drop,@"input.choose",self,@selector(open:),NSMakeRect(277,138,148,34));
    self.clearInput=button(drop,@"input.clear",self,@selector(resetInput:),NSMakeRect(658,10,32,28));
    self.clearInput.bordered=NO;
    self.clearInput.image=[NSImage imageWithSystemSymbolName:@"xmark.circle.fill" accessibilityDescription:nil];
    self.clearInput.imagePosition=NSImageOnly; self.clearInput.contentTintColor=NSColor.secondaryLabelColor;
    self.clearInput.hidden=YES;
    label(v,@"book.details",16,NSFontWeightSemibold,NSMakeRect(30,277,360,25));
    self.fields=@{@"title":field(v,@"book.title",31,315,399), @"author":field(v,@"book.author",31,377,399)};
    for (NSTextField *f in self.fields.allValues) f.enabled=NO;
    NSBox *column=[[NSBox alloc] initWithFrame:NSMakeRect(444,278,1,152)]; column.boxType=NSBoxSeparator; [v addSubview:column];
    NSTextField *coverTitle=label(v,@"cover.title",16,NSFontWeightSemibold,NSMakeRect(467,277,125,24));
    self.optionalLabel=label(v,@"cover.optional",11,NSFontWeightRegular,NSMakeRect(523,281,170,19));
    self.coverTitle=coverTitle; self.optionalLabel.textColor=NSColor.secondaryLabelColor;
    DropCard *card=[[DropCard alloc] initWithFrame:NSMakeRect(465,311,267,119)];
    [v addSubview:card]; [card registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    card.dropped=^(NSURL *url){[weak useCover:url];};
    DropCard *thumb=[[DropCard alloc] initWithFrame:NSMakeRect(2,2,80,113)]; self.coverThumb=thumb; thumb.dashed=YES; [card addSubview:thumb];
    paint(thumb,[NSColor colorWithRed:.957 green:.973 blue:.99 alpha:1],6);
    self.coverGlyph=[[NSImageView alloc] initWithFrame:NSMakeRect(24,40,32,32)];
    self.coverGlyph.image=[NSImage imageWithSystemSymbolName:@"photo" accessibilityDescription:nil];
    self.coverGlyph.contentTintColor=blue(); [thumb addSubview:self.coverGlyph];
    self.coverPreview=[[NSImageView alloc] initWithFrame:NSInsetRect(thumb.bounds,2,2)];
    self.coverPreview.imageScaling=NSImageScaleProportionallyUpOrDown; [thumb addSubview:self.coverPreview];
    self.coverLabel=label(card,@"cover.auto",12,NSFontWeightMedium,NSMakeRect(94,24,172,19));
    NSTextField *kinds=label(card,@"cover.formats",11,NSFontWeightRegular,NSMakeRect(94,47,172,17));
    kinds.textColor=NSColor.secondaryLabelColor;
    self.selectCover=button(card,@"cover.choose",self,@selector(showCoverActions:),NSMakeRect(88,69,178,30));
    self.coverMenu=[NSMenu new]; self.coverMenu.autoenablesItems=NO;
    for (NSArray *pair in @[@[@"cover.browse",NSStringFromSelector(@selector(pickCover:))],
        @[@"cover.gallery",NSStringFromSelector(@selector(showGallery:))],@[@"cover.reset",NSStringFromSelector(@selector(clearCover:))],
        @[@"epub.none",NSStringFromSelector(@selector(unassign:))]]) {
        NSMenuItem *item=[self.coverMenu addItemWithTitle:FolioString(pair[0]) action:NSSelectorFromString(pair[1]) keyEquivalent:@""];
        item.representedObject=pair[0]; item.target=self;
    }
    self.galleryButton=[self.coverMenu itemAtIndex:1]; self.clear=[self.coverMenu itemAtIndex:2];
    self.noCover=[self.coverMenu itemAtIndex:3]; self.galleryButton.enabled=NO; self.clear.enabled=NO; self.noCover.hidden=YES;
    NSBox *sep=[[NSBox alloc] initWithFrame:NSMakeRect(30,449,702,1)]; sep.boxType=NSBoxSeparator; [v addSubview:sep];
    self.advanced=button(v,@"advanced.title",self,@selector(toggleAdvanced:),NSMakeRect(26,457,320,31));
    self.advanced.bordered=NO; self.advanced.alignment=NSTextAlignmentLeft; self.advanced.imagePosition=NSImageLeft;
    self.advancedBody=[[Paper alloc] initWithFrame:NSMakeRect(31,499,698,67)]; [v addSubview:self.advancedBody];
    self.advancedBody.hidden=YES;
    self.network=[NSButton checkboxWithTitle:FolioString(@"network.label") target:self action:@selector(scanPictures:)];
    self.network.frame=NSMakeRect(0,1,421,23); self.network.state=NSControlStateValueOn;
    self.network.toolTip=FolioString(@"network.help"); [self.advancedBody addSubview:self.network];
    self.replacementButton=button(self.advancedBody,@"folder.choose",self,@selector(pickReplacements:),NSMakeRect(460,0,237,30));
    self.networkHint=label(self.advancedBody,@"network.hint",11,NSFontWeightRegular,NSMakeRect(3,34,692,30));
    self.networkHint.textColor=NSColor.secondaryLabelColor; self.networkHint.toolTip=self.network.toolTip;
    self.footer=[[Paper alloc] initWithFrame:NSMakeRect(0,499,width,61)]; [v addSubview:self.footer];
    NSBox *line=[[NSBox alloc] initWithFrame:NSMakeRect(30,0,702,1)]; line.boxType=NSBoxSeparator; [self.footer addSubview:line];
    self.statusGlyph=[[NSImageView alloc] initWithFrame:NSMakeRect(33,22,15,15)];
    paint(self.footer,[NSColor colorWithRed:.976 green:.981 blue:.987 alpha:1],0);
    [self.footer addSubview:self.statusGlyph];
    self.conversionProgress=[[NSProgressIndicator alloc] initWithFrame:NSMakeRect(32,22,16,16)];
    self.conversionProgress.style=NSProgressIndicatorStyleSpinning; self.conversionProgress.controlSize=NSControlSizeSmall;
    self.conversionProgress.indeterminate=YES; self.conversionProgress.displayedWhenStopped=NO;
    self.conversionProgress.hidden=YES; self.conversionProgress.accessibilityLabel=FolioString(@"progress.label");
    [self.footer addSubview:self.conversionProgress];
    self.status=label(self.footer,@"status.start",13,NSFontWeightRegular,NSMakeRect(58,18,323,38));
    self.status.maximumNumberOfLines=2; self.status.lineBreakMode=NSLineBreakByWordWrapping;
    self.reveal=button(self.footer,@"action.finder",self,@selector(reveal:),NSMakeRect(382,13,140,34));
    self.cancelExport=button(self.footer,@"action.cancel",self,@selector(cancelExport:),NSMakeRect(377,13,151,34));
    self.reveal.hidden=self.cancelExport.hidden=YES;
    self.convert=[[ExportButton alloc] initWithFrame:NSMakeRect(534,11,200,39)]; self.convert.bordered=NO;
    self.convert.identifier=@"action.save"; self.convert.title=FolioString(@"action.save"); self.convert.target=self; self.convert.action=@selector(save:); [self.footer addSubview:self.convert];
    self.convert.bezelColor=blue(); self.convert.keyEquivalent=@"\r"; self.convert.enabled=NO;
    [self refreshBookCard]; [self syncCoverActions]; [self updateAdvanced]; [self showStatus:@"status.start"];
    [self.win center];
    [self.win makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}
- (void)applicationWillTerminate:(NSNotification *)note {
    [self cancelCoverSelection];
    [self.prepared cancel];
    [self.metadataQueue cancelAllOperations];
    [self.metadataQueue waitUntilAllOperationsAreFinished];
    [self.prepared discardAfterCompletion];
    if (self.coverOwner != self.prepared)
        [self.coverOwner discardAfterCompletion];
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app {
    return !self.busy;
}
- (BOOL)windowShouldClose:(NSWindow *)window {
    if (!self.busy)
        return !self.updates || [self applicationShouldTerminate:NSApp] == NSTerminateNow;
    if (self.updates.updater.sessionInProgress) return NO;
    self.closeWhenDone = YES;
    [self cancelExport:nil];
    return NO;
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    if (self.busy || self.scanning || self.win.attachedSheet)
        return NSTerminateCancel;
    if (self.updates && self.win.visible && self.hasBookSelection) {
        NSAlert *prompt = [NSAlert new];
        prompt.messageText = FolioString(@"updates.selection");
        [prompt addButtonWithTitle:FolioString(@"updates.keep")];
        [prompt addButtonWithTitle:FolioString(@"updates.discard")];
        if (prompt.runModal != NSAlertSecondButtonReturn)
            return NSTerminateCancel;
    }
    return NSTerminateNow;
}
- (void)alert:(NSString *)title text:(NSString *)msg {
    [self alert:title text:msg operation:nil];
}
- (void)alert:(NSString *)title text:(NSString *)msg operation:(NSUUID *)identifier {
    NSAlert *a = [NSAlert new];
    a.messageText = title;
    a.informativeText = msg ?: @"";
    [a addButtonWithTitle:FolioString(@"action.ok")];
    if (identifier)
        [a addButtonWithTitle:FolioString(@"action.diagnostics")];
    [a addButtonWithTitle:FolioString(@"feedback.bug")];
    [a beginSheetModalForWindow:self.win completionHandler:^(NSModalResponse result) {
        if (result == (identifier ? NSAlertThirdButtonReturn : NSAlertSecondButtonReturn))
            [[FeedbackSheet new] present:self.win feature:NO summary:identifier ? [FolioLog feedbackSummary:identifier] : nil];
        if (identifier && result == NSAlertSecondButtonReturn)
            [self loadReports:identifier clear:NO];
    }];
}
- (void)history:(id)sender {
    if (!self.busy && !self.win.attachedSheet)
        [self loadReports:nil clear:NO];
}
- (void)loadReports:(NSUUID *)identifier clear:(BOOL)clear {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [FolioLog flush];
        NSArray *reports = clear && ![FolioLog clear] ? nil : [FolioLog reports:identifier];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!reports.count) {
                [self alert:reports ? FolioString(@"history.empty") : FolioString(@"history.unavailable") text:nil];
                return;
            }
            [self displayReports:reports index:0];
        });
    });
}
- (void)displayReports:(NSArray<NSString *> *)reports index:(NSUInteger)index {
    NSString *value = reports[index];
    NSAlert *a = [NSAlert new];
    a.messageText = [NSString stringWithFormat:FolioString(@"history.title"),
                     (unsigned long)index + 1, (unsigned long)reports.count];
    a.informativeText = FolioString(@"history.help");
    a.accessoryView = reportView(value);
    [a addButtonWithTitle:FolioString(@"action.close")];
    [a addButtonWithTitle:FolioString(@"action.copy")];
    [a addButtonWithTitle:FolioString(@"action.export")];
    if (reports.count > 1)
        [a addButtonWithTitle:FolioString(@"action.next")];
    [a addButtonWithTitle:FolioString(@"history.clear")];
    [a beginSheetModalForWindow:self.win completionHandler:^(NSModalResponse result) {
        NSInteger choice = result - NSAlertFirstButtonReturn;
        if (choice == 1) {
            [NSPasteboard.generalPasteboard clearContents];
            [NSPasteboard.generalPasteboard setString:value forType:NSPasteboardTypeString];
        } else if (choice == 2) {
            NSSavePanel *panel = NSSavePanel.savePanel;
            panel.nameFieldStringValue = @"Folio.txt";
            panel.allowedContentTypes = @[UTTypePlainText];
            [panel beginSheetModalForWindow:self.win completionHandler:^(NSModalResponse answer) {
                if (answer != NSModalResponseOK)
                    return;
                NSURL *url = panel.URL;
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                    if (![value writeToURL:url atomically:YES encoding:NSUTF8StringEncoding error:NULL])
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [self alert:FolioString(@"history.saveError") text:nil];
                        });
                });
            }];
        } else if (choice == 3 && reports.count > 1) {
            [self displayReports:reports index:(index+1) % reports.count];
        } else if (choice >= 3) {
            NSAlert *confirm = [NSAlert new];
            confirm.messageText = FolioString(@"history.confirm");
            [confirm addButtonWithTitle:FolioString(@"action.cancel")];
            [confirm addButtonWithTitle:FolioString(@"action.delete")];
            [confirm beginSheetModalForWindow:self.win completionHandler:^(NSModalResponse answer) {
                if (answer == NSAlertSecondButtonReturn)
                    [self loadReports:nil clear:YES];
            }];
        }
    }];
}
- (void)refreshBookCard {
    BOOL loaded=self.input!=nil;
    self.path.stringValue=loaded?self.input.lastPathComponent:FolioString(@"input.hint");
    self.fileInfo.stringValue=loaded?[NSString stringWithFormat:@"%@ · %@",self.input.pathExtension.uppercaseString,
        [NSByteCountFormatter stringFromByteCount:self.sourceBytes countStyle:NSByteCountFormatterCountStyleFile]]:FolioString(@"input.formats");
    self.bookCheck.hidden=!loaded;
    self.fields[@"title"].placeholderString=FolioString(@"book.titleHint"); self.fields[@"author"].placeholderString=FolioString(@"book.authorHint");
    [self.coverTitle sizeToFit]; [self.optionalLabel setFrameOrigin:NSMakePoint(NSMaxX(self.coverTitle.frame)+5,281)];
    self.clearInput.hidden=!loaded; self.clearInput.title=@""; self.clearInput.imagePosition=NSImageOnly; self.clearInput.toolTip=FolioString(@"input.clear"); self.clearInput.accessibilityLabel=self.clearInput.toolTip;
    self.convert.title=FolioString(loaded ? (self.epubInput?@"action.optimize":@"action.convert") : @"action.save");
}
- (void)syncCoverActions {
    self.coverGlyph.hidden=self.coverPreview.image!=nil;
    self.coverThumb.dashed=!self.coverGlyph.hidden; [self.coverThumb setNeedsDisplay:YES];
    self.selectCover.title=FolioString((self.cover || self.coverPending || self.coverPreview.image || self.publication.hasCover) ? @"cover.change" : @"cover.choose");
    for (NSMenuItem *item in self.coverMenu.itemArray) item.title=FolioString(item.representedObject);
    if (self.pictures.count) self.galleryButton.title=[NSString stringWithFormat:FolioString(@"cover.galleryCount"),(unsigned long)self.pictures.count];
}
- (void)showCoverActions:(id)sender {
    if (self.busy) return;
    if (!self.pictures.count && !self.cover && !self.coverPending && !self.epubInput) { [self pickCover:sender]; return; }
    [self syncCoverActions];
    [self.coverMenu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,NSHeight(self.selectCover.bounds)+2) inView:self.selectCover];
}
- (void)updateAdvanced {
    self.advanced.image=[NSImage imageWithSystemSymbolName:self.advancedBody.hidden?@"chevron.right":@"chevron.down" accessibilityDescription:nil];
    self.advanced.accessibilityValue=@(!self.advancedBody.hidden);
}
- (void)toggleAdvanced:(id)sender {
    BOOL opening=self.advancedBody.hidden;
    CGFloat delta=opening?74:-74; NSRect r=self.win.frame;
    r.origin.y-=delta; r.size.height+=delta;
    [self.win setFrame:r display:YES];
    self.advancedBody.hidden=!opening; [self.footer setFrameOrigin:NSMakePoint(0,opening?573:499)];
    [self updateAdvanced];
}
- (void)showSaved {
    NSString *size=[NSByteCountFormatter stringFromByteCount:self.savedBytes countStyle:NSByteCountFormatterCountStyleFile];
    self.status.identifier=nil;
    self.status.stringValue=[NSString stringWithFormat:FolioString(@"status.saved"),size];
    if (self.epubInput && self.sourceBytes>self.savedBytes)
        self.status.stringValue=[self.status.stringValue stringByAppendingFormat:FolioString(@"status.savings"),
            [NSByteCountFormatter stringFromByteCount:self.sourceBytes-self.savedBytes countStyle:NSByteCountFormatterCountStyleFile]];
    self.statusGlyph.image=[NSImage imageWithSystemSymbolName:@"checkmark.circle.fill" accessibilityDescription:nil];
    self.statusGlyph.contentTintColor=NSColor.systemGreenColor;
}
- (void)forgetPictures {
    [self.prepared cancel];
    self.prepared = nil;
    self.pictures = nil;
    self.scanning = NO;
    self.galleryButton.enabled = NO;
    self.galleryButton.title = FolioString(@"cover.gallery");
    self.cancelExport.hidden = YES;
    [self setConverting:NO];
}
- (void)scanPictures:(id)sender {
    if (self.epubInput || !self.metadataReady || self.busy || !self.input)
        return;
    FolioImageJob *previous = self.prepared;
    [self forgetPictures];
    NSURL *input = self.input;
    FolioImageJob *job = [FolioImageJob new];
    self.prepared = job;
    self.scanning = YES;
    self.convert.enabled = NO;
    self.cancelExport.enabled = YES;
    self.cancelExport.hidden = NO;
    self.reveal.hidden = YES;
    self.status.toolTip = nil;
    self.cancelExport.title = FolioString(@"action.skip");
    [self showStatus:@"status.search"];
    [self setConverting:YES];
    FolioExportOptions *options = [FolioExportOptions new];
    options.network = !self.epubInput && self.network.state == NSControlStateValueOn;
    options.replacementDirectory = self.replacementDir;
    options.sourceSnapshot = self.sourceSnapshot;
    [self.metadataQueue addOperationWithBlock:^{
        BookEngine *engine = [BookEngine new];
        engine.imageJob = job;
        if (options.network)
            [engine reuseDownloads:previous];
        engine.progress = ^(FolioProgress event) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self.prepared == job && self.scanning)
                    self.status.stringValue = FolioProgressText(event);
            });
        };
        NSError *error = nil;
        NSArray *pictures = [engine preparePictures:input options:options error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.prepared != job)
                return;
            self.scanning = NO;
            self.cancelExport.hidden = YES;
            [self refreshCoverReadiness];
            [self setConverting:NO];
            if (error) {
                self.prepared = nil;
                [self showStatus:@"status.galleryError"];
                self.status.toolTip = error.localizedDescription;
                [self alert:self.status.stringValue text:error.localizedDescription operation:engine.journal.identifier];
                return;
            }
            self.pictures = pictures;
            [self showStatus:@"status.readyHTML"];
            self.galleryButton.enabled = pictures.count > 0;
            if (pictures.count) {
                self.galleryButton.title = [NSString stringWithFormat:FolioString(@"cover.galleryCount"),
                                             (unsigned long)pictures.count];
                if (!self.cover && !self.coverPending && !self.win.attachedSheet &&
                    [pictures.firstObject recommended])
                    [self showGallery:nil];
            }
        });
    }];
}
- (void)showGallery:(id)sender {
    if (!self.pictures.count || self.busy || self.scanning || self.win.attachedSheet)
        return;
    FolioImageJob *owner = self.prepared;
    CoverGallery *gallery = [CoverGallery new];
    FolioLog *log = [FolioLog new];
    [log stage:FChoose];
    [gallery showPictures:self.pictures on:self.win completion:^(FolioPicture *picture, BOOL browse) {
        if (owner != self.prepared || !picture) {
            [log finish:browse ? FSkip : FCancel];
            if (owner == self.prepared && browse)
                [self pickCover:nil];
            return;
        }
        // A gallery original belongs to a job (or to the opened EPUB).
        // Keep the owner alive through decode and adopt it only on success.
        [self queueCover:picture.url journal:log picture:picture owner:owner];
    }];
}
- (void)configureInput:(BOOL)epub {
    self.epubInput = epub;
    self.publication = nil;
    self.sourceSnapshot = nil;
    self.originalThumbnail = nil;
    self.network.hidden = self.replacementButton.hidden = epub;
    self.noCover.hidden = !epub;
    self.networkHint.stringValue = FolioString(epub ? @"epub.offline" : @"network.hint");
    self.networkHint.toolTip = epub ? nil : self.network.toolTip;
}
- (void)showOriginalCover {
    self.coverPreview.image = self.removeCover ? nil : self.originalThumbnail;
    NSString *key = self.removeCover ? @"epub.none" :
                    self.publication && !self.publication.hasCover ? @"epub.absent" : @"epub.keep";
    self.coverLabel.stringValue = FolioString(key);
    [self refreshCoverReadiness];
}
- (void)unassign:(id)sender {
    if (!self.epubInput || self.busy) return;
    [self cancelCoverSelection];
    self.coverOwner = nil;
    self.cover = nil;
    self.coverSnapshot = nil;
    self.coverLabel.toolTip = nil;
    self.removeCover = YES;
    [self showOriginalCover];
}
- (void)loadPublication:(NSURL *)url sequence:(NSUInteger)seq {
    NSBlockOperation *op = [NSBlockOperation new];
    __weak NSBlockOperation *weakOp = op;
    [op addExecutionBlock:^{
        NSError *error = nil;
        FolioLog *log=[FolioLog new];
        Publication *book = [Publication open:url gallery:YES operation:weakOp journal:log error:&error];
        if (weakOp.cancelled) return;
        NSImage *originalThumbnail = [book.current thumbnail];
        if (weakOp.cancelled) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.loadSeq != seq) return;
            if (!book) {
                [self resetInput:nil];
                [self alert:FolioString(@"epub.error") text:error.localizedDescription operation:log.identifier];
                return;
            }
            self.publication = book;
            self.originalThumbnail = originalThumbnail;
            for (NSString *key in self.fields)
                self.fields[key].stringValue = book.metadata[key] ?: @"";
            for (NSTextField *f in self.fields.allValues) f.enabled=YES;
            self.prepared = [FolioImageJob new];
            self.pictures = book.pictures;
            self.metadataReady = YES;
            // Do not replace a manual cover whose decode is pending. The
            // original remains cached for Reset or a failed manual choice.
            if (!self.cover && !self.coverPending) [self showOriginalCover];
            [self refreshCoverReadiness];
            self.galleryButton.enabled = self.pictures.count > 0;
            if (self.pictures.count)
                self.galleryButton.title = [NSString stringWithFormat:FolioString(@"cover.galleryCount"),
                                            (unsigned long)self.pictures.count];
            [self showStatus:@"status.readyEPUB"]; [self setConverting:NO];
        });
    }];
    [self.metadataQueue addOperation:op];
}
- (void)load:(NSURL *)u {
    if (self.busy)
        return;
    BOOL epub = [u.pathExtension.lowercaseString isEqual:@"epub"];
    if (!u.isFileURL || (!epub && !extBook(u))) {
        [self alert:FolioString(@"input.required") text:FolioString(@"input.formats")];
        return;
    }
    [self forgetPictures];
    self.metadataReady = NO;
    [self configureInput:epub];
    [self clearCover:nil];
    NSUInteger seq = ++self.loadSeq;
    self.input = u;
    self.sourceBytes = [[[NSFileManager defaultManager] attributesOfItemAtPath:u.path error:NULL] fileSize];
    [self refreshBookCard];
    self.clearInput.enabled = YES;
    self.cover = nil;
    self.last = nil;
    self.reveal.hidden = YES;
    self.path.stringValue = u.lastPathComponent;
    self.path.toolTip = u.path;
    self.convert.enabled = NO;
    self.coverLabel.stringValue = FolioString(@"cover.auto");
    self.clear.enabled = NO;
    [self showStatus:@"status.metadata"]; [self setConverting:YES];
    for (NSTextField *f in self.fields.allValues)
        f.stringValue = @"";
    self.fields[@"title"].stringValue = u.lastPathComponent.stringByDeletingPathExtension;
    [self setReplacementFolder:nil];
    self.convert.enabled = NO;
    for (NSTextField *f in self.fields.allValues)
        f.enabled = NO;
    if (!self.metadataQueue) {
        self.metadataQueue = [NSOperationQueue new];
        self.metadataQueue.maxConcurrentOperationCount = 1;
        self.metadataQueue.qualityOfService = NSQualityOfServiceUserInitiated;
    }
    [self.metadataQueue cancelAllOperations];
    if (epub) {
        [self showOriginalCover];
        [self loadPublication:u sequence:seq];
        return;
    }
    NSBlockOperation *op = [NSBlockOperation new];
    __weak NSBlockOperation *weakOp = op;
    [op addExecutionBlock:^{
        FolioLog *log = [FolioLog new];
        FolioHTMLSnapshot *snapshot=nil;
        NSDictionary *m = [BookEngine suggestMetadata:u operation:weakOp journal:log snapshot:&snapshot];
        if (weakOp.cancelled)
            return;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.loadSeq != seq || ![self.input isEqual:u])
                return;
            if (m[@"_ao3Error"] || !snapshot) {
                NSControlStateValue network = self.network.state;
                [self resetInput:nil];
                self.network.state = network;
                [self alert:FolioString(@"input.ao3") text:m[@"_ao3Error"] ?: FolioString(@"html.read") operation:log.identifier];
                return;
            }
            for (NSString *k in self.fields) {
                self.fields[k].enabled = YES;
                if ([m[k] length])
                    self.fields[k].stringValue = m[k];
            }
            self.sourceSnapshot = snapshot;
            self.sourceBytes = snapshot.bytes.length;
            [self refreshBookCard];
            self.metadataReady = YES;
            [self scanPictures:nil];
        });
    }];
    [self.metadataQueue addOperation:op];
}
- (void)resetInput:(id)s {
    if (self.busy)
        return;
    [self.metadataQueue cancelAllOperations];
    [self forgetPictures];
    self.metadataReady = NO;
    [self configureInput:NO];
    ++self.loadSeq;
    self.input = nil;
    [self refreshBookCard];
    self.last = nil;
    self.clearInput.enabled = NO;
    self.path.stringValue = FolioString(@"input.hint");
    self.path.toolTip = nil;
    [self showStatus:@"status.start"];
    self.status.toolTip = nil;
    for (NSTextField *f in self.fields.allValues) {
        f.stringValue = @"";
        f.enabled = NO;
    }
    [self setReplacementFolder:nil];
    [self clearCover:nil];
    self.reveal.hidden = YES;
    self.convert.enabled = NO;
}
- (void)open:(id)sender {
    if (self.busy)
        return;
    NSOpenPanel *p = NSOpenPanel.openPanel;
    p.allowedContentTypes = @[
        [UTType typeWithFilenameExtension:@"epub"], UTTypeHTML, [UTType typeWithFilenameExtension:@"xhtml"], [UTType typeWithFilenameExtension:@"xht"]
    ];
    p.allowsMultipleSelection = NO;
    [p beginSheetModalForWindow:self.win
              completionHandler:^(NSModalResponse r) {
                  if (r == NSModalResponseOK)
                      [self load:p.URL];
              }];
}
- (void)pickCover:(id)s {
    if (self.busy)
        return;
    NSOpenPanel *p = NSOpenPanel.openPanel;
    NSMutableArray *types = [@[ UTTypeJPEG, UTTypePNG, UTTypeGIF ] mutableCopy];
    for (NSString *ext in @[@"avif", @"webp"]) {
        UTType *type = [UTType typeWithFilenameExtension:ext];
        if (type)
            [types addObject:type];
    }
    p.allowedContentTypes = types;
    [p beginSheetModalForWindow:self.win
              completionHandler:^(NSModalResponse r) {
                  if (r == NSModalResponseOK)
                      [self useCover:p.URL];
              }];
}
- (void)setReplacementFolder:(NSURL *)u {
    self.replacementDir = u;
    [self scanPictures:nil];
    [self refreshFolderLabel];
}
- (void)refreshFolderLabel {
    NSURL *u = self.replacementDir;
    self.replacementButton.title = u ? FolioString(@"folder.selected") : FolioString(@"folder.choose");
    self.replacementButton.toolTip =
        u ? u.path : FolioString(@"folder.help");
}
- (void)browseReplacementFolder {
    NSOpenPanel *p = NSOpenPanel.openPanel;
    p.canChooseDirectories = YES;
    p.canChooseFiles = NO;
    p.allowsMultipleSelection = NO;
    p.message = FolioString(@"folder.message");
    [p beginSheetModalForWindow:self.win
              completionHandler:^(NSModalResponse r) {
                  if (r == NSModalResponseOK)
                      [self setReplacementFolder:p.URL];
              }];
}
- (void)pickReplacements:(id)s {
    if (self.busy)
        return;
    if (!self.replacementDir) {
        [self browseReplacementFolder];
        return;
    }
    NSAlert *a = [NSAlert new];
    a.messageText = FolioString(@"folder.title");
    a.informativeText = self.replacementDir.path;
    [a addButtonWithTitle:FolioString(@"folder.change")];
    [a addButtonWithTitle:FolioString(@"folder.remove")];
    [a addButtonWithTitle:FolioString(@"action.cancel")];
    [a beginSheetModalForWindow:self.win
              completionHandler:^(NSModalResponse r) {
                  if (r == NSAlertFirstButtonReturn)
                      [self browseReplacementFolder];
                  if (r == NSAlertSecondButtonReturn)
                      [self setReplacementFolder:nil];
              }];
}
- (BOOL)useCover:(NSURL *)u {
    if (self.busy)
        return NO;
    FolioLog *log = [FolioLog new];
    [log stage:FChoose];
    return [self useCover:u journal:log];
}
- (void)refreshCoverReadiness {
    self.convert.enabled = self.input != nil && self.metadataReady && !self.busy &&
                           !self.scanning && !self.coverPending;
    self.clear.enabled = !self.busy && (self.cover != nil || self.removeCover || self.coverPending);
    [self syncCoverActions];
}

- (void)cancelCoverSelection {
    ++self.coverSeq;
    [self.coverQueue cancelAllOperations];
    [self.pendingCoverLog finish:FCancel];
    self.pendingCoverLog = nil;
    self.coverPending = NO;
}

- (BOOL)useCover:(NSURL *)u journal:(FolioLog *)log {
    return [self queueCover:u journal:log picture:nil owner:nil];
}

- (BOOL)queueCover:(NSURL *)u journal:(FolioLog *)log
            picture:(FolioPicture *)galleryPicture owner:(FolioImageJob *)owner {
    if (self.busy) { [log finish:FCancel]; return NO; }
    [self cancelCoverSelection];
    if (![@[ @"jpg", @"jpeg", @"png", @"avif", @"gif", @"webp" ] containsObject:u.pathExtension.lowercaseString]) {
        [log finish:FError];
        if (!self.cover && self.epubInput) [self showOriginalCover];
        [self refreshCoverReadiness];
        [self alert:FolioString(@"cover.unsupported") text:FolioString(@"cover.types") operation:log.identifier];
        return NO;
    }
    // Never mutate a gallery item being decoded by a different queue.
    FolioPicture *picture = [FolioPicture new];
    picture.url = u;
    picture.width = galleryPicture.width;
    picture.height = galleryPicture.height;
    // The Publication owns its gallery files, whereas the HTML job owns
    // other gallery originals. The operation retains both while reading.
    Publication *bookLease = galleryPicture ? self.publication : nil;
    NSUInteger generation = self.coverSeq, load = self.loadSeq;
    self.coverPending = YES;
    self.pendingCoverLog = log;
    [self refreshCoverReadiness];
    if (!self.coverQueue) {
        self.coverQueue = [NSOperationQueue new];
        self.coverQueue.maxConcurrentOperationCount = 2;
        self.coverQueue.qualityOfService = NSQualityOfServiceUserInitiated;
    }
    NSBlockOperation *op=[NSBlockOperation new];
    __weak NSBlockOperation *weakOp=op;
    __weak Controller *weakSelf=self;
    [op addExecutionBlock:^{
        if (weakOp.cancelled) return;
        FolioCoverSnapshot *snapshot=[FolioCoverSnapshot capture:u];
        picture.snapshotBytes=snapshot.bytes;
        NSImage *preview = snapshot ? [picture thumbnail] : nil;
        if (weakOp.cancelled) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            Controller *self=weakSelf;
            if (!self || self.coverSeq!=generation || self.loadSeq!=load || !self.coverPending) return;
            // Retaining the cache publication through this callback preserves
            // a gallery URL while it is being accepted on the UI thread.
            if (bookLease && self.publication!=bookLease) return;
            self.coverPending=NO;
            self.pendingCoverLog=nil;
            if (!preview) {
                [log finish:FError];
                if (!self.cover && self.epubInput) [self showOriginalCover];
                [self refreshCoverReadiness];
                [self alert:FolioString(@"cover.openError") text:FolioString(@"cover.check") operation:log.identifier];
                return;
            }
            [log stage:FSelect];
            [log finish:FSuccess];
            self.removeCover = NO;
            self.coverPreview.image = preview;
            self.coverOwner = owner;
            self.cover = u;
            self.coverSnapshot = snapshot;
            if (galleryPicture) {
                self.selectedSize=NSMakeSize(picture.width,picture.height);
                self.coverLabel.stringValue=[NSString stringWithFormat:FolioString(@"cover.dimensions"),
                    (unsigned long)picture.width,(unsigned long)picture.height];
                self.coverLabel.toolTip=nil;
            } else {
                self.coverLabel.stringValue=u.lastPathComponent;
                self.coverLabel.toolTip=u.path;
            }
            [self refreshCoverReadiness];
        });
    }];
    [self.coverQueue addOperation:op];
    return YES; // valid request queued; completion commits the cover.
}
- (void)clearCover:(id)s {
    [self cancelCoverSelection];
    self.removeCover = NO;
    self.coverPreview.image = nil;
    self.coverOwner = nil;
    self.cover = nil;
    self.coverSnapshot = nil;
    self.coverLabel.toolTip = nil;
    self.coverLabel.stringValue = FolioString(@"cover.auto");
    if (self.epubInput) [self showOriginalCover];
    [self refreshCoverReadiness];
}
- (void)reveal:(id)s {
    if (self.last)
        [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ self.last ]];
}
- (void)showStatus:(NSString *)key {
    BOOL ready=[key isEqual:@"status.readyHTML"] || [key isEqual:@"status.readyEPUB"];
    self.statusGlyph.image=[NSImage imageWithSystemSymbolName:ready?@"checkmark.circle":@"clock" accessibilityDescription:nil];
    self.statusGlyph.contentTintColor=ready?NSColor.systemGreenColor:NSColor.secondaryLabelColor;
    self.status.identifier = key;
    self.status.stringValue = FolioString(key);
}
- (void)setConverting:(BOOL)b {
    self.statusGlyph.hidden=b;
    if (b) {
        self.conversionProgress.hidden = NO;
        [self.conversionProgress startAnimation:nil];
    } else {
        [self.conversionProgress stopAnimation:nil];
        self.conversionProgress.hidden = YES;
    }
}
- (void)setWorking:(BOOL)b {
    self.busy = b;
    self.galleryButton.enabled = !b && self.pictures.count > 0;
    self.choose.enabled = self.selectCover.enabled = self.network.enabled =
        self.replacementButton.enabled = !b;
    self.noCover.enabled = !b;
    self.clearInput.enabled = !b && self.input != nil;
    [self refreshCoverReadiness];
    for (NSTextField *f in self.fields.allValues)
        f.enabled = !b && self.metadataReady;
    if (!b) {
        [self setConverting:NO];
        self.cancelExport.hidden = YES;
        self.cancelExport.enabled = YES;
        self.writeAccepted = NO;
        FolioImageJob *completed = self.job;
        if (completed && completed == self.prepared)
            [completed resetCancellationAfterCompletion];
        else if (completed)
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                [completed discardAfterCompletion];
            });
        self.job = nil;
        if (self.closeWhenDone) {
            self.closeWhenDone = NO;
            dispatch_async(dispatch_get_main_queue(), ^{
                [self.win performClose:nil];
            });
        }
    }
}
- (void)cancelExport:(id)sender {
    if (self.scanning) {
        [self forgetPictures];
        [self refreshCoverReadiness];
        [self showStatus:@"status.skipped"];
        return;
    }
    if (!self.busy || self.writeAccepted)
        return;
    if (self.job) {
        [self.job cancel];
        self.cancelExport.enabled = NO;
        [self showStatus:@"status.cancelling"];
    }
    NSWindow *sheet = self.win.attachedSheet;
    if (sheet)
        [self.win endSheet:sheet returnCode:NSModalResponseCancel];
}
- (void)showReport:(NSArray<NSString *> *)lines
             retry:(BOOL)retry
        completion:(void (^)(NSModalResponse))completion {
    NSAlert *a = [NSAlert new];
    BOOL sizeReport = self.publication != nil && !retry;
    a.messageText = sizeReport ? FolioString(@"budget.title") : FolioString(@"report.title");
    if (lines.count <= 7)
        a.informativeText = [lines componentsJoinedByString:@"\n"];
    else {
        a.informativeText = lines.firstObject;
        a.accessoryView = reportView([lines componentsJoinedByString:@"\n"]);
    }
    [a addButtonWithTitle:sizeReport ? FolioString(@"budget.save") : FolioString(@"report.save")];
    if (retry)
        [a addButtonWithTitle:FolioString(@"report.retry")];
    [a addButtonWithTitle:FolioString(@"action.cancel")];
    a.buttons[0].keyEquivalent = @"";
    a.buttons.lastObject.keyEquivalent = @"\e";
    [a beginSheetModalForWindow:self.win completionHandler:completion];
}
- (void)runExport:(NSURL *)source
               to:(NSURL *)dest
            cover:(NSURL *)cover
          options:(FolioExportOptions *)options
              job:(FolioImageJob *)job {
    self.cancelExport.title = FolioString(@"action.cancel");
    Publication *publication = self.publication;
    FolioCoverSnapshot *coverSnapshot = self.coverSnapshot;
    BOOL remove = self.removeCover;
    NSUInteger round = ++self.exportSeq;
    [self showStatus:@"status.build"];
    self.status.toolTip = nil;
    self.reveal.hidden = YES;
    self.cancelExport.hidden = NO;
    self.cancelExport.enabled = YES;
    [self setConverting:YES];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *err = nil;
        NSArray *notes = nil;
        BookEngine *engine = [BookEngine new];
        engine.imageJob = job;
        engine.coverSnapshot = coverSnapshot;
        engine.progress = ^(FolioProgress event) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self.busy && self.exportSeq == round && !job.cancelled)
                    self.status.stringValue = FolioProgressText(event);
            });
        };
        // Wait only on the background worker. The sheet and cancellation remain on the main queue.
        engine.reviewImages = ^BOOL(FolioImageReview *review) {
            NSArray *report = review.localizedLines;
            BOOL retry = review.retryAvailable;
            dispatch_semaphore_t answer = dispatch_semaphore_create(0);
            __block BOOL again = NO;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (job.cancelled) {
                    dispatch_semaphore_signal(answer);
                    return;
                }
                [self setConverting:NO];
                [self showStatus:@"status.review"];
                [self showReport:report
                           retry:retry
                      completion:^(NSModalResponse result) {
                          again = retry && result == NSAlertSecondButtonReturn;
                          if (!again && result != NSAlertFirstButtonReturn)
                              [job cancel];
                          if (!job.cancelled)
                              [self setConverting:YES];
                          dispatch_semaphore_signal(answer);
                      }];
            });
            dispatch_semaphore_wait(answer, DISPATCH_TIME_FOREVER);
            return again;
        };
        NSError *error = nil;
        engine.previewOnly = YES;
        if (publication) {
            [publication saveCopy:dest engine:engine cover:cover remove:remove metadata:options.metadata error:&error];
            notes = engine.notes.array;
        } else {
            notes = [engine exportBook:source to:dest options:options cover:cover error:&error];
        }
        FolioLog *log = engine.journal;
        err = error.localizedDescription;
        engine.progress = nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (job.cancelled || err) {
                if (job.cancelled && !err)
                    [log finish:FCancel];
                [self showStatus:job.cancelled ? @"status.cancelled" : @"status.exportFailed"];
                BOOL show = err && !job.cancelled && !self.closeWhenDone;
                [self setWorking:NO];
                if (show)
                    [self alert:FolioString(@"export.error") text:err operation:log.identifier];
                return;
            }
            void (^finish)(BOOL) = ^(BOOL write) {
                if (!write || job.cancelled) {
                    [log finish:FCancel];
                    [job cancel];
                    [self showStatus:@"status.saveCancelled"];
                    [self setWorking:NO];
                    return;
                }
                self.writeAccepted = YES;
                self.cancelExport.enabled = NO;
                [self showStatus:@"status.writing"];
                [self setConverting:YES];
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                    NSError *e = nil;
                    [log stage:FSave];
                    BOOL saved = [engine commitArchive:dest exclusive:publication != nil error:&e];
                    if (saved && log.checked)
                        [log stage:FWritten];
                    [log finish:saved ? FSuccess : FError];
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (saved) {
                            self.last = dest;
                            self.savedBytes = [[[NSFileManager defaultManager] attributesOfItemAtPath:dest.path error:NULL] fileSize];
                            [self showSaved];
                            self.status.toolTip = dest.path;
                            self.reveal.hidden = NO;
                        } else {
                            [self showStatus:@"status.writeError"];
                            if (!self.closeWhenDone)
                                [self alert:FolioString(@"write.error") text:e.localizedDescription operation:log.identifier];
                        }
                        [self setWorking:NO];
                    });
                });
            };
            if (!notes.count) {
                finish(YES);
                return;
            }
            [self setConverting:NO];
            [self showStatus:@"status.notes"];
            [self showReport:notes
                       retry:NO
                  completion:^(NSModalResponse rr) {
                      finish(rr == NSAlertFirstButtonReturn);
                  }];
        });
    });
}
- (FolioExportOptions *)exportOptions {
    NSMutableDictionary *m = [NSMutableDictionary dictionary];
    for (NSString *k in self.fields)
        m[k] = self.fields[k].stringValue;
    FolioExportOptions *options = [FolioExportOptions new];
    options.network = !self.epubInput && self.network.state == NSControlStateValueOn;
    options.allowPlaceholders = YES;
    options.replacementDirectory = self.replacementDir;
    options.metadata = m;
    options.sourceSnapshot = self.sourceSnapshot;
    return options;
}
- (BOOL)panel:(id)sender validateURL:(NSURL *)url error:(NSError **)error {
    if (!FolioSameFile(self.input, url) &&
        !(self.epubInput && [NSFileManager.defaultManager fileExistsAtPath:url.path])) return YES;
    if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:EEXIST
        userInfo:@{NSLocalizedDescriptionKey:FolioString(@"epub.new")}];
    return NO;
}
- (void)save:(id)sender {
    if (self.busy || self.coverPending || !self.input || !self.convert.enabled)
        return;
    NSSavePanel *p = NSSavePanel.savePanel;
    p.allowedContentTypes = @[ [UTType typeWithFilenameExtension:@"epub"] ];
    p.canCreateDirectories = YES;
    p.nameFieldStringValue = FolioOutputName(self.input, self.epubInput);
    p.delegate = self;
    if (self.epubInput) {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSURL *downloads = [fm URLsForDirectory:NSDownloadsDirectory inDomains:NSUserDomainMask].firstObject;
        for (NSURL *folder in @[downloads ?: fm.homeDirectoryForCurrentUser, fm.homeDirectoryForCurrentUser]) {
            if (![fm fileExistsAtPath:[folder URLByAppendingPathComponent:p.nameFieldStringValue].path]) {
                p.directoryURL = folder;
                break;
            }
        }
        p.message = FolioString(@"epub.new");
    }
    [self setWorking:YES];
    [p beginSheetModalForWindow:self.win
              completionHandler:^(NSModalResponse r) {
                  if (r != NSModalResponseOK) {
                      [self setWorking:NO];
                      return;
                  }
                  FolioExportOptions *options = [self exportOptions];
                  self.job = self.prepared ?: [FolioImageJob new];
                  [self runExport:self.input to:p.URL cover:self.cover options:options job:self.job];
              }];
}

@end
