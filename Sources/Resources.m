#import "EnginePrivate.h"

// Only input errors are recoverable. Cancellation, size limits and write errors still abort.
static void unavailable(NSString *reason) {
    @throw [NSException exceptionWithName:@"FolioUnavailableResource" reason:reason userInfo:nil];
}

@implementation BookEngine (Resources)
- (NSString *)asset:(NSString *)raw at:(NSURL *)from {
    @autoreleasepool {
        return [self processAsset:raw at:from];
    }
}
- (NSString *)processAsset:(NSString *)raw at:(NSURL *)from {
    [self validateCancelled];
    NSString *r = trim(raw);
    if (!r.length) return r;
    if ([r hasPrefix:@"#"]) {
        // Embedded SVG paint servers and other local fragments refer to this
        // chapter. External CSS/SVG files have their own identifier namespace.
        NSString *fragment = [r substringFromIndex:1];
        NSString *h = fragment.stringByRemovingPercentEncoding ?: fragment;
        NSString *mapped = h && [from isEqual:self.original] ? self.outputIDs[self.currentPart][h] : nil;
        return mapped ? [@"#" stringByAppendingString:[self fragment:mapped]] : r;
    }
    FolioRemoteImage *remote = nil;
    NSString *k, *ext, *mime;
    NSData *d = nil;
    NSURL *u = nil;
    NSString *frag = @"";
    if ([r.lowercaseString hasPrefix:@"data:"] && self.assets[r])
        return self.assets[r];
    if ([r.lowercaseString hasPrefix:@"data:"]) {
        NSRange comma = [r rangeOfString:@","];
        if (!comma.length)
            unavailable(FolioString(@"resource.uri"));
        NSString *sig = [r substringWithRange:NSMakeRange(5, comma.location - 5)].lowercaseString;
        mime = [sig componentsSeparatedByString:@";"].firstObject;
        ext = ([mime isEqual:@"image/jpeg"] ? @"jpg" : [mimes() allKeysForObject:mime].firstObject);
        if (!ext)
            unavailable(fmt(FolioString(@"resource.embedded"), mime));
        if (self.dry && !self.readingCoverReference && !self.pictures && ![ext isEqual:@"css"])
            return @"pending";
        NSString *b = [r substringFromIndex:comma.location + 1];
        if ([sig containsString:@";base64"])
            d = [[NSData alloc] initWithBase64EncodedString:b
                                                    options:NSDataBase64DecodingIgnoreUnknownCharacters];
        else
            d = [(b.stringByRemovingPercentEncoding ?: b) dataUsingEncoding:NSUTF8StringEncoding];
        k = r;
    } else {
        if ([r hasPrefix:@"//"] || [NSURLComponents componentsWithString:r].scheme.length) {
            k = r;
            NSURLComponents *c = [NSURLComponents
                componentsWithString:[r hasPrefix:@"//"] ? [@"https:" stringByAppendingString:r] : r];
            NSString *host = c.host ?: FolioString(@"download.unknown");
            FolioRemoteImage *item = [self remoteFor:r components:c];
            if (!self.readingCoverReference)
                item.usedOutsideCover = YES;
            NSString *existing = self.assets[k];
            if (existing)
                return existing;
            remote = item;
            NSUInteger ordinal = item.slot;
            if (self.replacementDir && !item.offered) {
                for (NSString *suffix in @[ @"jpg", @"jpeg", @"png" ]) {
                    NSString *name = self.replacementNames[
                        [NSString stringWithFormat:@"%lu.%@", (unsigned long)ordinal, suffix]];
                    if (!name)
                        continue;
                    NSURL *replacement = child(self.replacementDir, name).URLByResolvingSymlinksInPath;
                    if (![replacement.URLByDeletingLastPathComponent.path isEqual:self.replacementDir.path])
                        continue;
                    NSData *file = FolioCaptureFile(replacement,30*1024*1024,nil);
                    NSString *kind = validatedRaster(file);
                    if ([@[ @"jpg", @"png" ] containsObject:kind ?: @""]) {
                        if (self.dry) {
                            self.total += file.length;
                            if (self.total > FolioResourceLimit)
                                fail(FolioString(@"resource.limit"));
                        }
                        item.offered = YES;
                        item.optimized = nil;
                        [self ensureImageCache];
                        item.replacement =
                            child(self.imageJob.cacheRoot,
                                  [NSString stringWithFormat:@"replacement-%lu", (unsigned long)ordinal]);
                        writeData(file, item.replacement);
                        d = file;
                        item.ext = kind;
                        break;
                    }
                }
            }
            if (item.offered) {
                if (!d)
                    d = [NSData dataWithContentsOfURL:item.replacement
                                              options:NSDataReadingMappedIfSafe
                                                error:NULL];
                if (!d.length)
                    fail(FolioString(@"resource.temporary"));
                ext = item.ext;
            }
            if (!d && item.saved && !self.dry) {
                NSData *file = [NSData dataWithContentsOfURL:item.saved
                                                     options:NSDataReadingMappedIfSafe
                                                       error:NULL];
                if (!file.length)
                    fail(FolioString(@"resource.expired"));
                d = file;
                ext = item.ext;
            }
            if (!d) {
                if (!self.dry) {
                    self.remoteFailures++;
                    if (item.status == 403)
                        self.remote403++;
                    if (!self.allowPlaceholders)
                        fail(fmt(FolioString(@"resource.placeholder"),
                                 host));
                    if (!self.reviewed)
                        [self note:[NSString stringWithFormat:FolioString(@"report.image"),
                                                              (unsigned long)ordinal, host,
                            [item missingImageWithNetwork:self.network].reasonText]];
                }
                NSString *n =
                    [NSString stringWithFormat:@"folio-unavailable-%lu.png", (unsigned long)ordinal];
                self.assets[k] = n;
                self.missingIDs[n] = @(ordinal);
                return n;
            }
            mime = mimes()[ext];
        } else {
            NSRange h = [r rangeOfString:@"#"];
            if (h.length) {
                frag = [r substringFromIndex:h.location];
                r = [r substringToIndex:h.location];
            }
            r = [r componentsSeparatedByString:@"?"].firstObject;
            u = [self local:r at:from];
            k = key(u);
            ext = u.pathExtension.lowercaseString;
            mime = mimes()[ext];
            if (!mime)
                unavailable(fmt(FolioString(@"resource.type"), u.lastPathComponent));
        }
    }
    NSString *n = self.assets[k];
    if (n)
        return [n stringByAppendingString:frag];
    if (self.nassets >= 10000)
        fail(FolioString(@"resource.count"));
    if (self.dry && ![ext isEqual:@"css"]) {
        // A missing local first choice must let the following declared cover be
        // fetched in the planning pass, not discovered for the first time at render.
        if (self.readingCoverReference && !remote) {
            if (!d && u) {
                unsigned long long bytes=[[NSFileManager.defaultManager attributesOfItemAtPath:u.path error:NULL] fileSize];
                if (bytes > FolioResourceLimit || self.total > FolioResourceLimit-bytes)
                    fail(FolioString(@"resource.limit"));
                d = FolioCaptureFile(u,FolioResourceLimit-self.total,nil);
            }
            if (self.total > FolioResourceLimit || d.length > FolioResourceLimit - self.total)
                fail(FolioString(@"resource.limit"));
            if (!d.length || !renderableRaster(d,ext))
                unavailable(fmt(FolioString(@"resource.corrupt"), u.lastPathComponent ?: FolioString(@"resource.image")));
        }
        if (self.pictures && !remote && [mime hasPrefix:@"image/"] && ![ext isEqual:@"svg"]) {
            if (!d && u) {
                unsigned long long bytes=[[NSFileManager.defaultManager attributesOfItemAtPath:u.path error:NULL] fileSize];
                if (bytes > FolioResourceLimit || self.total > FolioResourceLimit-bytes)
                    fail(FolioString(@"resource.limit"));
                // Oversized gallery candidates were never selectable. Account
                // for their source bytes without allocating an unusable image.
                if (bytes>30*1024*1024) self.total+=bytes;
                else d=FolioCaptureFile(u,30*1024*1024,nil);
            }
            self.total += d.length;
            if (self.total > FolioResourceLimit)
                fail(FolioString(@"resource.limit"));
            [self collectPicture:d file:nil];
        }
        self.assets[k] = @"pending";
        return @"pending";
    }
    if (!d && u)
        d = [NSData dataWithContentsOfURL:u options:NSDataReadingMappedIfSafe error:NULL];
    if (!d.length)
        unavailable(fmt(FolioString(@"resource.read"), u.lastPathComponent ?: FolioString(@"resource.image")));
    self.total += d.length;
    if (self.total > FolioResourceLimit)
        fail(FolioString(@"resource.limit"));
    if ((u || [r.lowercaseString hasPrefix:@"data:"]) && !renderableRaster(d, ext))
        unavailable(fmt(FolioString(@"resource.corrupt"),
                 u.lastPathComponent ?: FolioString(@"resource.image")));
    NSData *processed = d;
    NSData *digest = nil;
    if (!self.dry && [mime hasPrefix:@"image/"] && ![ext isEqual:@"svg"]) {
        unsigned char hash[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(d.bytes, (CC_LONG)d.length, hash);
        digest = [NSData dataWithBytes:hash length:sizeof hash];
        NSString *same = self.imageDigests[digest];
        if (same) {
            self.assets[k] = same;
            return [same stringByAppendingString:frag];
        }
        if (remote.optimized && remote.optimizedType) {
            NSData *cached = [NSData dataWithContentsOfURL:remote.optimized
                                                   options:NSDataReadingMappedIfSafe
                                                     error:NULL];
            if (cached.length) {
                processed = cached;
                ext = remote.optimizedType;
            } else
                remote.optimized = nil;
        }
        if (!remote.optimized)
            processed = smallerImage(d, &ext, NO);
        mime = mimes()[ext];
        if ([ext isEqual:@"avif"])
            unavailable(FolioString(@"image.avif"));
    }
    n = [NSString stringWithFormat:@"asset-%05lu.%@", (unsigned long)++self.nassets, ext];
    self.assets[k] = n;
    self.media[n] = mime;
    if (digest)
        self.imageDigests[digest] = n;
    if ([ext isEqual:@"css"]) {
        NSString *css = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
        if (!css)
            css = [[NSString alloc] initWithData:d encoding:NSWindowsCP1251StringEncoding];
        if (!css)
            fail(FolioString(@"css.decode"));
        NSString *converted = [self styleSheet:css from:u ?: from];
        if (!self.dry)
            writeText(converted, child(self.epub, n));
    } else if ([ext isEqual:@"svg"]) {
        xmlDocPtr svg = xmlReadMemory(d.bytes, (int)d.length, NULL, NULL,
                                      XML_PARSE_NONET | XML_PARSE_NOERROR | XML_PARSE_NOWARNING);
        if (!svg || ![tag(xmlDocGetRootElement(svg)) isEqual:@"svg"] || svg->intSubset || svg->extSubset) {
            if (svg)
                xmlFreeDoc(svg);
            fail(FolioString(@"svg.invalid"));
        }
        @try {
            checkVectorTree(svg->children);
        } @finally {
            xmlFreeDoc(svg);
        }
        if (!self.dry)
            writeData(d, child(self.epub, n));
    } else if (!self.dry)
        @autoreleasepool {
            [self validateCancelled];
            NSURL *dest = child(self.epub, n);
            if (digest && processed != d && [mime isEqual:@"image/jpeg"])
                self.rasterSources[[@"EPUB/" stringByAppendingString:n]] = d;
            if (!remote.optimized || ![NSFileManager.defaultManager linkItemAtURL:remote.optimized
                                                                            toURL:dest
                                                                            error:NULL]) {

                writeData(processed, dest);
                if (remote.saved && !remote.offered && !remote.optimized) {
                    NSURL *cache = [remote.saved URLByAppendingPathExtension:@"optimized"];
                    if ([NSFileManager.defaultManager linkItemAtURL:dest toURL:cache error:NULL]) {
                        remote.optimized = cache;
                        remote.optimizedType = ext;
                    }
                }
            }
            [self validateCancelled];
        }
    return [n stringByAppendingString:frag];
}
- (NSString *)physicalAsset:(NSString *)name {
    if (!self.missingIDs[name] || self.dry)
        return name;
    NSString *f = @"folio-unavailable.png";
    if (!self.media[f]) {
        writeData(placeholder(), child(self.epub, f));
        self.media[f] = @"image/png";
    }
    return f;
}

@end
