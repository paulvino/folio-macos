#import <Foundation/Foundation.h>
#import <libxml/tree.h>
@interface FolioPart : NSObject
@property(copy) NSString *file;
@property(copy) NSString *label;
@property(copy) NSString *role;
// Pointers are borrowed from the export document. Metadata-only plans never move nodes.
@property xmlNodePtr body, container, start, end;
@end
BOOL hasClass(xmlNodePtr n, NSString *c);
xmlNodePtr directTag(xmlNodePtr n, NSString *name, NSString *cls);
BOOL oneOf(NSString *s, NSArray *list);
NSString *anchorID(xmlNodePtr n);
void materialize(NSArray<FolioPart *> *parts);
NSDictionary *planAO3(xmlDocPtr x, NSOperation *operation);
NSDictionary *planAO3WithLanguage(xmlDocPtr x, NSOperation *operation, NSString *language);
