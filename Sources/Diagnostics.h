#import <Foundation/Foundation.h>

// Append only. Values are persisted as integers, never as caller-provided strings.
typedef NS_ENUM(uint32_t, FStage) {
    FRead,
    FParse,
    FGallery,
    FExport,
    FSelect,
    FScan,
    FDownload,
    FEmpty,
    FTemporary,
    FDenied,
    FReceived,
    FRetry,
    FResolve,
    FText,
    FRestored,
    FRender,
    FPackage,
    FCheckCover,
    FChecked,
    FZip,
    FPreview,
    FSave,
    FWritten,
    FPrepared,
    FChoose,
    FCollect,
    FUnavailable,
    FEpubOpen,
    FEpubOptimize,
    FRemoveCover,
    FStageCount
};
typedef NS_ENUM(uint32_t, FResult) { FOpen, FSuccess, FSkip, FPartial, FCancel, FError };
typedef NS_ENUM(uint32_t, FFailure) {
    FNone,
    FTransport,
    FClient,
    FServer,
    FPolicy,
    FResource,
    FLimit,
    FRate,
    FOffline
};

@interface FolioLog : NSObject
@property(readonly) NSUUID *identifier;
@property BOOL partial, checked;
- (void)stage:(FStage)stage;
- (void)event:(FStage)stage slot:(NSUInteger)slot attempts:(NSUInteger)attempts failure:(FFailure)failure;
- (void)inputBytes:(NSUInteger)bytes;
- (void)chapters:(NSUInteger)count;
- (void)images:(NSUInteger)count;
- (void)outputBytes:(NSUInteger)bytes;
- (void)finish:(FResult)result;
+ (NSArray<NSString *> *)reports:(NSUUID *)identifier;
// nil selects only the most recent operation.
+ (NSString *)feedbackSummary:(NSUUID *)identifier;
+ (BOOL)clear;
+ (void)flush;
@end
