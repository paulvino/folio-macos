#import "BookEngine.h"
#import <libxml/HTMLparser.h>
#import <libxml/tree.h>
#import <libxml/xmlsave.h>
#import <ImageIO/ImageIO.h>
#include <arpa/inet.h>
#include <netdb.h>
#import <CommonCrypto/CommonDigest.h>

static const NSUInteger FolioBatchSize = 20, FolioMaxBatches = 5, FolioHTMLLimit = 48 * 1024 * 1024,
                        FolioResourceLimit = 450 * 1024 * 1024;
static const NSTimeInterval FolioWaveSeconds = 120;
static NSString *const XHTML = @"http://www.w3.org/1999/xhtml";
static NSString *const OPS = @"http://www.idpf.org/2007/ops";
// clang-format off
#define FOR_ELEMENTS(n,start) for(xmlNodePtr n=elementStart(start),stopNode=n?n->parent:NULL;n;n=nextElement(n,stopNode))
#define FOR_TREE(n,root) for(xmlNodePtr n=(root);n;n=nextElement(n,root))

// clang-format on
static inline NSString *skippedImageReport(NSUInteger count) {
    return [NSString stringWithFormat:FolioString(@"report.empty"), (unsigned long)count];
}
NSString *S(const xmlChar *p);
void compactGaps(NSMutableArray<NSArray<NSValue *> *> *gaps);
BOOL FolioTransparentPagebreak(xmlNodePtr node);
xmlNodePtr FolioTrailingAppleBreak(xmlNodePtr paragraph);
NSString *FolioBookLanguage(NSString *value);
NSString *trim(NSString *s);
NSString *tag(xmlNodePtr p);
NSString *get(xmlNodePtr p, NSString *k);
void set(xmlNodePtr p, NSString *k, NSString *v);
NSString *contents(xmlNodePtr p);
xmlNodePtr nextElement(xmlNodePtr p, xmlNodePtr stop);
xmlNodePtr elementStart(xmlNodePtr n);
xmlNodePtr first(xmlNodePtr p, NSString *n);
NSString *esc(NSString *s);
void fail(NSString *s);
void writeData(NSData *d, NSURL *u);
void writeText(NSString *s, NSURL *u);
NSURL *child(NSURL *u, NSString *n);
NSString *lname(NSString *s);
NSString *key(NSURL *u);
void mkdirp(NSURL *u);
BOOL extBook(NSURL *u);
NSDictionary *mimes(void);
NSString *fmt(NSString *s, NSString *a);
xmlDocPtr parseHTML(NSData *d, NSURL *u);
NSData *FolioCaptureFile(NSURL *url, NSUInteger limit, NSOperation *operation);
NSDictionary *metaFrom(xmlDocPtr d);

NSData *smallerImage(NSData *d, NSString **extension, BOOL cover);
NSString *validatedRaster(NSData *d);
BOOL renderableRaster(NSData *d, NSString *extension);
void checkVectorTree(xmlNodePtr p);
NSData *placeholder(void);
#import "AO3Edition.h"
#import "ImageRecovery.h"
static const NSUInteger FolioDownloadLimit = 20 * 1024 * 1024;
NSData *fetchImage(NSURL *u, NSString **format, NSInteger *http, NSString **why, BOOL *blocked,
                   BOOL *transient, NSTimeInterval *retryAfter, FolioWave *wave);
#import "OneDriveImageLoader.h"
@interface FolioPicture ()
@property(copy) NSData *snapshotBytes;
@end
@interface BookEngine ()
@property(readwrite) NSData *preparedArchive;
@property NSMutableDictionary *rasterSources;
@property(copy) void (^finalizePublicationMetadata)(NSMutableDictionary<NSString *,NSData *> *candidate);
@property(strong) NSURL *base, *epub, *original;
@property(strong) NSMutableDictionary *assets, *imageDigests, *media, *props, *ids, *owner;
@property(strong) NSMutableSet *ambiguous;
// Raw source fragments to final XHTML IDs, separately for each chapter.
@property(strong) NSMutableDictionary<NSString *, NSMutableDictionary<NSString *,NSString *> *> *outputIDs;
// A shared stylesheet must mean the same thing in every split chapter.
@property NSMutableDictionary<NSString *,NSString *> *selectorIDs;
@property NSMutableSet<NSString *> *generatedSelectorIDs;
@property NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *selectorVariants;
@property(strong) NSMutableOrderedSet *notes;
@property(strong) NSArray<FolioPart *> *parts;
@property(copy) NSString *sourceCover, *posted, *currentPart, *bookLanguage;
@property BOOL readingCoverReference, manualCover, sourceCoverVisible, dry, referenceTypography, network, allowPlaceholders;
@property NSUInteger nassets, total, remoteFailures, remote403, localApplied;
@property NSURL *replacementDir;
@property NSDictionary<NSString *, NSString *> *replacementNames;
@property NSUInteger visits, skippedImages, imageCount;
@property xmlNodePtr automaticCover;
@property(copy) NSString *automaticAsset;
@property NSMutableArray<FolioPicture *> *pictures;
@property NSMutableSet *pictureHashes;
@property FolioImageJob *previousDownloads;

@property BOOL reviewed, mayHaveAssets, resolvingLinks, collectingPictures;

@property NSMutableDictionary *missingIDs, *renderedIds;
@property NSMutableArray *links;
@property NSMutableArray<NSString *> *pageLinks;
@property NSUInteger pageLength;
@property NSUInteger pageLineBreaks;
- (BOOL)reservedSlotWarning;
- (void)validateCancelled;
- (void)note:(NSString *)msg;
- (NSURL *)local:(NSString *)ref at:(NSURL *)from;
@end

@interface BookEngine (ImageDownloader)
- (NSUInteger)sourceSlot:(NSString *)ref;
- (FolioRemoteImage *)remoteFor:(NSString *)ref components:(NSURLComponents *)c;
- (void)downloadPendingUntil:(NSTimeInterval)deadline freshOnly:(BOOL)fresh;
- (void)ensureImageCache;
- (void)resolveImages;
@end
@interface BookEngine (Pictures)
- (void)collectPicture:(NSData *)data file:(NSURL *)file;
@end
@interface BookEngine (Resources)
- (NSString *)asset:(NSString *)raw at:(NSURL *)from;
- (NSString *)physicalAsset:(NSString *)name;
@end
@interface BookEngine (CSSProcessor)
- (NSString *)css:(NSString *)input from:(NSURL *)u;
- (NSString *)styleSheet:(NSString *)input from:(NSURL *)u;
@end
@interface BookEngine (LinkResolver)
- (NSString *)anchor:(NSString *)r at:(NSURL *)u;
- (NSString *)fragment:(NSString *)a;
@end
@interface BookEngine (XHTMLSerializer)
- (void)appendNode:(xmlNodePtr)n at:(NSURL *)u inlineNS:(NSString *)inNS into:(NSMutableString *)out;
- (void)indexParts;
- (void)emitParts:(xmlNodePtr)root meta:(NSDictionary *)m;
@end
@interface BookEngine (EPUBNavigation)
- (NSString *)renderNav:(NSArray *)arr ncx:(BOOL)ncx counter:(NSInteger *)counter;
- (NSArray *)toc;
@end
@interface BookEngine (EPUBArchive)
- (BOOL)commitArchive:(NSURL *)url exclusive:(BOOL)exclusive error:(NSError **)error;
- (void)finishArchive:(NSDictionary *)files original:(NSData *)original to:(NSURL *)url
             exclusive:(BOOL)exclusive;
- (void)zipAt:(NSURL *)tmp archive:(NSURL *)zip args:(NSArray *)args;
@end
@interface BookEngine (EPUBWriter)
- (void)writePackage:(NSDictionary *)m cover:(NSURL *)cover folder:(NSURL *)tmp uuid:(NSString *)uuid;
@end
NSData *FolioRasterFile(NSURL *url);
