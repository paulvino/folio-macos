#import "EnginePrivate.h"

@implementation BookEngine (LinkResolver)
- (NSString *)anchor:(NSString *)r at:(NSURL *)u {
    if (!self.resolvingLinks) {
        self.resolvingLinks = YES;
        [self.journal stage:FResolve];
    }
    NSString *resolved = [self resolveAnchor:r at:u];
    if ((!self.dry || self.pictures) && trim(r).length) {
        if (!resolved.length) {
            self.journal.partial = YES;
            [self.journal event:FText slot:0 attempts:0 failure:FNone];
        } else if (![resolved isEqual:trim(r)]) {
            [self.journal event:FRestored slot:0 attempts:0 failure:FNone];
        }
    }
    return resolved;
}
- (NSString *)resolveAnchor:(NSString *)r at:(NSURL *)u {
    r = trim(r);
    // Only expand known routes on the AO3 origin validated by planAO3.
    if ([r hasPrefix:@"/"] && ![r hasPrefix:@"//"]) {
        NSURLComponents *base = [NSURLComponents componentsWithString:self.posted];
        NSURLComponents *route = [NSURLComponents componentsWithString:r];
        NSString *path = route.path;
        if (!base.host.length || !path.length ||
            [path rangeOfString:@"^/(users|works|tags|series|collections|chapters|bookmarks|fandoms|comments|pseuds)(/|$)"
                        options:NSRegularExpressionSearch].location == NSNotFound ||
            [path.pathComponents containsObject:@".."] || [path containsString:@"\\"] || route.host) {
            [self note:FolioString(@"link.path")];
            return @"";
        }
        route.scheme = @"https";
        route.host = base.host;
        r = route.string;
    }
    if (!r.length)
        return r;
    NSString *low = r.lowercaseString;
    if ([low hasPrefix:@"javascript:"] || [low hasPrefix:@"data:"]) {
        [self note:FolioString(@"link.active")];
        return @"";
    }
    NSRange cut = [r rangeOfString:@"#"];
    NSString *f = cut.location == NSNotFound ? @"" : [r substringFromIndex:cut.location + 1];
    NSString *h = f.stringByRemovingPercentEncoding ?: f;
    NSString *path = cut.location == NSNotFound ? r : [r substringToIndex:cut.location];
    if ([r hasPrefix:@"//"] || [NSURLComponents componentsWithString:r].scheme.length) {
        NSURLComponents *a = [NSURLComponents
            componentsWithString:[r hasPrefix:@"//"] ? [@"https:" stringByAppendingString:r] : r];
        NSURLComponents *b = [NSURLComponents componentsWithString:self.posted];
        BOOL same =
            h.length && oneOf(a.scheme.lowercaseString, @[ @"http", @"https" ]) && !a.user && !a.password &&
            !a.port && !a.query && [a.host.lowercaseString isEqual:b.host.lowercaseString] &&
            [[a.path stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]]
                isEqual:[b.path
                            stringByTrimmingCharactersInSet:[NSCharacterSet
                                                                characterSetWithCharactersInString:@"/"]]];
        if (!same) {
            if ([low hasPrefix:@"http:"] || [low hasPrefix:@"https:"] || [low hasPrefix:@"mailto:"] ||
                [low hasPrefix:@"tel:"] || [r hasPrefix:@"//"])
                return [r hasPrefix:@"//"] ? [@"https:" stringByAppendingString:r] : r;
            [self note:FolioString(@"link.removed")];
            return @"";
        }
        // This is a genuine external URL, not a local fragment. A link to
        // comments or another web-only section must survive when there is no
        // unique retained target in the ebook.
        NSString *owner=self.owner[h];
        NSString *output=owner ? self.outputIDs[owner][h] ?: h : nil;
        if (!owner || [self.ambiguous containsObject:h] || ![self.renderedIds[owner] containsObject:output])
            return [r hasPrefix:@"//"] ? [@"https:" stringByAppendingString:r] : r;
        path = @"";
    }
    NSString *localPath = [path componentsSeparatedByString:@"?"].firstObject;
    NSString *decoded = localPath.stringByRemovingPercentEncoding ?: localPath;
    if ([decoded hasPrefix:@"/"] || [decoded hasPrefix:@"~"] || [decoded containsString:@"\\"] ||
        [decoded.pathComponents containsObject:@".."] ||
        (decoded.length && !mimes()[decoded.pathExtension.lowercaseString] &&
         !extBook([NSURL fileURLWithPath:decoded]))) {
        [self note:FolioString(@"link.text")];
        return @"";
    }
    NSURL *target = localPath.length ? [self local:localPath at:u] : u;
    if (!extBook(target))
        return [self asset:r at:u];
    if (![key(target) isEqual:key(self.original)]) {
        [self note:FolioString(@"link.html")];
        return @"";
    }
    if (!h.length)
        return self.parts.firstObject.file;
    NSString *to = [self.ids[self.currentPart] containsObject:h] ? self.currentPart : self.owner[h];
    if (!to || ([self.ambiguous containsObject:h] && ![self.ids[self.currentPart] containsObject:h])) {
        if (!self.allowPlaceholders && !self.dry)
            fail(fmt(FolioString(@"link.anchor"), h));
        [self note:fmt(FolioString(@"link.ambiguous"), h)];
        return @"";
    }
    h = self.outputIDs[to][h] ?: h;
    if (!self.dry)
        [self.links addObject:@[ to, h ]];
    return [NSString stringWithFormat:@"%@#%@", to, [self fragment:h]];
}
- (NSString *)fragment:(NSString *)a {
    return [a stringByAddingPercentEncodingWithAllowedCharacters:
                   [NSCharacterSet characterSetWithCharactersInString:
                                       @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"]]
               ?: a;
}

@end
