#import "PublicationZIP.h"
#import "EnginePrivate.h"
#include <zlib.h>
#include <sys/stat.h>

static void requireZIP(BOOL ok) {
    if (!ok) fail(FolioString(@"epub.zip"));
}
static unsigned u16(const Byte *p) { return p[0] | p[1] << 8; }
static unsigned u32(const Byte *p) { return u16(p) | u16(p+2) << 16; }

static NSData *unpack(const Byte *data, unsigned packed, unsigned size, unsigned method) {
    if (!method) {
        requireZIP(size == packed);
        return [NSData dataWithBytes:data length:size];
    }
    requireZIP(method == 8);
    NSMutableData *out = [NSMutableData dataWithLength:size + 1];
    z_stream s = {.next_in=(Bytef *)data, .avail_in=packed, .next_out=out.mutableBytes, .avail_out=size+1};
    requireZIP(inflateInit2(&s, -MAX_WBITS) == Z_OK);
    int status = inflate(&s, Z_FINISH);
    inflateEnd(&s);
    requireZIP(status == Z_STREAM_END && s.total_out == size && s.total_in == packed);
    out.length = size;
    return out;
}

NSDictionary *ReadPublicationZIP(NSData *bytes) {
    const Byte *b = bytes.bytes;
    NSUInteger end = bytes.length;
    requireZIP(end >= 22 && end <= 256 * 1024 * 1024);
    NSUInteger tail = end - 22;
    while (u32(b+tail) != 0x06054b50 || tail + 22 + u16(b+tail+20) != end) {
        requireZIP(tail && end-tail < 65557);
        tail--;
    }
    const Byte *e = b+tail;
    NSUInteger count = u16(e+10), directory = u32(e+16), pos = directory, total = 0;
    requireZIP(!u32(e+4) && count == u16(e+8) && count && count <= 10000 &&
               directory + u32(e+12) == tail);
    NSMutableDictionary *files = [NSMutableDictionary dictionary];
    NSMutableSet *names = [NSMutableSet set];
    NSMutableIndexSet *used = [NSMutableIndexSet indexSet];
    for (NSUInteger i=0; i<count; i++) @autoreleasepool {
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
        NSData *data = unpack(b+start,(unsigned)packed,(unsigned)size,method);
        requireZIP(crc32(0,data.bytes,(uInt)size) == u32(c+16));
        if ([name isEqual:@"mimetype"])
            requireZIP(!offset && !method && !u16(local+28));
        if (!folder) files[name] = data;
    }
    requireZIP(pos == tail && [files[@"mimetype"] isEqual:[@"application/epub+zip" dataUsingEncoding:NSUTF8StringEncoding]]);
    return files;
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
static NSData *compressEntry(NSData *data) {
    if (data.length < 64) return data;
    NSMutableData *out = [NSMutableData dataWithLength:data.length];
    z_stream s = {.next_in=(Bytef *)data.bytes, .avail_in=(uInt)data.length,
                  .next_out=out.mutableBytes, .avail_out=(uInt)out.length};
    requireZIP(deflateInit2(&s,9,Z_DEFLATED,-MAX_WBITS,8,Z_DEFAULT_STRATEGY) == Z_OK);
    int result = deflate(&s,Z_FINISH);
    deflateEnd(&s);
    if (result != Z_STREAM_END) return data;
    out.length = s.total_out;
    return out;
}
NSUInteger PackedLength(NSData *data) { return compressEntry(data).length; }
NSData *PackPublication(NSDictionary *files, void (^checkpoint)(void)) {
    NSMutableData *zip = [NSMutableData data], *central = [NSMutableData data];
    NSMutableArray *order = [files.allKeys mutableCopy];
    [order sortUsingSelector:@selector(compare:)];
    [order removeObject:@"mimetype"];
    [order insertObject:@"mimetype" atIndex:0];
    for (NSString *name in order) @autoreleasepool {
        if (checkpoint) checkpoint();
        NSData *keyData = [name dataUsingEncoding:NSUTF8StringEncoding], *data = files[name];
        NSData *packed = compressEntry(data);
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
    return zip;
}
