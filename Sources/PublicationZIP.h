#import <Foundation/Foundation.h>
// OCF paths are logical keys only. Never extract archive names onto the filesystem.
NSDictionary<NSString *, NSData *> *ReadPublicationZIP(NSData *bytes);
NSUInteger PackedLength(NSData *data);
NSData *PackPublication(NSDictionary *files, void (^checkpoint)(void));
