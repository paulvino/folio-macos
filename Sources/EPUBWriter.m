#import "EnginePrivate.h"
#import "Styles.h"
@implementation BookEngine (EPUBWriter)
- (void)writePackage:(NSDictionary *)m cover:(NSURL *)cover folder:(NSURL *)tmp uuid:(NSString *)uuid {
    NSString *t = m[@"title"], *lang = m[@"language"];
    NSString *cn = self.sourceCover;
    if (!cover && !cn && self.automaticAsset &&
        oneOf(self.media[self.automaticAsset], @[@"image/jpeg", @"image/png"])) {
        NSURL *file = child(self.epub, self.automaticAsset);
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)file, NULL);
        if (src) {
            NSDictionary *info = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
            NSUInteger w = [info[(__bridge NSString *)kCGImagePropertyPixelWidth] unsignedIntegerValue];
            NSUInteger h = [info[(__bridge NSString *)kCGImagePropertyPixelHeight] unsignedIntegerValue];
            if (w >= 240 && h >= 360 && w < h && h <= 2.6 * w)
                cn = self.automaticAsset;
            CFRelease(src);
        }
    }
    if (cover) {
        NSString *ext = cover.pathExtension.lowercaseString;
        if (![@[ @"jpg", @"jpeg", @"png", @"avif", @"gif", @"webp" ] containsObject:ext])
            fail(FolioString(@"cover.format"));
        NSData *d = [NSData dataWithContentsOfURL:cover options:NSDataReadingMappedIfSafe error:NULL];
        if (!d.length || d.length > 30 * 1024 * 1024)
            fail(FolioString(@"cover.read"));
        if (!renderableRaster(d, ext))
            fail(FolioString(@"cover.corrupt"));
        NSString *kind = [ext isEqual:@"jpeg"] ? @"jpg" : ext;
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(d.bytes, (CC_LONG)d.length, digest);
        NSString *asset = self.imageDigests[[NSData dataWithBytes:digest length:sizeof digest]];
        NSData *processed = smallerImage(d, &kind, YES);
        if (!oneOf(kind, @[@"jpg", @"png"]))
            fail(FolioString(@"cover.convert"));
        NSString *mime=mimes()[kind];
        cn=nil;
        CGImageSourceRef source=CGImageSourceCreateWithData((__bridge CFDataRef)d,NULL);
        BOOL still=source && CGImageSourceGetCount(source)==1;
        if (source) CFRelease(source);
        if (asset && still) {
            NSString *bodyType=self.media[asset];
            if ([bodyType isEqual:mime]) {
                // Both representations originate in the same source raster.
                // Keep one bounded copy at cover quality (the JPEG cover encoder
                // is no more lossy than the ordinary illustration encoder).
                NSURL *file=child(self.epub,asset);
                NSData *existing=[NSData dataWithContentsOfURL:file options:NSDataReadingMappedIfSafe error:NULL];
                if (![existing isEqual:processed]) writeData(processed,file);
                if (processed!=d && [kind isEqual:@"jpg"])
                    self.rasterSources[[@"EPUB/" stringByAppendingString:asset]]=d;
                cn=asset;
            } else if ([bodyType isEqual:@"image/png"] && [mime isEqual:@"image/jpeg"]) {
                // A bounded lossless image from the very same source is at
                // least as detailed as the independently encoded JPEG cover.
                cn=asset;
            }
        }
        if (!cn) {
            // Different originals can produce identical final bytes. Equality,
            // not name/path/size alone, proves that this is a safe shared copy.
            for (NSString *n in [self.media.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
                [self validateCancelled];
                if (![self.media[n] isEqual:mime]) continue;
                NSURL *file=child(self.epub,n);
                if ([[NSFileManager.defaultManager attributesOfItemAtPath:file.path error:NULL] fileSize]!=processed.length)
                    continue;
                if ([processed isEqual:[NSData dataWithContentsOfURL:file options:NSDataReadingMappedIfSafe error:NULL]]) {
                    cn=n; break;
                }
            }
        }
        if (!cn) {
            cn = [@"cover" stringByAppendingPathExtension:kind];
            self.media[cn] = mime;
            if (processed != d && [kind isEqual:@"jpg"])
                self.rasterSources[[@"EPUB/" stringByAppendingString:cn]] = d;
            writeData(processed, child(self.epub, cn));
        }
    }
    BOOL hasCover = cn.length > 0;
    if (cn && self.missingIDs[cn]) {
        cn = nil;
        hasCover = NO;
    }
    if (hasCover && ![self.media[cn] hasPrefix:@"image/"])
        fail(FolioString(@"cover.notImage"));
    NSString *top = [NSString stringWithFormat:@"<?xml version=\"1.0\" encoding=\"UTF-8\"?><html "
                                               @"xmlns=\"%@\" xmlns:epub=\"%@\" xml:lang=\"%@\" lang=\"%@\">",
                                               XHTML, OPS, esc(lang), esc(lang)];
    NSString *serviceLanguage=self.bookLanguage ?: lang;
    NSString *coverLabel=esc(FolioBookString(@"book.generated.cover",serviceLanguage));
    NSString *contentsLabel=esc(FolioBookString(@"book.generated.contents",serviceLanguage));
    NSString *pagesLabel=esc(FolioBookString(@"book.generated.pages",serviceLanguage));
    BOOL coverPage = hasCover && (self.manualCover || !self.sourceCoverVisible);
    if (coverPage)
        writeText(
            [NSString stringWithFormat:@"%@<head><title>%@</title><link rel=\"stylesheet\" "
                                       @"href=\"folio-base.css\"/></head><body class=\"folio-cover\"><img "
                                       @"src=\"%@\" alt=\"%@\"/></body></html>",
                                       top, coverLabel, esc(cn), coverLabel],
            child(self.epub, @"cover.xhtml"));
    if (self.progress)
        self.progress((FolioProgress){ .stage = FolioContents });
    NSArray *nav = [self toc];
    NSInteger index = 0;
    NSString *ol = [self renderNav:nav ncx:NO counter:&index];
    NSMutableString *pages = [NSMutableString stringWithFormat:
        @"<nav epub:type=\"page-list\" hidden=\"hidden\"><h2>%@</h2><ol>",pagesLabel];
    NSUInteger page = 0;
    for (NSString *href in self.pageLinks)
        [pages appendFormat:@"<li><a href=\"%@\">%lu</a></li>", esc(href), (unsigned long)++page];
    [pages appendString:@"</ol></nav>"];
    NSString *points = [self renderNav:nav ncx:YES counter:&index];
    writeText(
        [NSString stringWithFormat:@"%@<head><title>%@</title></head><body><nav epub:type=\"toc\" "
                                   @"id=\"toc\"><h1>%@</h1>%@</nav>%@</body></html>",
                                   top, contentsLabel, contentsLabel, ol, pages],
        child(self.epub, @"nav.xhtml"));
    writeText(
        [NSString stringWithFormat:
                      @"<?xml version=\"1.0\" encoding=\"UTF-8\"?><ncx "
                      @"xmlns=\"http://www.daisy.org/z3986/2005/ncx/\" version=\"2005-1\"><head><meta "
                      @"name=\"dtb:uid\" "
                      @"content=\"%@\"/></head><docTitle><text>%@</text></docTitle><navMap>%@</navMap></ncx>",
                      uuid, esc(t), points],
        child(self.epub, @"toc.ncx"));
    writeText(baseStyle, child(self.epub, @"folio-base.css"));
    self.media[@"folio-base.css"] = @"text/css";
    if (self.referenceTypography) {
        writeText(readingStyle, child(self.epub, @"folio-reading.css"));
        self.media[@"folio-reading.css"] = @"text/css";
    }
    NSDateFormatter *df = [NSDateFormatter new];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    df.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss'Z'";
    NSMutableString *opf = [NSMutableString
        stringWithFormat:
            @"<?xml version=\"1.0\" encoding=\"UTF-8\"?><package xmlns=\"http://www.idpf.org/2007/opf\" "
            @"version=\"3.0\" unique-identifier=\"uid\" xml:lang=\"%@\"><metadata "
            @"xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:identifier "
            @"id=\"uid\">%@</dc:identifier><dc:title>%@</dc:title><dc:language>%@</dc:language><meta "
            @"property=\"dcterms:modified\">%@</meta>",
            esc(lang), uuid, esc(t), esc(lang), [df stringFromDate:NSDate.date]];
    for (NSString *k in @[ @"author", @"publisher", @"description" ]) {
        if (trim(m[k]).length) {
            NSString *dc = [k isEqual:@"author"] ? @"creator" : k;
            [opf appendFormat:@"<dc:%@>%@</dc:%@>", dc, esc(m[k]), dc];
        }
    }
    if (hasCover)
        [opf appendString:@"<meta name=\"cover\" content=\"cover-image\"/>"];
    [opf appendString:@"</metadata><manifest><item id=\"nav\" href=\"nav.xhtml\" "
                      @"media-type=\"application/xhtml+xml\" properties=\"nav\"/><item id=\"ncx\" "
                      @"href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml\"/>"];
    NSMutableString *sp = [NSMutableString stringWithString:@"</manifest><spine toc=\"ncx\">"];
    if (coverPage) {
        [opf appendString:
                 @"<item id=\"cover-page\" href=\"cover.xhtml\" media-type=\"application/xhtml+xml\"/>"];
        [sp appendString:@"<itemref idref=\"cover-page\"/>"];
    }
    NSUInteger j = 0;
    for (FolioPart *part in self.parts) {
        NSString *n = part.file;
        NSSet *p = self.props[n];
        NSString *prop =
            p.count ? fmt(@" properties=\"%@\"", [[p.allObjects sortedArrayUsingSelector:@selector(compare:)]
                                                     componentsJoinedByString:@" "])
                    : @"";
        [opf appendFormat:@"<item id=\"c%lu\" href=\"%@\" media-type=\"application/xhtml+xml\"%@/>",
                          (unsigned long)j, n, prop];
        [sp appendFormat:@"<itemref idref=\"c%lu\"/>", (unsigned long)j++];
    }
    j = 0;
    for (NSString *n in [self.media.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        BOOL cv = [n isEqual:cn];
        [opf appendFormat:@"<item id=\"%@\" href=\"%@\" media-type=\"%@\"%@/>",
                          cv ? @"cover-image" : [NSString stringWithFormat:@"r%lu", (unsigned long)j++],
                          esc(n), self.media[n], cv ? @" properties=\"cover-image\"" : @""];
    }
    [opf appendString:sp];
    [opf appendString:@"</spine></package>"];
    writeText(opf, child(self.epub, @"content.opf"));
    if (cover || hasCover) {
        [self.journal stage:FCheckCover];
        NSData *bytes = cn ? [NSData dataWithContentsOfURL:child(self.epub, cn)] : nil;
        NSString *manifest = [NSString stringWithContentsOfURL:child(self.epub, @"content.opf")
                                                     encoding:NSUTF8StringEncoding error:NULL];
        if (!bytes.length || ![manifest containsString:fmt(@"id=\"cover-image\" href=\"%@\"", esc(cn))] ||
            ![manifest containsString:@"properties=\"cover-image\""] ||
            ![manifest containsString:@"<meta name=\"cover\" content=\"cover-image\"/>"] ||
            (cover && !renderableRaster(bytes, cn.pathExtension)))
            fail(FolioString(@"cover.verify"));
        self.journal.checked = YES;
        [self.journal stage:FChecked];
    }
    writeText(@"<?xml version=\"1.0\"?><container version=\"1.0\" "
              @"xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles><rootfile "
              @"full-path=\"EPUB/content.opf\" "
              @"media-type=\"application/oebps-package+xml\"/></rootfiles></container>",
              child(child(tmp, @"META-INF"), @"container.xml"));
}
@end
