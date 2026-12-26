#import "EnginePrivate.h"
static void checkVectorCSS(NSString *css) {
    if (!css.length)
        return;
    NSRange unsupported =
        [css rangeOfString:
                 @"(?i)@(?:import|font-face|namespace)|(?:image-set|cross-fade|image|src)\\s*\\(|\\\\|/\\*"
                   options:NSRegularExpressionSearch];
    if (unsupported.location != NSNotFound)
        fail(FolioString(@"svg.css"));
    NSRegularExpression *valid = [NSRegularExpression
        regularExpressionWithPattern:@"(?i)url\\s*\\(\\s*(?:'#[^']+'|\"#[^\"]+\"|#[^\\s)]+)\\s*\\)"
                             options:0
                               error:NULL];
    NSString *rest = [valid stringByReplacingMatchesInString:css
                                                     options:0
                                                       range:NSMakeRange(0, css.length)
                                                withTemplate:@""];
    if ([rest rangeOfString:@"(?i)url\\s*\\(" options:NSRegularExpressionSearch].location != NSNotFound)
        fail(FolioString(@"svg.external"));
}
void checkVectorTree(xmlNodePtr p) {
    for (; p; p = p->next) {
        if (p->type == XML_PI_NODE)
            fail(FolioString(@"svg.instructions"));
        if (p->type != XML_ELEMENT_NODE)
            continue;
        NSString *t = tag(p);
        if ([@[
                @"script", @"foreignobject", @"animate", @"animatemotion", @"animatetransform",
                @"animatecolor", @"set", @"discard", @"handler", @"audio", @"video", @"iframe"
            ] containsObject:t])
            fail(FolioString(@"svg.active"));
        if ([t isEqual:@"style"])
            checkVectorCSS(contents(p));
        for (xmlAttrPtr a = p->properties; a; a = a->next) {
            NSString *an = S(a->name).lowercaseString;
            xmlChar *q = xmlNodeListGetString(p->doc, a->children, 1);
            NSString *av = trim(S(q));
            xmlFree(q);
            if ([an hasPrefix:@"on"] || [an isEqual:@"base"] ||
                ([@[ @"href", @"src" ] containsObject:an] && av.length && ![av hasPrefix:@"#"]))
                fail(FolioString(@"svg.handlers"));
            if ([an isEqual:@"style"] ||
                [av rangeOfString:@"url" options:NSCaseInsensitiveSearch].location != NSNotFound)
                checkVectorCSS(av);
        }
        checkVectorTree(p->children);
    }
}
// An alpha channel alone does not imply that any pixel is transparent.
// Inspect only the bounded output, never a full-resolution source bitmap.
static BOOL usesTransparency(CGImageRef bits) {
    size_t width = CGImageGetWidth(bits), height = CGImageGetHeight(bits);
    CGContextRef ctx = CGBitmapContextCreate(NULL, width, height, 8, 0, NULL, (CGBitmapInfo)kCGImageAlphaOnly);
    if (!ctx)
        return YES;
    CGContextSetBlendMode(ctx, kCGBlendModeCopy);
    CGContextDrawImage(ctx, CGRectMake(0,0,width,height), bits);
    const unsigned char *pixels = CGBitmapContextGetData(ctx);
    size_t stride = CGBitmapContextGetBytesPerRow(ctx);
    BOOL transparent = NO;
    for (size_t y = 0; y < height && !transparent; y++)
        for (size_t x = 0; x < width; x++)
            if (pixels[y * stride + x] != 255) {
                transparent = YES;
                break;
            }
    CGContextRelease(ctx);
    return transparent;
}
NSData *encodeRaster(CGImageRef bits, BOOL png, CGFloat quality) {
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef out = CGImageDestinationCreateWithData(
        (__bridge CFMutableDataRef)data, png ? CFSTR("public.png") : CFSTR("public.jpeg"), 1, NULL);
    if (!out)
        return nil;
    NSDictionary *opts =
        png ? @{}
            : @{(__bridge NSString *)kCGImageDestinationLossyCompressionQuality : @(quality)};
    CGImageDestinationAddImage(out, bits, (__bridge CFDictionaryRef)opts);
    BOOL ok = CGImageDestinationFinalize(out);
    CFRelease(out);
    return ok && data.length ? data : nil;
}
// Scale each frame without discarding motion. WebP is decoded to animated PNG.
static NSData *scaledAnimation(CGImageSourceRef src, NSString **extension, NSDictionary *opts) {
    BOOL gif = [*extension isEqual:@"gif"], webp = [*extension isEqual:@"webp"];
    NSString *sourceKey = (__bridge NSString *)(gif ? kCGImagePropertyGIFDictionary :
                                                webp ? kCGImagePropertyWebPDictionary : kCGImagePropertyPNGDictionary);
    NSString *targetKey = (__bridge NSString *)(gif ? kCGImagePropertyGIFDictionary : kCGImagePropertyPNGDictionary);
    NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyProperties(src, NULL));
    NSNumber *loop = properties[sourceKey][@"LoopCount"];
    size_t count = CGImageSourceGetCount(src);
    if (count > 200) fail(FolioString(@"image.limit"));
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data,
                                  gif ? CFSTR("com.compuserve.gif") : CFSTR("public.png"), count, NULL);
    if (!dest)
        fail(FolioString(@"image.animation"));
    @try {
        if (loop)
            CGImageDestinationSetProperties(dest, (__bridge CFDictionaryRef)@{targetKey:@{@"LoopCount":loop}});
        NSUInteger pixels = 0;
        for (size_t i = 0; i < count; i++) @autoreleasepool {
            NSDictionary *frame = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, i, NULL));
            NSUInteger w = [frame[(__bridge NSString *)kCGImagePropertyPixelWidth] unsignedIntegerValue];
            NSUInteger h = [frame[(__bridge NSString *)kCGImagePropertyPixelHeight] unsignedIntegerValue];
            if (!w || !h || MAX(w,h)>16000 || (pixels += w*h)>50000000)
                fail(FolioString(@"image.limit"));
            NSDictionary *timing = frame[sourceKey];
            NSNumber *delay = timing[@"UnclampedDelayTime"] ?: timing[@"DelayTime"] ?: @0.1;
            CGImageRef bits = CGImageSourceCreateThumbnailAtIndex(src, i, (__bridge CFDictionaryRef)opts);
            if (!bits)
                fail(FolioString(@"image.frame"));
            CGImageDestinationAddImage(dest, bits, (__bridge CFDictionaryRef)@{targetKey:@{@"DelayTime":delay}});
            CGImageRelease(bits);
            if (data.length > FolioResourceLimit)
                fail(FolioString(@"image.limit"));
        }
        if (!CGImageDestinationFinalize(dest) || !data.length)
            fail(FolioString(@"image.saveAnimation"));
        *extension = gif ? @"gif" : @"png";
        return data;
    } @finally {
        CFRelease(dest);
    }
}
NSData *smallerImage(NSData *d, NSString **extension, BOOL cover) {
    NSString *ext = (*extension).lowercaseString;
    BOOL modern = [ext isEqual:@"webp"] || [ext isEqual:@"avif"];
    BOOL png = [ext isEqual:@"png"];
    BOOL flatten = cover && (modern || [ext isEqual:@"gif"]);
    if (!modern && !png && ![ext isEqual:@"jpg"] && ![ext isEqual:@"jpeg"] && ![ext isEqual:@"gif"])
        return d;
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)d, NULL);
    if (!src)
        return d;
    @try {
        if (CGImageSourceGetCount(src) == 0 || CGImageSourceGetStatus(src) != kCGImageStatusComplete)
            return d;
        NSDictionary *info = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
        NSUInteger w = [info[(__bridge NSString *)kCGImagePropertyPixelWidth] unsignedIntegerValue],
                   h = [info[(__bridge NSString *)kCGImagePropertyPixelHeight] unsignedIntegerValue];
        if (!w || !h || w > 16000 || h > 16000 || w * h > 50000000)
            return d;
        NSUInteger longest = MIN(MAX(w,h), FolioImageEdge);
        BOOL resize = MAX(w,h) > FolioImageEdge;
        BOOL alpha = [info[(__bridge NSString *)kCGImagePropertyHasAlpha] boolValue];
        if (!flatten && !resize && !modern)
            return d;
        NSDictionary *opts = @{
            (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
            (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform : @YES,
            (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize : @(longest)
        };
        if (!flatten && CGImageSourceGetCount(src) > 1)
            return resize ? scaledAnimation(src, extension, opts) : d;
        CGImageRef bits = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
        if (!bits)
            fail(FolioString(@"image.resize"));
        @try {
            if (MAX(CGImageGetWidth(bits), CGImageGetHeight(bits)) > FolioImageEdge)
                fail(FolioString(@"image.bounds"));
            CGImageAlphaInfo mode = CGImageGetAlphaInfo(bits);
            if (png || modern || [ext isEqual:@"gif"])
                alpha |= mode == kCGImageAlphaFirst || mode == kCGImageAlphaLast ||
                         mode == kCGImageAlphaPremultipliedFirst || mode == kCGImageAlphaPremultipliedLast;
            NSData *best = nil;
            NSString *kind = nil;
            if (alpha && usesTransparency(bits)) {
                best = encodeRaster(bits, YES, 1);
                kind = @"png";
            } else {
                best = encodeRaster(bits, NO, cover ? .90 : .84);
                kind = @"jpg";
                // Sparse graphics often look sharper and occupy less space as PNG.
                if ((png || [ext isEqual:@"gif"]) && resize && d.length < w * h * 0.55) {
                    NSData *lossless = encodeRaster(bits, YES, 1);
                    if (lossless && (!best || lossless.length <= best.length * 1.25)) {
                        best = lossless;
                        kind = @"png";
                    }
                }
            }
            if (!best && resize)
                fail(FolioString(@"image.save"));
            if (best && (flatten || resize || [ext isEqual:@"avif"] || best.length < d.length * .94)) {
                *extension = kind;
                return best;
            }
            return d;
        } @finally {
            CGImageRelease(bits);
        }
    } @finally {
        CFRelease(src);
    }
}
NSString *validatedRaster(NSData *d) {
    if (!d.length || d.length > 30 * 1024 * 1024)
        return nil;
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)d, NULL);
    if (!src)
        return nil;
    NSString *type = (__bridge NSString *)CGImageSourceGetType(src);
    NSString *ext = @{
        @"public.png" : @"png",
        @"public.jpeg" : @"jpg",
        @"com.compuserve.gif" : @"gif",
        @"org.webmproject.webp" : @"webp",
        @"public.avif" : @"avif"
    }[type ?: @""];
    if (!ext || !CGImageSourceGetCount(src)) {
        CFRelease(src);
        return nil;
    }
    NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
    uint64_t w = [props[(__bridge NSString *)kCGImagePropertyPixelWidth] unsignedLongLongValue],
             h = [props[(__bridge NSString *)kCGImagePropertyPixelHeight] unsignedLongLongValue];
    BOOL ok = ext && w && h && w <= 16000 && h <= 16000 && w * h <= 50000000 &&
              CGImageSourceGetStatus(src) == kCGImageStatusComplete;
    CGImageRef image = ok ? CGImageSourceCreateImageAtIndex(src, 0, NULL) : NULL;
    CFRelease(src);
    if (!image)
        return nil;
    CGImageRelease(image);
    return ext;
}
BOOL renderableRaster(NSData *d, NSString *extension) {
    NSString *ext = extension.lowercaseString;
    NSString *wanted = @{
        @"jpg" : @"public.jpeg",
        @"jpeg" : @"public.jpeg",
        @"png" : @"public.png",
        @"gif" : @"com.compuserve.gif",
        @"webp" : @"org.webmproject.webp",
        @"avif" : @"public.avif"
    }[ext];
    if (!wanted)
        return YES;
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)d, NULL);
    if (!src)
        return NO;
    BOOL valid = NO;
    if ([(__bridge NSString *)CGImageSourceGetType(src) isEqual:wanted] && CGImageSourceGetCount(src) > 0 &&
        CGImageSourceGetStatus(src) == kCGImageStatusComplete) {
        NSDictionary *p = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
        uint64_t w = [p[(__bridge NSString *)kCGImagePropertyPixelWidth] unsignedLongLongValue],
                 h = [p[(__bridge NSString *)kCGImagePropertyPixelHeight] unsignedLongLongValue];
        if (w && h && w <= 16000 && h <= 16000 && w * h <= 50000000) {
            NSDictionary *opts = @{(__bridge NSString *)kCGImageSourceShouldCache : @NO};
            CGImageRef im = CGImageSourceCreateImageAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
            if (im) {
                valid = YES;
                CGImageRelease(im);
            }
        }
    }
    CFRelease(src);
    return valid;
}
NSData *placeholder(void) {
    // Generate a single neutral pixel locally, with no source image or metadata.
    uint8_t rgb[] = {224, 224, 224, 255};
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(rgb, 1, 1, 8, 4, space,
                                              kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!ctx) return nil;
    CGImageRef image = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!image) return nil;
    NSData *data = encodeRaster(image, YES, 1);
    CGImageRelease(image);
    return data;
}

NSData *FolioRasterFile(NSURL *url) {
    if (!url.isFileURL || ![@[@"jpg",@"jpeg",@"png",@"gif",@"webp",@"avif"]
                            containsObject:url.pathExtension.lowercaseString]) return nil;
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:url.path error:NULL];
    if (![attrs.fileType isEqual:NSFileTypeRegular] || attrs.fileSize > 30*1024*1024) return nil;
    return [NSData dataWithContentsOfURL:url options:0 error:NULL];
}
