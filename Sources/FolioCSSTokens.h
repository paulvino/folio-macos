#import <Foundation/Foundation.h>

// Ranges are UTF-16 offsets into the original stylesheet, never the decoded URL.
@interface FolioCSSReference : NSObject
@property(copy, readonly) NSString *value;
@property(readonly) BOOL isImport;
@property(readonly) NSRange tokenRange, statementRange;
@property(readonly) NSUInteger declarationStart;
@end
NSArray<FolioCSSReference *> *FolioCSSReferences(NSString *text);
NSString *FolioCSSURL(NSString *value);

// Rewrite an actual ID selector when the source ID has one unambiguous,
// globally reserved output spelling. Return nil when an affected selector
// cannot be preserved without changing the stylesheet's semantics.
NSString *FolioCSSRewriteIDSelectors(NSString *text, NSDictionary<NSString *,NSString *> *canonical,
    NSDictionary<NSString *,NSSet<NSString *> *> *variants, NSSet<NSString *> *generated);

// Refuse a format-changing remap only when actual changed attribute values
// could change an authored selector's match. Comments and strings are opaque.
BOOL FolioCSSAttributeRemapSafe(NSString *text, NSDictionary<NSString *, NSSet<NSArray *> *> *changes);

// Detect an authored marker even when escaped.
BOOL FolioCSSMentionsClass(NSString *text, NSString *marker);
