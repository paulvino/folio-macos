#import <Foundation/Foundation.h>
// OCF paths are logical keys only. Never extract archive names onto the filesystem.
NSDictionary<NSString *, NSData *> *ReadPublicationZIP(NSData *bytes);
NSDictionary<NSString *, NSData *> *ReadPublicationZIPChecked(NSData *bytes, void (^checkpoint)(void));
// Full structural/entry/CRC checks plus exact comparison to the already
// validated unpacked files; no second whole-book dictionary is allocated.
void VerifyPublicationZIP(NSData *bytes, NSDictionary<NSString *,NSData *> *expected, void (^checkpoint)(void));
NSUInteger PackedLength(NSData *data);
NSUInteger PackedLengthChecked(NSData *data, void (^checkpoint)(void));
NSData *PackPublication(NSDictionary *files, void (^checkpoint)(void));
