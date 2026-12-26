#import "BookEngine.h"
@interface CoverGallery : NSWindowController
- (void)showPictures:(NSArray<FolioPicture *> *)pictures on:(NSWindow *)parent
          completion:(void (^)(FolioPicture *picture, BOOL browse))completion;
@end
