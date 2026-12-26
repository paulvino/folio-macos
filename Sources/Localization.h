#import <Foundation/Foundation.h>

NSString *FolioLanguage(void);
void FolioChooseLanguage(NSString *code);
NSString *FolioString(NSString *key);

typedef NS_ENUM(NSUInteger, FolioStage) {
    FolioRead, FolioScan, FolioImages, FolioBatch, FolioRender, FolioRenderPart, FolioContents, FolioZip, FolioBudget
};
typedef struct {
    FolioStage stage;
    NSUInteger current, total, batchCurrent, batchTotal;
} FolioProgress;
NSString *FolioProgressText(FolioProgress event);
