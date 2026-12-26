#import "EnginePrivate.h"
int main(void) {
    @autoreleasepool {
        NSCAssert(oneDriveKnownHost(@"germanywestcentral1-mediap.svc.ms"), @"original");
        NSCAssert(oneDriveKnownHost(@"region2-mediap.svc.ms"), @"regional");
        NSCAssert(!oneDriveKnownHost(@"region2-mediap.svc.ms.example.net"), @"suffix");
        NSCAssert(!oneDriveKnownHost(@"other.svc.ms"), @"scope");
        NSCAssert(!oneDrivePublicAddress(@"127.0.0.1") && !oneDrivePublicAddress(@"::1") &&
                      !oneDrivePublicAddress(@"192.168.1.1"),
                  @"local");
        NSCAssert(!imageRequestURL(@"https://user:pw@example.org/a") &&
                      !imageRequestURL(@"https://example.org:8080/a") &&
                      !imageRequestURL(@"file:///tmp/image.png"),
                  @"invalid");
        NSCAssert([imageRequestURL(@"//www.dropbox.com/scl/fi/key/pic.png?rlkey=x%2By&dl=0").absoluteString
                      isEqual:@"https://www.dropbox.com/scl/fi/key/pic.png?rlkey=x%2By&raw=1"],
                  @"dropbox");
        NSCAssert(
            [imageRequestURL(@"https://drive.google.com/file/d/XYZ/view?resourcekey=test").absoluteString
                isEqual:@"https://drive.google.com/uc?export=download&id=XYZ&resourcekey=test"],
            @"drive");
        NSCAssert([imageRequestURL(@"http://cdn.example.org/path?sig=a%2Fb%3D&x=3#part").absoluteString
                      isEqual:@"https://cdn.example.org/path?sig=a%2Fb%3D&x=3"],
                  @"signed URL");
        puts("Image requests: policy, regional hosts, shared links, signed queries OK");
    }
    return 0;
}
