#import "EnginePrivate.h"
#import "ProseLayout.h"

// Only inspect the narrative container of a downloaded chapter. Unknown
// wrappers, notes and author-defined classes retain their original layout.
static BOOL proseParagraph(xmlNodePtr p, FolioProseLayout *layout) {
    if ([layout protects:p]) return NO;
    if (![tag(p) isEqual:@"p"] || get(p, @"role").length || get(p, @"epub:type").length ||
        !oneOf(get(p, @"align").lowercaseString, @[@"", @"left", @"justify"]))
        return NO;
    NSString *cl = trim(get(p, @"class"));
    if (cl.length && ![cl isEqual:@"normal"] && ![cl isEqual:@"MsoNormal"] &&
        !([cl hasPrefix:@"p"] && cl.length > 1 &&
          [[cl substringFromIndex:1] rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound))
        return NO;
    NSString *style = get(p, @"style").lowercaseString;
    for (NSString *property in @[@"center", @"right", @"white-space", @"break-", @"float", @"position"])
        if ([style containsString:property]) return NO;
    xmlNodePtr trailing=FolioTrailingAppleBreak(p);
    for (xmlNodePtr c = nextElement(p, p); c; c = nextElement(c, p)) {
        if ([layout protects:c]) return NO;
        if (c==trailing || FolioTransparentPagebreak(c)) continue;
        if (!oneOf(tag(c), @[@"a", @"em", @"strong", @"i", @"b", @"u", @"s", @"span", @"small", @"sub", @"sup", @"q"]))
            return NO;
        if (get(c, @"role").length || get(c, @"epub:type").length) return NO;
    }
    return [contents(p) rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location != NSNotFound;
}

static BOOL plainSpacer(xmlNodePtr n) {
    if ([tag(n) isEqual:@"br"]) return !n->properties;
    if (![tag(n) isEqual:@"p"]) return NO;
    // AO3 exports also repeat align="justify" on otherwise blank paragraphs.
    for (xmlAttrPtr a = n->properties; a; a = a->next)
        if (!xmlStrEqual(a->name, BAD_CAST "align") ||
            !oneOf(get(n, @"align").lowercaseString, @[@"left", @"justify"])) return NO;
    for (xmlNodePtr c = n->children; c; c = c->next) {
        if (c->type == XML_TEXT_NODE && !trim(S(c->content)).length) continue;
        if (![tag(c) isEqual:@"br"] || c->properties) return NO;
    }
    return YES;
}

// Compare separators only within an uninterrupted run of spaced prose.
static NSUInteger gapSize(NSArray<NSValue *> *gap) {
    NSUInteger breaks = 0, paragraphs = 0;
    for (NSValue *value in gap) {
        xmlNodePtr n = value.pointerValue;
        if ([tag(n) isEqual:@"br"]) ++breaks;
        else {
            // Callers admit only blank text and plain, attribute-free br
            // children. Three br inside one p must outweigh one br in a p.
            NSUInteger inside = 0;
            for (xmlNodePtr c=n->children; c; c=c->next)
                if (c->type == XML_ELEMENT_NODE) ++inside;
            paragraphs += MAX((NSUInteger)1, inside);
        }
    }
    // Two standalone line breaks conventionally stand for a blank paragraph.
    return paragraphs + (breaks + 1) / 2;
}

void compactGaps(NSMutableArray<NSArray<NSValue *> *> *gaps) {
    if (gaps.count >= 2) {
        NSUInteger smallest = NSUIntegerMax;
        for (NSArray *gap in gaps) smallest = MIN(smallest, gapSize(gap));
        for (NSArray *gap in gaps) {
            // Keep one visible pause where the source widens its usual gap.
            NSUInteger keep = gapSize(gap) > smallest ? 1 : 0;
            if (keep) {
                xmlNodePtr retained = [(NSValue *)gap.firstObject pointerValue];
                BOOL first = YES;
                for (xmlNodePtr c=retained->children, next; c; c=next) {
                    next=c->next;
                    if (c->type!=XML_ELEMENT_NODE) continue;
                    if (!first) { xmlUnlinkNode(c); xmlFreeNode(c); }
                    first = NO;
                }
            }
            for (NSUInteger i = keep; i < gap.count; ++i) {
                xmlNodePtr node = [gap[i] pointerValue];
                xmlUnlinkNode(node);
                xmlFreeNode(node);
            }
        }
    }
    [gaps removeAllObjects];
}

static void compactProseBlock(xmlNodePtr block, FolioProseLayout *layout) {
    if ([layout protects:block]) return;
    NSMutableArray *gaps = [NSMutableArray array], *gap = nil;
    BOOL prose = NO;
    for (xmlNodePtr n = block->children; n; n = n->next) {
        if (n->type == XML_TEXT_NODE && !trim(S(n->content)).length) continue;
        if (prose && plainSpacer(n) && ![layout protectsSpacer:n]) {
            if (!gap) gap = [NSMutableArray array];
            [gap addObject:[NSValue valueWithPointer:n]];
            continue;
        }
        // An unadorned grouping div can contain another run. Keep runs on
        // either side independent and leave styled or semantic subtrees alone.
        if ([tag(n) isEqual:@"div"] && !n->properties)
            compactProseBlock(n,layout);
        prose = proseParagraph(n,layout);
        if (prose && gap)
            [gaps addObject:gap];
        else
            compactGaps(gaps);
        gap = nil;
        if (prose) {
            xmlNodePtr trailing=FolioTrailingAppleBreak(n);
            if (trailing) { xmlUnlinkNode(trailing); xmlFreeNode(trailing); }
            set(n, @"class", trim([get(n, @"class") stringByAppendingString:@" folio-prose"]));
            // Keep geometry on the paragraph if a reader rewrites ancestor IDs.
            set(n, @"style", [get(n, @"style") stringByAppendingString:
                @";text-indent:1em!important;margin:0!important;padding-top:0!important;padding-bottom:0!important;"]);
        }
    }
    compactGaps(gaps);
}

static void compactChapter(xmlNodePtr body, FolioProseLayout *layout) {
    xmlNodePtr chapters = directTag(body, @"div", nil);
    if (!chapters || ![get(chapters, @"id") isEqual:@"chapters"]) return;
    for (xmlNodePtr n = chapters->children; n; n = n->next) {
        xmlNodePtr block = n;
        // planAO3 also accepts legacy chapter-N / chapter_N sections.
        if (oneOf(tag(n), @[@"div", @"section", @"article"]) &&
            [get(n, @"id") rangeOfString:@"^chapter[-_][0-9]+$"
                                 options:NSRegularExpressionSearch].location != NSNotFound)
            block = directTag(n, @"div", @"userstuff");
        if ([tag(block) isEqual:@"div"] &&
            oneOf(trim(get(block, @"class")), @[@"userstuff", @"userstuff module", @"module userstuff"]) &&
            !get(block, @"role").length && !get(block, @"epub:type").length)
            compactProseBlock(block,layout);
    }
}

// For srcset-only images prefer the smallest variant at least as wide as the
// reader target, otherwise the largest available.
static NSString *readerCandidate(NSString *source, NSString *original) {
    if ([source.lowercaseString hasPrefix:@"data:"])
        return [source componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
            .firstObject;
    NSString *choice = nil;
    double best = DBL_MAX, originalWidth = 0, selectedWidth = 0;
    for (NSString *part in [source componentsSeparatedByString:@","]) {
        NSArray *fields =
            [trim(part) componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSString *url = fields.firstObject, *descriptor = fields.lastObject;
        if (!url.length)
            continue;
        double width =
            fields.count == 1 ? 540 : descriptor.doubleValue * ([descriptor hasSuffix:@"x"] ? 540 : 1);
        if (!isfinite(width) || width <= 0)
            continue;
        if (original && ![descriptor hasSuffix:@"w"])
            continue;
        if ([url isEqual:original])
            originalWidth = width;
        double score = width >= FolioImageEdge ? width - FolioImageEdge : 1000000 + FolioImageEdge - width;
        if (score < best) {
            best = score;
            selectedWidth = width;
            choice = url;
        }
    }
    if (original && (selectedWidth >= originalWidth || selectedWidth < FolioImageEdge))
        return nil;
    return choice;
}
// A lone portrait before the first chapter's prose is a conservative fallback.
static BOOL opensChapter(xmlNodePtr image) {
    for (xmlNodePtr n = image; n; n = n->parent) {
        if ([tag(n) isEqual:@"div"] && hasClass(n, @"userstuff") && ![get(n, @"id") isEqual:@"chapters"])
            return YES;
        for (xmlNodePtr prev = n->prev; prev; prev = prev->prev)
            if ((prev->type == XML_ELEMENT_NODE || prev->type == XML_TEXT_NODE) && trim(contents(prev)).length)
                return NO;
    }
    return NO;
}

@implementation BookEngine (XHTMLSerializer)
- (NSString *)optionalImage:(NSString *)ref at:(NSURL *)u {
    @try {
        NSString *asset = [self asset:ref at:u];
        return asset.length ? asset : nil;
    } @catch (NSException *error) {
        if (![error.name isEqual:@"FolioUnavailableResource"] || (!self.allowPlaceholders && !self.dry))
            @throw;
        [self note:error.reason];
        return nil;
    }
}
// A candidate can be unused, missing or rejected by the renderer. Its ordinal is
// nevertheless a property of the unchanged source; registering it does no I/O.
- (void)reserveCoverSlot:(NSString *)raw {
    NSString *ref = trim(raw);
    if (![ref.lowercaseString hasPrefix:@"data:"] &&
        ([ref hasPrefix:@"//"] || [NSURLComponents componentsWithString:ref].scheme.length)) {
        [self.imageJob.coverReferences addObject:ref];
        [self sourceSlot:ref];
    }
}
- (NSString *)declaredCover:(NSString *)ref at:(NSURL *)u {
    self.readingCoverReference = YES;
    @try {
        return [self optionalImage:ref at:u];
    } @finally {
        self.readingCoverReference = NO;
    }
}
static NSArray *builtTags(void) {
    static NSArray *a;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        a = [@"html head body article section nav aside main header footer hgroup address h1 h2 h3 h4 h5 h6 "
             @"p br hr div span b strong i em u s small sup sub ins del mark kbd samp var code pre a ol ul "
             @"li dl dt dd figure figcaption img table caption colgroup col thead tbody tfoot tr td th "
             @"blockquote q cite abbr dfn bdi bdo wbr time ruby rt rp details summary link style title meta "
             @"picture source center font big strike tt" componentsSeparatedByString:@" "];
    });
    return a;
}
// Synthetic pages have stable positions across font changes. Keep markers out
// of foreign content and never cut a composed character or an XML entity.
- (void)appendPageMarker:(NSMutableString *)out {
    NSUInteger number = self.pageLinks.count + 1;
    NSString *anchor = [NSString stringWithFormat:@"folio-page-%lu", (unsigned long)number];
    while ([self.ids[self.currentPart] containsObject:anchor])
        anchor = [anchor stringByAppendingString:@"x"];
    [self.pageLinks addObject:[NSString stringWithFormat:@"%@#%@", self.currentPart, anchor]];
    [out appendFormat:@"<span epub:type=\"pagebreak\" role=\"doc-pagebreak\" id=\"%@\" title=\"%lu\"></span>",
                      anchor, (unsigned long)number];
    self.pageLength = 0;
    self.pageLineBreaks = 0;
}
- (void)appendPagedText:(NSString *)text into:(NSMutableString *)out {
    const NSUInteger target = 1850;
    // A word-boundary extension may consume the entire previous text node.
    // Never grant another extension on a full page. Wait for actual text so
    // a trailing break cannot create an empty final page.
    if (self.pageLength >= target || self.pageLineBreaks >= 40)
        [self appendPageMarker:out];
    NSUInteger start = 0;
    while (text.length - start > target - self.pageLength) {
        NSUInteger end = start + target - self.pageLength;
        NSRange space = [text rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet
                                              options:0 range:NSMakeRange(end, MIN(80, text.length - end))];
        if (space.location != NSNotFound)
            end = NSMaxRange(space);
        if (end)
            end = NSMaxRange([text rangeOfComposedCharacterSequenceAtIndex:end - 1]);
        if (end >= text.length) {
            self.pageLength = target;
            [out appendString:esc([text substringFromIndex:start])];
            return;
        }
        [out appendString:esc([text substringWithRange:NSMakeRange(start, end - start)])];
        [self appendPageMarker:out];
        start = end;
    }
    self.pageLength += text.length - start;
    [out appendString:esc([text substringFromIndex:start])];
}
- (void)appendNode:(xmlNodePtr)n at:(NSURL *)u inlineNS:(NSString *)inNS into:(NSMutableString *)out {
    static NSArray *blockedTags;
    static NSArray *ignoredTags;
    static NSArray *animationTags;
    static NSDictionary *svgNames;
    static NSArray *legacyTags;
    static NSArray *simpleTags;
    static NSDictionary *svgAttrs;
    static NSArray *resourceAttrs;
    static NSArray *emptyElements;
    static NSArray *floatValues;
    static NSArray *alignValues;
    static NSArray *legacyFormatting;
    static NSDictionary *legacyStyles;
    static NSArray *fontAttrs;
    static NSArray *voidTags;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        blockedTags = @[
            @"script", @"noscript", @"iframe", @"frame", @"frameset", @"object", @"embed", @"canvas",
            @"audio", @"video", @"form", @"input", @"select", @"button", @"textarea"
        ];
        ignoredTags = @[ @"head", @"title", @"meta", @"base" ];
        animationTags =
            @[ @"animate", @"animatemotion", @"animatetransform", @"animatecolor", @"set", @"discard" ];
        svgNames = @{
            @"lineargradient" : @"linearGradient",
            @"radialgradient" : @"radialGradient",
            @"clippath" : @"clipPath",
            @"textpath" : @"textPath",
            @"foreignobject" : @"foreignObject",
            @"fegaussianblur" : @"feGaussianBlur"
        };
        legacyTags = @[ @"center", @"font", @"big", @"strike", @"tt" ];
        simpleTags = @[
            @"p", @"em", @"strong", @"i", @"b", @"div", @"span", @"blockquote", @"ul", @"li", @"ol", @"h1",
            @"h2", @"h3"
        ];
        svgAttrs = @{
            @"viewbox" : @"viewBox",
            @"preserveaspectratio" : @"preserveAspectRatio",
            @"gradientunits" : @"gradientUnits",
            @"gradienttransform" : @"gradientTransform",
            @"patternunits" : @"patternUnits",
            @"stddeviation" : @"stdDeviation",
            @"attributename" : @"attributeName"
        };
        resourceAttrs = @[ @"href", @"xlink:href", @"poster", @"background", @"src" ];
        emptyElements = @[ @"img", @"br", @"hr", @"wbr", @"col", @"link" ];
        floatValues = @[ @"left", @"right" ];
        alignValues = @[ @"left", @"right", @"center", @"justify", @"start", @"end" ];
        legacyFormatting = @[ @"center", @"font", @"big", @"strike", @"tt" ];
        legacyStyles = @{
            @"center" : @"text-align:center;",
            @"big" : @"font-size:larger;",
            @"strike" : @"text-decoration:line-through;",
            @"tt" : @"font-family:monospace;"
        };
        fontAttrs = @[ @"color", @"face", @"size" ];
        voidTags = @[ @"img", @"br", @"hr", @"wbr", @"col", @"link" ];
    });
    if ((++self.visits & 511) == 0)
        [self validateCancelled];
    if (n->type == XML_TEXT_NODE || n->type == XML_CDATA_SECTION_NODE) {
        if (out && !inNS && self.pageLinks && ![tag(n->parent) isEqual:@"title"] && trim(S(n->content)).length)
            [self appendPagedText:S(n->content) into:out];
        else if (out)
            [out appendString:esc(S(n->content))];
        return;
    }
    if (n->type != XML_ELEMENT_NODE)
        return;
    NSString *t = tag(n);
    if ([blockedTags containsObject:t]) {
        if (![t isEqual:@"noscript"])
            [self note:fmt(FolioString(@"html.interactive"), t)];
        if (![t isEqual:@"form"] && ![t isEqual:@"noscript"])
            return;
        for (xmlNodePtr c = n->children; c; c = c->next)
            if (out || c->type == XML_ELEMENT_NODE)
                [self appendNode:c at:u inlineNS:inNS into:out];
        return;
    }
    if ([ignoredTags containsObject:t] && !([inNS isEqual:@"svg"] && [t isEqual:@"title"]))
        return;
    if ([t isEqual:@"link"] && ![lname(get(n, @"rel")) containsString:@"stylesheet"])
        return;
    NSString *d = self.currentPart;
    NSString *ns = inNS;
    BOOL startsSVG = [t isEqual:@"svg"], startsMath = [t isEqual:@"math"];
    if (startsSVG || startsMath) {
        ns = startsSVG ? @"svg" : @"mathml";
        [self.props[d] addObject:ns];
    }
    NSString *outTag = t;
    if ([ns isEqual:@"svg"]) {
        if ([animationTags containsObject:t])
            fail(FolioString(@"svg.animation"));
        NSDictionary *fix = svgNames;
        outTag = fix[t] ?: S(n->name);
        if ([t isEqual:@"foreignobject"]) {
            [self note:FolioString(@"svg.object")];
            return;
        }
    } else if (!ns.length) {
        if ([legacyTags containsObject:t])
            outTag = [t isEqual:@"center"] ? @"div" : @"span";
        else if (![builtTags() containsObject:t]) {
            [self note:fmt(FolioString(@"html.tag"), t)];
            outTag = @"span";
        }
    }
    if (!out && !n->properties && !ns.length && oneOf(t, simpleTags)) {
        for (xmlNodePtr c = n->children; c; c = c->next)
            if (c->type == XML_ELEMENT_NODE)
                [self appendNode:c at:u inlineNS:nil into:nil];
        return;
    }
    if (!n->properties && !startsSVG && !startsMath && !ns.length && oneOf(t, simpleTags)) {
        if (out)
            [out appendFormat:@"<%@>", t];
        for (xmlNodePtr c = n->children; c; c = c->next)
            if (out || c->type == XML_ELEMENT_NODE)
                [self appendNode:c at:u inlineNS:nil into:out];
        if (out)
            [out appendFormat:@"</%@>", t];
        if (out && [t isEqual:@"p"] && self.pageLength)
            self.pageLineBreaks++;
        return;
    }
    NSMutableDictionary *attrs = [NSMutableDictionary dictionary];
    NSString *srcset = @"";
    for (xmlAttrPtr a = n->properties; a; a = a->next) {
        NSString *an = S(a->name);
        if (a->ns) {
            // The input prefix is an alias, not the namespace. Only emit
            // attributes in vocabularies declared by the generated document.
            NSString *uri=S(a->ns->href);
            NSString *prefix=[uri isEqual:OPS] ? @"epub" :
                ([uri isEqual:@"http://www.w3.org/1999/xlink"] ? @"xlink" :
                 ([uri isEqual:@"http://www.w3.org/XML/1998/namespace"] ? @"xml" : nil));
            if (!prefix) continue;
            an=[NSString stringWithFormat:@"%@:%@",prefix,an];
        }
        if ([an hasPrefix:@"xmlns"] || [an.lowercaseString hasPrefix:@"on"] ||
            [an isEqual:@"contenteditable"] || [an isEqual:@"xml:base"] || [an isEqual:@"integrity"] ||
            [an isEqual:@"crossorigin"] || [an isEqual:@"loading"])
            continue;
        if ([an containsString:@":"] && ![an hasPrefix:@"xml:"] && ![an hasPrefix:@"xlink:"] &&
            ![an hasPrefix:@"epub:"])
            continue;
        xmlChar *val = xmlNodeListGetString(n->doc, a->children, 1);
        NSString *v = S(val);
        xmlFree(val);
        if (!v.length && ([an isEqual:@"id"] || ([t isEqual:@"a"] && [an isEqual:@"name"]))) continue;
        if ([t isEqual:@"img"] &&
            ([an isEqual:@"data-src"] || [an isEqual:@"data-original"] || [an isEqual:@"data-srcset"]))
            continue;
        if ([t isEqual:@"img"] && [an isEqual:@"src"] &&
            (!trim(v).length || ([v.lowercaseString hasPrefix:@"data:image/gif;base64,r0lgodlhaqab"] &&
            (get(n, @"data-src").length || get(n, @"data-original").length || get(n, @"data-srcset").length))))
            continue;
        // Prefer an explicitly sized, same-origin variant when the full URL is
        // itself listed as a larger candidate. Leave signed URLs untouched.
        if ([t isEqual:@"img"] && [an isEqual:@"src"] && [v.lowercaseString hasPrefix:@"https://"]) {
            NSString *variants = get(n, @"srcset");
            if (variants.length && [variants containsString:[v stringByAppendingString:@" "]]) {
                NSString *candidate = readerCandidate(variants, v);
                NSURL *original = [NSURL URLWithString:v];
                NSURL *alternate = candidate.length ? [NSURL URLWithString:candidate] : nil;
                if (imageRequestURL(v) && [alternate.scheme.lowercaseString isEqual:@"https"] &&
                    [alternate.host.lowercaseString isEqual:original.host.lowercaseString] &&
                    !alternate.user && !alternate.password && !alternate.port)
                    v = alternate.absoluteString;
            }
        }
        if ([an isEqual:@"srcset"]) {
            srcset = v;
            continue;
        }
        if ([an isEqual:@"style"])
            v = [self css:v from:u];
        else if ([ns isEqual:@"svg"] &&
                 [v rangeOfString:@"url(" options:NSCaseInsensitiveSearch].location != NSNotFound)
            v = [self css:v from:u];
        else if ([t isEqual:@"img"] && [an isEqual:@"src"])
            v = [self optionalImage:v at:u] ?: @"";
        else if ([an isEqual:@"src"] || [an isEqual:@"background"] || [an isEqual:@"poster"])
            v = [self asset:v at:u];
        else if ([an isEqual:@"href"] || [an isEqual:@"xlink:href"]) {
            if ([t isEqual:@"a"]) {
                @try {
                    v = [self anchor:v at:u];
                } @catch (NSException *error) {
                    if (![error.name isEqual:@"FolioUnavailableResource"])
                        @throw;
                    if (!self.dry || self.pictures) {
                        self.journal.partial = YES;
                        [self.journal event:FText slot:0 attempts:0 failure:FResource];
                    }
                    [self note:FolioString(@"link.unavailable")];
                    continue;
                }
                if (!v.length)
                    continue;
            } else if ([t isEqual:@"link"] || ns.length) {
                if ([t isEqual:@"link"] &&
                    ([NSURLComponents componentsWithString:v].scheme.length || [v hasPrefix:@"//"])) {
                    [self note:FolioString(@"css.external")];
                    return;
                }
                if (ns.length && ![t isEqual:@"image"] &&
                    ([NSURLComponents componentsWithString:v].scheme.length || [v hasPrefix:@"//"])) {
                    [self note:FolioString(@"svg.link")];
                    continue;
                }
                v = [self asset:v at:u];
            }
        }
        if ([ns isEqual:@"svg"]) {
            NSDictionary *fix = svgAttrs;
            an = fix[an] ?: an;
        }
        if (!([t isEqual:@"img"] && [an isEqual:@"src"]) && oneOf(an, resourceAttrs))
            v = [self physicalAsset:v];
        attrs[an] = v;
    }
    if ([t isEqual:@"picture"] || [t isEqual:@"source"] || srcset.length) {
        if (srcset.length || [t isEqual:@"picture"])
            [self note:FolioString(@"html.responsive")];
    }
    if ([t isEqual:@"source"])
        return;
    if ([t isEqual:@"img"]) {
        [self.journal images:++self.imageCount];
        if (![attrs[@"src"] length] || [attrs[@"src"] hasPrefix:@"#"]) {
            NSString *lazy = trim(get(n, @"data-src"));
            if (!lazy.length)
                lazy = trim(get(n, @"data-original"));
            if (!srcset.length)
                srcset = get(n, @"data-srcset");
            if (!lazy.length) {
                if (!srcset.length && [tag(n->parent) isEqual:@"picture"]) {
                    xmlNodePtr source = first(n->parent->children, @"source");
                    if (source)
                        srcset = get(source, @"srcset");
                }
                lazy = readerCandidate(srcset, nil);
            }
            if (trim(lazy).length)
                attrs[@"src"] = [self optionalImage:lazy at:u];
        }
        NSString *src = attrs[@"src"] ?: @"";
        BOOL missing = !src.length || [src hasPrefix:@"#"];
        // Interactive exports have already shown the download report. Keep only the author's text.
        if (missing || (self.reviewed && self.missingIDs[src])) {
            if (missing) {
                self.skippedImages++;
                if (!self.dry || self.pictures) {
                    self.journal.partial = YES;
                    [self.journal event:FEmpty slot:self.imageCount attempts:0 failure:FNone];
                }
            }
            NSString *alt = trim(attrs[@"alt"]);
            if ([attrs[@"id"] length])
                [out appendFormat:@"<span id=\"%@\">%@</span>", esc(attrs[@"id"]), esc(alt)];
            else if (alt.length)
                [out appendString:esc(alt)];
            return;
        }
        if (n == self.automaticCover && !self.missingIDs[src])
            self.automaticAsset = src;
        if (!attrs[@"alt"])
            attrs[@"alt"] = @"";
        if (self.missingIDs[src]) {
            NSString *alt = trim(attrs[@"alt"]);
            NSString *message =
                [NSString stringWithFormat:FolioBookString(@"book.generated.image",self.bookLanguage), self.missingIDs[attrs[@"src"]],
                                           alt.length ? [@" — " stringByAppendingString:alt] : @""];
            NSString *i =
                [attrs[@"id"] length] ? [NSString stringWithFormat:@" id=\"%@\"", esc(attrs[@"id"])] : @"";
            [out appendFormat:@"<span%@ class=\"folio-unavailable\">[%@]</span>", i, esc(message)];
            return;
        }
    }
    if (!out) {
        if ([t isEqual:@"style"])
            [self styleSheet:contents(n) from:u];
        else if (!oneOf(t, emptyElements))
            for (xmlNodePtr c = n->children; c; c = c->next)
                if (out || c->type == XML_ELEMENT_NODE)
                    [self appendNode:c at:u inlineNS:ns into:nil];
        return;
    }
    NSString *al = [attrs[@"align"] lowercaseString];
    if (al.length) {
        [attrs removeObjectForKey:@"align"];
        NSString *extra = nil;
        if ([t isEqual:@"img"]) {
            if ([al isEqual:@"center"])
                extra = @"display:block;margin-left:auto;margin-right:auto;";
            else if ([floatValues containsObject:al])
                extra = [NSString stringWithFormat:@"float:%@;", al];
        } else if ([alignValues containsObject:al])
            extra = [NSString stringWithFormat:@"text-align:%@;", al];
        if (extra)
            attrs[@"style"] = [extra stringByAppendingString:attrs[@"style"] ?: @""];
    }
    if ([t isEqual:@"a"] && !attrs[@"id"] && [attrs[@"name"] length])
        attrs[@"id"] = attrs[@"name"];
    if ([t isEqual:@"a"])
        [attrs removeObjectForKey:@"name"];
    if ([t isEqual:@"a"] && !attrs[@"href"])
        [attrs removeObjectsForKeys:@[
            @"rel", @"target", @"download", @"hreflang", @"type", @"referrerpolicy", @"ping"
        ]];
    if ([legacyFormatting containsObject:t]) {
        NSString *extra = legacyStyles[t] ?: @"";
        if ([t isEqual:@"font"]) {
            if ([attrs[@"color"] length])
                extra = [extra stringByAppendingFormat:@"color:%@;", attrs[@"color"]];
            if ([attrs[@"face"] length])
                extra = [extra stringByAppendingFormat:@"font-family:%@;", attrs[@"face"]];
            if ([attrs[@"size"] length])
                [self note:FolioString(@"html.font")];
            for (NSString *k in fontAttrs)
                [attrs removeObjectForKey:k];
        }
        attrs[@"style"] = [extra stringByAppendingString:attrs[@"style"] ?: @""];
    }
    if ([t isEqual:@"picture"])
        outTag = @"span";
    NSMutableString *r = out;
    [r appendFormat:@"<%@", outTag];
    if (startsSVG)
        [r appendString:@" xmlns=\"http://www.w3.org/2000/svg\""];
    if (startsMath)
        [r appendString:@" xmlns=\"http://www.w3.org/1998/Math/MathML\""];
    for (NSString *k in [[attrs allKeys] sortedArrayUsingSelector:@selector(compare:)])
        [r appendFormat:@" %@=\"%@\"", k, esc(attrs[k])];
    if ([voidTags containsObject:t]) {
        if (out && !ns && [t isEqual:@"br"] && self.pageLength)
            self.pageLineBreaks++;
        [r appendString:@" />"];
        return;
    }
    [r appendString:@">"];
    if (out && [t isEqual:@"body"])
        [self appendPageMarker:out];
    if ([t isEqual:@"style"])
        [r appendString:esc([self styleSheet:contents(n) from:u])];
    else
        for (xmlNodePtr c = n->children; c; c = c->next)
            if (out || c->type == XML_ELEMENT_NODE)
                [self appendNode:c at:u inlineNS:ns into:out];
    [r appendFormat:@"</%@>", outTag];
    if (out && !ns && [t isEqual:@"p"] && self.pageLength)
        self.pageLineBreaks++;
    return;
}
- (void)indexParts {
    self.ids = [NSMutableDictionary dictionary];
    self.outputIDs = [NSMutableDictionary dictionary];
    self.owner = [NSMutableDictionary dictionary];
    self.ambiguous = [NSMutableSet set];
    self.selectorIDs = [NSMutableDictionary dictionary];
    self.selectorVariants = [NSMutableDictionary dictionary];
    self.generatedSelectorIDs = [NSMutableSet set];
    NSMutableSet *reserved = [NSMutableSet set];
    NSMutableDictionary *partAnchors = [NSMutableDictionary dictionary];
    for (FolioPart *p in self.parts) {
        NSMutableSet *local = [NSMutableSet set];
        self.ids[p.file] = local;
        NSMutableDictionary *mapped = [NSMutableDictionary dictionary];
        self.outputIDs[p.file] = mapped;
        NSMutableArray<NSValue *> *anchors = [NSMutableArray array];
        partAnchors[p.file] = anchors;
        FOR_TREE (n, p.body) {
            if (!self.mayHaveAssets && (n->properties || !xmlStrcasecmp(n->name, BAD_CAST "style"))) {
                if (!xmlStrcasecmp(n->name, BAD_CAST "style") || !xmlStrcasecmp(n->name, BAD_CAST "svg"))
                    self.mayHaveAssets = YES;
                for (xmlAttrPtr attr = n->properties; attr && !self.mayHaveAssets; attr = attr->next) {
                    const char *name = (const char *)attr->name;
                    if (!strcasecmp(name, "src") || !strcasecmp(name, "srcset") ||
                        !strcasecmp(name, "style") || !strcasecmp(name, "data-src") ||
                        !strcasecmp(name, "data-srcset") || !strcasecmp(name, "data-original") ||
                        !strcasecmp(name, "background") || !strcasecmp(name, "poster") ||
                        (!strcasecmp(name, "href") &&
                         (xmlStrcasecmp(n->name, BAD_CAST "a") ||
                          [get(n, @"href").lowercaseString containsString:@".css"])))
                        self.mayHaveAssets = YES;
                }
            }
            if ((++self.visits & 1023) == 0)
                [self validateCancelled];
            NSString *i = anchorID(n);
            if (!i.length)
                continue;
            [reserved addObject:i];
            if ([tag(n) isEqual:@"a"] && get(n,@"name").length)
                [reserved addObject:get(n,@"name")];
            [anchors addObject:[NSValue valueWithPointer:n]];
            if ([local containsObject:i]) continue;
            [local addObject:i];
            if (!self.owner[i])
                self.owner[i] = p.file;
            else if (!([i isEqual:@"chapters"] && n->parent == p.body && [p.role isEqual:@"chapter"]))
                [self.ambiguous addObject:i];
        }
    }
    // Reserve all source IDs globally. The same invalid ID in two different
    // chapters uses one CSS selector name, but a second occurrence *within*
    // a chapter needs a distinct ID. Its link still points to the first.
    NSUInteger serial = 0;
    for (FolioPart *p in self.parts) {
        NSMutableSet *local = self.ids[p.file];
        NSMutableDictionary *mapped = self.outputIDs[p.file];
        NSMutableSet *emitted = [NSMutableSet set];
        for (NSValue *entry in partAnchors[p.file]) {
            xmlNodePtr n = entry.pointerValue;
            NSString *raw = anchorID(n), *outID = raw;
            BOOL duplicate = [emitted containsObject:raw];
            BOOL invalid = [raw rangeOfCharacterFromSet:
                              [NSCharacterSet characterSetWithCharactersInString:@" \t\n\r\f"]].location != NSNotFound;
            if (duplicate || invalid) {
                outID = duplicate ? nil : self.selectorIDs[raw];
                if (!outID) {
                    do { outID = [NSString stringWithFormat:@"folio-anchor-%lu",(unsigned long)++serial]; }
                    while ([reserved containsObject:outID]);
                    [reserved addObject:outID];
                    [self.generatedSelectorIDs addObject:outID];
                }
                NSMutableSet *variants = self.selectorVariants[raw];
                if (!variants) {
                    variants=[NSMutableSet set];
                    if (duplicate && !invalid) [variants addObject:raw];
                    self.selectorVariants[raw]=variants;
                }
                [variants addObject:outID];
                set(n, @"id", outID);
                if (!duplicate) {
                    mapped[raw] = outID;
                    self.selectorIDs[raw] = outID;
                }
            }
            [emitted addObject:raw];
            if ([tag(n) isEqual:@"a"]) {
                NSString *alias = get(n,@"name");
                // A real source id/name target takes precedence over an alias.
                if (alias.length && ![alias isEqual:raw] && ![local containsObject:alias]) {
                    [local addObject:alias];
                    mapped[alias] = outID;
                    if (!self.owner[alias]) self.owner[alias] = p.file;
                    else [self.ambiguous addObject:alias];
                }
            }
        }
    }
}
- (void)emitParts:(xmlNodePtr)root meta:(NSDictionary *)m {
    NSURL *u = self.original;
    xmlNodePtr head = directTag(root, @"head", nil);
    NSMutableString *styles = [NSMutableString string];
    self.currentPart = self.parts.firstObject.file;
    for (xmlNodePtr c = head ? head->children : NULL; c; c = c->next) {
        NSString *t = tag(c);
        if ([t isEqual:@"base"] && get(c, @"href").length)
            fail(FolioString(@"html.base"));
        if ([t isEqual:@"style"] || [t isEqual:@"link"])
            [self appendNode:c at:u inlineNS:nil into:self.dry ? nil : styles];
        if ([t isEqual:@"link"] && [lname(get(c, @"rel")) isEqual:@"cover"] && get(c, @"href").length) {
            NSString *candidate = get(c, @"href");
            [self reserveCoverSlot:candidate];
            if (!self.manualCover && !self.sourceCover.length)
                self.sourceCover = [self declaredCover:candidate at:u];
        }
    }
    if (self.mayHaveAssets) {
        NSString *candidate = @"";
        if (head) {
            FOR_TREE (n, head) {
                if ([tag(n) isEqual:@"meta"] &&
                    oneOf(get(n, @"name").lowercaseString, @[ @"cover", @"cover-image", @"epub:cover" ])) {
                    candidate = trim(get(n, @"content"));
                    break;
                }
            }
        }
        BOOL explicitId = [candidate hasPrefix:@"#"];
        if (explicitId) {
            candidate = [candidate substringFromIndex:1];
            // Interpret fragments consistently with LinkResolver, and look them
            // up against the original source IDs, not generated IDs.
            candidate = candidate.stringByRemovingPercentEncoding ?: candidate;
        }
        NSString *ref = self.sourceCover.length ? @"" : candidate;
        NSUInteger imageCount = 0;
        for (FolioPart *p in self.parts) {
            NSString *candidateID = candidate.length && [self.ids[p.file] containsObject:candidate]
                ? (self.outputIDs[p.file][candidate] ?: candidate) : nil;
            FOR_TREE (n, p.body) {
                if ((++self.visits & 1023) == 0)
                    [self validateCancelled];
                if (xmlStrcasecmp(n->name, BAD_CAST "img"))
                    continue;
                if (!self.manualCover && !self.dry && ++imageCount == 1 &&
                    [p.file isEqual:@"chapter-0001.xhtml"] && opensChapter(n))
                    self.automaticCover = n;
                BOOL semantic = [get(n, @"role").lowercaseString isEqual:@"doc-cover"] ||
                                [get(n, @"epub:type").lowercaseString isEqual:@"cover"];
                BOOL matchesId = candidateID && [candidateID isEqual:anchorID(n)];
                NSString *src = get(n, @"src");
                if (!(semantic || matchesId) || !src.length) continue;
                [self reserveCoverSlot:src];
                if (!self.manualCover && !self.sourceCoverVisible && (semantic || (ref.length && matchesId))) {
                    self.sourceCover = [self declaredCover:src at:u];
                    self.sourceCoverVisible = YES;
                    ref = @"";
                }
            }
        }
        if (!explicitId) [self reserveCoverSlot:candidate];
        if (imageCount != 1 || self.sourceCover.length || ref.length)
            self.automaticCover = NULL;
        if (!self.manualCover && !self.sourceCover.length && ref.length) {
            if (explicitId)
                [self note:FolioString(@"cover.notFound")];
            else
                self.sourceCover = [self declaredCover:ref at:u];
        }
    }
    FolioProseLayout *layout=nil;
    if (!self.dry) {
        // materialize() nests each staged body below a temporary source
        // body to keep ownership in one libxml document. That parent does
        // not exist in the EPUB, so e.g. html > body > #chapters otherwise
        // never matches. Present each body as the root's direct child for
        // the bounded child/descendant matcher, then restore ownership.
        // The supported selectors cannot relate separate sibling bodies.
        xmlNodePtr sourceBody=directTag(root,@"body",nil);
        @try {
            for (FolioPart *p in self.parts) {
                if (!sourceBody || p.body->parent!=sourceBody) fail(FolioString(@"html.invalid"));
                NSString *cl=trim(get(p.body,@"class"));
                if (!hasClass(p.body,@"folio-reading"))
                    set(p.body,@"class",trim([cl stringByAppendingString:@" folio-reading folio-ao3"]));
                xmlUnlinkNode(p.body);
                xmlAddChild(root,p.body);
            }
            layout=[[FolioProseLayout alloc] initWithRoot:root path:@"source" resolve:^NSString *(NSString *base,NSString *href) {
                // Only inspect local CSS already admitted and materialized by the
                // resource loader. Never fetch something just to inspect layout.
                NSString *asset=nil;
                if (![base isEqual:@"source"]) asset=href;
                else if ([href.lowercaseString hasPrefix:@"data:"]) asset=self.assets[href];
                else if (href.length && ![href hasPrefix:@"//"] && ![NSURLComponents componentsWithString:href].scheme.length) {
                    NSString *ref=[[href componentsSeparatedByString:@"#"].firstObject componentsSeparatedByString:@"?"].firstObject;
                    @try { asset=self.assets[key([self local:ref at:u])]; }
                    @catch (NSException *error) {
                        if (![error.name isEqual:@"FolioUnavailableResource"]) @throw;
                    }
                } else return @"external-omitted";
                return [self.media[asset ?: @""] isEqual:@"text/css"] ? asset : nil;
            } load:^NSString *(NSString *asset) {
                if ([asset isEqual:@"external-omitted"]) return @"";
                NSURL *file=child(self.epub,asset);
                NSNumber *size=nil;
                if (![file getResourceValue:&size forKey:NSURLFileSizeKey error:NULL] || size.unsignedLongLongValue>1024*1024) return nil;
                return [NSString stringWithContentsOfURL:file encoding:NSUTF8StringEncoding error:NULL];
            }];
        } @finally {
            for (FolioPart *p in self.parts) {
                if (p.body->parent==root) {
                    xmlUnlinkNode(p.body);
                    xmlAddChild(sourceBody,p.body);
                }
            }
        }
        if (layout.uncertain) [self note:FolioString(@"epub.proseCSS")];
    }
    [styles appendString:@"<link rel=\"stylesheet\" href=\"folio-reading.css\"/>"];
    NSMutableString *rootAttrs = [NSMutableString string];
    for (NSString *k in @[ @"class", @"dir", @"style" ])
        if (get(root, k).length) {
            NSString *v = get(root, k);
            if ([k isEqual:@"style"])
                v = [self css:v from:u];
            [rootAttrs appendFormat:@" %@=\"%@\"", k, esc(v)];
        }
    self.pageLinks = self.dry ? nil : [NSMutableArray array];
    NSUInteger partIndex = 0;
    for (FolioPart *p in self.parts)
        @autoreleasepool {
            [self validateCancelled];
            self.currentPart = p.file;
            ++partIndex;
            if (!self.dry && self.progress &&
                (partIndex == 1 || partIndex == self.parts.count ||
                 partIndex % MAX(1, self.parts.count / 100) == 0))
                self.progress((FolioProgress){ FolioRenderPart, partIndex, self.parts.count });
            NSString *cl = trim(get(p.body, @"class"));
            if (!hasClass(p.body, @"folio-reading"))
                set(p.body, @"class",
                    [[cl stringByAppendingString:@" folio-reading folio-ao3"]
                        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]);
            NSMutableString *body = self.dry ? nil : [NSMutableString string];
            if (!self.dry && [p.file hasPrefix:@"chapter-"]) compactChapter(p.body,layout);
            [self appendNode:p.body at:u inlineNS:nil into:body];
            if (self.dry)
                continue;
            if ([p.file isEqual:@"chapter-0001.xhtml"])
                self.automaticCover = NULL;
            xmlUnlinkNode(p.body);
            xmlFreeNode(p.body);
            p.body = NULL;
            NSString *txt = p.label.length ? p.label : m[@"title"];
            NSString *html =
                [NSString stringWithFormat:@"<?xml version=\"1.0\" encoding=\"UTF-8\"?><html xmlns=\"%@\" "
                                           @"xmlns:epub=\"%@\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" "
                                           @"xml:lang=\"%@\" lang=\"%@\"%@><head><title>%@</title><link "
                                           @"rel=\"stylesheet\" href=\"folio-base.css\"/>%@</head>%@</html>",
                                           XHTML, OPS, esc(m[@"language"]), esc(m[@"language"]), rootAttrs,
                                           esc(txt), styles, body];
            NSData *bytes = [html dataUsingEncoding:NSUTF8StringEncoding];
            xmlDocPtr rendered = xmlReadMemory(bytes.bytes, (int)bytes.length, NULL, NULL,
                                               XML_PARSE_NONET | XML_PARSE_NOERROR | XML_PARSE_NOWARNING);
            if (!rendered)
                fail(FolioString(@"html.invalid"));
            NSMutableSet *renderedIds = [NSMutableSet set];
            @try {
                FOR_ELEMENTS (node, xmlDocGetRootElement(rendered)) {
                    if ((++self.visits & 1023) == 0)
                        [self validateCancelled];
                    NSString *i = anchorID(node);
                    if (i.length)
                        [renderedIds addObject:i];
                }
            } @finally {
                xmlFreeDoc(rendered);
            }
            self.renderedIds[p.file] = renderedIds;
            writeData(bytes, child(self.epub, p.file));
        }
    if (!self.dry)
        for (NSArray *p in self.links)
            if (![self.renderedIds[p[0]] containsObject:p[1]])
                fail(fmt(FolioString(@"link.target"), p[1]));
}

@end
