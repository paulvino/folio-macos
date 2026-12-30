#import "Publication.h"
#import "BookEngine.h"
#import "AppController.h"
int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSArray *a = NSProcessInfo.processInfo.arguments;
        if (argc == 2 && [a[1] isEqual:@"--clear-history"])
            return [FolioLog clear] ? 0 : 1;
        if (argc == 2 && [a[1] isEqual:@"--history"]) {
            NSArray *reports = [FolioLog reports:nil];
            for (NSString *report in reports)
                printf("%s\n", [report componentsSeparatedByString:@"\n"].firstObject.UTF8String);
            return reports ? 0 : 1;
        }
        if (argc >= 2 && [a[1] isEqual:@"--diagnostics"]) {
            NSUUID *key = argc == 3 ? [[NSUUID alloc] initWithUUIDString:a[2]] : nil;
            if (argc > 3 || (argc == 3 && !key))
                return 2;
            NSString *report = [FolioLog reports:key].firstObject;
            return report && fputs(report.UTF8String, stdout) >= 0 && !fflush(stdout) ? 0 : 1;
        }
        if (argc > 1 && [a[1] isEqual:@"--epub"]) {
            BOOL remove = argc == 5 && [a[4] isEqual:@"--no-cover"];
            BOOL local = argc == 6 && [a[4] isEqual:@"--cover"];
            BOOL embedded = argc == 6 && [a[4] isEqual:@"--picture"];
            if (argc != 4 && !remove && !local && !embedded) {
                fprintf(stderr,"Folio --epub input.epub new.epub [--no-cover | --cover file | --picture N]\n");
                return 2;
            }
            NSError *error = nil;
            Publication *book = [Publication open:[NSURL fileURLWithPath:a[2]] gallery:embedded
                                         operation:nil error:&error];
            NSURL *image = local ? [NSURL fileURLWithPath:a[5]] : nil;
            if (book && embedded) {
                NSInteger index = [a[5] integerValue];
                if (index < 1 || index > book.pictures.count || ![a[5] isEqual:@(index).stringValue]) {
                    FolioLog *log=[FolioLog new];
                    [log stage:FEpubOptimize];
                    [log stage:FSelect];
                    [log finish:FError];
                    fprintf(stderr,"--picture: 1…%lu\n",(unsigned long)book.pictures.count);
                    return 2;
                }
                image = book.pictures[index-1].url;
            }
            if (book && [book saveCopy:[NSURL fileURLWithPath:a[3]] cover:image remove:remove error:&error])
                return 0;
            fprintf(stderr,"%s\n",error.localizedDescription.UTF8String);
            return 1;
        }
        if (argc > 1 && [a[1] isEqual:@"--convert"]) {
            if (argc < 4) {
                fprintf(stderr, "Folio --convert input.html output.epub [--title x --author x --language x "
                                "--publisher x --description x --cover image --download-images "
                                "--allow-placeholders --local-images folder]\n");
                return 2;
            }
            NSMutableDictionary *m = [NSMutableDictionary dictionary];
            NSURL *c = nil;
            for (int i = 4; i < argc; i++) {
                if ([a[i] isEqual:@"--local-images"]) {
                    if (i + 1 >= argc)
                        return 2;
                    m[@"_replacements"] = a[++i];
                    continue;
                }
                if ([a[i] isEqual:@"--download-images"]) {
                    m[@"_network"] = @YES;
                    continue;
                }
                if ([a[i] isEqual:@"--allow-placeholders"]) {
                    m[@"_allowPlaceholders"] = @YES;
                    continue;
                }
                if (i + 1 >= argc || ![a[i] hasPrefix:@"--"])
                    return 2;
                NSString *k = [a[i] substringFromIndex:2];
                if ([k isEqual:@"cover"])
                    c = [NSURL fileURLWithPath:a[i + 1]];
                else if ([@[ @"title", @"author", @"publisher", @"language", @"description" ]
                             containsObject:k])
                    m[k] = a[i + 1];
                else
                    return 2;
                i++;
            }
            BookEngine *engine = [BookEngine new];
            engine.imageJob = [FolioImageJob new];
            @try {
                NSArray *notes = [engine convert:[NSURL fileURLWithPath:a[2]]
                                              to:[NSURL fileURLWithPath:a[3]]
                                        metadata:m
                                           cover:c];
                for (NSString *n in notes)
                    fprintf(stderr, "%s\n", [NSString stringWithFormat:FolioString(@"cli.warning"), n].UTF8String);
                return 0;
            } @catch (NSException *e) {
                fprintf(stderr, "%s\n", [NSString stringWithFormat:FolioString(@"cli.error"), e.reason].UTF8String);
                return 1;
            } @finally {
                [engine.imageJob discardAfterCompletion];
            }
        }
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        NS_VALID_UNTIL_END_OF_SCOPE Controller *d = [Controller new];
        NSApp.delegate = d;
        [NSApp run];
        (void)d;
        return 0;
    }
}
