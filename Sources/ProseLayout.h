#import <Foundation/Foundation.h>
#import <libxml/tree.h>

// A conservative veto, not a cascade: matching intentional layout anywhere in
// the supplied styles is sufficient to preserve the source element/subtree.
// Shared conservative semantic and inline geometry veto for both converters.
BOOL FolioProseContextProtected(xmlNodePtr node);
BOOL FolioProseInlineProtected(xmlNodePtr node);
@interface FolioProseLayout : NSObject
@property(readonly) BOOL uncertain;
- (instancetype)initWithRoot:(xmlNodePtr)root path:(NSString *)path
                      resolve:(NSString *(^)(NSString *base, NSString *href))resolve
                         load:(NSString *(^)(NSString *key))load;
- (BOOL)protects:(xmlNodePtr)node;
- (BOOL)protectsSpacer:(xmlNodePtr)node;
- (NSString *)availableMarker:(NSString *)base;
- (BOOL)mayAugmentClass:(xmlNodePtr)node className:(NSString *)name;
- (BOOL)maySetStyle:(xmlNodePtr)node style:(NSString *)style;
@end
