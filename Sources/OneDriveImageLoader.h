#import "ImageRecovery.h"

NSData *oneDriveImage(NSURL *u, NSString **format, NSInteger *http, NSString **why, BOOL *blocked,
                      BOOL *transient, NSTimeInterval *retryAfter, FolioWave *wave);
BOOL oneDriveKnownHost(NSString *h);
BOOL oneDrivePublicAddress(NSString *value);
