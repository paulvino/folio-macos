#import "Publication.h"
#import "PublicationZIP.h"
#import "EnginePrivate.h"

static void check(BOOL condition) {
    if (!condition) fail(FolioString(@"epub.structure"));
}
static const xmlChar *DCURI = BAD_CAST "http://purl.org/dc/elements/1.1/";
static BOOL isDC(xmlNodePtr node) {
    return node && node->ns && xmlStrEqual(node->ns->href,DCURI);
}
// Use the very same primary-node selection when displaying and when editing. A
// creator can be an illustrator/translator; a dc:title can be a subtitle.
static xmlNodePtr primaryDC(xmlNodePtr md, NSString *field) {
    BOOL author=[field isEqual:@"creator"];
    NSMutableDictionary<NSString *,NSMutableSet *> *refinements=[NSMutableDictionary dictionary];
    for (xmlNodePtr n=md->children;n;n=n->next) {
        if (![tag(n) isEqual:@"meta"] || !n->ns || !md->ns || !xmlStrEqual(n->ns->href,md->ns->href)) continue;
        NSString *ref=get(n,@"refines"), *property=trim(get(n,@"property"));
        if (![ref hasPrefix:@"#"] || ref.length<2 || ![property isEqual:(author?@"role":@"title-type")]) continue;
        NSString *key=[ref substringFromIndex:1];
        if (!refinements[key]) refinements[key]=[NSMutableSet set];
        [refinements[key] addObject:trim(contents(n)).lowercaseString];
    }
    xmlNodePtr fallback=NULL;
    for (xmlNodePtr n=md->children;n;n=n->next) {
        if (!isDC(n) || ![tag(n) isEqual:field]) continue;
        NSMutableSet *values=[refinements[get(n,@"id")] mutableCopy] ?: [NSMutableSet set];
        if (author) {
            xmlChar *role=xmlGetNsProp(n,BAD_CAST "role",BAD_CAST "http://www.idpf.org/2007/opf");
            if (role) { [values addObject:trim(S(role)).lowercaseString]; xmlFree(role); }
        }
        if ([values containsObject:(author?@"aut":@"main")] || (author && [values containsObject:@"author"]))
            return n;
        if (!values.count && !fallback) fallback=n;
    }
    return fallback;
}
static NSArray *tokens(NSString *value) {
    NSMutableArray *parts = [[value componentsSeparatedByCharactersInSet:
                              NSCharacterSet.whitespaceAndNewlineCharacterSet] mutableCopy];
    [parts removeObject:@""];
    return parts;
}
static xmlNodePtr direct(xmlNodePtr parent, NSString *name) {
    xmlNodePtr result = NULL;
    for (xmlNodePtr n=parent ? parent->children : NULL; n; n=n->next)
        if ([tag(n) isEqual:name]) {
            check(!result);
            result = n;
        }
    return result;
}
// Resolve package IRIs without ever interpreting them as filesystem or network URLs.
static NSString *resolve(NSString *base, NSString *href) {
    NSString *path = [[href componentsSeparatedByString:@"#"].firstObject componentsSeparatedByString:@"?"].firstObject;
    if (!path.length) return base;
    NSMutableArray *parts = [[base componentsSeparatedByString:@"/"] mutableCopy];
    [parts removeLastObject];
    for (NSString *raw in [path componentsSeparatedByString:@"/"]) {
        NSString *part = raw.stringByRemovingPercentEncoding;
        check(part.length && ![part containsString:@":"] && ![part containsString:@"\\"] &&
              ![part containsString:@"/"]);
        if ([part isEqual:@"."]) continue;
        if ([part isEqual:@".."]) {
            check(parts.count > 0);
            [parts removeLastObject];
        } else [parts addObject:part];
    }
    return [parts componentsJoinedByString:@"/"];
}
static void readXML(NSData *data, NSString *expected, void (^visit)(xmlNodePtr)) {
    check(data.length && data.length <= 12*1024*1024);
    NSString *source = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    check(source && !memchr(data.bytes,0,data.length) && ![source containsString:@"<!ENTITY"] &&
          [source rangeOfString:@"<!DOCTYPE[^>]*\\[" options:NSRegularExpressionSearch].location == NSNotFound);
    // No entity substitution, DTD loading, XInclude, stylesheet or browser execution.
    xmlDocPtr doc = xmlReadMemory(data.bytes,(int)data.length,NULL,"UTF-8",
                                  XML_PARSE_NONET | XML_PARSE_NOERROR | XML_PARSE_NOWARNING);
    check(doc != NULL);
    @try {
        xmlNodePtr root = xmlDocGetRootElement(doc);
        check([tag(root) isEqual:expected]);
        FOR_TREE(n,root) {
            if (xmlHasNsProp(n,BAD_CAST "base",XML_XML_NAMESPACE)) fail(FolioString(@"epub.layout"));
            if ([tag(n) isEqual:@"signature"]) fail(FolioString(@"epub.signature"));
        }
        visit(root);
    } @finally {
        xmlFreeDoc(doc);
    }
}
static NSData *serialize(xmlNodePtr root) {
    xmlChar *bytes = NULL;
    int length = 0;
    xmlDocDumpMemoryEnc(root->doc,&bytes,&length,"UTF-8");
    check(bytes && length > 0);
    NSData *result = [NSData dataWithBytes:bytes length:length];
    xmlFree(bytes);
    return result;
}
static BOOL fontType(NSString *mime) {
    return [mime hasPrefix:@"font/"] || [@[@"application/vnd.ms-opentype",@"application/font-sfnt",
        @"application/font-woff",@"application/x-font-truetype",@"application/x-font-opentype",
        @"application/x-font-ttf"] containsObject:mime];
}
static void checkEncryption(NSData *data, NSDictionary *types) {
    if (!data) return;
    readXML(data,@"encryption",^(xmlNodePtr root) {
        NSUInteger count = 0;
        for (xmlNodePtr n=root->children; n; n=n->next) {
            if (n->type != XML_ELEMENT_NODE) continue;
            xmlNodePtr method = direct(n,@"encryptionmethod");
            xmlNodePtr cipher = direct(n,@"cipherdata");
            xmlNodePtr ref = direct(cipher,@"cipherreference");
            if (![tag(n) isEqual:@"encrypteddata"] || !method || !ref ||
                ![@[@"http://www.idpf.org/2008/embedding",@"http://ns.adobe.com/pdf/enc#RC"]
                  containsObject:get(method,@"Algorithm")] ||
                !fontType(types[resolve(@"",get(ref,@"URI"))]))
                fail(FolioString(@"epub.protection"));
            count++;
        }
        if (!count) fail(FolioString(@"epub.protection"));
    });
}
static void inspectContent(NSData *data, NSString *path, BOOL nav, BOOL ncx, NSDictionary *files) {
    readXML(data,ncx ? @"ncx" : @"html",^(xmlNodePtr root) {
        xmlNodePtr toc = NULL;
        BOOL link = NO;
        FOR_TREE(n,root) {
            NSString *t = tag(n);
            if ([@[@"script",@"audio",@"video",@"object",@"embed",@"iframe",@"base"] containsObject:t])
                fail(FolioString(@"epub.media"));
            for (xmlAttrPtr a=n->properties; a; a=a->next)
                if ([S(a->name).lowercaseString hasPrefix:@"on"]) fail(FolioString(@"epub.media"));
            if (nav && [t isEqual:@"nav"] && [tokens(get(n,@"type")) containsObject:@"toc"]) toc = n;
            if (ncx && [t isEqual:@"navmap"]) toc = n;
            if ((nav && [t isEqual:@"a"]) || (ncx && [t isEqual:@"content"])) {
                NSString *href = get(n,ncx ? @"src" : @"href");
                if (!href.length || [href containsString:@":"] || [href hasPrefix:@"//"]) continue;
                check(files[resolve(path,href)] != nil);
                for (xmlNodePtr parent=n->parent; parent; parent=parent->parent)
                    if (parent == toc) { link = YES; break; }
            }
        }
        if (nav || ncx) check(toc && link);
    });
}

// Collect anchors once per document. Validate references after the last document.
static void checkTargets(NSDictionary *files, NSDictionary *types, NSString *package,
                         NSMutableDictionary *rewrites, NSDictionary *aliases, BOOL *safe) {
    NSMutableDictionary *anchors = [NSMutableDictionary dictionary];
    NSMutableDictionary *wanted = [NSMutableDictionary dictionary];
    NSRegularExpression *cssURL = [NSRegularExpression regularExpressionWithPattern:
        @"(?i)(?:url\\s*\\(\\s*|@import\\s+(?=[\\\"\']))[\\\"']?([^\\\"'\\s)]+)" options:0 error:NULL];
    for (NSString *path in types) @autoreleasepool {
        NSString *mime = types[path];
        NSString *rootName = @{@"application/xhtml+xml":@"html",@"image/svg+xml":@"svg",
                               @"application/x-dtbncx+xml":@"ncx"}[mime];
        void (^target)(NSString *) = ^(NSString *value) {
            NSString *ref = trim(value);
            if (!ref.length || [ref hasPrefix:@"//"] ||
                [ref rangeOfString:@"^[A-Za-z][A-Za-z0-9+.-]*:" options:NSRegularExpressionSearch].location != NSNotFound) return;
            NSString *key = resolve(path,ref);
            check(types[key] != nil);
            if (aliases[key]) *safe = NO;
            NSRange hash = [ref rangeOfString:@"#"];
            if (hash.location != NSNotFound && NSMaxRange(hash)<ref.length &&
                [@[@"application/xhtml+xml",@"image/svg+xml"] containsObject:types[key]]) {
                NSString *anchor = [ref substringFromIndex:NSMaxRange(hash)].stringByRemovingPercentEncoding;
                check(anchor.length > 0);
                if (!wanted[key]) wanted[key] = [NSMutableSet set];
                [wanted[key] addObject:anchor];
            }
        };
        void (^css)(NSString *) = ^(NSString *text) {
            if (!text.length) return;
            if ([text containsString:@"\\"] || [text containsString:@"/*"]) *safe = NO;
            [cssURL enumerateMatchesInString:text options:0 range:NSMakeRange(0,text.length)
                usingBlock:^(NSTextCheckingResult *result, NSMatchingFlags flags, BOOL *stop) {
                target([text substringWithRange:[result rangeAtIndex:1]]);
            }];
        };
        if ([mime isEqual:@"text/css"]) {
            NSString *text = [[NSString alloc] initWithData:files[path] encoding:NSUTF8StringEncoding];
            check(text != nil);
            css(text);
            if ([text rangeOfString:@"url|@import|image-set|\\[" options:NSRegularExpressionSearch|NSCaseInsensitiveSearch].location != NSNotFound)
                *safe = NO;
        } else if (rootName) readXML(files[path],rootName,^(xmlNodePtr root) {
            NSMutableSet *ids = [NSMutableSet set];
            anchors[path] = ids;
            BOOL changed = NO;
            FOR_TREE(n,root) {
                NSString *t = tag(n);
                NSString *uid = get(n,@"id");
                if (uid.length) {
                    check(![ids containsObject:uid]);
                    [ids addObject:uid];
                }
                if ([t isEqual:@"style"]) { css(contents(n)); *safe = NO; }
                if ([t isEqual:@"svg"] || get(n,@"style").length) *safe = NO;
                for (xmlAttrPtr a=n->properties; a; a=a->next) {
                    NSString *name = S(a->name);
                    NSString *ref = get(n,name);
                    if ([name isEqual:@"style"] || [ref containsString:@"url("]) css(ref);
                    if ([name isEqual:@"src"] && [t isEqual:@"img"]) check(trim(ref).length > 0);
                    if ([name isEqual:@"srcset"]) {
                        *safe = NO;
                        for (NSString *part in [ref componentsSeparatedByString:@","]) target(tokens(part).firstObject);
                    }
                    if (![@[@"src",@"href",@"poster",@"longdesc",@"background"] containsObject:name]) continue;
                    if (aliases && [t isEqual:@"img"] && [name isEqual:@"src"] && !a->ns &&
                        ![ref containsString:@":"] && ![ref containsString:@"#"] && ![ref containsString:@"?"]) {
                        NSString *replacement = aliases[resolve(path,ref)];
                        if (replacement) {
                            ref = [ref.stringByDeletingLastPathComponent stringByAppendingPathComponent:replacement.lastPathComponent];
                            set(n,name,ref);
                            changed = YES;
                        }
                    }
                    target(ref);
                }
            }
            if (changed) rewrites[path] = serialize(root);
        });
        else if (![mime hasPrefix:@"image/"] && !fontType(mime)) *safe = NO;
    }
    for (NSString *key in wanted) check([wanted[key] isSubsetOfSet:anchors[key]]);
    readXML(files[package],@"package",^(xmlNodePtr root) {
        FOR_TREE(n,root) {
            if ([tag(n) isEqual:@"item"]) continue;
            NSString *href = get(n,@"href");
            if (!href.length || [href containsString:@":"]) continue;
            NSString *key = resolve(package,href);
            check(types[key] != nil);
            if (aliases[key]) *safe = NO;
            NSString *fragment = [href componentsSeparatedByString:@"#"].lastObject;
            if ([href containsString:@"#"] && fragment.length && anchors[key])
                check([anchors[key] containsObject:fragment.stringByRemovingPercentEncoding]);
        }
    });
}

// Limit changes to ordinary paragraphs in linear reading order. Never infer a
// paragraph's role from a generated CSS class alone: notes can share it.
static BOOL numberedClass(NSString *value, NSString *prefix) {
    if (![value hasPrefix:prefix] || value.length == prefix.length) return NO;
    return [[value substringFromIndex:prefix.length]
            rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound;
}

// A wrapper's arbitrary class is not a semantic boundary. Protect known
// non-narrative contexts even when they are nested inside an explicit chapter.
static BOOL specialContext(xmlNodePtr node) {
    static NSRegularExpression *special;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        special = [NSRegularExpression regularExpressionWithPattern:
            @"(?:^|[^a-z])(?:verse|poem|poetry|stanza|lyrics|haiku|linegroup|epigraph|quote|quotation|blockquote|"
             "caption|figcaption|figure|illustration|image|photo|credit|byline|author|notes?|footnotes?|endnotes?|"
             "title|subtitle|heading|header|footer|toc|nav|preface|dedication|copyright|colophon|metadata|meta|"
             "message|letter|address|list|code|pre|scene|separator|divider|ornament|center(?:ed)?|right)(?![a-z])"
            options:NSRegularExpressionCaseInsensitive error:NULL];
    });
    for (NSString *key in @[@"class",@"id"]) {
        NSString *value = get(node,key);
        if (value.length && [special firstMatchInString:value options:0 range:NSMakeRange(0,value.length)]) return YES;
    }
    return NO;
}

static BOOL neutralLayout(xmlNodePtr node, BOOL container) {
    NSString *role = get(node,@"role");
    if (role.length && !(container && oneOf(role,@[@"doc-chapter",@"main",@"article",@"region",@"group"]))) return NO;
    xmlChar *semantic = xmlGetNsProp(node,BAD_CAST "type",BAD_CAST "http://www.idpf.org/2007/ops");
    if (semantic) {
        NSArray *types = tokens(S(semantic));
        xmlFree(semantic);
        for (NSString *type in types)
            if (!container || !oneOf(type,@[@"bodymatter",@"chapter",@"part",@"division",@"subchapter",@"prologue",@"epilogue"]))
                return NO;
    }
    if (xmlHasNsProp(node,BAD_CAST "space",XML_XML_NAMESPACE) || xmlHasProp(node,BAD_CAST "hidden") ||
        !oneOf(get(node,@"align").lowercaseString,@[@"",@"left",@"justify"])) return NO;
    NSString *style = get(node,@"style").lowercaseString;
    if (style.length && [style rangeOfString:@"text-align\\s*:\\s*(right|end)" options:NSRegularExpressionSearch].location != NSNotFound)
        return NO;
    for (NSString *key in @[@"center",@"white-space",@"break-",@"float",@"position",@"display",@"border"])
        if ([style containsString:key]) return NO;
    return YES;
}

static BOOL narrativeBlock(xmlNodePtr node, BOOL *ao3) {
    *ao3 = NO;
    for (; node && node->type == XML_ELEMENT_NODE; node=node->parent) {
        NSString *name = tag(node);
        if (!oneOf(name,@[@"div",@"section",@"article",@"main",@"body"]) ||
            !neutralLayout(node,YES) || specialContext(node)) return NO;
        for (NSString *cl in tokens(get(node,@"class")))
            if ([cl isEqual:@"userstuff"] || numberedClass(cl,@"userstuff")) *ao3 = YES;
        if ([name isEqual:@"body"]) return YES;
    }
    return NO;
}

static NSString *const geometry = @"text-indent:1em!important;margin-top:0!important;margin-bottom:0!important;"
                                   @"padding-top:0!important;padding-bottom:0!important;";

// Some exports encode multiple prose paragraphs inside one p. Split only
// plain, paired direct breaks in long narrative passages. Mixed lineation,
// short lines, anchors on breaks and breaks within emphasis remain intact.
static BOOL splitPairs(xmlNodePtr p, NSArray<NSValue *> *pairs) {
    for (xmlAttrPtr a=p->properties; a; a=a->next)
        if (!oneOf(S(a->name),@[@"class",@"lang",@"dir",@"align",@"style"])) return NO;
    NSUInteger longest = 0;
    NSMutableString *part = [NSMutableString string];
    NSUInteger index = 0;
    for (xmlNodePtr n=p->children; ; n=n->next) {
        if (!n || (index < pairs.count && n == pairs[index].pointerValue)) {
            if ([part rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location == NSNotFound) return NO;
            longest = MAX(longest,part.length);
            if (!n) break;
            [part setString:@""];
            n=n->next;
            index++;
        } else {
            [part appendString:contents(n)];
        }
    }
    if (longest < 80) return NO;

    for (NSValue *value in pairs.reverseObjectEnumerator) {
        xmlNodePtr first = value.pointerValue, second = first->next;
        xmlNodePtr next = xmlNewNode(p->ns,p->name);
        check(next != NULL);
        xmlAddNextSibling(p,next);
        for (xmlAttrPtr a=p->properties; a; a=a->next) {
            xmlChar *value = xmlNodeListGetString(p->doc,a->children,1);
            xmlAttrPtr copy = xmlNewNsProp(next,a->ns,a->name,value);
            xmlFree(value);
            check(copy != NULL);
        }
        while (second->next) {
            xmlNodePtr child = second->next;
            xmlUnlinkNode(child);
            xmlAddChild(next,child);
        }
        xmlUnlinkNode(first);
        xmlFreeNode(first);
        xmlUnlinkNode(second);
        xmlFreeNode(second);
    }
    return YES;
}

static BOOL plainBreak(xmlNodePtr br) {
    if (![tag(br) isEqual:@"br"]) return NO;
    for (xmlAttrPtr a=br->properties; a; a=a->next)
        if (a->ns || !xmlStrEqual(a->name,BAD_CAST "class") || !numberedClass(get(br,@"class"),@"calibre")) return NO;
    return YES;
}

// A lone leading break sometimes sits inside an otherwise empty emphasis
// element. Never remove an anchor, a styled break or a break after content.
static BOOL firstInParagraph(xmlNodePtr br, xmlNodePtr p) {
    for (xmlNodePtr n=br; n!=p; n=n->parent) {
        if (n!=br && !oneOf(tag(n),@[@"em",@"strong",@"b",@"i",@"span"])) return NO;
        for (xmlNodePtr prev=n->prev; prev; prev=prev->prev)
            if (prev->type!=XML_TEXT_NODE || trim(S(prev->content)).length) return NO;
    }
    return YES;
}

// Only ignore the exact marker of a validated stylesheet created by Folio.
static NSString *originalClass(xmlNodePtr p, NSString *marker) {
    NSString *cl = get(p,@"class");
    NSArray *classTokens = tokens(cl);
    if (!marker || ![classTokens containsObject:marker]) return cl;
    NSMutableArray *without = [classTokens mutableCopy];
    [without removeObject:marker];
    return [without componentsJoinedByString:@" "];
}

static BOOL styleParagraph(xmlNodePtr p, BOOL ao3, NSString *dominant, NSString *marker, BOOL *matched) {
    *matched = NO;
    NSString *cl = originalClass(p,marker), *style = get(p,@"style");
    BOOL alreadyStyled = [style hasSuffix:geometry];
    if (!neutralLayout(p,NO) || specialContext(p) ||
        (cl.length && ![cl isEqual:dominant] && !oneOf(cl,@[@"normal",@"MsoNormal",@"prose",@"bodytext",@"text"])))
        return NO;
    NSMutableArray *pairs = [NSMutableArray array];
    xmlNodePtr leading = NULL, trailing=FolioTrailingAppleBreak(p);
    for (xmlNodePtr n=nextElement(p,p); n; n=nextElement(n,p)) {
        if (n==trailing || FolioTransparentPagebreak(n)) continue;
        if ([tag(n) isEqual:@"br"]) {
            if (!ao3 || leading || !plainBreak(n)) return NO;
            if (firstInParagraph(n,p)) {
                leading = n;
                continue;
            }
            if (n->parent != p || !plainBreak(n->next)) return NO;
            [pairs addObject:[NSValue valueWithPointer:n]];
            n=n->next;
        } else if (!oneOf(tag(n),@[@"a",@"em",@"strong",@"i",@"b",@"u",@"s",@"strike",@"span",@"small",@"sub",@"sup",@"q"]) ||
                   !neutralLayout(n,NO)) return NO;
    }
    if ([contents(p) rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location == NSNotFound) return NO;
    // Already compacted paragraphs from earlier Folio versions only need the
    // CSS fallback. Do not compact their gaps a second time on a repeat pass.
    if (alreadyStyled) {
        if (!leading && !pairs.count) *matched = YES;
        return NO;
    }
    if (pairs.count && !splitPairs(p,pairs)) return NO;
    if (leading) {
        xmlUnlinkNode(leading);
        xmlFreeNode(leading);
    }
    if (trailing) {
        xmlUnlinkNode(trailing);
        xmlFreeNode(trailing);
    }
    set(p,@"style",[(style.length ? [style stringByAppendingString:@";"] : @"") stringByAppendingString:geometry]);
    *matched = YES;
    return YES;
}

static BOOL plainPublicationGap(xmlNodePtr n, NSString *dominant) {
    if (![tag(n) isEqual:@"p"] || specialContext(n)) return NO;
    for (xmlAttrPtr a=n->properties; a; a=a->next)
        if (!xmlStrEqual(a->name,BAD_CAST "class") || ![get(n,@"class") isEqual:dominant]) return NO;
    for (xmlNodePtr c=n->children; c; c=c->next) {
        if (c->type == XML_TEXT_NODE && !trim(S(c->content)).length) continue;
        if (![tag(c) isEqual:@"br"] || c->properties) return NO;
    }
    return YES;
}

// The class rule is deliberately ordinary CSS as well as an important rule:
// some reading-device pipelines discard inline styles or !important. Keep
// the original inline geometry, scope both rules to these vetted paragraphs.
static NSData *reflowCSS(NSString *marker) {
    NSString *css = [NSString stringWithFormat:
        @"p.%@ { text-indent: 1em; margin-top: 0; margin-bottom: 0; padding-top: 0; padding-bottom: 0; }\n"
         "html body p.%@ { %@ }\n",marker,marker,geometry];
    return [css dataUsingEncoding:NSUTF8StringEncoding];
}

static NSString *reflowMarker(NSDictionary *files, NSString *package, BOOL *existing) {
    *existing = NO;
    __block NSString *old = nil;
    readXML(files[package],@"package",^(xmlNodePtr root) {
        xmlNodePtr manifest = direct(root,@"manifest");
        for (xmlNodePtr n=manifest->children;n;n=n->next) {
            NSString *uid=get(n,@"id"), *filename=[uid stringByAppendingString:@".css"];
            if ([tag(n) isEqual:@"item"] && [get(n,@"media-type").lowercaseString isEqual:@"text/css"] &&
                [uid rangeOfString:@"^folio-reflow-v1-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
                           options:NSRegularExpressionSearch].location != NSNotFound &&
                [get(n,@"href") isEqual:filename] &&
                [files[resolve(package,filename)] isEqual:reflowCSS(uid)]) {
                old=uid;
                break;
            }
        }
    });
    if (old) { *existing=YES; return old; }

    // Avoid reusing a publisher's arbitrary class, manifest id or filename.
    // Random names also protect against escaped CSS class spellings.
    for (NSUInteger attempts=0;attempts<16;attempts++) {
        NSString *marker=[@"folio-reflow-v1-" stringByAppendingString:NSUUID.UUID.UUIDString.lowercaseString];
        NSData *bytes=[marker dataUsingEncoding:NSUTF8StringEncoding];
        BOOL collision=NO;
        for (NSString *path in files) {
            NSData *data=files[path];
            if ([path.lowercaseString containsString:marker] ||
                [data rangeOfData:bytes options:0 range:NSMakeRange(0,data.length)].location!=NSNotFound) {
                collision=YES; break;
            }
        }
        if (!collision) return marker;
    }
    fail(FolioString(@"epub.structure"));
    return nil;
}

// The asset lives beside the OPF; content documents may be in unrelated nested
// directories. Build an IRI from path segments, not a filesystem URL.
static NSString *relativeHref(NSString *fromPath, NSString *toPath) {
    NSArray *from=[fromPath componentsSeparatedByString:@"/"], *to=[toPath componentsSeparatedByString:@"/"];
    NSUInteger common=0;
    while (common+1<MIN(from.count,to.count) && [from[common] isEqual:to[common]]) common++;
    NSMutableArray *parts=[NSMutableArray array];
    for (NSUInteger i=common;i+1<from.count;i++) [parts addObject:@".."];
    NSMutableCharacterSet *safe=[NSCharacterSet.alphanumericCharacterSet mutableCopy];
    [safe addCharactersInString:@"-._~"];
    for (NSUInteger i=common;i<to.count;i++)
        [parts addObject:[to[i] stringByAddingPercentEncodingWithAllowedCharacters:safe]];
    NSString *href=[parts componentsJoinedByString:@"/"];
    check([resolve(fromPath,href) isEqual:toPath]);
    return href;
}

static BOOL linkReflowCSS(xmlNodePtr head, NSString *path, NSString *cssPath) {
    NSString *href=relativeHref(path,cssPath);
    for (xmlNodePtr n=head->children;n;n=n->next)
        if ([tag(n) isEqual:@"link"] && [get(n,@"rel") isEqual:@"stylesheet"] &&
            [get(n,@"href") isEqual:href] && !get(n,@"media").length)
            return NO;
    xmlNodePtr link=xmlNewChild(head,head->ns,BAD_CAST "link",NULL);
    check(link!=NULL);
    set(link,@"rel",@"stylesheet");
    set(link,@"type",@"text/css");
    set(link,@"href",href);
    return YES;
}

static BOOL reflowChapter(xmlNodePtr root, NSString *marker, NSString *path, NSString *cssPath, BOOL *usesCSS) {
    BOOL changed = NO;
    xmlNodePtr head=direct(root,@"head");
    BOOL marked=NO;
    FOR_TREE(block,root) {
        if (!oneOf(tag(block),@[@"body",@"div",@"section",@"article",@"main"])) continue;
        BOOL ao3;
        if (!narrativeBlock(block,&ao3)) continue;
        NSCountedSet *classes = [NSCountedSet set];
        NSUInteger count = 0;
        for (xmlNodePtr n=block->children; n; n=n->next) {
            if (![tag(n) isEqual:@"p"]) continue;
            count++;
            [classes addObject:originalClass(n,marker)];
        }
        if (count < 2 || (count * 2 <= xmlChildElementCount(block) && ao3)) continue;
        NSString *dominant = nil;
        for (NSString *cl in classes)
            if (cl.length && [classes countForObject:cl] > count/2 &&
                (!ao3 || numberedClass(cl,@"calibre"))) dominant = cl;
        NSMutableArray *gaps = [NSMutableArray array], *gap = nil;
        BOOL prose = NO;
        for (xmlNodePtr n=block->children; n; n=n->next) @autoreleasepool {
            if (n->type == XML_TEXT_NODE && !trim(S(n->content)).length) continue;
            if (prose && plainPublicationGap(n,dominant)) {
                if (!gap) gap = [NSMutableArray array];
                [gap addObject:[NSValue valueWithPointer:n]];
                continue;
            }
            BOOL matched=NO;
            prose = [tag(n) isEqual:@"p"] && styleParagraph(n,ao3,dominant,marker,&matched);
            if (matched && head) {
                marked=YES;
                NSString *cl=get(n,@"class");
                if (![tokens(cl) containsObject:marker]) {
                    set(n,@"class",trim([cl stringByAppendingFormat:@" %@",marker]));
                    changed=YES;
                }
            }
            if (prose && gap) [gaps addObject:gap];
            else compactGaps(gaps);
            gap = nil;
            if (prose) changed = YES;
        }
        compactGaps(gaps);
    }
    if (marked) {
        *usesCSS=YES;
        changed=linkReflowCSS(head,path,cssPath) || changed;
    }
    return changed;
}

@implementation Publication {
    NSMutableOrderedSet *_readingOrder;
    NSDictionary *_types;
    NSData *_original;
    NSDictionary *_files;
    NSString *_package, *_coverPath;
    FolioImageJob *_cache;
}
// Restrict merging to plain siblings with simple names and no OPF ID consumers.
+ (NSDictionary *)mergeDuplicates:(NSDictionary *)files types:(NSDictionary *)types {
    Publication *book = [Publication new];
    book->_files = files;
    [book inspect:NO operation:nil];
    NSString *package = book->_package;
    for (NSString *path in files)
        if (!types[path] && ![path isEqual:package] && ![path isEqual:@"mimetype"] &&
            ![path isEqual:@"META-INF/container.xml"]) return nil;
    NSMutableDictionary *output = [files mutableCopy], *aliases = [NSMutableDictionary dictionary];
    NSMutableDictionary *seen = [NSMutableDictionary dictionary];
    __block BOOL safe = YES;
    readXML(files[package],@"package",^(xmlNodePtr root) {
        xmlNodePtr manifest = direct(root,@"manifest");
        NSMutableSet *used = [NSMutableSet set];
        FOR_TREE(n,root) {
            for (xmlAttrPtr a=n->properties;a;a=a->next) {
                NSString *name = S(a->name);
                if ([name isEqual:@"id"]) continue;
                NSString *value = get(n,name);
                [used addObjectsFromArray:tokens(value)];
                if ([value containsString:@"#"]) [used addObject:[value componentsSeparatedByString:@"#"].lastObject];
            }
        }
        for (xmlNodePtr n=manifest->children,next;n;n=next) {
            next = n->next;
            if (![tag(n) isEqual:@"item"] || [used containsObject:get(n,@"id")]) continue;
            NSString *path = resolve(package,get(n,@"href"));
            if (![@[@"image/jpeg",@"image/png"] containsObject:types[path]] ||
                [path isEqual:book->_coverPath] ||
                [path.lastPathComponent rangeOfString:@"[^a-zA-Z0-9._-]" options:NSRegularExpressionSearch].location != NSNotFound) continue;
            int attrs = 0;
            for (xmlAttrPtr a=n->properties;a;a=a->next) attrs++;
            if (attrs != 3) continue;
            NSData *data = files[path];
            unsigned char hash[CC_SHA256_DIGEST_LENGTH];
            CC_SHA256(data.bytes,(CC_LONG)data.length,hash);
            NSArray *key = @[path.stringByDeletingLastPathComponent,types[path],
                             [NSData dataWithBytes:hash length:sizeof hash]];
            NSString *firstPath = seen[key];
            if (!firstPath) seen[key] = path;
            else if ([data isEqual:files[firstPath]]) {
                aliases[path] = firstPath;
                [output removeObjectForKey:path];
                xmlUnlinkNode(n);
                xmlFreeNode(n);
            }
        }
        if (aliases.count) output[package] = serialize(root);
    });
    if (!aliases.count) return nil;
    checkTargets(files,types,package,output,aliases,&safe);
    if (!safe) return nil;
    [self inspectFiles:output];
    return output;
}

+ (NSDictionary *)inspectFiles:(NSDictionary *)files {
    Publication *book = [Publication new];
    book->_files = files;
    [book inspect:NO operation:nil];
    BOOL safe = YES;
    checkTargets(files,book->_types,book->_package,nil,nil,&safe);
    return book->_types;
}
+ (instancetype)open:(NSURL *)url gallery:(BOOL)gallery operation:(NSOperation *)op error:(NSError **)error {
    @try {
        Publication *book = [Publication new];
        check(url.isFileURL && [url.pathExtension.lowercaseString isEqual:@"epub"]);
        NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:url.path error:NULL];
        if (![attrs.fileType isEqual:NSFileTypeRegular] || attrs.fileSize > 256*1024*1024)
            fail(FolioString(@"epub.zip"));
        book->_original = [NSData dataWithContentsOfURL:url options:0 error:error];
        if (!book->_original) return nil;
        book->_files = ReadPublicationZIP(book->_original);
        [book inspect:gallery operation:op];
        return book;
    } @catch (NSException *exception) {
        if (error) *error = [NSError errorWithDomain:@"app.folio.epub" code:1
                        userInfo:@{NSLocalizedDescriptionKey:exception.reason ?: FolioString(@"epub.structure")}];
        return nil;
    }
}
- (void)inspect:(BOOL)gallery operation:(NSOperation *)op {
    for (NSString *name in @[@"META-INF/com.apple.ibooks.display-options.xml",
                             @"META-INF/com.kobobooks.display-options.xml"]) {
        if (!_files[name]) continue;
        readXML(_files[name],@"display_options",^(xmlNodePtr root) {
            FOR_TREE(n,root)
                if ([get(n,@"name") isEqual:@"fixed-layout"] && trim(contents(n)).boolValue)
                    fail(FolioString(@"epub.layout"));
        });
    }
    readXML(_files[@"META-INF/container.xml"],@"container",^(xmlNodePtr root) {
        FOR_TREE(n,root) {
            if (![tag(n) isEqual:@"rootfile"]) continue;
            if (self->_package) fail(FolioString(@"epub.renditions"));
            if (![get(n,@"media-type") isEqual:@"application/oebps-package+xml"])
                fail(FolioString(@"epub.layout"));
            self->_package = get(n,@"full-path");
        }
        check(self->_package.length > 0);
    });
    NSMutableDictionary *meta = [NSMutableDictionary dictionary], *types = [NSMutableDictionary dictionary];
    NSMutableDictionary *ids = [NSMutableDictionary dictionary];
    _readingOrder = [NSMutableOrderedSet orderedSet];
    NSMutableArray *images = [NSMutableArray array], *spine = [NSMutableArray array];
    readXML(_files[_package],@"package",^(xmlNodePtr root) {
        NSString *version = get(root,@"version");
        if (![@[@"2.0",@"3.0"] containsObject:version]) fail(FolioString(@"epub.layout"));
        xmlNodePtr metadata = direct(root,@"metadata"), manifest = direct(root,@"manifest");
        xmlNodePtr order = direct(root,@"spine");
        check(metadata && manifest && order);
        NSString *legacy = nil, *modern = nil, *nav = nil, *ncx = nil;
        for (NSString *key in @[@"title",@"creator"]) {
            xmlNodePtr node=primaryDC(metadata,key);
            if (node) meta[[key isEqual:@"creator"]?@"author":key]=trim(contents(node));
        }
        for (xmlNodePtr n=metadata->children; n; n=n->next) {
            if (n->type != XML_ELEMENT_NODE) continue;
            NSString *t = tag(n);
            if ([t isEqual:@"meta"]) {
                if ([get(n,@"name") isEqual:@"cover"]) legacy = get(n,@"content");
                if (([get(n,@"property") hasSuffix:@":layout"] && ![trim(contents(n)) isEqual:@"reflowable"]) ||
                    ([get(n,@"name") isEqual:@"fixed-layout"] && ![get(n,@"content") isEqual:@"false"]))
                    fail(FolioString(@"epub.layout"));
            } else if (isDC(n) && ![t isEqual:@"title"] && ![t isEqual:@"creator"]) {
                NSString *field = t;
                if (!meta[field]) meta[field] = trim(contents(n));
            }
        }
        for (xmlNodePtr n=manifest->children; n; n=n->next) {
            if (n->type != XML_ELEMENT_NODE) continue;
            NSString *uid = get(n,@"id"), *mime = get(n,@"media-type").lowercaseString;
            NSArray *props = tokens(get(n,@"properties"));
            check([tag(n) isEqual:@"item"] && uid.length && mime.length && !ids[uid] && get(n,@"href").length);
            if ([mime hasPrefix:@"audio/"] || [mime hasPrefix:@"video/"] ||
                [mime containsString:@"javascript"] || [mime containsString:@"smil"] ||
                [props containsObject:@"scripted"] || get(n,@"media-overlay").length ||
                [props containsObject:@"remote-resources"] || [get(n,@"href") containsString:@":"])
                fail(FolioString(@"epub.media"));
            NSString *path = resolve(self->_package,get(n,@"href"));
            check(self->_files[path] && !types[path]);
            ids[uid] = path;
            types[path] = mime;
            if ([mime hasPrefix:@"image/"] && ![mime isEqual:@"image/svg+xml"]) [images addObject:path];
            if ([props containsObject:@"cover-image"]) {
                check(!modern);
                modern = uid;
            }
            if ([props containsObject:@"nav"]) {
                check(!nav && [mime isEqual:@"application/xhtml+xml"]);
                nav = path;
            }
            if ([mime isEqual:@"application/x-dtbncx+xml"]) ncx = path;
        }
        checkEncryption(self->_files[@"META-INF/encryption.xml"],types);
        if (modern || legacy) {
            self->_coverPath = ids[modern ?: legacy];
            check(self->_coverPath && [types[self->_coverPath] hasPrefix:@"image/"]);
            self->_hasCover = YES;
        }
        xmlNodePtr guide = direct(root,@"guide");
        for (xmlNodePtr n=guide ? guide->children : NULL; n; n=n->next) {
            if (![tag(n) isEqual:@"reference"] || ![get(n,@"type") isEqual:@"cover"]) continue;
            NSString *path = resolve(self->_package,get(n,@"href"));
            check(types[path] != nil);
            self->_hasCover = YES;
            if (!self->_coverPath && [types[path] hasPrefix:@"image/"]) self->_coverPath = path;
        }
        for (xmlNodePtr n=order->children; n; n=n->next) {
            if (n->type != XML_ELEMENT_NODE) continue;
            NSString *path = ids[get(n,@"idref")];
            check([tag(n) isEqual:@"itemref"] && path);
            if (![types[path] isEqual:@"application/xhtml+xml"] ||
                [get(n,@"properties") containsString:@"layout-pre-paginated"]) fail(FolioString(@"epub.layout"));
            [spine addObject:path];
            if (![path isEqual:nav] && ![get(n,@"linear") isEqual:@"no"])
                [self->_readingOrder addObject:path];
        }
        check(spine.count && ([version isEqual:@"3.0"] ? nav != nil : ncx != nil));
        if (legacy && modern) check([legacy isEqual:modern]);
        for (xmlNodePtr item=manifest->children;item;item=item->next) {
            if (item->type != XML_ELEMENT_NODE) continue;
            NSString *fallback = get(item,@"fallback");
            if (fallback.length) check(ids[fallback] && ![fallback isEqual:get(item,@"id")]);
        }
        if (get(order,@"toc").length) {
            ncx = ids[get(order,@"toc")];
            check(ncx && [types[ncx] isEqual:@"application/x-dtbncx+xml"]);
        }
        if (direct(root,@"bindings")) fail(FolioString(@"epub.media"));
        if (ncx) inspectContent(self->_files[ncx],ncx,NO,YES,self->_files);
        if (nav) inspectContent(self->_files[nav],nav,YES,NO,self->_files);
        NSMutableOrderedSet *content = [NSMutableOrderedSet orderedSetWithArray:spine];
        for (NSString *path in types)
            if ([types[path] isEqual:@"application/xhtml+xml"]) [content addObject:path];
        for (NSString *path in content) @autoreleasepool {
            if (op.cancelled) return;
            if (![path isEqual:nav]) inspectContent(self->_files[path],path,NO,NO,self->_files);
        }
    });
    _types = types;
    _metadata = meta;
    if (!gallery || op.cancelled) return;
    BookEngine *engine = [BookEngine new];
    engine.imageJob = _cache = [FolioImageJob new];
    engine.pictures = [NSMutableArray array];
    engine.pictureHashes = [NSMutableSet set];
    if ([images containsObject:_coverPath ?: @""]) {
        [images removeObject:_coverPath];
        [images insertObject:_coverPath atIndex:0];
    }
    for (NSString *path in images) @autoreleasepool {
        if (op.cancelled) return;
        [engine collectPicture:_files[path] file:nil];
        engine.pictures.lastObject.recommended = NO;
        if ([path isEqual:_coverPath]) _current = engine.pictures.lastObject;
    }
    _pictures = [engine.pictures copy];
}

// A chapter may share its image with a dedicated cover page. Only retarget
// a clearly marked, image-only wrapper, never rewrite the shared image.
- (void)updateWrapper:(NSString *)path image:(NSString *)image files:(NSMutableDictionary *)files {
    readXML(_files[path],@"html",^(xmlNodePtr root) {
        xmlNodePtr body = direct(root,@"body"), picture = NULL;
        if (!body || trim(contents(body)).length) return;
        FOR_TREE(n,body) {
            NSString *t = tag(n);
            if ([t isEqual:@"img"] || [t isEqual:@"image"]) {
                if (picture) return;
                picture = n;
            } else if (![@[@"body",@"div",@"p",@"section",@"span",@"svg",@"g",@"figure",@"a"] containsObject:t])
                return;
        }
        if (!picture) return;
        const xmlChar *key = BAD_CAST ([tag(picture) isEqual:@"img"] ? "src" : "href");
        xmlAttrPtr attr = xmlHasProp(picture,key);
        if (!attr || !attr->children) return;
        NSString *old = get(picture,S(key));
        if ([old containsString:@":"] || [old hasPrefix:@"//"]) return;
        NSString *oldPath = resolve(path,old);
        if ([oldPath isEqual:image] || (self->_coverPath && ![oldPath isEqual:self->_coverPath])) return;
        NSArray *from = [path componentsSeparatedByString:@"/"];
        NSArray *to = [image componentsSeparatedByString:@"/"];
        NSUInteger common = 0;
        while (common+1 < MIN(from.count,to.count) && [from[common] isEqual:to[common]]) common++;
        NSMutableArray *parts = [NSMutableArray array];
        for (NSUInteger i=common; i+1<from.count; i++) [parts addObject:@".."];
        for (NSUInteger i=common; i<to.count; i++)
            [parts addObject:[to[i] stringByAddingPercentEncodingWithAllowedCharacters:
                              NSCharacterSet.alphanumericCharacterSet]];
        NSString *relative = [parts componentsJoinedByString:@"/"];
        check([resolve(path,relative) isEqual:image]);
        xmlSetNsProp(picture,attr->ns,key,BAD_CAST relative.UTF8String);
        files[path] = serialize(root);
    });
}
- (NSDictionary *)edited:(NSURL *)cover engine:(BookEngine *)engine {
    NSMutableDictionary *files = [_files mutableCopy];
    NSData *bytes = nil;
    NSString *ext = nil;
    NSData *source = nil;
    if (cover) {
        source = bytes = FolioRasterFile(cover);
        ext = validatedRaster(bytes);
        if (!ext) fail(FolioString(@"cover.corrupt"));
        bytes = smallerImage(bytes,&ext,YES);
        if (![@[@"jpg",@"png"] containsObject:ext] || ![validatedRaster(bytes) isEqual:ext])
            fail(FolioString(@"cover.convert"));
    }
    readXML(_files[_package],@"package",^(xmlNodePtr root) {
        xmlNodePtr metadata = direct(root,@"metadata"), manifest = direct(root,@"manifest");
        BOOL modern = [get(root,@"version") isEqual:@"3.0"];
        NSString *uid = nil, *filename = nil, *image = nil;
        NSString *media = [ext isEqual:@"png"] ? @"image/png" : @"image/jpeg";
        xmlNodePtr legacy = NULL;
        for (xmlNodePtr n=metadata->children, next; n; n=next) {
            next = n->next;
            if (![tag(n) isEqual:@"meta"]) continue;
            if ([get(n,@"name") isEqual:@"cover"]) {
                if (cover && !legacy) legacy = n;
                else { xmlUnlinkNode(n); xmlFreeNode(n); }
            } else if ([get(n,@"property") isEqual:@"dcterms:modified"]) {
                NSISO8601DateFormatter *formatter = [NSISO8601DateFormatter new];
                xmlNodeSetContent(n,BAD_CAST [formatter stringFromDate:NSDate.date].UTF8String);
            }
        }
        NSMutableDictionary *pages = [NSMutableDictionary dictionary];
        for (xmlNodePtr n=manifest->children; n; n=n->next) {
            if (![tag(n) isEqual:@"item"]) continue;
            NSMutableArray *props = [tokens(get(n,@"properties")) mutableCopy];
            if ([props containsObject:@"cover-image"]) {
                [props removeObject:@"cover-image"];
                if (props.count) set(n,@"properties",[props componentsJoinedByString:@" "]);
                else xmlUnsetProp(n,BAD_CAST "properties");
            }
            NSString *path = resolve(self->_package,get(n,@"href"));
            if ([get(n,@"media-type") isEqual:@"application/xhtml+xml"])
                pages[get(n,@"id")] = path;
            // Keep the existing manifest id if the chosen raster needs no conversion.
            if (cover && !uid && [get(n,@"media-type") isEqual:media] && [bytes isEqual:files[path]]) {
                uid = get(n,@"id");
                filename = get(n,@"href");
                image = path;
                if (modern) {
                    [props addObject:@"cover-image"];
                    set(n,@"properties",[props componentsJoinedByString:@" "]);
                }
            }
        }
        if (cover && !uid) {
            uid = [@"cover-" stringByAppendingString:NSUUID.UUID.UUIDString];
            filename = [[@"folio-" stringByAppendingString:NSUUID.UUID.UUIDString] stringByAppendingPathExtension:ext];
            image = resolve(self->_package,filename);
            files[image] = bytes;
            if ([ext isEqual:@"jpg"] && bytes != source) engine.rasterSources[image] = source;
            xmlNodePtr item = xmlNewChild(manifest,manifest->ns,BAD_CAST "item",NULL);
            set(item,@"id",uid);
            set(item,@"href",filename);
            set(item,@"media-type",media);
            if (modern) set(item,@"properties",@"cover-image");
        }
        if (cover) {
            if (!legacy) legacy = xmlNewChild(metadata,metadata->ns,BAD_CAST "meta",NULL);
            set(legacy,@"name",@"cover");
            set(legacy,@"content",uid);
        }
        xmlNodePtr guide = direct(root,@"guide");
        NSMutableSet *wrappers = [NSMutableSet set];
        for (xmlNodePtr n=guide ? guide->children : NULL, next; n; n=next) {
            next = n->next;
            if (![tag(n) isEqual:@"reference"] || ![get(n,@"type") isEqual:@"cover"]) continue;
            if (!cover) { xmlUnlinkNode(n); xmlFreeNode(n); continue; }
            NSString *path = resolve(self->_package,get(n,@"href"));
            if ([pages.allValues containsObject:path]) [wrappers addObject:path];
            else if ([path isEqual:self->_coverPath]) set(n,@"href",filename);
            else fail(FolioString(@"epub.layout"));
        }
        if (guide && !elementStart(guide->children)) { xmlUnlinkNode(guide); xmlFreeNode(guide); }
        xmlNodePtr firstRef = elementStart(direct(root,@"spine")->children);
        NSString *firstID = get(firstRef,@"idref"), *front = pages[firstID];
        if (cover && self->_coverPath && front &&
            ([@[@"cover",@"cover-page",@"coverpage"] containsObject:firstID.lowercaseString] ||
             [front.lastPathComponent.stringByDeletingPathExtension.lowercaseString isEqual:@"cover"]))
            [wrappers addObject:front];
        for (NSString *path in wrappers) [self updateWrapper:path image:image files:files];
        files[self->_package] = serialize(root);
    });
    NSUInteger expanded = 0;
    for (NSData *file in files.objectEnumerator) expanded += file.length;
    if (expanded > 320*1024*1024 || [files[_package] length] > 12*1024*1024)
        fail(FolioString(@"epub.zip"));
    check(files.count <= 10000);
    return files;
}
- (BOOL)saveCopy:(NSURL *)url cover:(NSURL *)cover remove:(BOOL)remove error:(NSError **)error {
    return [self saveCopy:url engine:[BookEngine new] cover:cover remove:remove error:error];
}
- (BOOL)saveCopy:(NSURL *)url engine:(BookEngine *)engine cover:(NSURL *)cover remove:(BOOL)remove error:(NSError **)error {
    return [self saveCopy:url engine:engine cover:cover remove:remove metadata:nil error:error];
}
- (BOOL)saveCopy:(NSURL *)url engine:(BookEngine *)engine cover:(NSURL *)cover remove:(BOOL)remove metadata:(NSDictionary *)overrides error:(NSError **)error {
    @try {
        check(url.isFileURL && [url.pathExtension.lowercaseString isEqual:@"epub"] && !(remove && cover));
        engine.rasterSources = [NSMutableDictionary dictionary];
        BOOL edit = cover || (remove && _hasCover);
        NSDictionary *files = edit ? [self edited:cover engine:engine] : _files;
        NSMutableDictionary *result = [files mutableCopy];
        NSMutableDictionary *changes=[NSMutableDictionary dictionary];
        for (NSString *key in @[@"title",@"author"]) {
            NSString *v=overrides[key];
            if (v && ![trim(v) isEqual:(_metadata[key] ?: @"")]) {
                // Refined primary nodes must not be deleted or lose their identifier.
                if (!trim(v).length) fail(FolioString(@"epub.blankField"));
                changes[[key isEqual:@"author"]?@"creator":key]=trim(v);
            }
        }
        if (changes.count) readXML(files[_package],@"package",^(xmlNodePtr root) {
            xmlNodePtr md=direct(root,@"metadata"); check(md!=NULL);
            for (NSString *key in changes) {
                xmlNodePtr node=primaryDC(md,key);
                if (!node) {
                    xmlNsPtr ns=xmlSearchNsByHref(root->doc,md,DCURI);
                    if (!ns) {
                        NSString *prefix=@"dc"; NSUInteger index=0;
                        while (xmlSearchNs(root->doc,md,BAD_CAST prefix.UTF8String))
                            prefix=[NSString stringWithFormat:@"dc%lu",(unsigned long)++index];
                        ns=xmlNewNs(md,DCURI,BAD_CAST prefix.UTF8String);
                    }
                    check(ns!=NULL); node=xmlNewChild(md,ns,BAD_CAST key.UTF8String,NULL); check(node!=NULL);
                }
                check(!xmlFirstElementChild(node));
                xmlNodeSetContent(node,NULL);
                check(xmlAddChild(node,xmlNewText(BAD_CAST [changes[key] UTF8String]))!=NULL);
            }
            for (xmlNodePtr n=md->children;n;n=n->next)
                if ([tag(n) isEqual:@"meta"] && [get(n,@"property") isEqual:@"dcterms:modified"] && !get(n,@"refines").length)
                    xmlNodeSetContent(n,BAD_CAST [[[NSISO8601DateFormatter new] stringFromDate:NSDate.date] UTF8String]);
            result[self->_package]=serialize(root);
        });
        BOOL cssExists=NO;
        NSString *marker=reflowMarker(result,_package,&cssExists);
        NSString *cssName=[marker stringByAppendingString:@".css"], *cssPath=resolve(_package,cssName);
        __block BOOL usesCSS=NO;
        for (NSString *path in _readingOrder) @autoreleasepool {
            [engine validateCancelled];
            readXML(result[path],@"html",^(xmlNodePtr root) {
                if (reflowChapter(root,marker,path,cssPath,&usesCSS)) result[path] = serialize(root);
            });
        }
        if (usesCSS && !cssExists) {
            check(!result[cssPath] && result.count<10000);
            result[cssPath]=reflowCSS(marker);
            readXML(result[_package],@"package",^(xmlNodePtr root) {
                xmlNodePtr manifest=direct(root,@"manifest");
                check(manifest!=NULL);
                xmlNodePtr item=xmlNewChild(manifest,manifest->ns,BAD_CAST "item",NULL);
                check(item!=NULL);
                set(item,@"id",marker);
                set(item,@"href",cssName);
                set(item,@"media-type",@"text/css");
                result[self->_package]=serialize(root);
            });
        }
        // The small-archive fast path must not discard chapter edits.
        NSData *original = !edit && [result isEqualToDictionary:_files] ? _original : nil;
        [engine finishArchive:result original:original to:url exclusive:YES];
        if (engine.preparedArchive.length != _original.length) {
            NSString *message = [NSString stringWithFormat:FolioString(@"budget.change"),
                                (unsigned long)_original.length,(unsigned long)engine.preparedArchive.length];
            engine.notes = [NSMutableOrderedSet orderedSetWithObject:message];
            if (!engine.previewOnly) fprintf(stderr,"%s\n",message.UTF8String);
        }
        return YES;
    } @catch (NSException *exception) {
        if (error) *error = [NSError errorWithDomain:@"app.folio.epub" code:2
                        userInfo:@{NSLocalizedDescriptionKey:exception.reason ?: FolioString(@"epub.structure")}];
        return NO;
    }
}
@end
