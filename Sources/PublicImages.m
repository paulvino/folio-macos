#import "EnginePrivate.h"
#import <curl/curl.h>
#import <sys/socket.h>

// A handle belongs to one origin and one worker at a time. Reset request
// options between uses but keep the connection and DNS cache for the batch.
@interface FolioConnection : NSObject
@property(readonly) CURL *handle;
@end
@implementation FolioConnection
- (instancetype)init {
    if ((self = [super init])) {
        static dispatch_once_t once;
        static CURLcode startup;
        dispatch_once(&once, ^{
            startup = curl_global_init(CURL_GLOBAL_DEFAULT);
        });
        if (startup != CURLE_OK || !(_handle = curl_easy_init()))
            return nil;
    }
    return self;
}
- (void)dealloc {
    if (_handle)
        curl_easy_cleanup(_handle);
}
@end

typedef struct {
    __unsafe_unretained NSMutableData *data;
    __unsafe_unretained FolioWave *wave;
    BOOL denied, tooLarge;
    NSTimeInterval retryAfter;
} Transfer;

// Check the actual destination before opening each IPv4 or IPv6 socket,
// including fallback addresses. TLS still verifies the original hostname.
static curl_socket_t openPublic(void *context, curlsocktype purpose, struct curl_sockaddr *addr) {
    Transfer *t = context;
    char host[INET6_ADDRSTRLEN];
    const void *ip = NULL;
    uint16_t port = 0;
    if (addr->family == AF_INET) {
        const struct sockaddr_in *v = (const struct sockaddr_in *)&addr->addr;
        ip = &v->sin_addr;
        port = ntohs(v->sin_port);
    } else if (addr->family == AF_INET6) {
        const struct sockaddr_in6 *v = (const struct sockaddr_in6 *)&addr->addr;
        ip = &v->sin6_addr;
        port = ntohs(v->sin6_port);
    }
    if (purpose != CURLSOCKTYPE_IPCXN || !ip || port != 443 ||
        !inet_ntop(addr->family, ip, host, sizeof host) || !oneDrivePublicAddress(@(host))) {
        t->denied = YES;
        return CURL_SOCKET_BAD;
    }
    return socket(addr->family, addr->socktype, addr->protocol);
}
static size_t receiveImage(char *ptr, size_t size, size_t count, void *context) {
    Transfer *t = context;
    size_t bytes = size * count;
    if (t->wave.cancelled)
        return 0;
    if (bytes > FolioDownloadLimit - t->data.length) {
        t->tooLarge = YES;
        return 0;
    }
    [t->data appendBytes:ptr length:bytes];
    return bytes;
}
static size_t receiveHeader(char *ptr, size_t size, size_t count, void *context) {
    Transfer *t = context;
    size_t bytes = size * count;
    if (bytes > 12 && bytes < 256 && !strncasecmp(ptr, "Retry-After:", 12)) {
        NSString *value = [[NSString alloc] initWithBytes:ptr + 12
                                                   length:bytes - 12
                                                 encoding:NSASCIIStringEncoding];
        t->retryAfter = retryAfterValue(trim(value));
    }
    return bytes;
}
static int progress(void *context, curl_off_t total, curl_off_t done, curl_off_t up, curl_off_t sent) {
    Transfer *t = context;
    return t->wave.cancelled || monotonic() >= t->wave.deadline;
}

static FolioConnection *checkout(FolioWave *wave, NSString *host) {
    @synchronized(wave) {
        NSMutableArray *pool = wave.connections[host];
        if (!pool)
            wave.connections[host] = pool = [NSMutableArray array];
        FolioConnection *connection = pool.lastObject;
        if (connection) {
            [pool removeLastObject];
            return connection;
        }
    }
    return [FolioConnection new];
}

NSData *fetchImage(NSURL *u, NSString **format, NSInteger *http, NSString **why, BOOL *blocked,
                   BOOL *transient, NSTimeInterval *retryAfter, FolioWave *wave) {
    NSTimeInterval cutoff = MIN(wave.deadline, monotonic() + 42);
    NSMutableSet *seen = [NSMutableSet set];
    for (int hop = 0; hop < 6; hop++)
        @autoreleasepool {
            NSURLComponents *c = [NSURLComponents componentsWithURL:u resolvingAgainstBaseURL:YES];
            if (!initialHTTPImage(c)) {
                *blocked = YES;
                *why = @"download.address";
                return nil;
            }
            NSString *h = c.host.lowercaseString;
            c.fragment = nil;
            c.host = h;

            NSString *url = c.URL.absoluteString;
            if (!url || [seen containsObject:url]) {
                *blocked = YES;
                *why = @"download.redirect";
                return nil;
            }
            [seen addObject:url];
            if (![wave acquireHost:h until:cutoff]) {
                *transient = YES;
                *why = @"download.server";
                return nil;
            }
            FolioConnection *connection = checkout(wave, h);
            CURL *curl = connection.handle;
            @try {
                long timeout = (long)((cutoff - monotonic()) * 1000);
                if (!curl || timeout < 1 || wave.cancelled) {
                    *why = @"download.stopped";
                    return nil;
                }
                NS_VALID_UNTIL_END_OF_SCOPE NSMutableData *data = [NSMutableData data];
                Transfer t = {data, wave, NO, NO, -1};
#define SET_OPTION(key, value)                                                                               \
    if (curl_easy_setopt(curl, key, value) != CURLE_OK) {                                                    \
        *why = @"download.option";                                                       \
        return nil;                                                                                          \
    }
                SET_OPTION(CURLOPT_URL, url.UTF8String)
                SET_OPTION(CURLOPT_PROXY, "")
                SET_OPTION(CURLOPT_FOLLOWLOCATION, 0L)
                SET_OPTION(CURLOPT_DISALLOW_USERNAME_IN_URL, 1L)
                SET_OPTION(CURLOPT_NOSIGNAL, 1L)
                SET_OPTION(CURLOPT_OPENSOCKETFUNCTION, openPublic)
                SET_OPTION(CURLOPT_OPENSOCKETDATA, &t)
                SET_OPTION(CURLOPT_USERAGENT, "Folio/1.9 (macOS; EPUB reader)")
                SET_OPTION(CURLOPT_CONNECTTIMEOUT_MS, MIN(6000L, timeout))
                SET_OPTION(CURLOPT_TIMEOUT_MS, timeout)
                SET_OPTION(CURLOPT_LOW_SPEED_LIMIT, 1L)
                SET_OPTION(CURLOPT_LOW_SPEED_TIME, 14L)
                SET_OPTION(CURLOPT_MAXFILESIZE_LARGE, (curl_off_t)FolioDownloadLimit)
                SET_OPTION(CURLOPT_WRITEFUNCTION, receiveImage)
                SET_OPTION(CURLOPT_WRITEDATA, &t)
                SET_OPTION(CURLOPT_HEADERFUNCTION, receiveHeader)
                SET_OPTION(CURLOPT_HEADERDATA, &t)
                SET_OPTION(CURLOPT_XFERINFOFUNCTION, progress)
                SET_OPTION(CURLOPT_XFERINFODATA, &t)
                SET_OPTION(CURLOPT_NOPROGRESS, 0L)
#undef SET_OPTION
                CURLcode code = curl_easy_perform(curl);
                long status = 0;
                curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &status);
                *http = status;
                *retryAfter = t.retryAfter;
                if (code != CURLE_OK) {
                    if (t.denied) {
                        *blocked = YES;
                        *why = @"download.private";
                    } else if (t.tooLarge || code == CURLE_FILESIZE_EXCEEDED)
                        *why = @"download.large";
                    else {
                        *transient = code == CURLE_COULDNT_RESOLVE_HOST || code == CURLE_COULDNT_CONNECT ||
                                     code == CURLE_OPERATION_TIMEDOUT || code == CURLE_PARTIAL_FILE ||
                                     code == CURLE_RECV_ERROR || code == CURLE_SEND_ERROR ||
                                     code == CURLE_HTTP2 || code == CURLE_GOT_NOTHING;
                        *why = code == CURLE_OPERATION_TIMEDOUT         ? @"download.timeout"
                               : code == CURLE_COULDNT_RESOLVE_HOST     ? @"download.resolve"
                               : code == CURLE_PEER_FAILED_VERIFICATION ? @"download.certificate"
                                                                        : @"download.response";
                    }
                    return nil;
                }
                if (status >= 300 && status < 400) {
                    char *target = NULL;
                    curl_easy_getinfo(curl, CURLINFO_REDIRECT_URL, &target);
                    if (!target)
                        return nil;
                    u = [NSURL URLWithString:@(target)];
                    if (!u)
                        return nil;
                    continue;
                }
                if (status != 200)
                    return nil;
                NSString *ext = validatedRaster(data);
                if (!ext) {
                    char *type = NULL;
                    curl_easy_getinfo(curl, CURLINFO_CONTENT_TYPE, &type);
                    *why = type && !strncasecmp(type, "text/html", 9)
                               ? @"download.page"
                               : @"download.format";
                    return nil;
                }
                *format = ext;
                return data;
            } @finally {
                if (curl) {
                    curl_easy_reset(curl);
                    @synchronized(wave) {
                        [wave.connections[h] addObject:connection];
                    }
                }
                [wave releaseHost:h];
            }
        }
    *blocked = YES;
    *why = @"download.redirects";
    return nil;
}
