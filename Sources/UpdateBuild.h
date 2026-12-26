#import <Foundation/Foundation.h>

static inline BOOL FolioNewerBuild(NSString *build, NSString *current) {
    NSPredicate *valid = [NSPredicate predicateWithFormat:@"SELF MATCHES %@", @"[1-9][0-9]{0,17}"];
    return [build isKindOfClass:NSString.class] && [current isKindOfClass:NSString.class] &&
           [valid evaluateWithObject:build] && [valid evaluateWithObject:current] &&
           build.longLongValue > current.longLongValue;
}

static inline NSString *FolioUpdateURL(NSString *identity, NSString *base, NSString *version,
                                       NSString *build, NSString *asset) {
    BOOL beta = [identity isEqual:@"app.folio.htmltoepub.beta"];
    return beta
        ? [NSString stringWithFormat:@"%@/download/beta-v%@-%@/%@-BETA-ADHOC-NOT-NOTARIZED.zip", base, version, build, asset]
        : [NSString stringWithFormat:@"%@/download/v%@-%@/%@.zip", base, version, build, asset];
}
