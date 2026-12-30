#import "EnginePrivate.h"
NSString *S(const xmlChar *p) { return p ? [NSString stringWithUTF8String:(const char *)p] ?: @"" : @""; }
NSString *trim(NSString *s) {
    return [s ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}
NSString *tag(xmlNodePtr p) { return p && p->type == XML_ELEMENT_NODE ? S(p->name).lowercaseString : @""; }
NSString *get(xmlNodePtr p, NSString *k) {
    xmlChar *v;
    if ([k isEqual:@"epub:type"] && p && p->doc && p->doc->type!=XML_HTML_DOCUMENT_NODE)
        v=xmlGetNsProp(p,BAD_CAST "type",BAD_CAST OPS.UTF8String);
    else v=xmlGetProp(p,BAD_CAST k.UTF8String);
    NSString *s = S(v);
    xmlFree(v);
    return s;
}
// An empty inline page-list anchor is navigation, not a change of prose
// role. Folio inserts these itself during HTML export. Only recognize an
// actual pagination span; visible, styled or non-pagination semantics remain
// intentionally outside of prose normalization.
BOOL FolioTransparentPagebreak(xmlNodePtr node) {
    if (![tag(node) isEqual:@"span"] || node->children || !trim(get(node,@"id")).length ||
        (node->ns && !xmlStrEqual(node->ns->href,BAD_CAST XHTML.UTF8String))) return NO;
    BOOL isHTML=node->doc && node->doc->type==XML_HTML_DOCUMENT_NODE;
    BOOL pageType=NO, pageRole=NO;
    for (xmlAttrPtr a=node->properties;a;a=a->next) {
        NSString *name=S(a->name);
        BOOL type=(a->ns && xmlStrEqual(a->ns->href,BAD_CAST OPS.UTF8String) && [name isEqual:@"type"]) ||
                  (isHTML && !a->ns && [name isEqual:@"epub:type"]);
        if (type) {
            xmlChar *value=xmlNodeListGetString(node->doc,a->children,1);
            pageType=[S(value) isEqual:@"pagebreak"];
            xmlFree(value);
            if (!pageType) return NO;
        } else if (a->ns) return NO;
        else if ([name isEqual:@"role"]) {
            pageRole=[get(node,@"role") isEqual:@"doc-pagebreak"];
            if (!pageRole) return NO;
        } else if (![@[@"id",@"title",@"aria-label",@"aria-labelledby",@"aria-describedby",@"aria-hidden"] containsObject:name])
            return NO;
    }
    return pageType || pageRole;
}
// Some browser exports put a stray terminal break inside an Apple space
// wrapper. Keep the NBSP and wrapper, and remove only this exact empty BR in
// an ordinary paragraph. Interior breaks and all other wrappers are data.
xmlNodePtr FolioTrailingAppleBreak(xmlNodePtr paragraph) {
    xmlNodePtr span=paragraph ? paragraph->last : NULL;
    if (![tag(span) isEqual:@"span"] || !span->properties || span->properties->next ||
        span->properties->ns || !xmlStrEqual(span->properties->name,BAD_CAST "class") ||
        ![get(span,@"class") isEqual:@"Apple-converted-space"] ||
        (span->ns && !xmlStrEqual(span->ns->href,BAD_CAST XHTML.UTF8String))) return NULL;
    xmlNodePtr space=span->children, br=space ? space->next : NULL;
    if (!space || space->type!=XML_TEXT_NODE || ![S(space->content) isEqual:@"\u00a0"] ||
        ![tag(br) isEqual:@"br"] || br->next || br->properties || br->children ||
        (br->ns && !xmlStrEqual(br->ns->href,BAD_CAST XHTML.UTF8String))) return NULL;
    return br;
}
void set(xmlNodePtr p, NSString *k, NSString *v) {
    xmlSetProp(p, BAD_CAST k.UTF8String, BAD_CAST v.UTF8String);
}
NSString *contents(xmlNodePtr p) {
    xmlChar *v = xmlNodeGetContent(p);
    NSString *s = S(v);
    xmlFree(v);
    return s;
}
xmlNodePtr nextElement(xmlNodePtr p, xmlNodePtr stop) {
    if (p->children && p->type == XML_ELEMENT_NODE)
        p = p->children;
    else {
        while (p && p != stop && !p->next)
            p = p->parent;
        if (!p || p == stop)
            return NULL;
        p = p->next;
    }
    while (p && p->type != XML_ELEMENT_NODE) {
        while (p && p != stop && !p->next)
            p = p->parent;
        if (!p || p == stop)
            return NULL;
        p = p->next;
    }
    return p;
}
xmlNodePtr elementStart(xmlNodePtr n) {
    while (n && n->type != XML_ELEMENT_NODE)
        n = n->next;
    return n;
}
xmlNodePtr first(xmlNodePtr p, NSString *n) {
    FOR_ELEMENTS (q, p)
        if (!xmlStrcasecmp(q->name, BAD_CAST n.UTF8String))
            return q;
    return NULL;
}
NSString *esc(NSString *s) {
    if (!s.length)
        return @"";
    static NSCharacterSet *special;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        special = [NSCharacterSet characterSetWithCharactersInString:@"&<>\"'"];
    });
    NSRange match = [s rangeOfCharacterFromSet:special];
    if (!match.length)
        return s;
    NSMutableString *out = [NSMutableString stringWithCapacity:s.length];
    NSUInteger offset = 0;
    while (match.length) {
        if (match.location > offset)
            [out appendString:[s substringWithRange:NSMakeRange(offset, match.location - offset)]];
        switch ([s characterAtIndex:match.location]) {
        case '&':
            [out appendString:@"&amp;"];
            break;
        case '<':
            [out appendString:@"&lt;"];
            break;
        case '>':
            [out appendString:@"&gt;"];
            break;
        case '"':
            [out appendString:@"&quot;"];
            break;
        default:
            [out appendString:@"&apos;"];
            break;
        }
        offset = NSMaxRange(match);
        match = [s rangeOfCharacterFromSet:special options:0 range:NSMakeRange(offset, s.length - offset)];
    }
    if (offset < s.length)
        [out appendString:[s substringFromIndex:offset]];
    return out;
}
void fail(NSString *s) {
    @throw [NSException exceptionWithName:@"BookConversionError" reason:s userInfo:nil];
}
void writeData(NSData *d, NSURL *u) {
    NSError *e = nil;
    if (!d || ![d writeToURL:u options:NSDataWritingAtomic error:&e])
        fail([NSString stringWithFormat:FolioString(@"file.write"), u.lastPathComponent,
                                        e.localizedDescription ?: FolioString(@"file.empty")]);
}
void writeText(NSString *s, NSURL *u) { writeData([s dataUsingEncoding:NSUTF8StringEncoding], u); }
NSURL *child(NSURL *u, NSString *n) { return [u URLByAppendingPathComponent:n]; }
NSString *lname(NSString *s) { return s.lowercaseString; }
NSString *key(NSURL *u) { return u.URLByStandardizingPath.URLByResolvingSymlinksInPath.path; }
void mkdirp(NSURL *u) {
    NSError *e = nil;
    if (![NSFileManager.defaultManager createDirectoryAtURL:u
                                withIntermediateDirectories:YES
                                                 attributes:nil
                                                      error:&e])
        fail(e.localizedDescription);
}
BOOL extBook(NSURL *u) {
    return [@[ @"html", @"htm", @"xhtml", @"xht" ] containsObject:u.pathExtension.lowercaseString];
}
NSDictionary *mimes(void) {
    static NSDictionary *types;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        types = @{
            @"jpg" : @"image/jpeg",
            @"jpeg" : @"image/jpeg",
            @"png" : @"image/png",
            @"gif" : @"image/gif",
            @"svg" : @"image/svg+xml",
            @"webp" : @"image/webp",
            @"avif" : @"image/avif",
            @"css" : @"text/css",
            @"otf" : @"font/otf",
            @"ttf" : @"font/ttf",
            @"woff" : @"font/woff",
            @"woff2" : @"font/woff2"
        };
    });
    return types;
}
NSString *fmt(NSString *s, NSString *a) { return [NSString stringWithFormat:s, a]; }
xmlDocPtr parseHTML(NSData *d, NSURL *u) {
    if (!d.length || d.length > FolioHTMLLimit)
        fail(fmt(FolioString(@"html.size"), u.lastPathComponent));
    if (![d isKindOfClass:NSData.class])
        fail(FolioString(@"html.read"));
    const char *url = u.absoluteString.UTF8String;
    int options = XML_PARSE_NONET | XML_PARSE_NOERROR | XML_PARSE_NOWARNING | XML_PARSE_COMPACT;
    // XML mode retains namespaces and case in valid XHTML / inline SVG.
    xmlDocPtr x = xmlReadMemory(d.bytes, (int)d.length, url, NULL, options);
    if (x) {
        xmlNodePtr root = xmlDocGetRootElement(x);
        if (root && [tag(root) isEqual:@"html"] && !x->extSubset &&
            (!x->intSubset || !x->intSubset->children))
            return x;
        xmlFreeDoc(x);
    }
    NSString *utf = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    NSString *head = [[NSString alloc] initWithData:[d subdataWithRange:NSMakeRange(0, MIN(d.length, 8192))]
                                           encoding:NSISOLatin1StringEncoding]
                         ?: @"";
    NSString *encoding =
        utf ? @"UTF-8"
            : ([head rangeOfString:@"charset" options:NSCaseInsensitiveSearch].location != NSNotFound
                   ? nil
                   : @"windows-1251");
    // htmlReadMemory may return a non-empty *prefix* on a resource-limit
    // error. Keep tolerant HTML recovery, but never accept a stopped parser.
    htmlParserCtxtPtr ctxt = htmlNewParserCtxt();
    if (!ctxt) fail(fmt(FolioString(@"html.parse"), u.lastPathComponent));
    x = htmlCtxtReadMemory(ctxt, d.bytes, (int)d.length, url, encoding.UTF8String,
                           HTML_PARSE_RECOVER | HTML_PARSE_NONET | HTML_PARSE_NOERROR | HTML_PARSE_NOWARNING);
    const xmlError *err = xmlCtxtGetLastError(ctxt);
    BOOL incomplete = err && (err->level >= XML_ERR_FATAL || err->code == XML_ERR_INTERNAL_ERROR ||
                              err->code == XML_ERR_NO_MEMORY);
    htmlFreeParserCtxt(ctxt);
    if (!x || !xmlDocGetRootElement(x) || incomplete) {
        if (x) xmlFreeDoc(x);
        fail(fmt(incomplete ? FolioString(@"html.incomplete") : FolioString(@"html.parse"), u.lastPathComponent));
    }
    return x;
}
// Validate the full tag, not just its first two letters. Preserve source casing/subtags.
NSString *FolioBookLanguage(NSString *value) {
    NSString *s=trim(value);
    if (!s.length || s.length>255) return nil;
    static NSRegularExpression *tagPattern;
    static NSSet *legacy;
    static dispatch_once_t once; dispatch_once(&once,^{
        tagPattern=[NSRegularExpression regularExpressionWithPattern:
            @"^(?:[a-z]{2,3}(?:-[a-z]{3}){0,3}|[a-z]{4,8})(?:-[a-z]{4})?(?:-[a-z]{2}|-[0-9]{3})?"
             "(?:-(?:[a-z0-9]{5,8}|[0-9][a-z0-9]{3}))*(?:-[0-9a-wy-z](?:-[a-z0-9]{2,8})+)*(?:-x(?:-[a-z0-9]{1,8})+)?$"
             "|^x(?:-[a-z0-9]{1,8})+$" options:NSRegularExpressionCaseInsensitive error:NULL];
        legacy=[NSSet setWithArray:[@"en-gb-oed i-ami i-bnn i-default i-enochian i-hak i-klingon i-lux i-mingo i-navajo i-pwn i-tao i-tay i-tsu sgn-be-fr sgn-be-nl sgn-ch-de art-lojban cel-gaulish no-bok no-nyn zh-guoyu zh-hakka zh-min zh-min-nan zh-xiang" componentsSeparatedByString:@" "]];
    });
    if ([legacy containsObject:s.lowercaseString]) return s;
    if ([tagPattern numberOfMatchesInString:s options:0 range:NSMakeRange(0,s.length)]!=1) return nil;
    NSArray *parts=[s.lowercaseString componentsSeparatedByString:@"-"];
    NSMutableSet *seen=[NSMutableSet set]; BOOL extension=NO;
    for (NSUInteger i=1;i<parts.count;i++) {
        NSString *p=parts[i]; if ([parts[0] isEqual:@"x"] || [p isEqual:@"x"]) break;
        if (p.length==1) extension=YES;
        if (p.length==1 || (!extension && (p.length>=5 || (p.length==4 && [@"0123456789" containsString:[p substringToIndex:1]])))) {
            if ([seen containsObject:p]) return nil; [seen addObject:p];
        }
    }
    return s;
}
NSDictionary *metaFrom(xmlDocPtr d) {
    xmlNodePtr root = xmlDocGetRootElement(d);
    NSMutableDictionary *m = [NSMutableDictionary dictionary];
    xmlNodePtr t = first(root, @"title");
    if (t)
        m[@"title"] = trim(contents(t));
    xmlChar *xmlLang=xmlGetNsProp(root,BAD_CAST "lang",XML_XML_NAMESPACE);
    NSString *l=FolioBookLanguage(S(xmlLang)) ?: FolioBookLanguage(get(root,@"xml:lang")) ?: FolioBookLanguage(get(root,@"lang"));
    xmlFree(xmlLang);
    if (l.length)
        m[@"language"] = l;
    xmlNodePtr head = first(root, @"head");
    FOR_ELEMENTS (n, head ? head->children : NULL) {
        if (![tag(n) isEqual:@"meta"])
            continue;
        NSString *f = lname(get(n, @"name")), *val = trim(get(n, @"content"));
        if (!val.length)
            continue;
        for (NSString *k in @[ @"author", @"description", @"publisher", @"language", @"title" ]) {
            if ([f isEqual:k] ||
                [f isEqual:[@"dc." stringByAppendingString:([k isEqual:@"author"] ? @"creator" : k)]])
                if (![k isEqual:@"language"] || FolioBookLanguage(val)) m[k] = val;
        }
    }
    xmlNodePtr byline = NULL, front = NULL;
    FOR_ELEMENTS (z, root) {
        NSString *i = get(z, @"id").lowercaseString, *cl = get(z, @"class").lowercaseString;
        if (!front &&
            ([i isEqual:@"preface"] ||
             [cl rangeOfString:@"(^|\\s)preface($|\\s)" options:NSRegularExpressionSearch].location !=
                 NSNotFound)) {
            front = z;
            break;
        }
    }
    FOR_ELEMENTS (z, front ? front->children : root) {
        NSString *cl = get(z, @"class").lowercaseString;
        if ([cl rangeOfString:@"(^|\\s)byline($|\\s)" options:NSRegularExpressionSearch].location !=
            NSNotFound) {
            byline = z;
            break;
        }
    }
    // A work's own metadata outranks the language of the export template.
    // Read only a labeled preface value, never guess from prose or translate it.
    FOR_ELEMENTS (z, front ? front->children : NULL) {
        if (![tag(z) isEqual:@"dt"]) continue;
        NSString *caption=[trim(contents(z)).lowercaseString stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@": "]];
        if (![caption isEqual:@"language"] && ![caption isEqual:@"язык"]) continue;
        xmlNodePtr value=xmlNextElementSibling(z);
        if (![tag(value) isEqual:@"dd"]) continue;
        NSString *name=trim(contents(value)); if (!name.length) continue;
        static NSDictionary *names; static dispatch_once_t namesOnce;
        dispatch_once(&namesOnce, ^{
            NSMutableDictionary *map=[NSMutableDictionary dictionary];
            NSLocale *english=[NSLocale localeWithLocaleIdentifier:@"en"];
            NSArray *codes=[NSLocale.ISOLanguageCodes sortedArrayUsingSelector:@selector(compare:)];
            for (NSString *code in codes) {
                for (NSLocale *locale in @[english,[NSLocale localeWithLocaleIdentifier:code]]) {
                    NSString *display=[locale localizedStringForLanguageCode:code].lowercaseString;
                    if (display.length && (!map[display] || [map[display] length]>code.length)) map[display]=code;
                }
            }
            names=map.copy;
        });
        NSString *code=names[name.lowercaseString];
        if (!code && ([name containsString:@"-"] || name.length<=3)) code=FolioBookLanguage(name);
        if (code) m[@"language"]=code;
        break;
    }
    if (front || byline) {
        xmlNodePtr h = first(front ? front->children : root, @"h1");
        if (h && trim(contents(h)).length)
            m[@"title"] = trim(contents(h));
        NSMutableOrderedSet *authors = [NSMutableOrderedSet orderedSet];
        FOR_ELEMENTS (z, byline ? byline->children : (front ? front->children : root)) {
            if ([[get(z, @"rel").lowercaseString
                    componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
                    containsObject:@"author"]) {
                NSString *a = trim(contents(z));
                if (a.length)
                    [authors addObject:a];
            }
        }
        if (!authors.count && byline) {
            NSString *a = trim(contents(byline));
            if ([a.lowercaseString hasPrefix:@"by "])
                a = trim([a substringFromIndex:3]);
            if (a.length)
                [authors addObject:a];
        }
        if (authors.count)
            m[@"author"] = [authors.array componentsJoinedByString:@", "];
        if (![m[@"author"] length] && h && t) {
            NSString *stem = [m[@"title"] stringByAppendingString:@" - "], *full = trim(contents(t));
            if ([full hasPrefix:stem])
                m[@"author"] = trim(
                    [[[full substringFromIndex:stem.length] componentsSeparatedByString:@" - "] firstObject]);
        }
    }
    return m;
}
