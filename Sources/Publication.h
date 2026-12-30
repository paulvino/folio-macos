#import "BookEngine.h"

// Immutable input snapshot. Cover edits always start from the original package.
@interface Publication : NSObject
@property(readonly) NSDictionary *metadata;
@property(readonly) NSArray<FolioPicture *> *pictures;
@property(readonly) FolioPicture *current;
@property(readonly) BOOL hasCover;
+ (instancetype)open:(NSURL *)url gallery:(BOOL)gallery operation:(NSOperation *)op error:(NSError **)error;
+ (NSDictionary *)mergeDuplicates:(NSDictionary *)files types:(NSDictionary *)types;
+ (NSDictionary *)inspectFiles:(NSDictionary *)files;
- (BOOL)saveCopy:(NSURL *)url engine:(BookEngine *)engine cover:(NSURL *)cover remove:(BOOL)remove error:(NSError **)error;
- (BOOL)saveCopy:(NSURL *)url engine:(BookEngine *)engine cover:(NSURL *)cover remove:(BOOL)remove metadata:(NSDictionary *)overrides error:(NSError **)error;
- (BOOL)saveCopy:(NSURL *)url cover:(NSURL *)cover remove:(BOOL)remove error:(NSError **)error;
@end
