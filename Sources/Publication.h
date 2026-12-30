#import "BookEngine.h"

// Immutable input snapshot. Cover edits always start from the original package.
@interface Publication : NSObject
@property(readonly) NSDictionary *metadata;
@property(readonly) NSArray<FolioPicture *> *pictures;
@property(readonly) FolioPicture *current;
@property(readonly) BOOL hasCover;
+ (instancetype)open:(NSURL *)url gallery:(BOOL)gallery operation:(NSOperation *)op error:(NSError **)error;
+ (instancetype)open:(NSURL *)url gallery:(BOOL)gallery operation:(NSOperation *)op
                  journal:(FolioLog *)log error:(NSError **)error;
+ (NSDictionary *)mergeDuplicates:(NSDictionary *)files types:(NSDictionary *)types;
+ (NSDictionary *)remapRasters:(NSDictionary *)files types:(NSDictionary *)types
                       paths:(NSDictionary<NSString *,NSString *> *)paths media:(NSDictionary<NSString *,NSString *> *)media;
// New resource paths and manifest types are returned together after a single
// validated rewrite. Both callers and the remapper share cancellation checks.
+ (NSDictionary *)remapRasters:(NSDictionary *)files types:(NSDictionary *)types
                       paths:(NSDictionary<NSString *,NSString *> *)paths media:(NSDictionary<NSString *,NSString *> *)media
                  checkpoint:(void (^)(void))checkpoint resultTypes:(NSDictionary **)resultTypes;
+ (NSDictionary *)inspectFiles:(NSDictionary *)files;
+ (NSDictionary *)inspectFiles:(NSDictionary *)files checkpoint:(void (^)(void))checkpoint;
+ (NSDictionary *)mergeDuplicates:(NSDictionary *)files types:(NSDictionary *)types
                       checkpoint:(void (^)(void))checkpoint;
- (BOOL)saveCopy:(NSURL *)url engine:(BookEngine *)engine cover:(NSURL *)cover remove:(BOOL)remove error:(NSError **)error;
- (BOOL)saveCopy:(NSURL *)url engine:(BookEngine *)engine cover:(NSURL *)cover remove:(BOOL)remove metadata:(NSDictionary *)overrides error:(NSError **)error;
- (BOOL)saveCopy:(NSURL *)url cover:(NSURL *)cover remove:(BOOL)remove error:(NSError **)error;
@end
