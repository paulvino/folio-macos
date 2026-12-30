#import "EnginePrivate.h"

@implementation FolioPicture
- (CGImageRef)scaled:(NSUInteger)size CF_RETURNS_RETAINED {
    NSData *bytes = self.snapshotBytes ?: FolioRasterFile(self.url);
    if (!validatedRaster(bytes)) return NULL;
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)bytes, NULL);
    if (!src)
        return NULL;
    NSDictionary *options = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform : @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize : @(size)
    };
    CGImageRef bits = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)options);
    CFRelease(src);
    return bits;
}
- (NSImage *)thumbnail {
    CGImageRef bits = [self scaled:320];
    if (!bits)
        return nil;
    NSImage *thumb = [[NSImage alloc] initWithCGImage:bits size:NSZeroSize];
    CGImageRelease(bits);
    return thumb;
}
@end

@implementation BookEngine (Pictures)
- (void)collectPicture:(NSData *)data file:(NSURL *)file {
    if (!self.collectingPictures) {
        self.collectingPictures = YES;
        [self.journal stage:FCollect];
    }
    if (!data.length)
        return;
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, hash);
    NSData *digest = [NSData dataWithBytes:hash length:sizeof hash];
    if ([self.pictureHashes containsObject:digest])
        return;
    NSString *ext = validatedRaster(data);
    if (!ext)
        return;
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!src)
        return;
    NSDictionary *info = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
    CFRelease(src);
    NSUInteger w = [info[(__bridge NSString *)kCGImagePropertyPixelWidth] unsignedIntegerValue];
    NSUInteger h = [info[(__bridge NSString *)kCGImagePropertyPixelHeight] unsignedIntegerValue];
    NSUInteger orientation = [info[(__bridge NSString *)kCGImagePropertyOrientation] unsignedIntegerValue];
    FolioPicture *picture = [FolioPicture new];
    BOOL rotate = orientation >= 5 && orientation <= 8;
    picture.width = rotate ? h : w;
    picture.height = rotate ? w : h;
    picture.recommended = MIN(w,h) >= 240 && MAX(w,h) >= 360 &&
                          picture.width <= 1.65 * picture.height && picture.height <= 2.6 * picture.width;
    [self ensureImageCache];
    picture.url = child(self.imageJob.cacheRoot, [NSString stringWithFormat:@"image-%05lu.%@",
                                                   (unsigned long)self.pictures.count + 1, ext]);
    // Only the already captured/downloaded private cache file can be
    // hardlinked. External local image data gets a separate private copy,
    // preserving the gallery even if the user's file changes.
    BOOL privateFile=file && [file.URLByDeletingLastPathComponent.path isEqual:self.imageJob.cacheRoot.path];
    if ((!privateFile || ![NSFileManager.defaultManager linkItemAtURL:file toURL:picture.url error:NULL]) &&
        ![data writeToURL:picture.url options:NSDataWritingAtomic error:NULL])
        return;
    [self.pictureHashes addObject:digest];
    [self.pictures addObject:picture];
}
@end
