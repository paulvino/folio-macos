#import "PublicationZIP.h"
#import "EnginePrivate.h"
#include <zlib.h>
#include <sys/stat.h>

static void requireZIP(BOOL ok) {
    if (!ok) fail(FolioString(@"epub.zip"));
}
static unsigned u16(const Byte *p) { return p[0] | p[1] << 8; }
static unsigned u32(const Byte *p) { return u16(p) | u16(p+2) << 16; }

// A single entry can be 64 MiB. Keep the existing memory/ZIP limits and
// buffers, but give operation cancellation a chance between zlib chunks.
static const NSUInteger ZIPChunk=256*1024;
static NSData *unpack(const Byte *data, unsigned packed, unsigned size, unsigned method,
                      void (^checkpoint)(void)) {
    if (checkpoint) checkpoint();
    if (!method) {
        requireZIP(size == packed);
        NSData *result=[NSData dataWithBytes:data length:size];
        if (checkpoint) checkpoint();
        return result;
    }
    requireZIP(method == 8);
    NSMutableData *out = [NSMutableData dataWithLength:size + 1];
    z_stream s = {.next_in=(Bytef *)data, .avail_in=packed, .next_out=out.mutableBytes, .avail_out=size+1};
    requireZIP(inflateInit2(&s, -MAX_WBITS) == Z_OK);
    int status;
    @try {
        if (!checkpoint) status=inflate(&s,Z_FINISH);
        else {
            s.avail_in=0;
            do {
                checkpoint();
                requireZIP(s.total_out<out.length);
                if (!s.avail_in && s.total_in<packed)
                    s.avail_in=(uInt)MIN(ZIPChunk,packed-s.total_in);
                s.avail_out=(uInt)MIN(ZIPChunk,out.length-s.total_out);
                status=inflate(&s,Z_NO_FLUSH);
            } while (status==Z_OK);
            checkpoint();
        }
        requireZIP(status == Z_STREAM_END && s.total_out == size && s.total_in == packed);
    } @finally {
        inflateEnd(&s);
    }
    out.length = size;
    return out;
}

static void requireMatch(BOOL ok) {
    if (!ok) fail(FolioString(@"archive.failed"));
}
// A fixed-size inflate buffer, with cancellation before every read/compare.
// Do not trust the central directory CRC or matching lengths as identity.
static void verifyEntry(const Byte *data, unsigned packed, unsigned size, unsigned method,
                        unsigned checksum, NSData *expected, void (^checkpoint)(void)) {
    requireMatch(expected && expected.length==size);
    const Byte *wanted=expected.bytes;
    uLong crc=crc32(0,Z_NULL,0);
    if (!method) {
        requireZIP(size == packed);
        for (NSUInteger offset=0;offset<size;) {
            if (checkpoint) checkpoint();
            NSUInteger n=MIN(ZIPChunk,size-offset);
            requireMatch(!memcmp(data+offset,wanted+offset,n));
            crc=crc32(crc,data+offset,(uInt)n);
            offset+=n;
        }
    } else {
        requireZIP(method==8);
        Byte *buffer=malloc(ZIPChunk);
        requireZIP(buffer!=NULL);
        z_stream z={.next_in=(Bytef *)data};
        BOOL initialized=NO;
        @try {
            requireZIP(inflateInit2(&z,-MAX_WBITS)==Z_OK);
            initialized=YES;
            int status;
            do {
                if (checkpoint) checkpoint();
                if (!z.avail_in && z.total_in<packed)
                    z.avail_in=(uInt)MIN(ZIPChunk,packed-z.total_in);
                NSUInteger offset=z.total_out, in=z.total_in;
                z.next_out=buffer;
                z.avail_out=(uInt)ZIPChunk;
                status=inflate(&z,Z_NO_FLUSH);
                NSUInteger n=ZIPChunk-z.avail_out;
                requireZIP(z.total_out<=size);
                requireMatch(!n || !memcmp(buffer,wanted+offset,n));
                crc=crc32(crc,buffer,(uInt)n);
                requireZIP(status!=Z_OK || z.total_in!=in || z.total_out!=offset);
            } while (status==Z_OK);
            requireZIP(status==Z_STREAM_END && z.total_out==size && z.total_in==packed);
        } @finally {
            if (initialized) inflateEnd(&z);
            free(buffer);
        }
    }
    requireZIP(crc==checksum);
    if (checkpoint) checkpoint();
}

static NSDictionary *walkPublicationZIP(NSData *bytes, NSDictionary *expected, void (^checkpoint)(void)) {
    if (checkpoint) checkpoint();
    const Byte *b = bytes.bytes;
    NSUInteger end = bytes.length;
    requireZIP(end >= 22 && end <= 256 * 1024 * 1024);
    NSUInteger tail = end - 22;
    while (u32(b+tail) != 0x06054b50 || tail + 22 + u16(b+tail+20) != end) {
        requireZIP(tail && end-tail < 65557);
        tail--;
        if (checkpoint && !(tail & 1023)) checkpoint();
    }
    const Byte *e = b+tail;
    NSUInteger count = u16(e+10), directory = u32(e+16), pos = directory, total = 0;
    requireZIP(!u32(e+4) && count == u16(e+8) && count && count <= 10000 &&
               directory + u32(e+12) == tail);
    NSMutableDictionary *files = expected ? nil : [NSMutableDictionary dictionary];
    NSUInteger checkedFiles=0;
    NSMutableSet *names = [NSMutableSet set];
    NSMutableIndexSet *used = [NSMutableIndexSet indexSet];
    for (NSUInteger i=0; i<count; i++) @autoreleasepool {
        if (checkpoint) checkpoint();
        requireZIP(pos + 46 <= tail);
        const Byte *c = b+pos;
        unsigned flags = u16(c+8), method = u16(c+10), length = u16(c+28);
        NSUInteger offset = u32(c+42), packed = u32(c+20), size = u32(c+24);
        pos += 46 + length + u16(c+30) + u16(c+32);
        requireZIP(u32(c) == 0x02014b50 && !u16(c+34) && pos <= tail &&
                   length && length <= 2048 && offset+30+length <= directory);
        const Byte *local = b+offset;
        NSUInteger start = offset+30+length+u16(local+28);
        requireZIP(u32(local) == 0x04034b50 && u16(local+6) == flags && u16(local+8) == method &&
                   u16(local+26) == length && !memcmp(local+30,c+46,length) && start+packed <= directory);
        if (flags & 0x41) fail(FolioString(@"epub.protection"));
        requireZIP(!(flags & ~0x80e));
        NSUInteger limit = start+packed;
        if (flags & 8) {
            // A classic descriptor may omit its marker, even when CRC equals that marker.
            requireZIP(directory-limit >= 12);
            if (directory-limit >= 16 && u32(b+limit) == 0x08074b50 &&
                !memcmp(b+limit+4,c+16,12)) limit += 4;
            requireZIP(!memcmp(b+limit,c+16,12));
            limit += 12;
        } else {
            requireZIP(!memcmp(local+14,c+16,12));
        }
        NSRange region = NSMakeRange(offset,limit-offset);
        requireZIP(![used intersectsIndexesInRange:region]);
        [used addIndexesInRange:region];
        NSString *name = [[NSString alloc] initWithBytes:c+46 length:length encoding:NSUTF8StringEncoding];
        unsigned type = u16(c+40) & S_IFMT;
        BOOL folder = [name hasSuffix:@"/"];
        requireZIP(name.length && (!type || type == (folder ? S_IFDIR : S_IFREG)) &&
                   ![name containsString:@"\\"] && ![name containsString:@":"] &&
                   [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound);
        NSString *path = folder ? [name substringToIndex:name.length-1] : name;
        for (NSString *part in [path componentsSeparatedByString:@"/"])
            requireZIP(part.length && ![part isEqual:@"."] && ![part isEqual:@".."]);
        NSString *keyName = path.precomposedStringWithCanonicalMapping.lowercaseString;
        requireZIP(![names containsObject:keyName]);
        [names addObject:keyName];
        if ([keyName isEqual:@"meta-inf/signatures.xml"]) fail(FolioString(@"epub.signature"));
        if ([@[@"meta-inf/rights.xml",@"meta-inf/license.lcpl",@"license.lcpl"] containsObject:keyName])
            fail(FolioString(@"epub.protection"));
        if ([keyName isEqual:@"meta-inf/encryption.xml"] && ![path isEqual:@"META-INF/encryption.xml"])
            fail(FolioString(@"epub.protection"));
        total += size;
        requireZIP(size <= 64*1024*1024 && total <= 320*1024*1024 && (!folder || !size));
        if (expected) {
            // Folder records were already excluded from the logical dictionary
            // by the reader, but their ZIP data/CRC still must be checked.
            NSData *want=folder ? [NSData data] : expected[name];
            verifyEntry(b+start,(unsigned)packed,(unsigned)size,method,u32(c+16),want,checkpoint);
        } else {
            NSData *data = unpack(b+start,(unsigned)packed,(unsigned)size,method,checkpoint);
            requireZIP(crc32(0,data.bytes,(uInt)size) == u32(c+16));
            if (!folder) files[name] = data;
        }
        if ([name isEqual:@"mimetype"])
            requireZIP(!offset && !method && !u16(local+28));
        if (!folder) checkedFiles++;
    }
    requireZIP(pos == tail && [(expected ?: files)[@"mimetype"] isEqual:[@"application/epub+zip" dataUsingEncoding:NSUTF8StringEncoding]]);
    if (expected) {
        // The traversal verified unique names; count equality rules out
        // missing expected entries, including mimetype itself.
        requireMatch(checkedFiles==expected.count);
    }
    if (checkpoint) checkpoint();
    return files;
}
NSDictionary *ReadPublicationZIP(NSData *bytes) { return ReadPublicationZIPChecked(bytes,nil); }
NSDictionary *ReadPublicationZIPChecked(NSData *bytes, void (^checkpoint)(void)) {
    return walkPublicationZIP(bytes,nil,checkpoint);
}
void VerifyPublicationZIP(NSData *bytes, NSDictionary<NSString *,NSData *> *expected, void (^checkpoint)(void)) {
    requireMatch(expected!=nil);
    walkPublicationZIP(bytes,expected,checkpoint);
}

// Emit classic ZIP records, UTF-8 filenames, no descriptors, stored mimetype first.
static void put16(NSMutableData *d, NSUInteger n) {
    Byte v[] = {n & 255, (n>>8) & 255};
    [d appendBytes:v length:2];
}
static void put32(NSMutableData *d, NSUInteger n) {
    put16(d,n);
    put16(d,n>>16);
}
static NSData *compressEntry(NSData *data, void (^checkpoint)(void)) {
    if (checkpoint) checkpoint();
    if (data.length < 64) return data;
    NSMutableData *out = [NSMutableData dataWithLength:data.length];
    z_stream s = {.next_in=(Bytef *)data.bytes, .avail_in=(uInt)data.length,
                  .next_out=out.mutableBytes, .avail_out=(uInt)out.length};
    requireZIP(deflateInit2(&s,9,Z_DEFLATED,-MAX_WBITS,8,Z_DEFAULT_STRATEGY) == Z_OK);
    int result;
    @try {
        if (checkpoint) {
            // No intermediate flush, no alternate format or extra copying.
            // If deflate cannot save space, the existing stored fallback wins.
            for (NSUInteger offset=0;offset<data.length;) {
                checkpoint();
                if (!s.avail_out) return data;
                s.next_in=(Bytef *)data.bytes+offset;
                s.avail_in=(uInt)MIN(ZIPChunk,data.length-offset);
                while (s.avail_in) {
                    if (!s.avail_out || deflate(&s,Z_NO_FLUSH)!=Z_OK) return data;
                }
                offset=s.total_in;
            }
            checkpoint();
        }
        result=deflate(&s,Z_FINISH);
        if (checkpoint) checkpoint();
        if (result != Z_STREAM_END) return data;
        out.length = s.total_out;
        return out;
    } @finally {
        deflateEnd(&s);
    }
}
NSUInteger PackedLength(NSData *data) { return PackedLengthChecked(data,nil); }
NSUInteger PackedLengthChecked(NSData *data,void (^checkpoint)(void)) {
    return compressEntry(data,checkpoint).length;
}
NSData *PackPublication(NSDictionary *files, void (^checkpoint)(void)) {
    NSMutableData *zip = [NSMutableData data], *central = [NSMutableData data];
    NSMutableArray *order = [files.allKeys mutableCopy];
    [order sortUsingSelector:@selector(compare:)];
    [order removeObject:@"mimetype"];
    [order insertObject:@"mimetype" atIndex:0];
    for (NSString *name in order) @autoreleasepool {
        if (checkpoint) checkpoint();
        NSData *keyData = [name dataUsingEncoding:NSUTF8StringEncoding], *data = files[name];
        NSData *packed = compressEntry(data,checkpoint);
        NSUInteger offset = zip.length;
        put32(zip,0x04034b50);
        put32(central,0x02014b50);
        put16(central,20);
        unsigned checksum = (unsigned)crc32(0,data.bytes,(uInt)data.length);
        for (NSMutableData *record in @[zip,central]) {
            put16(record,20);
            put16(record,0x800);
            put16(record,packed == data ? 0 : 8);
            put32(record,0x00210000);
            put32(record,checksum);
            put32(record,packed.length);
            put32(record,data.length);
            put16(record,keyData.length);
            put16(record,0);
        }
        put32(central,0);
        put16(central,0);
        put32(central,0);
        put32(central,offset);
        [central appendData:keyData];
        [zip appendData:keyData];
        [zip appendData:packed];
    }
    NSUInteger offset = zip.length;
    [zip appendData:central];
    put32(zip,0x06054b50);
    put32(zip,0);
    put16(zip,files.count);
    put16(zip,files.count);
    put32(zip,central.length);
    put32(zip,offset);
    put16(zip,0);
    if (checkpoint) checkpoint();
    return zip;
}
