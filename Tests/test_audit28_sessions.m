#import "EnginePrivate.h"
#import "Publication.h"
#import "PublicationZIP.h"
#include <assert.h>
#include <sys/stat.h>
#include <unistd.h>

static NSURL *path(NSURL *dir,NSString *name) { return [dir URLByAppendingPathComponent:name]; }
static void save(NSURL *url,NSData *bytes,BOOL atomic) {
    assert([bytes writeToURL:url options:atomic?NSDataWritingAtomic:0 error:NULL]);
}
static NSData *utf(NSString *s) { return [s dataUsingEncoding:NSUTF8StringEncoding]; }
static NSData *book(NSString *revision) {
    return utf([NSString stringWithFormat:
        @"<!doctype html><html lang='en'><head><meta charset='utf-8'/><title>Session Test</title></head><body>"
        "<div id='preface'><p class='message'><a href='https://archiveofourown.org/works/123'>Source</a></p>"
        "<div class='meta'><h1>Title %@</h1><div class='byline'>by <a rel='author'>Author %@</a></div></div></div>"
        "<div id='chapters' class='userstuff'><h2 class='toc-heading'>Chapter Original</h2>"
        "<div class='userstuff'><p>Text of revision %@.</p><img src='local.png' alt='Synthetic'/></div></div></body></html>",
        revision,revision,revision]);
}
static NSData *png(NSUInteger w,NSUInteger h) {
    NSBitmapImageRep *im=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:w pixelsHigh:h
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:w*4 bitsPerPixel:32];
    assert(im);
    for (NSUInteger i=0;i<w*h;i++) { im.bitmapData[i*4]=17; im.bitmapData[i*4+1]=68; im.bitmapData[i*4+2]=99; im.bitmapData[i*4+3]=255; }
    return [im representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}
static BOOL contains(NSData *bytes, NSString *value) {
    return [[[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding] containsString:value];
}
int main(int argc, const char **argv) {
    @autoreleasepool {
        assert(argc==2);
        NSURL *dir=[NSURL fileURLWithPath:@(argv[1]) isDirectory:YES];
        NSURL *source=path(dir,@"selected.html"), *image=path(dir,@"local.png"), *cover=path(dir,@"manual.png");
        NSURL *out=path(dir,@"first.epub"), *out2=path(dir,@"second.epub"), *out3=path(dir,@"third.epub"),*out4=path(dir,@"refused.epub");
        NSData *a=book(@"Alpha"), *b=book(@"Beta"), *c=book(@"Gamma");
        NSData *local=png(24,36), *old=png(80,120), *replacement=png(60,40);
        save(source,a,YES);save(image,local,YES);save(cover,old,YES);

        FolioHTMLSnapshot *initial=nil;
        NSDictionary *metadata=[BookEngine suggestMetadata:source operation:nil journal:[FolioLog new] snapshot:&initial];
        assert(initial && [initial.bytes isEqual:a] && [metadata[@"title"] isEqual:@"Title Alpha"]);
        // First edit in place, during the exact interval previously mixing
        // metadata A with gallery B. Another atomic edit before export.
        save(source,b,NO);
        FolioExportOptions *options=[FolioExportOptions new];options.sourceSnapshot=initial;
        options.network=NO; options.metadata=@{@"title":metadata[@"title"],@"author":metadata[@"author"],@"language":@"ru"};
        BookEngine *gallery=[BookEngine new];
        NSError *error=nil;
        NSArray *pictures=[gallery preparePictures:source options:options error:&error];
        assert(pictures.count==1 && !error);
        FolioPicture *picture=pictures.firstObject;
        assert([[NSData dataWithContentsOfURL:picture.url] isEqual:local]);
        save(image,png(32,32),NO);
        assert([[NSData dataWithContentsOfURL:picture.url] isEqual:local]); // private gallery copy
        save(source,c,YES);
        FolioCoverSnapshot *chosen=[FolioCoverSnapshot capture:cover];
        assert(chosen && [chosen.bytes isEqual:old]);
        save(cover,replacement,NO);
        BookEngine *engine=[BookEngine new];engine.imageJob=gallery.imageJob;engine.coverSnapshot=chosen;
        assert([engine exportBook:source to:out options:options cover:cover error:&error] && !error);
        NSDictionary *files=ReadPublicationZIP([NSData dataWithContentsOfURL:out]);
        assert(contains(files[@"EPUB/chapter-0001.xhtml"],@"Text of revision Alpha."));
        assert(!contains(files[@"EPUB/chapter-0001.xhtml"],@"revision Beta") && !contains(files[@"EPUB/chapter-0001.xhtml"],@"revision Gamma"));
        assert(contains(files[@"EPUB/content.opf"],@"Title Alpha") && contains(files[@"EPUB/content.opf"],@"Author Alpha"));
        assert(contains(files[@"EPUB/content.opf"],@"<dc:language>ru</dc:language>"));
        assert(contains(files[@"EPUB/nav.xhtml"],FolioBookString(@"book.generated.contents",@"ru")) &&
               contains(files[@"EPUB/nav.xhtml"],FolioBookString(@"book.generated.pages",@"ru")) &&
               contains(files[@"EPUB/nav.xhtml"],FolioBookString(@"book.generated.preface",@"ru")) &&
               contains(files[@"EPUB/nav.xhtml"],@"Chapter Original"));
        Publication *publication=[Publication open:out gallery:YES operation:nil error:&error];
        assert(publication && publication.current.width==80 && publication.current.height==120);
        // Atomic replacement and removal of the manually selected file do not
        // alter what was previewed and accepted. EPUB->EPUB uses same bytes.
        save(cover,png(20,40),YES);
        assert([NSFileManager.defaultManager removeItemAtURL:cover error:NULL]);
        BookEngine *opt=[BookEngine new];opt.coverSnapshot=chosen;
        assert([publication saveCopy:out2 engine:opt cover:cover remove:NO error:&error] && !error);
        Publication *second=[Publication open:out2 gallery:YES operation:nil error:&error];
        assert(second && second.current.width==80 && second.current.height==120);
        // Refuse an inconsistent snapshot/URL pair; no stale export.
        NSURL *other=path(dir,@"other.png");save(other,replacement,YES);
        error=nil;
        BookEngine *bad=[BookEngine new];bad.coverSnapshot=chosen;
        assert(![bad exportBook:source to:out4 options:options cover:other error:&error] && error);
        assert(![NSFileManager.defaultManager fileExistsAtPath:out4.path]);
        // Selecting again explicitly adopts the new revision. Not cached by path.
        FolioHTMLSnapshot *fresh=nil;
        NSDictionary *newMeta=[BookEngine suggestMetadata:source operation:nil journal:[FolioLog new] snapshot:&fresh];
        assert(fresh && [fresh.bytes isEqual:c] && [newMeta[@"title"] isEqual:@"Title Gamma"]);
        FolioExportOptions *newOptions=[FolioExportOptions new];newOptions.sourceSnapshot=fresh;
        save(cover,replacement,YES);
        BookEngine *newEngine=[BookEngine new];
        assert([newEngine exportBook:source to:out3 options:newOptions cover:cover error:&error]);
        NSDictionary *newFiles=ReadPublicationZIP([NSData dataWithContentsOfURL:out3]);
        assert(contains(newFiles[@"EPUB/chapter-0001.xhtml"],@"Text of revision Gamma."));
        Publication *third=[Publication open:out3 gallery:YES operation:nil error:&error];
        assert(third && third.current.width==60 && third.current.height==40);
        // Explicit URL association is checked even when filenames are identical.
        NSURL *otherSource=path(dir,@"other.html");save(otherSource,a,YES);
        error=nil;
        assert(![[BookEngine new] exportBook:otherSource to:out4 options:newOptions cover:nil error:&error] && error);
        assert(![NSFileManager.defaultManager fileExistsAtPath:out4.path]);
        assert([[NSData dataWithContentsOfURL:source] isEqual:c]); // input never overwritten
        // Previously a source could be mapped/read unbounded before parsing
        // the size check. A sparse oversized regular file and FIFO must be
        // refused immediately without allocating the sparse file or waiting.
        NSURL *huge=path(dir,@"oversized.html");save(huge,a,YES);
        assert(!truncate(huge.fileSystemRepresentation,(off_t)FolioHTMLLimit+1));
        FolioHTMLSnapshot *invalid=nil;
        assert([BookEngine suggestMetadata:huge operation:nil journal:[FolioLog new] snapshot:&invalid][@"_ao3Error"] && !invalid);
        NSURL *fifo=path(dir,@"pipe.html");
        assert(!mkfifo(fifo.fileSystemRepresentation,0600));
        assert([BookEngine suggestMetadata:fifo operation:nil journal:[FolioLog new] snapshot:&invalid][@"_ao3Error"] && !invalid);
        NSOperation *stopped=[NSBlockOperation new];[stopped cancel];
        assert(![BookEngine suggestMetadata:source operation:stopped journal:[FolioLog new] snapshot:&invalid].count && !invalid);
        NSURL *hugeCover=path(dir,@"oversized.png");save(hugeCover,old,YES);
        assert(!truncate(hugeCover.fileSystemRepresentation,30*1024*1024+1));
        assert(![FolioCoverSnapshot capture:hugeCover]);
        puts("Immutable HTML/cover selection: in-place and atomic replacement, removal, stale URL, fresh selection, gallery, HTML/EPUB and generated language OK.");
        [gallery.imageJob discardAfterCompletion];
    }
}
