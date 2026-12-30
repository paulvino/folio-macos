#import <Foundation/Foundation.h>

NSString *FolioLanguage(void);
void FolioChooseLanguage(NSString *code);
NSString *FolioString(NSString *key);
// Generated reading labels follow the source language, never UI preference.
// English is the fallback for unknown or unsupported languages.
NSString *FolioBookString(NSString *key, NSString *language);

typedef NS_ENUM(NSUInteger, FolioStage) {
    FolioRead, FolioScan, FolioImages, FolioBatch, FolioRender, FolioRenderPart, FolioContents, FolioZip, FolioBudget
};
typedef struct {
    FolioStage stage;
    NSUInteger current, total, batchCurrent, batchTotal;
} FolioProgress;
NSString *FolioProgressText(FolioProgress event);
