#import "EnginePrivate.h"
#import "PublicationZIP.h"
#include <assert.h>
#include <zlib.h>

static unsigned read16(const uint8_t *p) { return p[0] | p[1]<<8; }
static unsigned read32(const uint8_t *p) { return read16(p)|read16(p+2)<<16; }
static void write32(uint8_t *p,unsigned n) { p[0]=n&255;p[1]=(n>>8)&255;p[2]=(n>>16)&255;p[3]=(n>>24)&255; }
static void reject(NSData *zip,NSDictionary *expected,void (^checkpoint)(void)) {
    BOOL refused=NO;
    @try { VerifyPublicationZIP(zip,expected,checkpoint); }
    @catch(NSException *error) { refused=YES; }
    assert(refused);
}
int main(int argc,const char **argv) {
    @autoreleasepool {
        NSMutableData *large=[NSMutableData dataWithLength:16*1024*1024];
        memset(large.mutableBytes,42,large.length);
        NSMutableData *stored=[NSMutableData dataWithLength:512*1024+1];
        arc4random_buf(stored.mutableBytes,stored.length);
        NSDictionary *files=@{@"mimetype":[@"application/epub+zip" dataUsingEncoding:NSUTF8StringEncoding],
                              @"META-INF/big.bin":large,@"x.bin":stored,@"y.bin":[NSData data],@"empty.dat":[NSData data]};
        NSData *zip=PackPublication(files,nil);
        assert([ReadPublicationZIP(zip) isEqual:files]);
        __block NSUInteger steps=0;
        VerifyPublicationZIP(zip,files,^{steps++;});
        assert(steps>60);
        __block NSUInteger cancel=0;
        reject(zip,files,^{if (++cancel==24) fail(@"intentional cancellation");});
        assert(cancel==24);
        VerifyPublicationZIP(zip,files,nil); // no lingering zlib state
        reject([zip subdataWithRange:NSMakeRange(0,zip.length-1)],files,nil);
        NSMutableDictionary *missing=[files mutableCopy];[missing removeObjectForKey:@"empty.dat"];reject(zip,missing,nil);
        NSMutableDictionary *extra=[files mutableCopy];extra[@"absent"]=[NSData data];reject(zip,extra,nil);
        missing=[files mutableCopy]; missing[@"empty.dat"]=stored;reject(zip,missing,nil);
        NSMutableData *other=[large mutableCopy]; ((uint8_t *)other.mutableBytes)[other.length-1]^=1;
        NSMutableDictionary *changed=[files mutableCopy];changed[@"META-INF/big.bin"]=other;
        NSData *newZIP=PackPublication(changed,nil);
        assert([ReadPublicationZIP(newZIP) isEqual:changed]);reject(newZIP,files,nil); // valid CRC, wrong bytes
        VerifyPublicationZIP(newZIP,changed,nil);
        // Central and local CRC fields agree with each other, not the actual
        // payload. Header equality alone must not permit a corrupt result.
        NSMutableData *bad=[zip mutableCopy]; uint8_t *p=bad.mutableBytes;
        NSUInteger central=read32(p+bad.length-22+16), local=read32(p+central+42);
        assert(read32(p+central)==0x02014b50 && read32(p+local)==0x04034b50);
        unsigned wrong=read32(p+central+16)^1;
        write32(p+central+16,wrong);write32(p+local+14,wrong);
        reject(bad,files,nil);
        // Duplicate logical name with matching local/central records.
        bad=[zip mutableCopy];p=bad.mutableBytes;
        NSUInteger pos=read32(p+bad.length-22+16), tail=bad.length-22;
        BOOL duplicateMade=NO;
        while(pos<tail) {
            NSUInteger nameLength=read16(p+pos+28);
            if(nameLength==5 && !memcmp(p+pos+46,"y.bin",5)) {
                NSUInteger off=read32(p+pos+42);
                p[pos+46]='x';p[off+30]='x';duplicateMade=YES;
            }
            pos+=46+nameLength+read16(p+pos+30)+read16(p+pos+32);
        }
        assert(duplicateMade);reject(bad,files,nil);
        // Byte corruption in stored mimetype and in deflated large entry.
        bad=[zip mutableCopy];p=bad.mutableBytes;p[local+30+read16(p+local+26)+read16(p+local+28)]^=1;
        reject(bad,files,nil);
        bad=[zip mutableCopy];p=bad.mutableBytes;
        pos=read32(p+bad.length-22+16);
        BOOL corrupted=NO;
        while(pos<tail) {
            NSUInteger length=read16(p+pos+28);
            if(length==16 && !memcmp(p+pos+46,"META-INF/big.bin",16)) {
                assert(read16(p+pos+10)==8);
                NSUInteger off=read32(p+pos+42);
                p[off+30+read16(p+off+26)+read16(p+off+28)]=0xff;corrupted=YES;
            }
            pos+=46+length+read16(p+pos+30)+read16(p+pos+32);
        }
        assert(corrupted);reject(bad,files,nil);
        if (argc==2) {
            NSData *external=[NSData dataWithContentsOfFile:@(argv[1])];
            NSDictionary *externalFiles=ReadPublicationZIP(external);
            VerifyPublicationZIP(external,externalFiles,nil); // descriptors + folders from stdlib
        }
        puts("ZIP streaming: exact names, bytes and CRC, stored/deflate/empty/directory/descriptor, truncation, changed valid archive, cancellation OK.");
    }
}
