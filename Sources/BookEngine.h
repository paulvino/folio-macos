#import "Localization.h"
#import <Cocoa/Cocoa.h>
#import "Diagnostics.h"
static const NSUInteger FolioImageEdge = 1200;
NSString *FolioOutputName(NSURL *source, BOOL epub);
BOOL FolioSameFile(NSURL *source, NSURL *target);
@interface FolioImageJob : NSObject
@property(atomic, readonly) BOOL cancelled, retryAvailable;
- (void)cancel;
- (void)discardAfterCompletion;
- (void)resetCancellationAfterCompletion;
@end
// Own the exact selected regular-file bytes; no file-backed mapping.
@interface FolioHTMLSnapshot : NSObject
@property(readonly, copy) NSURL *url;
@property(readonly, copy) NSData *bytes, *digest;
@end
@interface FolioCoverSnapshot : NSObject
@property(readonly, copy) NSURL *url;
@property(readonly, copy) NSData *bytes;
+ (instancetype)capture:(NSURL *)url;
@end
@interface FolioExportOptions : NSObject
@property(copy) NSDictionary<NSString *, NSString *> *metadata;
@property BOOL network, allowPlaceholders;
@property NSURL *replacementDirectory;
@property FolioHTMLSnapshot *sourceSnapshot;
+ (instancetype)optionsFromDictionary:(NSDictionary *)values;
@end
@interface FolioPicture : NSObject
@property NSURL *url;
@property NSUInteger width, height;
@property BOOL recommended;
- (NSImage *)thumbnail;
@end
// Snapshot for a review sheet. No URL paths, localized control text or mutable job state.
@interface FolioMissingImage : NSObject
@property NSUInteger slot;
@property NSInteger httpStatus;
@property(copy) NSString *host, *reasonKey;
- (NSString *)reasonText;
@end
@interface FolioImageReview : NSObject
@property NSUInteger total, pending, skipped;
@property BOOL retryAvailable, slotWarning;
@property(copy) NSArray<FolioMissingImage *> *missing;
- (NSArray<NSString *> *)localizedLines;
@end
@interface BookEngine : NSObject
@property(nonatomic, strong) FolioLog *journal;
@property(nonatomic, strong) FolioCoverSnapshot *coverSnapshot;
- (NSData *)dataForCover:(NSURL *)cover;
@property BOOL previewOnly;
@property(readonly) NSData *preparedArchive;
+ (NSDictionary *)suggestMetadata:(NSURL *)u operation:(NSOperation *)op journal:(FolioLog *)log;
+ (NSDictionary *)suggestMetadata:(NSURL *)u operation:(NSOperation *)op journal:(FolioLog *)log
                       snapshot:(FolioHTMLSnapshot **)snapshot;
@property(nonatomic, copy) BOOL (^reviewImages)(FolioImageReview *review);
+ (NSDictionary *)suggestMetadata:(NSURL *)u operation:(NSOperation *)op;
@property(nonatomic, copy) void (^progress)(FolioProgress event);
@property(nonatomic, strong) FolioImageJob *imageJob;
+ (NSDictionary *)suggestMetadata:(NSURL *)input;
- (void)reuseDownloads:(FolioImageJob *)previous;
- (NSArray<FolioPicture *> *)preparePictures:(NSURL *)input options:(FolioExportOptions *)options
                                      error:(NSError **)error;
- (NSArray<NSString *> *)exportBook:(NSURL *)input
                                 to:(NSURL *)output
                            options:(FolioExportOptions *)options
                              cover:(NSURL *)cover
                              error:(NSError **)error;
- (NSArray<NSString *> *)convert:(NSURL *)input
                              to:(NSURL *)output
                        metadata:(NSDictionary *)meta
                           cover:(NSURL *)cover;
@end
