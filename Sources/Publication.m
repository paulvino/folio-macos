#import "FolioCSSTokens.h"
#import "FolioSrcset.h"
#import "Publication.h"
#import "PublicationZIP.h"
#import "ProseLayout.h"
#import "EnginePrivate.h"

@interface BookEngine (EPUBLayoutCandidates)
- (NSUInteger)finishArchive:(NSDictionary *)input original:(NSData *)original
          alternateLayout:(NSDictionary *(^)(BOOL compact))alternateLayout
          originalBeforeLayout:(NSData *)originalBeforeLayout to:(NSURL *)url exclusive:(BOOL)exclusive;
@end

static void check(BOOL condition) {
    if (!condition) fail(FolioString(@"epub.structure"));
}
static const xmlChar *DCURI = BAD_CAST "http://purl.org/dc/elements/1.1/";
static BOOL isDC(xmlNodePtr node) {
    return node && node->ns && xmlStrEqual(node->ns->href,DCURI);
}
static NSString *localRefinement(xmlNodePtr n) {
    NSString *ref=trim(get(n,@"refines"));
    if (![ref hasPrefix:@"#"] || ref.length<2) return nil;
    NSString *fragment=[ref substringFromIndex:1];
    return fragment.stringByRemovingPercentEncoding ?: fragment;
}
static BOOL opfElement(xmlNodePtr n,xmlNodePtr parent,NSString *name) {
    return n && [tag(n) isEqual:name] && n->ns && parent->ns &&
           xmlStrEqual(n->ns->href,parent->ns->href);
}
// A changed primary name no longer has a trustworthy old sorting form or
// alternative script. Remove only these dependents and any metadata that
// directly refined a deleted dependent. Keep identities, roles, positions,
// other authors/titles and all unrelated metadata exactly as they were.
static void clearPrimaryNameDependents(xmlNodePtr md,xmlNodePtr primary) {
    xmlAttrPtr fileAs=xmlHasNsProp(primary,BAD_CAST "file-as",
                                  BAD_CAST "http://www.idpf.org/2007/opf");
    if (fileAs) xmlRemoveProp(fileAs);
    NSString *uid=get(primary,@"id");
    if (!uid.length) return;
    NSMutableDictionary<NSString *,NSNumber *> *idCounts=[NSMutableDictionary dictionary];
    for (xmlNodePtr n=md->children;n;n=n->next) {
        NSString *identifier=get(n,@"id");
        if (identifier.length) idCounts[identifier]=@([idCounts[identifier] unsignedIntegerValue]+1);
    }
    check([idCounts[uid] unsignedIntegerValue]==1);
    NSMutableDictionary<NSString *,NSMutableArray<NSValue *> *> *byTarget=[NSMutableDictionary dictionary];
    NSMutableOrderedSet<NSValue *> *removed=[NSMutableOrderedSet orderedSet];
    NSMutableArray<NSString *> *deletedIDs=[NSMutableArray array];
    NSMutableSet<NSString *> *seenIDs=[NSMutableSet set];
    void (^remove)(xmlNodePtr)=^(xmlNodePtr node) {
        NSValue *entry=[NSValue valueWithPointer:node];
        if ([removed containsObject:entry]) return;
        [removed addObject:entry];
        NSString *identifier=get(node,@"id");
        if (identifier.length && ![seenIDs containsObject:identifier]) {
            // Duplicate metadata IDs must not cause unrelated refinements to
            // be removed. A change to this ambiguous source fails atomically.
            check([idCounts[identifier] unsignedIntegerValue]==1);
            [seenIDs addObject:identifier];
            [deletedIDs addObject:identifier];
        }
    };
    for (xmlNodePtr n=md->children;n;n=n->next) {
        BOOL meta=opfElement(n,md,@"meta");
        if (!meta && !opfElement(n,md,@"link")) continue;
        NSString *target=localRefinement(n);
        if (!target.length) continue;
        if (!byTarget[target]) byTarget[target]=[NSMutableArray array];
        [byTarget[target] addObject:[NSValue valueWithPointer:n]];
        if (meta && [target isEqual:uid] &&
            [@[@"file-as",@"alternate-script"] containsObject:trim(get(n,@"property"))])
            remove(n);
    }
    for (NSUInteger i=0;i<deletedIDs.count;i++)
        for (NSValue *entry in byTarget[deletedIDs[i]]) remove(entry.pointerValue);
    for (NSValue *entry in removed) {
        xmlNodePtr n=entry.pointerValue;
        xmlUnlinkNode(n); xmlFreeNode(n);
    }
}
// Use the very same primary-node selection when displaying and when editing. A
// creator can be an illustrator/translator; a dc:title can be a subtitle.
static xmlNodePtr primaryDC(xmlNodePtr md, NSString *field) {
    BOOL author=[field isEqual:@"creator"];
    NSMutableDictionary<NSString *,NSMutableSet *> *refinements=[NSMutableDictionary dictionary];
    for (xmlNodePtr n=md->children;n;n=n->next) {
        if (![tag(n) isEqual:@"meta"] || !n->ns || !md->ns || !xmlStrEqual(n->ns->href,md->ns->href)) continue;
        NSString *key=localRefinement(n), *property=trim(get(n,@"property"));
        if (!key.length || ![property isEqual:(author?@"role":@"title-type")]) continue;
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
static const NSUInteger ChapterXMLLimit=12*1024*1024;
// Apple libxml2 also enforces its own input-lookup window (10,000,000
// bytes for the memory reader on our minimum-compatible configuration).
// Leave room below both bounds *for additions*, never relax readXML.
static const NSUInteger ReflowOutputBudget=9*1024*1024;
static void readXMLChecked(NSData *data,NSString *expected,void (^checkpoint)(void),void (^visit)(xmlNodePtr)) {
    if (checkpoint) checkpoint();
    check(data.length && data.length <= ChapterXMLLimit);
    NSString *source = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    check(source && !memchr(data.bytes,0,data.length) && ![source containsString:@"<!ENTITY"] &&
          [source rangeOfString:@"<!DOCTYPE[^>]*\\[" options:NSRegularExpressionSearch].location == NSNotFound);
    // No entity substitution, DTD loading, XInclude, stylesheet or browser execution.
    xmlDocPtr doc = xmlReadMemory(data.bytes,(int)data.length,NULL,"UTF-8",
                                  XML_PARSE_NONET | XML_PARSE_NOERROR | XML_PARSE_NOWARNING);
    check(doc != NULL);
    @try {
        if (checkpoint) checkpoint();
        xmlNodePtr root = xmlDocGetRootElement(doc);
        check([tag(root) isEqual:expected]);
        NSUInteger visits=0;
        FOR_TREE(n,root) {
            if (checkpoint && !(++visits & 1023)) checkpoint();
            if (xmlHasNsProp(n,BAD_CAST "base",XML_XML_NAMESPACE)) fail(FolioString(@"epub.layout"));
            if ([tag(n) isEqual:@"signature"]) fail(FolioString(@"epub.signature"));
        }
        visit(root);
        if (checkpoint) checkpoint();
    } @finally {
        xmlFreeDoc(doc);
    }
}
static void readXML(NSData *data,NSString *expected,void (^visit)(xmlNodePtr)) {
    readXMLChecked(data,expected,nil,visit);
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
// EPUB3 has one publication-level modification date. A date refining a
// manifest resource or metadata node describes that target, not the book.
static void stampPublication(NSMutableDictionary *files,NSDictionary *baseline,NSString *package,NSString *timestamp) {
    if ([files isEqualToDictionary:baseline]) return;
    readXML(files[package],@"package",^(xmlNodePtr root) {
        if (![get(root,@"version") isEqual:@"3.0"]) return;
        xmlNodePtr md=direct(root,@"metadata"); check(md!=NULL);
        BOOL found=NO,changed=NO;
        for (xmlNodePtr n=md->children;n;n=n->next) {
            if (!opfElement(n,md,@"meta") || ![get(n,@"property") isEqual:@"dcterms:modified"] ||
                trim(get(n,@"refines")).length) continue;
            found=YES;
            if (![trim(contents(n)) isEqual:timestamp]) {
                check(!xmlFirstElementChild(n));
                xmlNodeSetContent(n,BAD_CAST timestamp.UTF8String);
                changed=YES;
            }
        }
        if (!found) {
            xmlNodePtr n=xmlNewChild(md,md->ns,BAD_CAST "meta",BAD_CAST timestamp.UTF8String);
            check(n!=NULL); set(n,@"property",@"dcterms:modified");
            changed=YES;
        }
        if (changed) files[package]=serialize(root);
    });
}
static BOOL fontType(NSString *mime) {
    return [mime hasPrefix:@"font/"] || [@[@"application/vnd.ms-opentype",@"application/font-sfnt",
        @"application/font-woff",@"application/x-font-truetype",@"application/x-font-opentype",
        @"application/x-font-ttf"] containsObject:mime];
}
static void checkEncryption(NSData *data, NSDictionary *types,void (^checkpoint)(void)) {
    if (!data) return;
    readXMLChecked(data,@"encryption",checkpoint,^(xmlNodePtr root) {
        NSUInteger count = 0;
        for (xmlNodePtr n=root->children; n; n=n->next) {
            if (checkpoint) checkpoint();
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
static void inspectContent(NSData *data, NSString *path, BOOL nav, BOOL ncx, NSDictionary *files,
                           void (^checkpoint)(void)) {
    readXMLChecked(data,ncx ? @"ncx" : @"html",checkpoint,^(xmlNodePtr root) {
        xmlNodePtr toc = NULL;
        BOOL link = NO;
        NSUInteger visits=0;
        FOR_TREE(n,root) {
            if (checkpoint && !(++visits & 1023)) checkpoint();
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
                         NSMutableDictionary *rewrites, NSDictionary *aliases, BOOL *safe,void (^checkpoint)(void)) {
    NSMutableDictionary *anchors = [NSMutableDictionary dictionary];
    NSMutableDictionary *wanted = [NSMutableDictionary dictionary];
    for (NSString *path in types) @autoreleasepool {
        if (checkpoint) checkpoint();
        __block NSUInteger targetVisits=0;
        NSString *mime = types[path];
        NSString *rootName = @{@"application/xhtml+xml":@"html",@"image/svg+xml":@"svg",
                               @"application/x-dtbncx+xml":@"ncx"}[mime];
        void (^target)(NSString *) = ^(NSString *value) {
            if (checkpoint && !(++targetVisits & 1023)) checkpoint();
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
            // Deduplication is allowed for our ordinary inline geometry and
            // non-dependent CSS; selectors/opaque reference syntax still
            // block it rather than changing the author's selector semantics.
            if ([text containsString:@"\\"] || [text containsString:@"/*"] ||
                [text rangeOfString:@"\\[|@import|image-set|cross-fade|image\\s*\\(|src\\s*\\(" options:NSRegularExpressionSearch|NSCaseInsensitiveSearch].location != NSNotFound)
                *safe = NO;
            for (FolioCSSReference *ref in FolioCSSReferences(text)) target(ref.value);
        };
        if ([mime isEqual:@"text/css"]) {
            NSString *text = [[NSString alloc] initWithData:files[path] encoding:NSUTF8StringEncoding];
            check(text != nil);
            css(text);
            // All actual CSS dependencies are checked by css() above.
        } else if (rootName) readXMLChecked(files[path],rootName,checkpoint,^(xmlNodePtr root) {
            NSMutableSet *ids = [NSMutableSet set];
            anchors[path] = ids;
            BOOL changed = NO;
            NSUInteger visits=0;
            FOR_TREE(n,root) {
                if (checkpoint && !(++visits & 1023)) checkpoint();

                NSString *t = tag(n);
                NSString *uid = get(n,@"id");
                if (uid.length) {
                    check(![ids containsObject:uid]);
                    [ids addObject:uid];
                }
                if ([t isEqual:@"style"]) css(contents(n));
                if ([t isEqual:@"svg"]) *safe = NO;
                for (xmlAttrPtr a=n->properties; a; a=a->next) {
                    NSString *name = S(a->name);
                    xmlChar *raw=xmlNodeListGetString(n->doc,a->children,1);
                    NSString *ref=S(raw); xmlFree(raw);
                    BOOL svg=n->ns && xmlStrEqual(n->ns->href,BAD_CAST "http://www.w3.org/2000/svg");
                    if ([name isEqual:@"style"] || (svg &&
                        [@[@"fill",@"stroke",@"filter",@"mask",@"clip-path",@"marker",@"marker-start",@"marker-mid",@"marker-end",@"cursor",@"color-profile"] containsObject:name])) css(ref);
                    if ([name isEqual:@"src"] && [t isEqual:@"img"]) check(trim(ref).length > 0);
                    if ([name isEqual:@"srcset"]) {
                        *safe = NO;
                        for (FolioSrcsetCandidate *candidate in FolioSrcsetCandidates(ref)) target(candidate.url);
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
    for (NSString *key in wanted) {
        if (checkpoint) checkpoint();
        check([wanted[key] isSubsetOfSet:anchors[key]]);
    }
    readXMLChecked(files[package],@"package",checkpoint,^(xmlNodePtr root) {
        NSUInteger visits=0;
        FOR_TREE(n,root) {
            if (checkpoint && !(++visits & 1023)) checkpoint();
            if ([tag(n) isEqual:@"item"]) continue;
            NSString *href = get(n,@"href");
            if (!href.length || [href containsString:@":"]) continue;
            NSString *key = resolve(package,href);
            BOOL record=opfElement(n,n->parent,@"link") && [tag(n->parent) isEqual:@"metadata"] &&
                        [tokens(get(n,@"rel")) containsObject:@"record"];
            // Linked metadata records are not publication resources and may
            // legitimately be absent from the manifest. They must still exist.
            check(types[key] != nil || (record && files[key] != nil));
            if (aliases[key] || (record && !types[key])) *safe = NO;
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
    return FolioProseContextProtected(node);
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
    return !FolioProseInlineProtected(node);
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

static BOOL styleParagraph(xmlNodePtr p, BOOL ao3, NSString *dominant, NSString *marker, BOOL compact, FolioProseLayout *layout, BOOL *matched, BOOL *retainedForCSS) {
    *matched = NO;
    NSString *cl = originalClass(p,marker), *style = get(p,@"style");
    BOOL alreadyStyled = [style hasSuffix:geometry] || [tokens(get(p,@"class")) containsObject:marker];
    if ([layout protects:p] || !neutralLayout(p,NO) || specialContext(p) ||
        (cl.length && ![cl isEqual:dominant] && !oneOf(cl,@[@"normal",@"MsoNormal",@"prose",@"bodytext",@"text"])))
        return NO;
    NSMutableArray *pairs = [NSMutableArray array];
    xmlNodePtr leading = NULL, trailing=FolioTrailingAppleBreak(p);
    for (xmlNodePtr n=nextElement(p,p); n; n=nextElement(n,p)) {
        if ([layout protects:n]) return NO;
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
    NSString *newStyle=[(style.length ? [style stringByAppendingString:@";"] : @"") stringByAppendingString:geometry];
    // Adding a class or style can change [class=...], [class], [style]
    // and similar authored selector matches. Leave this paragraph and its
    // original lineation alone if either attribute change is unsafe.
    if (![layout mayAugmentClass:p className:marker] ||
        (!alreadyStyled && !compact && ![layout maySetStyle:p style:newStyle])) {
        *retainedForCSS=YES;
        return NO;
    }
    // Already compacted paragraphs from earlier Folio versions only need the
    // CSS fallback. Do not compact their gaps a second time on a repeat pass.
    if (alreadyStyled) {
        if (!leading && !pairs.count) *matched = YES;
        return NO;
    }
    // A linked declaration cannot reliably outrank an inline !important. On
    // budget-constrained chapters retain such author styles instead.
    if (compact && [style.lowercaseString containsString:@"!important"]) {
        *retainedForCSS=YES;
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
    if (!compact) set(p,@"style",newStyle);
    *matched = YES;
    return YES;
}

static BOOL plainPublicationGap(xmlNodePtr n, NSString *dominant) {
    if ([tag(n) isEqual:@"br"]) return !n->properties;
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

static BOOL reflowChapter(xmlNodePtr root, NSString *marker, NSString *path, NSString *cssPath, BOOL compact, FolioProseLayout *layout, BOOL *usesCSS, BOOL *retainedForCSS) {
    BOOL changed = NO;
    xmlNodePtr head=direct(root,@"head");
    if (compact && !head) return NO;
    BOOL marked=NO;
    FOR_TREE(block,root) {
        if (!oneOf(tag(block),@[@"body",@"div",@"section",@"article",@"main"])) continue;
        BOOL ao3;
        if ([layout protects:block] || !narrativeBlock(block,&ao3)) continue;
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
            if (prose && plainPublicationGap(n,dominant) && ![layout protectsSpacer:n]) {
                if (!gap) gap = [NSMutableArray array];
                [gap addObject:[NSValue valueWithPointer:n]];
                continue;
            }
            BOOL matched=NO;
            prose = [tag(n) isEqual:@"p"] && styleParagraph(n,ao3,dominant,marker,compact,layout,&matched,retainedForCSS);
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

// A generated cover may be physically retained after its designation is removed.
// Recognize Folio's own exact image-only wrapper, not arbitrary title/illustration pages.
static NSString *ownedCoverWrapper(NSString *package, NSString *path, NSDictionary *files, NSDictionary *types) {
    if (![path isEqual:resolve(package,@"cover.xhtml")] ||
        ![types[resolve(package,@"folio-base.css")] isEqual:@"text/css"]) return nil;
    __block NSString *image=nil;
    readXML(files[path],@"html",^(xmlNodePtr root) {
        xmlNodePtr head=direct(root,@"head"), body=direct(root,@"body");
        if (!head || !body || ![get(body,@"class") isEqual:@"folio-cover"] ||
            trim(contents(body)).length) return;
        for (xmlAttrPtr a=body->properties;a;a=a->next)
            if (a->ns || !xmlStrEqual(a->name,BAD_CAST "class")) return;
        xmlNodePtr title=direct(head,@"title"), link=direct(head,@"link");
        if (!title || !link || ![get(link,@"rel") isEqual:@"stylesheet"] ||
            ![get(link,@"href") isEqual:@"folio-base.css"]) return;
        NSUInteger count=0;
        for (xmlNodePtr n=head->children;n;n=n->next)
            if (n->type==XML_ELEMENT_NODE && ++count>2) return;
        xmlNodePtr picture=NULL;
        for (xmlNodePtr n=body->children;n;n=n->next) {
            if (n->type!=XML_ELEMENT_NODE) continue;
            if (picture || ![tag(n) isEqual:@"img"]) return;
            picture=n;
        }
        if (!picture || elementStart(picture->children)) return;
        for (xmlAttrPtr a=picture->properties;a;a=a->next)
            if (a->ns || !(xmlStrEqual(a->name,BAD_CAST "src") || xmlStrEqual(a->name,BAD_CAST "alt"))) return;
        NSString *ref=get(picture,@"src");
        if (!ref.length || [ref containsString:@":"] || [ref hasPrefix:@"//"] ||
            [ref containsString:@"#"] || [ref containsString:@"?"]) return;
        NSString *target=resolve(path,ref);
        if ([@[@"image/jpeg",@"image/png"] containsObject:types[target]]) image=target;
    });
    return image;
}
static BOOL generatedCoverItem(xmlNodePtr item, NSString *package, NSString *path, NSString *wrapperImage) {
    NSString *uid=get(item,@"id"), *file=path.lastPathComponent;
    if (![path.stringByDeletingLastPathComponent isEqual:package.stringByDeletingLastPathComponent] ||
        ![@[@"image/jpeg",@"image/png"] containsObject:get(item,@"media-type")]) return NO;
    if ([uid isEqual:@"cover-image"] && [path isEqual:wrapperImage] &&
        [@[@"cover.jpg",@"cover.png"] containsObject:file]) return YES;
    NSString *stem=file.stringByDeletingPathExtension;
    return [uid hasPrefix:@"cover-"] && [stem hasPrefix:@"folio-"] &&
           [[NSUUID alloc] initWithUUIDString:[uid substringFromIndex:6]] &&
           [[NSUUID alloc] initWithUUIDString:[stem substringFromIndex:6]] &&
           [@[@"jpg",@"png"] containsObject:file.pathExtension];
}
// Retire only provably unused previous generated covers. Any opaque resource,
// escaped/unrecognized text reference or ID consumer conservatively blocks removal.
static BOOL mentionsCover(NSString *value, NSString *file, NSString *uid) {
    if (!value.length) return NO;
    NSString *decoded=value.stringByRemovingPercentEncoding;
    if (!decoded && [value rangeOfString:@"%[0-9A-Fa-f]{2}" options:NSRegularExpressionSearch].location!=NSNotFound)
        return YES;
    decoded=decoded ?: value;
    return [value containsString:file] || [decoded containsString:file] || (uid.length && [decoded containsString:uid]) ||
           [value containsString:@"\\"];
}
static BOOL xmlMentionsCover(xmlNodePtr root, xmlNodePtr except, NSString *file, NSString *uid) {
    if (mentionsCover(contents(root),file,uid)) return YES;
    FOR_TREE(n,root) {
        if (n==except) continue;
        for (xmlAttrPtr a=n->properties;a;a=a->next) {
            xmlChar *raw=xmlNodeListGetString(n->doc,a->children,1);
            BOOL uses=mentionsCover(S(raw),file,xmlStrEqual(a->name,BAD_CAST "properties") ? nil : uid);
            xmlFree(raw);
            if (uses) return YES;
        }
    }
    return NO;
}
static BOOL previousCoverUnused(NSDictionary *files, NSDictionary *types, NSString *package,
                                xmlNodePtr root, xmlNodePtr item, NSString *path) {
    NSString *name=path.lastPathComponent, *uid=get(item,@"id");
    if (xmlMentionsCover(root,item,name,uid)) return NO;
    for (NSString *other in files) @autoreleasepool {
        if ([other isEqual:package] || [other isEqual:@"mimetype"] ||
            [other isEqual:@"META-INF/container.xml"] || [other isEqual:path]) continue;
        NSString *type=types[other];
        if (fontType(type) || [@[@"image/jpeg",@"image/png",@"image/gif",@"image/webp",@"image/avif"] containsObject:type])
            continue;
        if ([type isEqual:@"text/css"]) {
            NSString *text=[[NSString alloc] initWithData:files[other] encoding:NSUTF8StringEncoding];
            if (!text || mentionsCover(text,name,nil)) return NO;
            for (FolioCSSReference *ref in FolioCSSReferences(text))
                if (mentionsCover(ref.value,name,nil)) return NO;
            continue;
        }
        NSString *expected=@{@"application/xhtml+xml":@"html",@"image/svg+xml":@"svg",
          @"application/x-dtbncx+xml":@"ncx"}[type ?: @""];
        if (!expected && [other isEqual:@"META-INF/encryption.xml"]) expected=@"encryption";
        if (!expected) return NO;
        __block BOOL used=NO;
        @try {
            readXML(files[other],expected,^(xmlNodePtr tree) { used=xmlMentionsCover(tree,NULL,name,nil); });
        } @catch (NSException *error) { return NO; }
        if (used) return NO;
    }
    return YES;
}

// A format-changing resize must change the actual EPUB member, not only
// label JPEG/PNG bytes with their previous WebP suffix. Keep manifest IDs.
static NSString *mappedRasterReference(NSString *from, NSString *value, NSDictionary *paths) {
    NSString *ref=trim(value);
    if (!ref.length || [ref hasPrefix:@"#"] || [ref hasPrefix:@"//"] ||
        [ref rangeOfString:@"^[A-Za-z][A-Za-z0-9+.-]*:" options:NSRegularExpressionSearch].location!=NSNotFound)
        return value;
    NSString *old=resolve(from,ref), *replacement=paths[old];
    if (!replacement || [replacement isEqual:old]) return value;
    NSRange suffix=[ref rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"?#"]];
    return [relativeHref(from,replacement) stringByAppendingString:
            suffix.location==NSNotFound ? @"" : [ref substringFromIndex:suffix.location]];
}
static NSString *mappedRasterCSS(NSString *from, NSString *text, NSDictionary *paths, void (^checkpoint)(void)) {
    NSMutableString *result=[text mutableCopy];
    BOOL changed=NO;
    for (FolioCSSReference *ref in [FolioCSSReferences(text) reverseObjectEnumerator]) {
        if (checkpoint) checkpoint();
        NSString *mapped=mappedRasterReference(from,ref.value,paths);
        if (![mapped isEqual:ref.value]) {
            [result replaceCharactersInRange:ref.tokenRange withString:FolioCSSURL(mapped)];
            changed=YES;
        }
    }
    // Alternate-image syntax can contain quoted URL alternatives and MIME
    // descriptors outside url() tokens. Refuse an uncertain rewrite rather
    // than retaining an old hint that would hide the converted illustration.
    BOOL complex=[result rangeOfString:@"(?i)image-set\\s*\\(|cross-fade\\s*\\(|image\\s*\\(|src\\s*\\(" options:NSRegularExpressionSearch].location!=NSNotFound;
    if (complex) {
        if (changed && [result rangeOfString:@"(?i)type\\s*\\(" options:NSRegularExpressionSearch].location!=NSNotFound)
            fail(FolioString(@"image.relink"));
        for (NSString *old in paths) if (![old isEqual:paths[old]] &&
             mentionsCover(result,old.lastPathComponent,nil)) fail(FolioString(@"image.relink"));
    }
    return result;
}
static NSString *mappedRasterSrcset(NSString *from, NSString *value, NSDictionary *paths) {
    NSMutableString *result=[value mutableCopy];
    for (FolioSrcsetCandidate *candidate in [FolioSrcsetCandidates(value) reverseObjectEnumerator]) {
        NSString *mapped=mappedRasterReference(from,candidate.url,paths);
        if (![mapped isEqual:candidate.url]) [result replaceCharactersInRange:candidate.urlRange withString:mapped];
    }
    return result;
}

static void recordRasterAttribute(NSMutableDictionary *changes, NSString *name, NSString *source, NSString *output) {
    if ([source isEqual:output]) return;
    if (!changes[name]) changes[name]=[NSMutableSet set];
    [changes[name] addObject:@[source ?: @"",output ?: @""]];
}
// HTML <picture> source descriptors are used by browsers to pick a supported
// image. A MIME hint is meaningful only if every candidate has the same type.
static NSString *mappedPictureType(xmlNodePtr node, NSString *path, NSDictionary *types, NSDictionary *media) {
    NSString *declared=get(node,@"type");
    if (!declared.length || ![tag(node) isEqual:@"source"] || ![tag(node->parent) isEqual:@"picture"]) return declared;
    NSString *setValue=trim(get(node,@"srcset"));
    if (!setValue.length) setValue=trim(get(node,@"src"));
    NSMutableSet *found=[NSMutableSet set];
    BOOL changed=NO, unknown=NO;
    for (FolioSrcsetCandidate *candidate in FolioSrcsetCandidates(setValue)) {
        NSString *ref=candidate.url;
        if ([ref.lowercaseString hasPrefix:@"data:image/"]) {
            NSString *header=[[ref componentsSeparatedByString:@","].firstObject substringFromIndex:5];
            NSString *type=[header componentsSeparatedByString:@";"].firstObject.lowercaseString;
            if (type.length) [found addObject:type]; else unknown=YES;
            continue;
        }
        if (!ref.length || [ref hasPrefix:@"//"] || [ref containsString:@":"] || [ref hasPrefix:@"#"]) { unknown=YES; continue; }
        NSString *original=resolve(path,ref);
        NSString *type=media[original] ?: types[original];
        if (!type) { unknown=YES; continue; }
        if (media[original]) changed=YES;
        [found addObject:type];
    }
    if (!changed) return declared;
    if (unknown || found.count!=1) fail(FolioString(@"image.relink"));
    return found.anyObject;
}

@implementation Publication {
    NSMutableOrderedSet *_readingOrder;
    NSDictionary *_types;
    NSData *_original;
    NSDictionary *_files;
    NSString *_package, *_coverPath;
    FolioImageJob *_cache;
}
+ (NSDictionary *)remapRasters:(NSDictionary *)files types:(NSDictionary *)types
                       paths:(NSDictionary<NSString *,NSString *> *)paths media:(NSDictionary<NSString *,NSString *> *)media {
    return [self remapRasters:files types:types paths:paths media:media checkpoint:nil resultTypes:NULL];
}
+ (NSDictionary *)remapRasters:(NSDictionary *)files types:(NSDictionary *)types
                       paths:(NSDictionary<NSString *,NSString *> *)paths media:(NSDictionary<NSString *,NSString *> *)media
                  checkpoint:(void (^)(void))checkpoint resultTypes:(NSDictionary **)resultTypes {
    if (!paths.count) { if (resultTypes) *resultTypes=types; return files; }
    Publication *book=[Publication new]; book->_files=files; [book inspect:NO operation:nil checkpoint:checkpoint];
    NSString *package=book->_package;
    NSMutableDictionary *out=[files mutableCopy];
    NSMutableDictionary<NSString *,NSMutableSet<NSArray<NSString *> *> *> *attributeChanges=[NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *styleSources=[NSMutableArray array];
    for (NSString *path in paths) {
        if (checkpoint) checkpoint();
        NSString *target=paths[path];
        check(files[path] && ([path isEqual:target] || !files[target]));
        if (![path isEqual:target]) {
            out[target]=files[path];
            [out removeObjectForKey:path];
        }
    }
    for (NSString *path in files) @autoreleasepool {
        if (checkpoint) checkpoint();
        if (paths[path] || [path isEqual:@"mimetype"] || [path isEqual:@"META-INF/container.xml"] ||
            [path isEqual:@"META-INF/encryption.xml"]) continue;
        NSString *type=types[path];
        if (fontType(type) || [@[@"image/jpeg",@"image/png",@"image/gif",@"image/webp",@"image/avif"] containsObject:type])
            continue;
        if ([type isEqual:@"text/css"]) {
            NSString *text=[[NSString alloc] initWithData:files[path] encoding:NSUTF8StringEncoding];
            check(text!=nil);
            [styleSources addObject:text];
            NSString *mapped=mappedRasterCSS(path,text,paths,checkpoint);
            if (![mapped isEqual:text]) out[path]=[mapped dataUsingEncoding:NSUTF8StringEncoding];
            continue;
        }
        BOOL opf=[path isEqual:package];
        NSString *expected=opf ? @"package" : @{@"application/xhtml+xml":@"html",@"image/svg+xml":@"svg",
          @"application/x-dtbncx+xml":@"ncx"}[type ?: @""];
        if (!expected) fail(FolioString(@"image.relink"));
        readXMLChecked(files[path],expected,checkpoint,^(xmlNodePtr root) {
            BOOL changed=NO;
            NSUInteger visits=0;
            FOR_TREE(n,root) {
                if (checkpoint && !(++visits & 1023)) checkpoint();
                BOOL item=opf && [tag(n) isEqual:@"item"];
                if (item) {
                    NSString *ref=get(n,@"href"), *original=resolve(path,ref);
                    if (paths[original]) {
                        set(n,@"media-type",media[original]);
                        changed=YES;
                    }
                }
                if ([tag(n) isEqual:@"style"]) {
                    NSString *old=contents(n), *mapped=mappedRasterCSS(path,old,paths,checkpoint);
                    [styleSources addObject:old];
                    if (![mapped isEqual:old]) {
                        // CSS is literal text, not XML entity syntax. A raw
                        // ampersand in a CSS string must survive the rewrite.
                        xmlNodeSetContent(n,NULL);
                        check(xmlAddChild(n,xmlNewText(BAD_CAST mapped.UTF8String))!=NULL);
                        check([contents(n) isEqual:mapped]);
                        changed=YES;
                    }
                }
                NSString *sourceType=get(n,@"type"), *mappedType=mappedPictureType(n,path,types,media);
                if (![mappedType isEqual:sourceType]) {
                    recordRasterAttribute(attributeChanges,@"type",sourceType,mappedType);
                    set(n,@"type",mappedType);
                    changed=YES;
                }
                for (xmlAttrPtr a=n->properties,next;a;a=next) {
                    next=a->next;
                    NSString *name=S(a->name).lowercaseString;
                    xmlChar *raw=xmlNodeListGetString(n->doc,a->children,1);
                    NSString *old=S(raw); xmlFree(raw);
                    NSString *mapped=old;
                    if ([name isEqual:@"srcset"]) mapped=mappedRasterSrcset(path,old,paths);
                    else if ([@[@"src",@"href",@"poster",@"longdesc",@"background",@"data",@"cite",
                                 @"action",@"formaction",@"icon"] containsObject:name])
                        mapped=mappedRasterReference(path,old,paths);
                    else if ([@[@"style",@"fill",@"stroke",@"filter",@"mask",@"clip-path",@"marker",
                                 @"marker-start",@"marker-mid",@"marker-end"] containsObject:name])
                        mapped=mappedRasterCSS(path,old,paths,checkpoint);
                    if (![mapped isEqual:old]) {
                        if (!opf) recordRasterAttribute(attributeChanges,name,old,mapped);
                        xmlSetNsProp(n,a->ns,a->name,BAD_CAST mapped.UTF8String);
                        changed=YES;
                    }
                }
            }
            if (changed) out[path]=serialize(root);
        });
    }
    for (NSString *css in styleSources) {
        if (checkpoint) checkpoint();
        if (!FolioCSSAttributeRemapSafe(css,attributeChanges)) fail(FolioString(@"image.relink"));
    }
    NSDictionary *checked=[self inspectFiles:out checkpoint:checkpoint];
    if (resultTypes) *resultTypes=checked;
    return out;
}
// Restrict merging to plain siblings with simple names and no OPF ID consumers.
+ (NSDictionary *)mergeDuplicates:(NSDictionary *)files types:(NSDictionary *)types {
    return [self mergeDuplicates:files types:types checkpoint:nil];
}
+ (NSDictionary *)mergeDuplicates:(NSDictionary *)files types:(NSDictionary *)types
                       checkpoint:(void (^)(void))checkpoint {
    Publication *book = [Publication new];
    book->_files = files;
    [book inspect:NO operation:nil checkpoint:checkpoint];
    NSString *package = book->_package;
    for (NSString *path in files) {
        if (checkpoint) checkpoint();
        if (!types[path] && ![path isEqual:package] && ![path isEqual:@"mimetype"] &&
            ![path isEqual:@"META-INF/container.xml"]) return nil;
    }
    NSMutableDictionary *output = [files mutableCopy], *aliases = [NSMutableDictionary dictionary];
    NSMutableDictionary *seen = [NSMutableDictionary dictionary];
    __block BOOL safe = YES;
    readXMLChecked(files[package],@"package",checkpoint,^(xmlNodePtr root) {
        xmlNodePtr manifest = direct(root,@"manifest");
        NSMutableSet *used = [NSMutableSet set];
        NSUInteger visits=0;
        FOR_TREE(n,root) {
            if (checkpoint && !(++visits & 1023)) checkpoint();
            for (xmlAttrPtr a=n->properties;a;a=a->next) {
                NSString *name = S(a->name);
                if ([name isEqual:@"id"]) continue;
                NSString *value = get(n,name);
                [used addObjectsFromArray:tokens(value)];
                if ([value containsString:@"#"]) [used addObject:[value componentsSeparatedByString:@"#"].lastObject];
            }
        }
        for (xmlNodePtr n=manifest->children,next;n;n=next) {
            if (checkpoint) checkpoint();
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
    checkTargets(files,types,package,output,aliases,&safe,checkpoint);
    if (!safe) return nil;
    [self inspectFiles:output checkpoint:checkpoint];
    return output;
}

+ (NSDictionary *)inspectFiles:(NSDictionary *)files {
    return [self inspectFiles:files checkpoint:nil];
}
+ (NSDictionary *)inspectFiles:(NSDictionary *)files checkpoint:(void (^)(void))checkpoint {
    Publication *book = [Publication new];
    book->_files = files;
    [book inspect:NO operation:nil checkpoint:checkpoint];
    BOOL safe = YES;
    checkTargets(files,book->_types,book->_package,nil,nil,&safe,checkpoint);
    return book->_types;
}
+ (instancetype)open:(NSURL *)url gallery:(BOOL)gallery operation:(NSOperation *)op error:(NSError **)error {
    return [self open:url gallery:gallery operation:op journal:[FolioLog new] error:error];
}
+ (instancetype)open:(NSURL *)url gallery:(BOOL)gallery operation:(NSOperation *)op
                  journal:(FolioLog *)log error:(NSError **)error {
    [log stage:FEpubOpen];
    FResult result=FError;
    @try {
        if (op.cancelled) return nil;
        Publication *book = [Publication new];
        check(url.isFileURL && [url.pathExtension.lowercaseString isEqual:@"epub"]);
        NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:url.path error:NULL];
        if (![attrs.fileType isEqual:NSFileTypeRegular] || attrs.fileSize > 256*1024*1024)
            fail(FolioString(@"epub.zip"));
        book->_original = [NSData dataWithContentsOfURL:url options:0 error:error];
        [log inputBytes:book->_original.length];
        if (!book->_original || op.cancelled) return nil;
        [log stage:FParse];
        void (^checkpoint)(void)=nil;
        if (op) checkpoint=^{ if (op.cancelled) fail(FolioString(@"engine.cancelled")); };
        book->_files = ReadPublicationZIPChecked(book->_original,checkpoint);
        [book inspect:gallery operation:op checkpoint:checkpoint];
        if (op.cancelled) return nil;
        [log chapters:book->_readingOrder.count];
        NSUInteger images=0;
        for (NSString *type in book->_types.objectEnumerator)
            if ([type hasPrefix:@"image/"]) images++;
        [log images:images];
        result=FSuccess;
        return book;
    } @catch (NSException *exception) {
        if (error) *error = [NSError errorWithDomain:@"app.folio.epub" code:1
                        userInfo:@{NSLocalizedDescriptionKey:op.cancelled ? FolioString(@"engine.cancelled") :
                                  (exception.reason ?: FolioString(@"epub.structure"))}];
        return nil;
    } @finally {
        [log finish:op.cancelled ? FCancel : result];
    }
}
- (void)inspect:(BOOL)gallery operation:(NSOperation *)op {
    [self inspect:gallery operation:op checkpoint:nil];
}
- (void)inspect:(BOOL)gallery operation:(NSOperation *)op checkpoint:(void (^)(void))checkpoint {
    if (checkpoint) checkpoint();
    for (NSString *name in @[@"META-INF/com.apple.ibooks.display-options.xml",
                             @"META-INF/com.kobobooks.display-options.xml"]) {
        if (!_files[name]) continue;
        readXMLChecked(_files[name],@"display_options",checkpoint,^(xmlNodePtr root) {
            NSUInteger visits=0;
            FOR_TREE(n,root) {
                if (checkpoint && !(++visits & 1023)) checkpoint();
                if ([get(n,@"name") isEqual:@"fixed-layout"] && trim(contents(n)).boolValue)
                    fail(FolioString(@"epub.layout"));
            }
        });
    }
    readXMLChecked(_files[@"META-INF/container.xml"],@"container",checkpoint,^(xmlNodePtr root) {
        NSUInteger visits=0;
        FOR_TREE(n,root) {
            if (checkpoint && !(++visits & 1023)) checkpoint();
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
    readXMLChecked(_files[_package],@"package",checkpoint,^(xmlNodePtr root) {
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
            if (checkpoint) checkpoint();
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
            if (checkpoint) checkpoint();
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
        checkEncryption(self->_files[@"META-INF/encryption.xml"],types,checkpoint);
        if (modern || legacy) {
            self->_coverPath = ids[modern ?: legacy];
            check(self->_coverPath && [types[self->_coverPath] hasPrefix:@"image/"]);
            self->_hasCover = YES;
        }
        xmlNodePtr guide = direct(root,@"guide");
        for (xmlNodePtr n=guide ? guide->children : NULL; n; n=n->next) {
            if (checkpoint) checkpoint();
            if (![tag(n) isEqual:@"reference"] || ![get(n,@"type") isEqual:@"cover"]) continue;
            NSString *path = resolve(self->_package,get(n,@"href"));
            check(types[path] != nil);
            self->_hasCover = YES;
            if (!self->_coverPath && [types[path] hasPrefix:@"image/"]) self->_coverPath = path;
        }
        for (xmlNodePtr n=order->children; n; n=n->next) {
            if (checkpoint) checkpoint();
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
            if (checkpoint) checkpoint();
            if (item->type != XML_ELEMENT_NODE) continue;
            NSString *fallback = get(item,@"fallback");
            if (fallback.length) check(ids[fallback] && ![fallback isEqual:get(item,@"id")]);
        }
        if (get(order,@"toc").length) {
            ncx = ids[get(order,@"toc")];
            check(ncx && [types[ncx] isEqual:@"application/x-dtbncx+xml"]);
        }
        if (direct(root,@"bindings")) fail(FolioString(@"epub.media"));
        if (ncx) inspectContent(self->_files[ncx],ncx,NO,YES,self->_files,checkpoint);
        if (nav) inspectContent(self->_files[nav],nav,YES,NO,self->_files,checkpoint);
        NSMutableOrderedSet *content = [NSMutableOrderedSet orderedSetWithArray:spine];
        for (NSString *path in types)
            if ([types[path] isEqual:@"application/xhtml+xml"]) [content addObject:path];
        for (NSString *path in content) @autoreleasepool {
            if (checkpoint) checkpoint();
            if (op.cancelled) return;
            if (![path isEqual:nav]) inspectContent(self->_files[path],path,NO,NO,self->_files,checkpoint);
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
        if (checkpoint) checkpoint();
        if (op.cancelled) return;
        [engine collectPicture:_files[path] file:nil];
        engine.pictures.lastObject.recommended = NO;
        if ([path isEqual:_coverPath]) _current = engine.pictures.lastObject;
    }
    _pictures = [engine.pictures copy];
}

// EPUB semantics can explicitly identify a cover page even when its filename
// and manifest ID are arbitrary. A landmark is also a semantic designation.
static BOOL coverSemantic(xmlNodePtr node, NSString *semantic) {
    xmlChar *type=xmlGetNsProp(node,BAD_CAST "type",BAD_CAST "http://www.idpf.org/2007/ops");
    NSArray *value=tokens(S(type)); xmlFree(type);
    return [value containsObject:semantic];
}
static BOOL svgNode(xmlNodePtr node) {
    return node && node->ns && xmlStrEqual(node->ns->href,BAD_CAST "http://www.w3.org/2000/svg");
}
static BOOL localCoverRef(NSString *path,NSString *ref,NSDictionary *types) {
    if (!ref.length || [ref containsString:@":"] || [ref hasPrefix:@"//"] || [ref hasPrefix:@"#"] ||
        [ref containsString:@"?"] || [ref containsString:@"#"]) return NO;
    return [types[resolve(path,ref)] hasPrefix:@"image/"];
}
static BOOL coverCandidates(NSString *path,NSString *value,NSDictionary *types) {
    NSArray *candidates=FolioSrcsetCandidates(value);
    if (!candidates.count) return NO;
    for (FolioSrcsetCandidate *candidate in candidates)
        if (!localCoverRef(path,candidate.url,types)) return NO;
    return YES;
}
// Do not change any shared raster in place. Retarget only a dedicated wrapper
// with one logical image; its responsive variants and SVG title/desc are part
// of that same visual. An author's mixed title page remains unchanged.
- (BOOL)updateWrapper:(NSString *)path image:(NSString *)image media:(NSString *)media
                owned:(BOOL)owned explicit:(BOOL)explicit files:(NSMutableDictionary *)files engine:(BookEngine *)engine {
    __block BOOL updated=NO;
    readXMLChecked(_files[path],@"html",^{ [engine validateCancelled]; },^(xmlNodePtr root) {
        xmlNodePtr body=direct(root,@"body"), picture=NULL, responsive=NULL;
        if (!body) return;
        NSMutableArray<NSValue *> *sources=[NSMutableArray array];
        NSMutableArray<NSString *> *styles=[NSMutableArray array];
        NSUInteger visits=0;
        FOR_TREE(n,body) {
            if (!(++visits & 1023)) [engine validateCancelled];
            NSString *t=tag(n);
            BOOL svgLabel=svgNode(n) && oneOf(t,@[@"title",@"desc"]);
            if (svgLabel) {
                if (elementStart(n->children)) return;
                continue;
            }
            for (xmlNodePtr child=n->children;child;child=child->next)
                if ((child->type==XML_TEXT_NODE || child->type==XML_CDATA_SECTION_NODE) && trim(S(child->content)).length) return;
            if (oneOf(t,@[@"img",@"image"])) {
                if (picture || ([t isEqual:@"image"] && !svgNode(n))) return;
                picture=n;
            } else if ([t isEqual:@"picture"]) {
                if (responsive) return;
                responsive=n;
            } else if ([t isEqual:@"source"]) {
                if (n->parent!=responsive || !responsive) return;
                [sources addObject:[NSValue valueWithPointer:n]];
            } else if (!oneOf(t,@[@"body",@"div",@"p",@"section",@"span",@"svg",@"g",@"figure",@"a"])) return;
        }
        if (!picture || (responsive && (picture->parent!=responsive || ![tag(picture) isEqual:@"img"]))) return;
        NSString *relative=relativeHref(path,image), *primary=nil;
        NSMutableArray<NSArray *> *edits=[NSMutableArray array];
        NSMutableDictionary *changes=[NSMutableDictionary dictionary];
        void (^change)(xmlNodePtr,xmlAttrPtr,NSString *)=^(xmlNodePtr n,xmlAttrPtr a,NSString *value) {
            xmlChar *raw=xmlNodeListGetString(n->doc,a->children,1);
            NSString *old=S(raw); xmlFree(raw);
            if ([old isEqual:value]) return;
            NSString *name=S(a->name);
            if (!changes[name]) changes[name]=[NSMutableSet set];
            [changes[name] addObject:@[old,value]];
            [edits addObject:@[[NSValue valueWithPointer:n],[NSValue valueWithPointer:a],value]];
        };
        BOOL htmlImage=[tag(picture) isEqual:@"img"];
        for (xmlAttrPtr attr=picture->properties;attr;attr=attr->next) {
            NSString *key=S(attr->name);
            xmlChar *raw=xmlNodeListGetString(picture->doc,attr->children,1);
            NSString *old=S(raw); xmlFree(raw);
            if ([key isEqual:(htmlImage?@"src":@"href")]) {
                if (!localCoverRef(path,old,self->_types)) return;
                NSString *target=resolve(path,old);
                if (primary && ![primary isEqual:target]) return;
                primary=target; change(picture,attr,relative);
            } else if (htmlImage && [key isEqual:@"srcset"]) {
                if (!coverCandidates(path,old,self->_types)) return;
                // A new raster is one image, not N widths/densities. Keep the
                // responsive element and media conditions; use one honest URL.
                change(picture,attr,relative);
            }
        }
        if (!primary || (!owned && !explicit && (![primary isEqual:self->_coverPath] || !self->_coverPath))) return;
        if ([primary isEqual:image] && [self->_coverPath isEqual:image]) { updated=YES; return; }
        for (NSValue *value in sources) {
            xmlNodePtr source=value.pointerValue;
            xmlAttrPtr srcset=xmlHasProp(source,BAD_CAST "srcset");
            if (!srcset || !coverCandidates(path,get(source,@"srcset"),self->_types)) return;
            change(source,srcset,relative);
            xmlAttrPtr type=xmlHasProp(source,BAD_CAST "type");
            if (type) change(source,type,media);
        }
        // Attribute-dependent author rules would change meaning if we rewrite
        // these URLs; preserve the wrapper and explicitly warn instead.
        FOR_TREE(n,root) if ([tag(n) isEqual:@"style"]) [styles addObject:contents(n)];
        for (NSString *key in self->_types) {
            [engine validateCancelled];
            if (![self->_types[key] isEqual:@"text/css"]) continue;
            NSString *style=[[NSString alloc] initWithData:self->_files[key] encoding:NSUTF8StringEncoding];
            if (!style) return;
            [styles addObject:style];
        }
        for (NSString *style in styles) {
            [engine validateCancelled];
            if (!FolioCSSAttributeRemapSafe(style,changes)) return;
        }
        for (NSArray *edit in edits) {
            xmlNodePtr node=[edit[0] pointerValue]; xmlAttrPtr attr=[edit[1] pointerValue];
            // Never reuse a possibly freed attribute after changing it.
            NSString *value=edit[2];
            check(xmlSetNsProp(node,attr->ns,attr->name,BAD_CAST value.UTF8String)!=NULL);
        }
        if (edits.count) files[path]=serialize(root);
        updated=YES;
    });
    return updated;
}
- (NSDictionary *)edited:(NSURL *)cover engine:(BookEngine *)engine {
    NSMutableDictionary *files = [_files mutableCopy];
    NSData *bytes = nil;
    NSString *ext = nil;
    NSData *source = nil;
    if (cover) {
        source = bytes = [engine dataForCover:cover];
        ext = validatedRaster(bytes);
        if (!ext) fail(FolioString(@"cover.corrupt"));
        bytes = smallerImage(bytes,&ext,YES);
        if (![@[@"jpg",@"png"] containsObject:ext] || ![validatedRaster(bytes) isEqual:ext])
            fail(FolioString(@"cover.convert"));
    }
    readXML(_files[_package],@"package",^(xmlNodePtr root) {
        NSData *before=serialize(root);
        xmlNodePtr metadata = direct(root,@"metadata"), manifest = direct(root,@"manifest");
        BOOL modern = [get(root,@"version") isEqual:@"3.0"];
        BOOL keptModernDesignation=NO;
        NSString *uid = nil, *filename = nil, *image = nil;
        NSString *media = [ext isEqual:@"png"] ? @"image/png" : @"image/jpeg";
        xmlNodePtr legacy = NULL;
        for (xmlNodePtr n=metadata->children, next; n; n=next) {
            next = n->next;
            if (![tag(n) isEqual:@"meta"]) continue;
            if ([get(n,@"name") isEqual:@"cover"]) {
                if (cover && !legacy) legacy = n;
                else { xmlUnlinkNode(n); xmlFreeNode(n); }
            }
        }
        NSMutableDictionary *pages = [NSMutableDictionary dictionary];
        NSMutableArray *navigationPages=[NSMutableArray array];
        for (xmlNodePtr n=manifest->children; n; n=n->next) {
            if (![tag(n) isEqual:@"item"]) continue;
            NSMutableArray *props = [tokens(get(n,@"properties")) mutableCopy];
            BOOL wasMarked=[props containsObject:@"cover-image"], shouldMark=NO;
            NSString *path = resolve(self->_package,get(n,@"href"));
            if ([get(n,@"media-type") isEqual:@"application/xhtml+xml"]) {
                pages[get(n,@"id")] = path;
                if ([props containsObject:@"nav"]) [navigationPages addObject:path];
            }
            // Identify the exact imported illustration *before* resizing a
            // selected copy. The archive pipeline bounds the shared original.
            NSString *existingType=get(n,@"media-type");
            BOOL identicalOutput=[existingType isEqual:media] && [bytes isEqual:files[path]];
            BOOL identicalSource=[@[@"image/jpeg",@"image/png"] containsObject:existingType] &&
                                 [source isEqual:files[path]];
            if (cover && !uid && (identicalSource || identicalOutput)) {
                media=existingType;
                uid = get(n,@"id");
                filename = get(n,@"href");
                image = path;
                shouldMark=modern;
                keptModernDesignation=modern && wasMarked && [path isEqual:self->_coverPath];
            }
            // Do not remove and recreate an already correct attribute: even
            // changing its XML order would masquerade as a publication edit.
            if (wasMarked!=shouldMark) {
                if (shouldMark) [props addObject:@"cover-image"];
                else [props removeObject:@"cover-image"];
                if (props.count) set(n,@"properties",[props componentsJoinedByString:@" "]);
                else xmlUnsetProp(n,BAD_CAST "properties");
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
        // EPUB3's modern designation does not require the optional legacy
        // metadata. Preserve its absence when the same cover was already
        // selected; genuinely new or changed covers still get both markers.
        if (cover && (legacy || !keptModernDesignation)) {
            if (!legacy) legacy = xmlNewChild(metadata,metadata->ns,BAD_CAST "meta",NULL);
            set(legacy,@"name",@"cover");
            set(legacy,@"content",uid);
        }
        xmlNodePtr guide = direct(root,@"guide");
        NSMutableSet *wrappers = [NSMutableSet set], *explicitWrappers=[NSMutableSet set];
        for (xmlNodePtr n=guide ? guide->children : NULL, next; n; n=next) {
            next = n->next;
            if (![tag(n) isEqual:@"reference"] || ![get(n,@"type") isEqual:@"cover"]) continue;
            if (!cover) { xmlUnlinkNode(n); xmlFreeNode(n); continue; }
            NSString *path = resolve(self->_package,get(n,@"href"));
            if ([pages.allValues containsObject:path]) {
                [wrappers addObject:path]; [explicitWrappers addObject:path];
            }
            else if ([path isEqual:self->_coverPath]) set(n,@"href",filename);
            else fail(FolioString(@"epub.layout"));
        }
        if (guide && !elementStart(guide->children)) { xmlUnlinkNode(guide); xmlFreeNode(guide); }
        xmlNodePtr firstRef = elementStart(direct(root,@"spine")->children);
        NSString *firstID = get(firstRef,@"idref"), *front = pages[firstID];
        NSString *ownedImage=[firstID isEqual:@"cover-page"] && front
            ? ownedCoverWrapper(self->_package,front,self->_files,self->_types) : nil;
        // A cover landmark can name any XHTML manifest member; a semantic
        // body/section on the first reading page is an independent designation.
        if (cover) for (NSString *nav in navigationPages) {
            readXMLChecked(self->_files[nav],@"html",^{ [engine validateCancelled]; },^(xmlNodePtr tree) {
                FOR_TREE(n,tree) {
                    if (![tag(n) isEqual:@"a"] || !coverSemantic(n,@"cover")) continue;
                    BOOL landmark=NO;
                    for (xmlNodePtr a=n->parent;a && a->type==XML_ELEMENT_NODE;a=a->parent)
                        if ([tag(a) isEqual:@"nav"] && coverSemantic(a,@"landmarks")) { landmark=YES; break; }
                    NSString *href=get(n,@"href");
                    if (!landmark || !href.length || [href hasPrefix:@"//"] || [href containsString:@":"]) continue;
                    NSString *path=resolve(nav,href);
                    if ([pages.allValues containsObject:path] && ![navigationPages containsObject:path]) {
                        [wrappers addObject:path]; [explicitWrappers addObject:path];
                    }
                }
            });
        }
        if (cover && front && ![navigationPages containsObject:front]) {
            readXMLChecked(self->_files[front],@"html",^{ [engine validateCancelled]; },^(xmlNodePtr tree) {
                FOR_TREE(n,tree) if (oneOf(tag(n),@[@"body",@"section",@"div",@"article"]) && coverSemantic(n,@"cover")) {
                    [wrappers addObject:front]; [explicitWrappers addObject:front]; break;
                }
            });
        }
        if (cover && front && (ownedImage || (self->_coverPath &&
            ([@[@"cover",@"cover-page",@"coverpage"] containsObject:firstID.lowercaseString] ||
             [front.lastPathComponent.stringByDeletingPathExtension.lowercaseString isEqual:@"cover"]))))
            [wrappers addObject:front];
        for (NSString *path in wrappers) {
            if ([self updateWrapper:path image:image media:media owned:ownedImage && [path isEqual:front]
                           explicit:[explicitWrappers containsObject:path] files:files engine:engine]) continue;
            if ([image isEqual:self->_coverPath]) continue;
            if (!engine.notes) engine.notes=[NSMutableOrderedSet orderedSet];
            [engine note:FolioString(@"epub.coverWrapper")];
            if (!engine.previewOnly) fprintf(stderr,"%s\n",FolioString(@"epub.coverWrapper").UTF8String);
        }
        NSMutableDictionary *editedTypes=[self->_types mutableCopy];
        if (cover && image) editedTypes[image]=media;
        if (cover || self->_coverPath) for (xmlNodePtr n=manifest->children,next;n;n=next) {
            next=n->next;
            if (![tag(n) isEqual:@"item"]) continue;
            NSString *path=resolve(self->_package,get(n,@"href"));
            if ([path isEqual:image] ||
                !([path isEqual:self->_coverPath] || [path isEqual:ownedImage]) ||
                !generatedCoverItem(n,self->_package,path,ownedImage)) continue;
            int attrs=0;
            for (xmlAttrPtr a=n->properties;a;a=a->next) attrs++;
            if (attrs!=3 || !previousCoverUnused(files,editedTypes,self->_package,root,n,path)) continue;
            [files removeObjectForKey:path];
            xmlUnlinkNode(n); xmlFreeNode(n);
        }
        NSData *after=serialize(root);
        if (![after isEqual:before]) files[self->_package] = after;
    });
    NSUInteger expanded = 0;
    for (NSData *file in files.objectEnumerator) expanded += file.length;
    if (expanded > 320*1024*1024 || [files[_package] length] > 12*1024*1024)
        fail(FolioString(@"epub.zip"));
    check(files.count <= 10000);
    return files;
}
- (NSDictionary *)reflowFiles:(NSDictionary *)files engine:(BookEngine *)engine compact:(BOOL)forceCompact
                      retained:(BOOL *)retained uncertain:(BOOL *)uncertain {
        NSMutableDictionary *result=[files mutableCopy];
        BOOL cssExists=NO;
        NSString *marker=reflowMarker(result,_package,&cssExists);
        NSString *cssName=[marker stringByAppendingString:@".css"], *cssPath=resolve(_package,cssName);
        __block BOOL usesCSS=NO, retainedLayout=NO, uncertainLayout=NO;
        for (NSString *path in _readingOrder) @autoreleasepool {
            [engine validateCancelled];
            readXMLChecked(result[path],@"html",^{ [engine validateCancelled]; },^(xmlNodePtr root) {
                // Keep the accepted inline geometry in ordinary chapters. For
                // very dense chapters prefer the exact same linked class rules,
                // rather than pushing a valid source past our own XML limit.
                NSUInteger originalSize=[result[path] length];
                NSUInteger room=originalSize<ReflowOutputBudget ? ReflowOutputBudget-originalSize : 0, candidates=0;
                NSUInteger visits=0;
                FOR_TREE(n,root) {
                    if (!(++visits & 1023)) [engine validateCancelled];
                    if (xmlStrEqual(n->name,BAD_CAST "p") || xmlStrEqual(n->name,BAD_CAST "br")) candidates++;
                    if (candidates > room/224) break;
                }
                FolioProseLayout *layout=[[FolioProseLayout alloc] initWithRoot:root path:path
                    resolve:^NSString *(NSString *base,NSString *href){
                        if ([href hasPrefix:@"/"] || [NSURLComponents componentsWithString:href].scheme.length) return nil;
                        NSString *file=resolve(base,href);
                        return [self->_types[file] isEqual:@"text/css"] ? file : nil;
                    } load:^NSString *(NSString *key){
                        NSData *css=result[key];
                        return css && css.length<=1024*1024 ? [[NSString alloc] initWithData:css encoding:NSUTF8StringEncoding] : nil;
                    }];
                if (layout.uncertain) { uncertainLayout=YES; return; }
                BOOL compact=forceCompact || candidates > room/224, localCSS=NO;
                if (compact && !direct(root,@"head")) retainedLayout=YES;
                if (reflowChapter(root,marker,path,cssPath,compact,layout,&localCSS,&uncertainLayout)) {
                    NSData *bytes=serialize(root);
                    if (bytes.length > ReflowOutputBudget) {
                        // Never split links/anchors, expand the parser cap, or
                        // replace a valid original with an unreadable chapter.
                        retainedLayout=YES;
                        return;
                    }
                    result[path]=bytes;
                }
                if (localCSS) usesCSS=YES;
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
        *retained=retainedLayout;
        *uncertain=uncertainLayout;
        return result;
}
- (BOOL)saveCopy:(NSURL *)url cover:(NSURL *)cover remove:(BOOL)remove error:(NSError **)error {
    return [self saveCopy:url engine:[BookEngine new] cover:cover remove:remove error:error];
}
- (BOOL)saveCopy:(NSURL *)url engine:(BookEngine *)engine cover:(NSURL *)cover remove:(BOOL)remove error:(NSError **)error {
    return [self saveCopy:url engine:engine cover:cover remove:remove metadata:nil error:error];
}
- (BOOL)saveCopy:(NSURL *)url engine:(BookEngine *)engine cover:(NSURL *)cover remove:(BOOL)remove metadata:(NSDictionary *)overrides error:(NSError **)error {
    FolioLog *log=engine.journal=[FolioLog new];
    [log stage:FEpubOptimize];
    [log inputBytes:_original.length];
    [log chapters:_readingOrder.count];
    NSUInteger images=0;
    for (NSString *type in _types.objectEnumerator) if ([type hasPrefix:@"image/"]) images++;
    [log images:images];
    FResult resultStatus=FError;
    @try {
        check(url.isFileURL && [url.pathExtension.lowercaseString isEqual:@"epub"] && !(remove && cover));
        engine.rasterSources = [NSMutableDictionary dictionary];
        [engine validateCancelled];
        BOOL edit = cover || (remove && _hasCover);
        if (cover) [log stage:FSelect];
        else if (remove && _hasCover) [log stage:FRemoveCover];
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
                clearPrimaryNameDependents(md,node);
                xmlNodeSetContent(node,NULL);
                check(xmlAddChild(node,xmlNewText(BAD_CAST [changes[key] UTF8String]))!=NULL);
            }
            result[self->_package]=serialize(root);
        });
        if (changes[@"title"] && _metadata[@"title"]) {
            for (NSString *path in _types) @autoreleasepool {
                [engine validateCancelled];
                if (![_types[path] isEqual:@"application/x-dtbncx+xml"]) continue;
                readXMLChecked(result[path],@"ncx",^{ [engine validateCancelled]; },^(xmlNodePtr root) {
                    xmlNodePtr title=direct(root,@"doctitle"), text=direct(title,@"text");
                    if (!text || xmlFirstElementChild(text) || ![trim(contents(text)) isEqual:self->_metadata[@"title"]]) return;
                    xmlNodeSetContent(text,NULL);
                    check(xmlAddChild(text,xmlNewText(BAD_CAST [changes[@"title"] UTF8String]))!=NULL);
                    result[path]=serialize(root);
                });
            }
        }
        [log stage:FRender];
        NSDictionary *beforeLayout=[result copy];
        __block BOOL retainedLayout=NO, uncertainLayout=NO;
        result=[[self reflowFiles:beforeLayout engine:engine compact:NO retained:&retainedLayout uncertain:&uncertainLayout] mutableCopy];
        // Metadata and cover operations are mandatory in every candidate. A
        // compact reflow is computed only if the ordinary result is too large.
        NSDictionary *(^alternate)(BOOL)=nil;
        __block BOOL compactRetained=NO, compactUncertain=NO;
        if (![beforeLayout isEqualToDictionary:result]) alternate=^NSDictionary *(BOOL compact) {
            if (!compact) return beforeLayout;
            return [self reflowFiles:beforeLayout engine:engine compact:YES retained:&compactRetained uncertain:&compactUncertain];
        };
        // The small-archive fast path must not discard chapter edits.
        NSData *original = [result isEqualToDictionary:_files] ? _original : nil;
        NSDictionary *baseline=_files;
        NSString *package=_package;
        NSString *timestamp=[[NSISO8601DateFormatter new] stringFromDate:NSDate.date];
        engine.finalizePublicationMetadata=^(NSMutableDictionary *candidate) {
            stampPublication(candidate,baseline,package,timestamp);
        };
        [log stage:FPackage];
        [log stage:FZip];
        NSUInteger layoutChoice=[engine finishArchive:result original:original alternateLayout:alternate
            originalBeforeLayout:[beforeLayout isEqualToDictionary:_files] ? _original : nil to:url exclusive:YES];
        if (layoutChoice==1) {
            retainedLayout=compactRetained;
            uncertainLayout=compactUncertain;
        }
        if (layoutChoice==2) {
            if (!engine.notes) engine.notes=[NSMutableOrderedSet orderedSet];
            [engine note:FolioString(@"epub.layoutBudgetFallback")];
            if (!engine.previewOnly) fprintf(stderr,"%s\n",FolioString(@"epub.layoutBudgetFallback").UTF8String);
            retainedLayout=uncertainLayout=NO;
        }
        if (uncertainLayout) {
            if (!engine.notes) engine.notes=[NSMutableOrderedSet orderedSet];
            [engine note:FolioString(@"epub.proseCSS")];
            if (!engine.previewOnly) fprintf(stderr,"%s\n",FolioString(@"epub.proseCSS").UTF8String);
        }
        if (retainedLayout) {
            if (!engine.notes) engine.notes=[NSMutableOrderedSet orderedSet];
            [engine note:FolioString(@"epub.proseBudget")];
            if (!engine.previewOnly) fprintf(stderr,"%s\n",FolioString(@"epub.proseBudget").UTF8String);
        }
        if (engine.preparedArchive.length != _original.length) {
            NSString *message = [NSString stringWithFormat:FolioString(@"budget.change"),
                                (unsigned long)_original.length,(unsigned long)engine.preparedArchive.length];
            if (!engine.notes) engine.notes=[NSMutableOrderedSet orderedSet];
            [engine.notes addObject:message];
            if (!engine.previewOnly) fprintf(stderr,"%s\n",message.UTF8String);
        }
        resultStatus=FSuccess;
        return YES;
    } @catch (NSException *exception) {
        if (error) *error = [NSError errorWithDomain:@"app.folio.epub" code:2
                        userInfo:@{NSLocalizedDescriptionKey:engine.imageJob.cancelled ? FolioString(@"engine.cancelled") :
                                  (exception.reason ?: FolioString(@"epub.structure"))}];
        return NO;
    } @finally {
        engine.finalizePublicationMetadata=nil;
        // A GUI preview still needs the save/review decision. The controller
        // finishes successful previews only after the actual atomic write.
        if (resultStatus!=FSuccess || !engine.previewOnly)
            [log finish:engine.imageJob.cancelled ? FCancel : resultStatus];
    }
}
@end
