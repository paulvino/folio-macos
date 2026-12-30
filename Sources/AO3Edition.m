#import "EnginePrivate.h"
// Independent Folio parser for the structure of the published AO3 Download → HTML format.

BOOL hasClass(xmlNodePtr n, NSString *c) {
    return [[get(n, @"class")
        componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
        containsObject:c];
}
static xmlNodePtr skipBlank(xmlNodePtr n) {
    for (; n; n = n->next) {
        if (n->type == XML_ELEMENT_NODE || (n->type == XML_TEXT_NODE && trim(S(n->content)).length))
            return n;
    }
    return NULL;
}
xmlNodePtr directTag(xmlNodePtr n, NSString *name, NSString *cls) {
    for (xmlNodePtr c = n ? n->children : NULL; c; c = c->next)
        if ([tag(c) isEqual:name] && (!cls || hasClass(c, cls)))
            return c;
    return NULL;
}
BOOL oneOf(NSString *s, NSArray *list) { return [list containsObject:s ?: @""]; }
NSString *anchorID(xmlNodePtr n) {
    if (!n->properties)
        return @"";
    NSString *i = get(n, @"id");
    if (!i.length && [tag(n) isEqual:@"a"])
        i = get(n, @"name");
    return i;
}
static NSString *aoProvenance(xmlNodePtr pref) {
    for (xmlNodePtr c = pref ? pref->children : NULL; c; c = c->next) {
        if (![tag(c) isEqual:@"p"] || !hasClass(c, @"message"))
            continue;
        FOR_ELEMENTS (a, c->children) {
            if (![tag(a) isEqual:@"a"])
                continue;
            NSURLComponents *u = [NSURLComponents componentsWithString:get(a, @"href")];
            if (!oneOf(u.scheme.lowercaseString, @[ @"http", @"https" ]) || u.user || u.password || u.port)
                continue;
            if (!oneOf(u.host.lowercaseString,
                       @[ @"archiveofourown.org", @"www.archiveofourown.org", @"archiveofourown.gay" ]))
                continue;
            if ([u.path rangeOfString:@"^/works/[0-9]+/?$" options:NSRegularExpressionSearch].location !=
                NSNotFound)
                return [NSString stringWithFormat:@"https://%@%@", u.host.lowercaseString, u.path];
        }
    }
    return nil;
}

@implementation FolioPart
@end
static FolioPart *onePart(xmlNodePtr body, xmlNodePtr container, xmlNodePtr start, xmlNodePtr end,
                          NSString *role, NSString *label, NSString *filename) {
    FolioPart *p = [FolioPart new];
    p.file = filename;
    p.role = role;
    p.label = label;
    p.body = body;
    p.container = container;
    p.start = start;
    p.end = end;
    return p;
}
// All ranges must be known before moving the first node. The same xmlDoc owns
// the shallow wrappers and the original nodes throughout, including on error.
void materialize(NSArray<FolioPart *> *parts) {
    for (FolioPart *p in parts) {
        xmlNodePtr b = xmlDocCopyNode(p.body, p.body->doc, 2);
        if (!b)
            fail(FolioString(@"ao3.split"));
        xmlAddChild(p.body, b);
        p.body = b;
        if (p != parts.firstObject)
            xmlUnsetProp(b, BAD_CAST "id");
        xmlNodePtr target = b;
        if (p.container) {
            target = xmlDocCopyNode(p.container, b->doc, 2);
            if (!target)
                fail(FolioString(@"ao3.container"));
            xmlAddChild(b, target);
        }
        for (xmlNodePtr c = p.start; c && c != p.end;) {
            xmlNodePtr next = c->next;
            xmlUnlinkNode(c);
            xmlAddChild(target, c);
            if (!p.container)
                break;
            c = next;
        }
        p.start = p.end = p.container = NULL;
    }
}
static BOOL hasAfterwordContent(xmlNodePtr after) {
    for (xmlNodePtr d = after ? after->children : NULL; d; d = d->next) {
        if (d->type != XML_ELEMENT_NODE && d->type != XML_TEXT_NODE)
            continue;
        if ([tag(d) isEqual:@"h2"] && hasClass(d, @"toc-heading"))
            continue;
        if (d->type==XML_ELEMENT_NODE)
            FOR_TREE(n,d) {
                if (oneOf(tag(n),@[@"img",@"svg",@"math",@"hr"])) return YES;
            }
        // The conventional AO3 footer is just the stock comment invitation.
        // An arbitrary author's paragraph using the same class is not boilerplate.
        if ([tag(d) isEqual:@"p"] && hasClass(d, @"message")) {
            NSString *text=[trim(contents(d)) lowercaseString];
            text=[text stringByReplacingOccurrencesOfString:@"\\s+" withString:@" " options:NSRegularExpressionSearch range:NSMakeRange(0,text.length)];
            xmlNodePtr link=first(d->children,@"a");
            NSURLComponents *comment=link ? [NSURLComponents componentsWithString:get(link,@"href")] : nil;
            BOOL commentPage=[comment.path rangeOfString:@"^/works/[0-9]+/comments/new/?$" options:NSRegularExpressionSearch].location!=NSNotFound;
            BOOL commentFragment=[comment.path rangeOfString:@"^/works/[0-9]+/?$" options:NSRegularExpressionSearch].location!=NSNotFound &&
                                 [comment.fragment isEqual:@"comments"];
            BOOL known=oneOf(comment.scheme.lowercaseString,@[@"http",@"https"]) && !comment.user && !comment.password && !comment.port &&
                       oneOf(comment.host.lowercaseString,@[@"archiveofourown.org",@"www.archiveofourown.org",@"archiveofourown.gay"]) &&
                       (commentPage || commentFragment);
            if (known && oneOf(text,@[@"please drop by the archive and comment to let the creator know if you enjoyed their work!",
                                       @"please drop by the archive and comment to let the author know if you enjoyed their work!"]))
                continue;
        }
        if (trim(contents(d)).length) return YES;
    }
    return NO;
}
NSDictionary *planAO3(xmlDocPtr x, NSOperation *operation) {
    return planAO3WithLanguage(x,operation,metaFrom(x)[@"language"]);
}
NSDictionary *planAO3WithLanguage(xmlDocPtr x, NSOperation *operation, NSString *language) {
    xmlNodePtr root = xmlDocGetRootElement(x), body = directTag(root, @"body", nil), pref = NULL, chap = NULL,
               after = NULL;
    if (!body)
        fail(FolioString(@"ao3.instructions"));
    for (xmlNodePtr c = skipBlank(body->children); c; c = skipBlank(c->next)) {
        NSString *i = get(c, @"id"), *t = tag(c);
        if (![t isEqual:@"div"])
            fail(FolioString(@"ao3.instructions"));
        if ([i isEqual:@"preface"] && !pref && !chap)
            pref = c;
        else if ([i isEqual:@"chapters"] && pref && !chap)
            chap = c;
        else if ([i isEqual:@"afterword"] && chap && !after)
            after = c;
        else
            fail(FolioString(@"ao3.instructions"));
    }
    NSString *posted = aoProvenance(pref);
    xmlNodePtr meta = directTag(pref, @"div", @"meta"), h = directTag(meta, @"h1", nil);
    if (!pref || !chap || !posted.length || !h || !trim(contents(h)).length ||
        !directTag(meta, @"div", @"byline"))
        fail(FolioString(@"ao3.instructions"));
    NSString *title = trim(contents(h));
    NSMutableArray<FolioPart *> *parts = [NSMutableArray array];
    xmlNodePtr frontName = directTag(pref, @"h2", @"toc-heading");
    NSString *frontLabel = frontName ? trim(contents(frontName)) : @"";
    [parts addObject:onePart(body, NULL, pref, NULL, @"front",
                             frontLabel.length ? frontLabel : FolioBookString(@"book.generated.preface",language), @"preface.xhtml")];
    NSMutableArray<NSValue *> *markers = [NSMutableArray array], *headings = [NSMutableArray array];
    BOOL legacy = NO, modern = NO;
    for (xmlNodePtr n = chap->children; n; n = n->next) {
        if (operation.cancelled)
            return nil;
        xmlNodePtr hd = NULL;
        if ([tag(n) isEqual:@"div"] && hasClass(n, @"meta") && hasClass(n, @"group")) {
            hd = directTag(n, @"h2", @"heading");
            if (hd)
                modern = YES;
        }
        NSString *i = get(n, @"id");
        if (!hd && oneOf(tag(n), @[ @"div", @"section", @"article" ]) &&
            [i rangeOfString:@"^chapter[-_][0-9]+$" options:NSRegularExpressionSearch].location !=
                NSNotFound) {
            hd = directTag(n, @"h2", nil) ?: directTag(n, @"h3", nil) ?: directTag(n, @"h1", nil);
            if (hd)
                legacy = YES;
        }
        if (hd) {
            if (markers.count >= 2000)
                fail(FolioString(@"ao3.limit"));
            [markers addObject:[NSValue valueWithPointer:n]];
            [headings addObject:[NSValue valueWithPointer:hd]];
        }
    }
    if (markers.count) {
        if (legacy && modern)
            fail(FolioString(@"ao3.mixed"));
        if (skipBlank(chap->children) != markers.firstObject.pointerValue)
            fail(FolioString(@"ao3.instructions"));
        for (NSUInteger i = 0; i < markers.count; i++) {
            if (operation.cancelled)
                return nil;
            xmlNodePtr begin = markers[i].pointerValue,
                       end = i + 1 < markers.count ? markers[i + 1].pointerValue : NULL;
            xmlNodePtr heading = headings[i].pointerValue;
            NSString *name = trim(contents(heading));
            if (!name.length)
                fail(FolioString(@"ao3.heading"));
            BOOL substantial = legacy && directTag(begin, @"div", @"userstuff") != NULL;
            for (xmlNodePtr n = begin->next; n && n != end; n = n->next)
                if ([tag(n) isEqual:@"div"] && hasClass(n, @"userstuff")) {
                    substantial = YES;
                    break;
                }
            if (!substantial)
                fail(FolioString(@"ao3.structure"));
            [parts
                addObject:onePart(body, chap, begin, end, @"chapter", name,
                                  [NSString stringWithFormat:@"chapter-%04lu.xhtml", (unsigned long)i + 1])];
        }
    } else {
        xmlNodePtr heading = directTag(chap, @"h2", @"toc-heading");
        xmlNodePtr content = directTag(chap, @"div", @"userstuff");
        if (!content)
            fail(FolioString(@"ao3.empty"));
        NSUInteger bodies = 0;
        for (xmlNodePtr n = skipBlank(chap->children); n; n = skipBlank(n->next))
            if (n == heading)
                continue;
            else if ([tag(n) isEqual:@"div"] && hasClass(n, @"userstuff"))
                bodies++;
            else
                fail(FolioString(@"ao3.instructions"));
        if (bodies != 1)
            fail(FolioString(@"ao3.instructions"));
        NSString *label = heading ? trim(contents(heading)) : title;
        [parts addObject:onePart(body, chap, chap->children, NULL, @"chapter", label.length ? label : title,
                                 @"chapter-0001.xhtml")];
    }
    if (hasAfterwordContent(after)) {
        xmlNodePtr last = directTag(after, @"h2", @"toc-heading");
        NSString *endLabel = last ? trim(contents(last)) : @"";
        [parts addObject:onePart(body, NULL, after, NULL, @"after",
                                 endLabel.length ? endLabel : FolioBookString(@"book.generated.afterword",language), @"afterword.xhtml")];
    }
    return @{@"parts" : parts, @"url" : posted, @"rootTitle" : title};
}
