#import <Foundation/Foundation.h>
#import <libxml/tree.h>

// A conservative veto, not a cascade: matching intentional layout anywhere in
// the supplied styles is sufficient to preserve the source element/subtree.
@interface FolioProseLayout : NSObject
@property(readonly) BOOL uncertain;
- (instancetype)initWithRoot:(xmlNodePtr)root path:(NSString *)path
                      resolve:(NSString *(^)(NSString *base, NSString *href))resolve
                         load:(NSString *(^)(NSString *key))load;
- (BOOL)protects:(xmlNodePtr)node;
- (BOOL)protectsSpacer:(xmlNodePtr)node;
@end
