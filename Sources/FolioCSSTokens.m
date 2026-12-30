#import "FolioCSSTokens.h"
#import "FolioSrcset.h"

@interface FolioCSSReference ()
@property(copy, readwrite) NSString *value;
@property(readwrite) BOOL isImport;
@property(readwrite) NSRange tokenRange, statementRange;
@property(readwrite) NSUInteger declarationStart;
@end
@implementation FolioCSSReference
@end

// A small CSS lexical pass, not an evaluator. Strings and comments are opaque;
// supported dependencies are url() tokens and the two forms of @import.
static unichar ch(NSString *s, NSUInteger i) { return i<s.length ? [s characterAtIndex:i] : 0; }
static BOOL nl(unichar c) { return c=='\r'||c=='\n'||c=='\f'; }
static BOOL ws(unichar c) { return nl(c)||c==' '||c=='\t'; }
static BOOL name(unichar c) { return c>=128||c=='_'||c=='-'||(c>='0'&&c<='9')||(c>='a'&&c<='z')||(c>='A'&&c<='Z'); }
static NSInteger hexval(unichar c) {
    if (c>='0'&&c<='9') return c-'0';
    if (c>='A'&&c<='F') return c-'A'+10;
    if (c>='a'&&c<='f') return c-'a'+10;
    return -1;
}
static void append(NSMutableString *dst, unichar c) {
    if (dst) [dst appendString:[NSString stringWithCharacters:&c length:1]];
}
static BOOL escapeOK(NSString *s,NSUInteger i) {
    return ch(s,i)=='\\' && i+1<s.length && !nl(ch(s,i+1));
}
static NSUInteger escape(NSString *s,NSUInteger i,NSMutableString *value) {
    i++;
    if (i>=s.length) return i;
    unichar c=ch(s,i);
    if (nl(c)) return i+1+(c=='\r'&&ch(s,i+1)=='\n');
    if (hexval(c)<0) { append(value,c); return i+1; }
    uint32_t v=0;
    for (unsigned j=0;j<6&&hexval(ch(s,i))>=0;j++,i++)
        v=v*16+(uint32_t)hexval(ch(s,i));
    if (ws(ch(s,i))) { BOOL crlf=ch(s,i)=='\r'&&ch(s,i+1)=='\n'; i+=1+crlf; }
    if (!v || v>0x10ffff || (v>=0xd800&&v<=0xdfff)) v=0xfffd;
    if (v<=0xffff) append(value,(unichar)v);
    else { v-=0x10000; append(value,0xd800+(v>>10)); append(value,0xdc00+(v&1023)); }
    return i;
}
static BOOL comment(NSString *s,NSUInteger i) { return ch(s,i)=='/'&&ch(s,i+1)=='*'; }
static NSUInteger endComment(NSString *s,NSUInteger i) {
    NSRange r=[s rangeOfString:@"*/" options:0 range:NSMakeRange(i+2,s.length-i-2)];
    return r.location==NSNotFound ? s.length : NSMaxRange(r);
}
static NSUInteger trivia(NSString *s,NSUInteger i) {
    while (i<s.length) {
        if (ws(ch(s,i))) i++;
        else if (comment(s,i)) i=endComment(s,i);
        else break;
    }
    return i;
}
static BOOL quoted(NSString *s,NSUInteger *pos,NSMutableString *dst) {
    NSUInteger i=*pos;
    unichar q=ch(s,i++);
    while (i<s.length) {
        unichar c=ch(s,i);
        if (c==q) { *pos=i+1; return YES; }
        if (nl(c)) break;
        if (c=='\\') i=escape(s,i,dst);
        else { append(dst,c); i++; }
    }
    *pos=i;
    return NO;
}
static NSString *ident(NSString *s,NSUInteger *pos) {
    NSUInteger i=*pos,start=i;
    NSMutableString *decoded=nil;
    while (i<s.length) {
        if (name(ch(s,i))) i++;
        else if (escapeOK(s,i)) {
            if (!decoded) decoded=[NSMutableString string];
            [decoded appendString:[s substringWithRange:NSMakeRange(start,i-start)]];
            i=escape(s,i,decoded); start=i;
        } else break;
    }
    NSString *last=[s substringWithRange:NSMakeRange(start,i-start)];
    *pos=i;
    if (!decoded) return last;
    [decoded appendString:last]; return decoded;
}
static NSString *url(NSString *s,NSUInteger *pos) {
    NSUInteger i=*pos+1;
    while (ws(ch(s,i))) i++;
    NSMutableString *r=[NSMutableString string];
    if (ch(s,i)=='"'||ch(s,i)=='\'') {
        if (!quoted(s,&i,r)) { *pos=i; return nil; }
        i=trivia(s,i);
    } else {
        NSUInteger start=i;
        while (i<s.length && !ws(ch(s,i)) && ch(s,i)!=')') {
            unichar c=ch(s,i);
            if (c=='('||c=='"'||c=='\''||c<0x20||c==0x7f) break;
            if (c=='\\') {
                if (!escapeOK(s,i)) break;
                [r appendString:[s substringWithRange:NSMakeRange(start,i-start)]];
                i=escape(s,i,r); start=i;
            } else i++;
        }
        [r appendString:[s substringWithRange:NSMakeRange(start,i-start)]];
        while (ws(ch(s,i))) i++;
    }
    if (ch(s,i)==')') { *pos=i+1; return r; }
    // Consume a bad-url token as one unit, rather than discovering phantom
    // references inside the malformed argument.
    while (i<s.length && ch(s,i)!=')') i=escapeOK(s,i)?escape(s,i,nil):i+1;
    *pos=i+(i<s.length);
    return nil;
}
static NSUInteger endImport(NSString *s,NSUInteger i) {
    NSUInteger level=0;
    while (i<s.length) {
        unichar c=ch(s,i);
        if (c=='"'||c=='\'') { quoted(s,&i,nil); continue; }
        if (comment(s,i)) { i=endComment(s,i); continue; }
        if (escapeOK(s,i)) { i=escape(s,i,nil); continue; }
        if (c=='(') level++;
        else if (c==')'&&level) level--;
        else if (!level&&(c==';'||c=='{'||c=='}')) return c==';'?i+1:i;
        i++;
    }
    return i;
}
NSArray<FolioCSSReference *> *FolioCSSReferences(NSString *s) {
    NSMutableArray *out=[NSMutableArray array], *functions=[NSMutableArray array];
    NSUInteger i=0,decl=0;
    BOOL optionStart=NO;
    while (i<s.length) {
        unichar c=ch(s,i);
        if (comment(s,i)) { i=endComment(s,i); continue; }
        if (ws(c)) { i++; continue; }
        NSUInteger start=i, arg=i;
        BOOL imp=c=='@';
        NSString *word=nil,*value=nil;
        BOOL imageSet=[@[@"image-set",@"-webkit-image-set"] containsObject:functions.lastObject ?: @""];
        if (c=='"'||c=='\'') {
            NSMutableString *q=(imageSet && optionStart) ? [NSMutableString string] : nil;
            if (quoted(s,&i,q) && q) value=q;
            optionStart=NO;
        } else if (name(c)||escapeOK(s,i)||imp) {
            if (imp) i++;
            word=ident(s,&i);
            if (imp) {
                if ([word caseInsensitiveCompare:@"import"]!=NSOrderedSame) continue;
                i=trivia(s,i); arg=i;
                if (ch(s,i)=='"'||ch(s,i)=='\'') {
                    NSMutableString *q=[NSMutableString string];
                    if (quoted(s,&i,q)) value=q;
                } else {
                    word=ident(s,&i);
                    if ([word caseInsensitiveCompare:@"url"]==NSOrderedSame&&ch(s,i)=='(') value=url(s,&i);
                }
            } else if ([word caseInsensitiveCompare:@"url"]==NSOrderedSame&&ch(s,i)=='(') {
                value=url(s,&i);
                optionStart=NO;
            } else if (ch(s,i)=='(') {
                [functions addObject:word.lowercaseString];
                i++;
                optionStart=[@[@"image-set",@"-webkit-image-set"] containsObject:word.lowercaseString];
            } else optionStart=NO;
        } else {
            if (c=='(') { [functions addObject:@""]; optionStart=NO; }
            else if (c==')') { if (functions.count) [functions removeLastObject]; optionStart=NO; }
            else if (c==',') optionStart=imageSet;
            else { if ((c=='{'||c=='}'||c==';')&&!functions.count) decl=i+1; optionStart=NO; }
            i++; continue;
        }
        if (!value) continue;
        FolioCSSReference *ref=[FolioCSSReference new];
        ref.value=value; ref.isImport=imp; ref.declarationStart=decl;
        ref.tokenRange=NSMakeRange(arg,i-arg);
        if (imp) { i=endImport(s,i); decl=i; }
        ref.statementRange=NSMakeRange(start,i-start);
        [out addObject:ref];
    }
    return out;
}

@interface FolioSrcsetCandidate ()
@property(copy, readwrite) NSString *url, *descriptor;
@property(readwrite) NSRange urlRange;
@end
@implementation FolioSrcsetCandidate
@end
NSArray<FolioSrcsetCandidate *> *FolioSrcsetCandidates(NSString *s) {
    NSMutableArray *out=[NSMutableArray array];
    for (NSUInteger i=0;i<s.length;) {
        while (i<s.length && (ws(ch(s,i))||ch(s,i)==',')) i++;
        NSUInteger start=i;
        while (i<s.length && !ws(ch(s,i))) i++;
        NSUInteger end=i;
        while (end>start && ch(s,end-1)==',') end--;
        if (end==start) continue;
        FolioSrcsetCandidate *candidate=[FolioSrcsetCandidate new];
        candidate.urlRange=NSMakeRange(start,end-start);
        candidate.url=[s substringWithRange:candidate.urlRange];
        candidate.descriptor=@"";
        if (end==i) {
            while (i<s.length && ws(ch(s,i))) i++;
            NSUInteger descriptorStart=i, depth=0;
            while (i<s.length) {
                unichar c=ch(s,i);
                if (c=='(') depth++;
                else if (c==')'&&depth) depth--;
                else if (c==','&&!depth) break;
                i++;
            }
            candidate.descriptor=[[s substringWithRange:NSMakeRange(descriptorStart,i-descriptorStart)]
                stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" \t\n\r\f"]];
            if (i<s.length) i++;
        }
        [out addObject:candidate];
    }
    return out;
}
NSString *FolioCSSURL(NSString *value) {
    NSMutableString *s=[NSMutableString stringWithString:@"url(\""];
    for (NSUInteger i=0;i<value.length;i++) {
        unichar c=ch(value,i);
        if (c=='"'||c=='\\') [s appendString:@"\\"];
        if (c<32||c==127) [s appendFormat:@"\\%x ",c]; else append(s,c);
    }
    [s appendString:@"\")"];
    return s;
}

// Match the ID value as the original attribute selector would. The exact
// equality case has a lossless spelling substitution; substring/wildcard/
// case-folded selectors may need several mutually exclusive values, so
// compare affected source/output IDs rather than guessing a new selector.
static NSString *asciiFold(NSString *s) {
    NSMutableString *out=nil;
    for (NSUInteger i=0;i<s.length;i++) {
        unichar c=ch(s,i);
        if (c>='A'&&c<='Z') {
            if (!out) out=[s mutableCopy];
            c+='a'-'A';
            [out replaceCharactersInRange:NSMakeRange(i,1) withString:[NSString stringWithCharacters:&c length:1]];
        }
    }
    return out ?: s;
}
static BOOL idMatches(NSString *candidate, NSString *op, NSString *value, BOOL fold) {
    if (fold) { candidate=asciiFold(candidate); value=asciiFold(value); }
    if ([op isEqual:@"="]) return [candidate isEqual:value];
    if ([op isEqual:@"|="]) return [candidate isEqual:value] ||
        [candidate hasPrefix:[value stringByAppendingString:@"-"]];
    if (!value.length) return NO;
    if ([op isEqual:@"^="]) return [candidate hasPrefix:value];
    if ([op isEqual:@"$="]) return [candidate hasSuffix:value];
    if ([op isEqual:@"*="]) return [candidate containsString:value];
    if ([op isEqual:@"~="])
        return [[candidate componentsSeparatedByCharactersInSet:
                 [NSCharacterSet characterSetWithCharactersInString:@" \t\r\n\f"]] containsObject:value];
    return NO;
}
// Advance over a bracketed selector and process only ID constraints. Other
// attribute values are opaque, including "#..." strings and comments.
static BOOL idAttribute(NSString *s,NSUInteger *pos,NSDictionary *canonical,NSDictionary *variants,
                        NSSet *generated,NSMutableArray<NSArray *> *edits) {
    NSUInteger start=*pos+1,i=start;
    while (i<s.length && ch(s,i)!=']') {
        if (comment(s,i)) { i=endComment(s,i); continue; }
        if (ch(s,i)=='"'||ch(s,i)=='\'') { quoted(s,&i,nil); continue; }
        if (escapeOK(s,i)) i=escape(s,i,nil); else i++;
    }
    NSUInteger end=i;
    *pos=i+(i<s.length);
    i=trivia(s,start);
    NSString *attr=ident(s,&i);
    // XML namespace qualifiers can be used in CSS attribute selectors; a
    // prefixed name cannot reference the (unqualified) attributes we edit.
    if (ch(s,i)=='*' && !attr.length) i++;
    if (ch(s,i)=='|' && ch(s,i+1)!='=') {
        if (attr.length) return YES;
        i++; attr=ident(s,&i);
    }
    if (![attr isEqual:@"id"]) return YES;
    i=trivia(s,i);
    if (i>=end) return YES;
    NSUInteger opStart=i;
    if (ch(s,i)=='^'||ch(s,i)=='$'||ch(s,i)=='*'||ch(s,i)=='|'||ch(s,i)=='~') i++;
    if (ch(s,i++)!='=') return YES;
    NSString *op=[s substringWithRange:NSMakeRange(opStart,i-opStart)];
    i=trivia(s,i);
    NSUInteger valueStart=i;
    NSString *value=nil;
    if (ch(s,i)=='"'||ch(s,i)=='\'') {
        NSMutableString *q=[NSMutableString string];
        if (quoted(s,&i,q)) value=q;
    } else value=ident(s,&i);
    NSUInteger valueEnd=i;
    if (!value || valueEnd==valueStart || valueEnd>end) return YES;
    i=trivia(s,i);
    NSString *flag=ident(s,&i).lowercaseString;
    if (trivia(s,i)!=end || (flag.length && ![@[@"s",@"i"] containsObject:flag])) return YES;
    if ([op isEqual:@"="] && ![flag isEqual:@"i"]) {
        NSSet *changed=variants[value];
        if (changed) {
            NSString *newID=canonical[value];
            if (changed.count!=1 || !newID) return NO;
            [edits addObject:@[[NSValue valueWithRange:NSMakeRange(valueStart,valueEnd-valueStart)],
                               [NSString stringWithFormat:@"\"%@\"",newID]]];
        } else if ([generated containsObject:value]) return NO;
    } else {
        for (NSString *oldID in variants) {
            BOOL source=idMatches(oldID,op,value,[flag isEqual:@"i"]);
            for (NSString *newID in variants[oldID])
                if (source!=idMatches(newID,op,value,[flag isEqual:@"i"])) return NO;
        }
    }
    return YES;
}
static BOOL selector(NSString *s,NSUInteger i,NSUInteger end,NSDictionary *canonical,
                     NSDictionary *variants,NSSet *generated,NSMutableArray<NSArray *> *edits) {
    while (i<end) {
        unichar c=ch(s,i);
        if (comment(s,i)) { i=endComment(s,i); continue; }
        if (c=='"'||c=='\'') { quoted(s,&i,nil); continue; }
        if (c=='[') {
            if (!idAttribute(s,&i,canonical,variants,generated,edits)) return NO;
            continue;
        }
        if (escapeOK(s,i)) { i=escape(s,i,nil); continue; }
        if (c=='#') {
            NSUInteger start=i++;
            NSString *idValue=ident(s,&i);
            NSSet *changed=variants[idValue];
            if (changed) {
                NSString *newID=canonical[idValue];
                if (changed.count!=1 || !newID) return NO;
                [edits addObject:@[[NSValue valueWithRange:NSMakeRange(start,i-start)],
                                   [@"#" stringByAppendingString:newID]]];
            } else if ([generated containsObject:idValue]) return NO;
            continue;
        }
        i++;
    }
    return YES;
}

NSString *FolioCSSRewriteIDSelectors(NSString *s,NSDictionary *canonical,NSDictionary *variants,NSSet *generated) {
    if (!variants.count) return s;
    NSMutableArray<NSArray *> *edits=[NSMutableArray array];
    NSUInteger start=0,i=0,parens=0,brackets=0,custom=0;
    while (i<s.length) {
        unichar c=ch(s,i);
        if (comment(s,i)) { i=endComment(s,i); continue; }
        if (c=='"'||c=='\'') { quoted(s,&i,nil); continue; }
        if (escapeOK(s,i)) { i=escape(s,i,nil); continue; }
        // Curly blocks inside custom-property values aren't style rules.
        if (custom) {
            if (c=='{') custom++;
            else if (c=='}') custom--;
            i++; continue;
        }
        if (c=='(') parens++;
        else if (c==')'&&parens) parens--;
        else if (c=='[') brackets++;
        else if (c==']'&&brackets) brackets--;
        else if (!parens&&!brackets) {
            if (c=='{') {
                NSUInteger prelude=trivia(s,start);
                BOOL rule=YES;
                if (ch(s,prelude)=='@') {
                    prelude++;
                    NSString *atRule=ident(s,&prelude).lowercaseString;
                    // The preludes of these at-rules themselves contain
                    // selectors. Others contain conditions, declarations or
                    // URLs; their nested qualified rules are visited below.
                    rule=[@[@"scope",@"nest"] containsObject:atRule];
                } else {
                    NSUInteger q=prelude;
                    NSString *token=ident(s,&q);
                    if ([token hasPrefix:@"--"] && ch(s,trivia(s,q))==':') {
                        custom=1; i++; continue;
                    }
                }
                if (rule && !selector(s,prelude,i,canonical,variants,generated,edits)) return nil;
                start=i+1;
            } else if (c==';'||c=='}') start=i+1;
        }
        i++;
    }
    if (!edits.count) return s;
    NSMutableString *out=[s mutableCopy];
    for (NSArray *edit in edits.reverseObjectEnumerator)
        [out replaceCharactersInRange:[edit[0] rangeValue] withString:edit[1]];
    return out;
}


// No CSS evaluator: test each changed source/output attribute pair using the
// lexical selector operators. Namespace-qualified constraints are considered
// conservatively even when their exact namespace cannot be inferred here.
BOOL FolioCSSAttributeRemapSafe(NSString *s, NSDictionary<NSString *,NSSet<NSArray *> *> *changes) {
    if (!changes.count) return YES;
    for (NSUInteger i=0;i<s.length;) {
        unichar c=ch(s,i);
        if (comment(s,i)) { i=endComment(s,i); continue; }
        if (c=='"'||c=='\'') { quoted(s,&i,nil); continue; }
        if (escapeOK(s,i)) { i=escape(s,i,nil); continue; }
        if (c!='[') { i++; continue; }
        NSUInteger start=++i;
        while (i<s.length && ch(s,i)!=']') {
            if (comment(s,i)) { i=endComment(s,i); continue; }
            if (ch(s,i)=='"'||ch(s,i)=='\'') { quoted(s,&i,nil); continue; }
            i=escapeOK(s,i)?escape(s,i,nil):i+1;
        }
        NSUInteger end=i;
        i+=(i<s.length);
        NSUInteger j=trivia(s,start);
        NSString *attr=ident(s,&j);
        if (ch(s,j)=='*' && !attr.length) j++;
        if (ch(s,j)=='|' && ch(s,j+1)!='=') { j++; attr=ident(s,&j); }
        attr=attr.lowercaseString;
        NSSet<NSArray *> *pairs=changes[attr];
        if (!pairs.count) continue;
        j=trivia(s,j);
        if (j==end) {
            for (NSArray *pair in pairs)
                if ((pair[0]==NSNull.null)!=(pair[1]==NSNull.null)) return NO;
            continue;
        }
        NSUInteger opStart=j;
        if (ch(s,j)=='^'||ch(s,j)=='$'||ch(s,j)=='*'||ch(s,j)=='|'||ch(s,j)=='~') j++;
        if (ch(s,j++)!='=' || j>end) return NO;
        NSString *op=[s substringWithRange:NSMakeRange(opStart,j-opStart)];
        j=trivia(s,j);
        NSString *value=nil;
        if (ch(s,j)=='"'||ch(s,j)=='\'') {
            NSMutableString *q=[NSMutableString string];
            if (quoted(s,&j,q)) value=q;
        } else value=ident(s,&j);
        if (!value||j>end) return NO;
        j=trivia(s,j);
        NSString *flag=ident(s,&j).lowercaseString;
        if (trivia(s,j)!=end || (flag.length && ![@[@"s",@"i"] containsObject:flag])) return NO;
        BOOL fold=[flag isEqual:@"i"];
        // HTML type is normally an ASCII-insensitive token; also check that
        // interpretation when the author did not explicitly require case.
        BOOL either=[attr isEqual:@"type"] && !flag.length;
        for (NSArray *pair in pairs) {
            BOOL left=pair[0]!=NSNull.null, right=pair[1]!=NSNull.null;
            if ((left && idMatches(pair[0],op,value,fold))!=(right && idMatches(pair[1],op,value,fold))) return NO;
            if (either && (left && idMatches(pair[0],op,value,YES))!=(right && idMatches(pair[1],op,value,YES))) return NO;
        }
    }
    return YES;
}

BOOL FolioCSSMentionsClass(NSString *s, NSString *marker) {
    // Includes escaped class names, and treats literal mentions conservatively.
    if ([s containsString:marker]) return YES;
    for (NSUInteger i=0;i<s.length;) {
        unichar c=ch(s,i);
        if (comment(s,i)) { i=endComment(s,i); continue; }
        if (c=='"'||c=='\'') { quoted(s,&i,nil); continue; }
        if (escapeOK(s,i)) { i=escape(s,i,nil); continue; }
        if (c=='.') {
            i++;
            if ([ident(s,&i) isEqual:marker]) return YES;
        } else i++;
    }
    return NO;
}
