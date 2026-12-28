#import <Foundation/Foundation.h>

// A retry of the same immutable preview always carries the same key.
@interface FolioFeedback : NSObject
@property(readonly, copy) NSString *body, *repository;
@property(readonly) NSURL *form;
@property(readonly) BOOL enabled;
- (instancetype)initWithConfig:(NSDictionary *)config feature:(BOOL)feature
                        fields:(NSArray<NSString *> *)fields summary:(NSString *)summary;
- (void)confirm:(BOOL)confirmed completion:(void (^)(NSURL *issue))completion;
@end

@interface FolioMail : NSObject
@property(readonly, copy) NSString *recipient, *subject, *body, *log;
- (instancetype)initWithCategory:(NSString *)category message:(NSString *)message log:(NSString *)log;
- (NSData *)eml;
- (NSArray *)itemsInDirectory:(NSURL *)directory;
@end
