#import <Foundation/Foundation.h>

// URL and descriptor spans follow the HTML image candidate lexical algorithm:
// a URL is not split on embedded commas; trailing commas delimit candidates.
// Return source ranges so format-changing EPUB remaps can preserve whitespace,
// descriptors and unrelated/data URLs byte-for-byte.
@interface FolioSrcsetCandidate : NSObject
@property(copy, readonly) NSString *url, *descriptor;
@property(readonly) NSRange urlRange;
@end
NSArray<FolioSrcsetCandidate *> *FolioSrcsetCandidates(NSString *source);
