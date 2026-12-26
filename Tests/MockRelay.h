#import <Foundation/Foundation.h>
#import <assert.h>
static int statusCode, requests;
static NSMutableDictionary *issues;
static NSString *expectedBody, *kind;
static NSString *issueLink = @"https://github.com/test/folio/issues/42";
@interface MockRelay : NSURLProtocol
@end
@implementation MockRelay
+ (BOOL)canInitWithRequest:(NSURLRequest *)request { return YES; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)stopLoading {}
- (void)startLoading {
    requests++;
    NSURLRequest *request = self.request;
    assert([request.URL.absoluteString isEqual:@"https://relay.invalid/v1/issues"]);
    assert([request.HTTPMethod isEqual:@"POST"]);
    assert(![request valueForHTTPHeaderField:@"Authorization"]);
    NSString *key = [request valueForHTTPHeaderField:@"Idempotency-Key"];
    assert([[NSUUID alloc] initWithUUIDString:key]);
    NSData *data = request.HTTPBody;
    if (!data) {
        NSInputStream *stream = request.HTTPBodyStream;
        [stream open];
        NSMutableData *bytes = [NSMutableData data];
        uint8_t buffer[512];
        NSInteger n;
        while ((n = [stream read:buffer maxLength:sizeof(buffer)]) > 0) [bytes appendBytes:buffer length:n];
        [stream close];
        data = bytes;
    }
    NSDictionary *payload = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    assert(payload.count == 2 && [payload[@"kind"] isEqual:kind]);
    NSString *body = payload[@"body"];
    assert([body isEqual:expectedBody] && [body lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= 4096);
    assert(![body containsString:@"книга X"] && ![body containsString:@"private.invalid"]);
    if ([kind isEqual:@"feature"]) assert(![body containsString:@"Operation "]);
    int code = statusCode;
    if (code == 201 || code == -1) {
        if (issues[key]) {
            assert([issues[key] isEqual:body]);
            code = 200;
        } else {
            // Simulated GitHub create, including the lost-acknowledgment case.
            issues[key] = body;
        }
    }
    if (code <= 0) {
        [self.client URLProtocol:self didFailWithError:[NSError errorWithDomain:NSURLErrorDomain
            code:NSURLErrorNetworkConnectionLost userInfo:nil]];
        return;
    }
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:code
        HTTPVersion:@"HTTP/1.1" headerFields:@{}];
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    NSDictionary *reply = @{@"number":@42, @"html_url": statusCode == 200 ? @"https://other.invalid" : issueLink};
    [self.client URLProtocol:self didLoadData:[NSJSONSerialization dataWithJSONObject:reply options:0 error:nil]];
    [self.client URLProtocolDidFinishLoading:self];
}
@end
