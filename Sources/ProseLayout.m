#import "EnginePrivate.h"
#import "ProseLayout.h"
#import "FolioCSSTokens.h"
#import <libxml/xpath.h>

// Never evaluate document-supplied XPath. Generate a small allowlisted XPath
// from tag/class/id compounds and child/descendant combinators. An unknown
// selector carrying protected geometry means preserve, not guess.
static NSString *selectorPath(NSString *selector) {
    static NSRegularExpression *parts,*simple;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        parts=[NSRegularExpression regularExpressionWithPattern:@"[\\w.*#-]+|\\s*>\\s*|\\s+" options:0 error:NULL];
        simple=[NSRegularExpression regularExpressionWithPattern:@"([.#]?)([a-zA-Z_][a-zA-Z0-9_-]*|\\*)" options:0 error:NULL];
    });
    selector=trim(selector);
    if (!selector.length || selector.length>512) return nil;
    NSUInteger pos=0; BOOL wantTerm=YES;
    NSMutableString *xp=[@"descendant-or-self::*" mutableCopy];
    for (NSTextCheckingResult *m in [parts matchesInString:selector options:0 range:NSMakeRange(0,selector.length)]) {
        if (m.range.location!=pos) return nil;
        pos=NSMaxRange(m.range);
        NSString *s=[selector substringWithRange:m.range];
        if (!wantTerm) {
            if ([trim(s) isEqual:@">"]) [xp appendString:@"/child::*"];
            else if (!trim(s).length) [xp appendString:@"/descendant::*"];
            else return nil;
        } else {
            NSUInteger part=0;
            for (NSTextCheckingResult *t in [simple matchesInString:s options:0 range:NSMakeRange(0,s.length)]) {
                if (t.range.location!=part) return nil;
                NSString *prefix=[s substringWithRange:[t rangeAtIndex:1]], *name=[s substringWithRange:[t rangeAtIndex:2]];
                if (!prefix.length) {
                    if (part) return nil;
                    if (![name isEqual:@"*"]) [xp appendFormat:@"[local-name()='%@']",name.lowercaseString];
                } else if ([name isEqual:@"*"]) return nil;
                else if ([prefix isEqual:@"#"]) [xp appendFormat:@"[@id='%@']",name];
                else [xp appendFormat:@"[contains(concat(' ',normalize-space(@class),' '),' %@ ')]",name];
                part=NSMaxRange(t.range);
            }
            if (!part || part!=s.length) return nil;
        }
        wantTerm=!wantTerm;
    }
    return pos==selector.length && !wantTerm ? xp : nil;
}

BOOL FolioProseContextProtected(xmlNodePtr node) {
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
        NSString *value=get(node,key);
        if (value.length && [special firstMatchInString:value options:0 range:NSMakeRange(0,value.length)]) return YES;
    }
    return NO;
}
BOOL FolioProseInlineProtected(xmlNodePtr node) {
    if (xmlHasNsProp(node,BAD_CAST "space",XML_XML_NAMESPACE) || xmlHasProp(node,BAD_CAST "hidden") ||
        !oneOf(get(node,@"align").lowercaseString,@[@"",@"left",@"justify"])) return YES;
    NSString *style=get(node,@"style").lowercaseString;
    if (style.length && [style rangeOfString:@"text-align(?:-last)?\\s*:\\s*(right|end|match-parent|var\\()" options:NSRegularExpressionSearch].location!=NSNotFound)
        return YES;
    for (NSString *key in @[@"center",@"white-space",@"break-",@"float",@"position",@"display",@"border",@"writing-mode"])
        if ([style containsString:key]) return YES;
    return NO;
}

@implementation FolioProseLayout {
    NSMutableSet<NSValue *> *_nodes;
    NSMutableSet<NSString *> *_seenSelectors;
    NSMutableSet<NSString *> *_classes;
    NSMutableArray<NSString *> *_styles;
    NSMutableDictionary<NSArray *,NSNumber *> *_safeAttributes;
    NSUInteger _bytes, _matches;
    BOOL _uncertain;
}
- (BOOL)uncertain { return _uncertain; }

- (void)inspect:(NSString *)css context:(xmlXPathContextPtr)ctx {
    static NSRegularExpression *mask,*intent;
    static NSCharacterSet *delimiters;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Mask strings and comments before looking at declarations/braces:
        // content:"text-align:center" is not a layout rule.
        mask=[NSRegularExpression regularExpressionWithPattern:@"(?s)/\\*.*?(?:\\*/|$)|\"(?:\\\\.|[^\"\\\\])*\"|'(?:\\\\.|[^'\\\\])*'" options:0 error:NULL];
        delimiters=[NSCharacterSet characterSetWithCharactersInString:@"{};"];
        intent=[NSRegularExpression regularExpressionWithPattern:
            @"(?i)(?:^|;)\\s*(?:text-align(?:-last)?\\s*:\\s*(?:center|right|end|match-parent|var\\()|"
             "white-space\\s*:\\s*(?:pre|break-spaces|nowrap|var\\()|"
             "display\\s*:\\s*(?:none|flex|grid|inline|table|ruby|list-item|var\\()|"
             "float\\s*:\\s*(?:left|right|inline-|var\\()|position\\s*:\\s*(?:absolute|fixed|sticky|var\\()|"
             "(?:page-)?break-(?:before|after)\\s*:\\s*(?:always|page|column|left|right)|"
             "writing-mode\\s*:\\s*(?:vertical|sideways|var\\())" options:0 error:NULL];
    });
    NSString *clean=[mask stringByReplacingMatchesInString:css options:0 range:NSMakeRange(0,css.length) withTemplate:@" "];
    void (^classify)(NSString *,NSString *)=^(NSString *selectors,NSString *decl) {
            if (![intent firstMatchInString:decl options:0 range:NSMakeRange(0,decl.length)]) return;
            if ([selectors hasPrefix:@"@font-face"] || [selectors hasPrefix:@"@page"]) return;
            for (NSString *s in [selectors componentsSeparatedByString:@","]) {
                if ([self->_seenSelectors containsObject:s]) continue;
                [self->_seenSelectors addObject:s];
                NSString *path=selectorPath(s);
                if (!path || self->_seenSelectors.count>192) { self->_uncertain=YES; return; }
                xmlXPathObjectPtr hits=xmlXPathEvalExpression(BAD_CAST path.UTF8String,ctx);
                if (!hits || hits->type!=XPATH_NODESET) self->_uncertain=YES;
                else if (hits->nodesetval) {
                    NSInteger count=hits->nodesetval->nodeNr;
                    self->_matches+=count;
                    if (self->_matches>100000) self->_uncertain=YES;
                    else for (NSInteger i=0;i<count;i++)
                        [self->_nodes addObject:[NSValue valueWithPointer:hits->nodesetval->nodeTab[i]]];
                }
                if (hits) xmlXPathFreeObject(hits);
                if (self->_uncertain) return;
            }
    };
    // Visit each delimiter once; a long prologue or a rule with no closing
    // brace must not trigger repeated scans of the same stylesheet.
    NSUInteger pos=0, start=0, declarations=0;
    NSString *selectors=nil;
    while (!_uncertain && pos<clean.length) {
        NSRange next=[clean rangeOfCharacterFromSet:delimiters options:0 range:NSMakeRange(pos,clean.length-pos)];
        if (!next.length) break;
        pos=NSMaxRange(next);
        unichar c=[clean characterAtIndex:next.location];
        if (c=='{') {
            if (selectors && ![selectors hasPrefix:@"@"]) {
                // Nested author rules can depend on '&' and cannot safely be
                // scoped by the simple selector matcher.
                _uncertain=YES; break;
            }
            selectors=trim([clean substringWithRange:NSMakeRange(start,next.location-start)]);
            start=declarations=pos;
        } else if (c=='}') {
            if (selectors) classify(selectors,[clean substringWithRange:NSMakeRange(declarations,next.location-declarations)]);
            selectors=nil; start=pos;
        } else if (!selectors) start=pos;
    }
}

- (instancetype)initWithRoot:(xmlNodePtr)root path:(NSString *)path
                      resolve:(NSString *(^)(NSString *,NSString *))resolve
                         load:(NSString *(^)(NSString *))load {
    if (!(self=[super init])) return nil;
    _nodes=[NSMutableSet new]; _seenSelectors=[NSMutableSet new];
    _classes=[NSMutableSet new]; _styles=[NSMutableArray new];
    _safeAttributes=[NSMutableDictionary new];
    xmlXPathContextPtr ctx=xmlXPathNewContext(root->doc);
    if (!ctx) { _uncertain=YES; return self; }
    ctx->node=root;
    @try {
        NSMutableSet *seen=[NSMutableSet new]; NSMutableArray *pending=[NSMutableArray new];
        void (^queue)(NSString *,NSString *)=^(NSString *base,NSString *href){
            NSString *key=resolve(base,href);
            if (!key.length) { self->_uncertain=YES; return; }
            if (![seen containsObject:key]) {
                [seen addObject:key];
                if (seen.count>128) self->_uncertain=YES;
                else [pending addObject:key];
            }
        };
        void (^read)(NSString *,NSString *)=^(NSString *text,NSString *base){
            // Bound before parsing or allocating auxiliary rule structures.
            if (!text || text.length>1024*1024-self->_bytes) { self->_uncertain=YES; return; }
            self->_bytes+=text.length;
            [self->_styles addObject:text];
            for (FolioCSSReference *ref in FolioCSSReferences(text))
                if (ref.isImport) queue(base,ref.value);
            if (!self->_uncertain) [self inspect:text context:ctx];
        };
        FOR_TREE(n,root) {
            if (xmlHasProp(n,BAD_CAST "class"))
                [_classes addObjectsFromArray:[get(n,@"class") componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]];
            if (_uncertain) continue;
            if (n->ns && !xmlStrEqual(n->ns->href,BAD_CAST XHTML.UTF8String)) continue;
            if (xmlStrEqual(n->name,BAD_CAST "style")) read(contents(n),path);
            if (xmlStrEqual(n->name,BAD_CAST "link") && [[get(n,@"rel").lowercaseString componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] containsObject:@"stylesheet"] && get(n,@"href").length)
                queue(path,get(n,@"href"));
        }
        while (!_uncertain && pending.count) {
            NSString *key=pending.lastObject; [pending removeLastObject];
            read(load(key),key);
        }
    } @finally { xmlXPathFreeContext(ctx); }
    return self;
}

- (NSString *)availableMarker:(NSString *)base {
    for (NSUInteger i=0;i<64;i++) {
        NSString *name=i ? [base stringByAppendingFormat:@"-%lu",(unsigned long)i] : base;
        if ([_classes containsObject:name]) continue;
        BOOL collision=NO;
        for (NSString *css in _styles)
            if (FolioCSSMentionsClass(css,name)) { collision=YES; break; }
        if (!collision) return name;
    }
    return [base stringByAppendingFormat:@"-%@",NSUUID.UUID.UUIDString.lowercaseString];
}
- (BOOL)safeAttribute:(NSString *)attr node:(xmlNodePtr)node value:(NSString *)value {
    if (_uncertain) return NO;
    id old=xmlHasProp(node,BAD_CAST attr.UTF8String) ? get(node,attr) : NSNull.null;
    if ([old isEqual:value]) return YES;
    NSArray *key=@[attr,old,value];
    NSNumber *safe=_safeAttributes[key];
    if (safe) return safe.boolValue;
    BOOL allowed=YES;
    for (NSString *css in _styles)
        if (!FolioCSSAttributeRemapSafe(css,@{attr:[NSSet setWithObject:@[old,value]]})) { allowed=NO; break; }
    if (_safeAttributes.count<8192) _safeAttributes[key]=@(allowed);
    return allowed;
}
- (BOOL)mayAugmentClass:(xmlNodePtr)node className:(NSString *)name {
    NSString *cl=trim(get(node,@"class"));
    if ([[cl componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] containsObject:name]) return YES;
    NSString *value=trim([cl stringByAppendingFormat:@" %@",name]);
    return [self safeAttribute:@"class" node:node value:value];
}
- (BOOL)maySetStyle:(xmlNodePtr)node style:(NSString *)style {
    return [self safeAttribute:@"style" node:node value:style];
}

- (BOOL)protects:(xmlNodePtr)node {
    if (_uncertain) return YES;
    if (!_nodes.count) return NO;
    for (;node && node->type==XML_ELEMENT_NODE;node=node->parent)
        if ([_nodes containsObject:[NSValue valueWithPointer:node]]) return YES;
    return NO;
}
- (BOOL)protectsSpacer:(xmlNodePtr)node {
    if ([self protects:node]) return YES;
    for (xmlNodePtr c=node->children;c;c=c->next)
        if (c->type==XML_ELEMENT_NODE && [_nodes containsObject:[NSValue valueWithPointer:c]]) return YES;
    return NO;
}
@end
