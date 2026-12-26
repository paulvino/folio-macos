#import "BookEngine.h"
@interface FolioWave : NSObject
@property(readonly) BOOL cancelled;
@property NSTimeInterval deadline;
@property NSMutableDictionary<NSString *, NSMutableArray *> *connections;
@property NSMutableDictionary<NSString *, NSURLSession *> *sessions;
- (BOOL)acquireHost:(NSString *)host until:(NSTimeInterval)cutoff;
- (void)releaseHost:(NSString *)host;
- (NSUUID *)watchCancellation:(void (^)(void))block;
- (void)unwatch:(NSUUID *)token;
- (void)cancel;
- (BOOL)pauseFor:(NSTimeInterval)delay;
@end
@interface FolioRemoteImage : NSObject
@property NSUInteger slot, lastWave, lastAttempts;
@property FFailure lastFailure;
@property(copy) NSString *ref, *ext, *reasonKey;
- (FolioMissingImage *)missingImageWithNetwork:(BOOL)network;
@property NSInteger status;
@property BOOL eligible, offered;
@property NSURL *optimized;
@property(copy) NSString *optimizedType;
@property NSURL *replacement;
@property NSURL *saved;
@end
@interface FolioImageJob ()
@property(atomic, readwrite) BOOL cancelled, retryAvailable;
@property(atomic) NSTask *archiver;
@property(atomic) FolioWave *wave;
@property(copy) NSData *sourceHash;
@property NSURL *cacheRoot;
@property NSMutableDictionary<NSString *, FolioRemoteImage *> *items;
@property NSMutableArray<FolioRemoteImage *> *ordered;
@property NSUInteger downloaded;
@property BOOL planned, overBudget, preparedForExport;
@property NSUInteger generation, emptyImages;
@end
NSURL *imageRequestURL(NSString *ref);
BOOL initialHTTPImage(NSURLComponents *u);
NSTimeInterval monotonic(void);
NSTimeInterval retryAfterValue(NSString *s);
