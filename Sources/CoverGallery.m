#import "CoverGallery.h"
#import <QuickLookUI/QuickLookUI.h>

@interface PictureCell : NSCollectionViewItem
@end
@implementation PictureCell
- (void)loadView {
    self.view = [[NSView alloc] initWithFrame:NSMakeRect(0,0,144,184)];
    self.view.wantsLayer = YES;
    self.view.layer.cornerRadius = 9;
    NSImageView *image = [[NSImageView alloc] initWithFrame:NSMakeRect(7,28,130,148)];
    image.imageScaling = NSImageScaleProportionallyUpOrDown;
    [self.view addSubview:image];
    self.imageView = image;
    NSTextField *label = [NSTextField labelWithString:@""];
    label.frame = NSMakeRect(3,5,138,18);
    label.alignment = NSTextAlignmentCenter;
    label.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
    [self.view addSubview:label];
    self.textField = label;
}
- (void)setSelected:(BOOL)selected {
    [super setSelected:selected];
    self.view.layer.borderWidth = selected ? 2 : 0;
    self.view.layer.borderColor = NSColor.controlAccentColor.CGColor;
    self.view.layer.backgroundColor = [NSColor.controlAccentColor colorWithAlphaComponent:selected ? .12 : 0].CGColor;
}
@end

@interface PicturePanel : NSPanel
@property(weak) NSCollectionView *grid;
@property QLPreviewView *preview;
@end
@implementation PicturePanel
- (void)sendEvent:(NSEvent *)event {
    if (event.type == NSEventTypeKeyDown &&
        (event.keyCode == 49 || event.keyCode == 53 || (event.keyCode >= 123 && event.keyCode <= 126))) {
        [self.grid keyDown:event];
        return;
    }
    [super sendEvent:event];
}
@end

@interface PictureGrid : NSCollectionView
@property NSArray<FolioPicture *> *pictures;
@property PicturePanel *panel;
@end
@implementation PictureGrid
- (void)closePreview {
    if (self.panel.parentWindow)
        [self.panel.parentWindow removeChildWindow:self.panel];
    [self.panel close];
    self.panel = nil;
    [self.window makeFirstResponder:self];
}
- (void)keyDown:(NSEvent *)event {
    if (self.panel.visible && (event.keyCode == 49 || event.keyCode == 53)) {
        [self closePreview];
        return;
    }
    NSUInteger index = self.selectionIndexes.firstIndex;
    if (self.panel.visible && event.keyCode >= 123 && event.keyCode <= 126) {
        NSInteger columns = MAX(1, (NSInteger)((NSWidth(self.bounds) - 24 + 8) / (144 + 8)));
        NSInteger step = event.keyCode == 123 ? -1 : event.keyCode == 124 ? 1 :
                         event.keyCode == 125 ? columns : -columns;
        NSInteger next = (NSInteger)index + step;
        if (next < 0 || next >= (NSInteger)self.pictures.count)
            return;
        index = (NSUInteger)next;
        self.selectionIndexes = [NSIndexSet indexSetWithIndex:index];
        [self scrollToItemsAtIndexPaths:self.selectionIndexPaths scrollPosition:NSCollectionViewScrollPositionNearestVerticalEdge];
    } else if (event.keyCode != 49) {
        [super keyDown:event];
        return;
    }
    if (index >= self.pictures.count)
        return;
    if (!self.panel.visible) {
        NSRect screen = (self.window.screen ?: NSScreen.mainScreen).visibleFrame;
        NSRect frame = NSMakeRect(0,0,MIN(940, screen.size.width * .86), MIN(960, screen.size.height * .84));
        self.panel = [[PicturePanel alloc] initWithContentRect:frame
                         styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
                         backing:NSBackingStoreBuffered defer:NO];
        self.panel.releasedWhenClosed = NO;
        self.panel.hidesOnDeactivate = NO;
        self.panel.grid = self;
        self.panel.preview = [[QLPreviewView alloc] initWithFrame:frame style:QLPreviewViewStyleNormal];
        self.panel.preview.shouldCloseWithWindow = YES;
        self.panel.contentView = self.panel.preview;
        [self.panel setFrameOrigin:NSMakePoint(NSMidX(screen)-NSWidth(self.panel.frame)/2,
                                               NSMidY(screen)-NSHeight(self.panel.frame)/2)];
        [self.window addChildWindow:self.panel ordered:NSWindowAbove];
    }
    FolioPicture *picture = self.pictures[index];
    self.panel.title = [NSString stringWithFormat:FolioString(@"gallery.preview"),
                        (unsigned long)index+1, (unsigned long)self.pictures.count,
                        (unsigned long)picture.width, (unsigned long)picture.height];
    self.panel.preview.previewItem = picture.url;
    [self.panel makeKeyAndOrderFront:nil];
}
@end

@interface CoverGallery () <NSCollectionViewDataSource, NSCollectionViewDelegate>
@property(strong) FolioPicture *chosen;
@property PictureGrid *grid;
@property NSArray *all, *suggestions;
@property NSOperationQueue *queue;
@property NSCache *cache;
@property NSButton *accept;
@end
@implementation CoverGallery
- (void)showPictures:(NSArray<FolioPicture *> *)pictures on:(NSWindow *)parent
          completion:(void (^)(FolioPicture *, BOOL))completion {
    self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,692,548)
                                              styleMask:NSWindowStyleMaskTitled
                                                backing:NSBackingStoreBuffered defer:NO];
    self.window.title = FolioString(@"gallery.title");
    NSView *body = self.window.contentView;
    self.all = pictures;
    self.suggestions = [pictures filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"recommended == YES"]];
    self.queue = [NSOperationQueue new];
    self.queue.maxConcurrentOperationCount = 2;
    self.cache = [NSCache new];
    self.cache.countLimit = 64;
    NSTextField *heading = [NSTextField labelWithString:FolioString(@"gallery.title")];
    heading.font = [NSFont systemFontOfSize:19 weight:NSFontWeightSemibold];
    heading.frame = NSMakeRect(22,502,240,28);
    [body addSubview:heading];
    NSArray *labels = @[[NSString stringWithFormat:FolioString(@"gallery.suggested"), (unsigned long)self.suggestions.count],
                         [NSString stringWithFormat:FolioString(@"gallery.all"), (unsigned long)pictures.count]];
    NSSegmentedControl *filter = [NSSegmentedControl segmentedControlWithLabels:labels
                              trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(filter:)];
    filter.frame = NSMakeRect(356,501,316,30);
    filter.selectedSegment = self.suggestions.count ? 0 : 1;
    [filter setEnabled:self.suggestions.count > 0 forSegment:0];
    [body addSubview:filter];
    NSTextField *hint = [NSTextField labelWithString:FolioString(@"gallery.help")];
    hint.textColor = NSColor.secondaryLabelColor;
    hint.font = [NSFont systemFontOfSize:12];
    hint.frame = NSMakeRect(23,476,650,21);
    [body addSubview:hint];
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(18,64,656,404)];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    self.grid = [[PictureGrid alloc] initWithFrame:scroll.contentView.bounds];
    NSCollectionViewFlowLayout *layout = [NSCollectionViewFlowLayout new];
    layout.itemSize = NSMakeSize(144,184);
    layout.sectionInset = NSEdgeInsetsMake(10,12,10,12);
    layout.minimumInteritemSpacing = 8;
    self.grid.collectionViewLayout = layout;
    self.grid.selectable = YES;
    self.grid.allowsMultipleSelection = NO;
    [self.grid registerClass:PictureCell.class forItemWithIdentifier:@"picture"];
    self.grid.dataSource = self;
    self.grid.delegate = self;
    scroll.documentView = self.grid;
    [body addSubview:scroll];
    NSButton *custom = [NSButton buttonWithTitle:FolioString(@"cover.browse") target:self action:@selector(finish:)];
    custom.tag = 2;
    custom.frame = NSMakeRect(14,15,144,33);
    [body addSubview:custom];
    NSButton *skip = [NSButton buttonWithTitle:FolioString(@"action.close") target:self action:@selector(finish:)];
    skip.keyEquivalent = @"\e";
    skip.frame = NSMakeRect(360,15,116,33);
    [body addSubview:skip];
    self.accept = [NSButton buttonWithTitle:FolioString(@"gallery.accept") target:self action:@selector(finish:)];
    self.accept.tag = 1;
    self.accept.keyEquivalent = @"\r";
    self.accept.frame = NSMakeRect(478,15,199,33);
    [body addSubview:self.accept];
    [self filter:filter];
    [parent beginSheet:self.window completionHandler:^(NSModalResponse result) {
        [self.queue cancelAllOperations];
        completion(result == 1 ? self.chosen : nil, result == 2);
    }];
    [self.window makeFirstResponder:self.grid];
}
- (void)filter:(NSSegmentedControl *)sender {
    if (self.grid.panel)
        [self.grid closePreview];
    self.grid.pictures = sender.selectedSegment ? self.all : self.suggestions;
    [self.grid reloadData];
    self.grid.selectionIndexes = [NSIndexSet indexSetWithIndex:0];
    [self.grid scrollToItemsAtIndexPaths:self.grid.selectionIndexPaths scrollPosition:NSCollectionViewScrollPositionTop];
    [self.window makeFirstResponder:self.grid];
}
- (void)finish:(NSButton *)sender {
    if (self.grid.panel)
        [self.grid closePreview];
    if (sender == self.accept) {
        NSUInteger i = self.grid.selectionIndexes.firstIndex;
        if (i >= self.grid.pictures.count) {
            NSBeep();
            return;
        }
        self.chosen = self.grid.pictures[i];
    }
    [self.window.sheetParent endSheet:self.window returnCode:sender.tag];
}
- (NSInteger)collectionView:(NSCollectionView *)view numberOfItemsInSection:(NSInteger)section {
    return self.grid.pictures.count;
}
- (NSCollectionViewItem *)collectionView:(NSCollectionView *)view itemForRepresentedObjectAtIndexPath:(NSIndexPath *)path {
    PictureCell *cell = [view makeItemWithIdentifier:@"picture" forIndexPath:path];
    FolioPicture *picture = self.grid.pictures[path.item];
    cell.representedObject = picture;
    cell.textField.stringValue = [NSString stringWithFormat:@"%lu × %lu", (unsigned long)picture.width,
                                  (unsigned long)picture.height];
    cell.view.toolTip = [NSString stringWithFormat:FolioString(@"gallery.size"),
                          (unsigned long)FolioImageEdge];
    cell.imageView.image = [self.cache objectForKey:picture.url];
    if (!cell.imageView.image) {
        __weak PictureCell *weakCell = cell;
        [self.queue addOperationWithBlock:^{
            NSImage *thumb = [picture thumbnail];
            if (thumb)
                [self.cache setObject:thumb forKey:picture.url];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (weakCell.representedObject == picture)
                    weakCell.imageView.image = thumb;
            });
        }];
    }
    return cell;
}
@end
