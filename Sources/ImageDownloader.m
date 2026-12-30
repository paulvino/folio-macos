#import "EnginePrivate.h"
#ifdef FOLIO_TEST_TRANSPORT
#import "FixtureTransport.h"
#endif
@implementation BookEngine (ImageDownloader)
- (NSUInteger)sourceSlot:(NSString *)ref {
    NSNumber *slot = self.imageJob.slots[ref];
    if (slot) return slot.unsignedIntegerValue;
    if (self.imageJob.planned) fail(FolioString(@"html.changed"));
    if (self.imageJob.slots.count >= 10000) fail(FolioString(@"resource.count"));
    NSUInteger number = self.imageJob.slots.count + 1;
    self.imageJob.slots[ref] = @(number);
    return number;
}
- (FolioRemoteImage *)remoteFor:(NSString *)ref components:(NSURLComponents *)c {
    FolioRemoteImage *item = self.imageJob.items[ref];
    if (item)
        return item;
    item = [FolioRemoteImage new];
    item.ref = ref;
    item.slot = [self sourceSlot:ref];
    if (item.slot != self.imageJob.ordered.count + 1) self.imageJob.reserveChangedOrder = YES;
    item.requestURL=imageRequestURL(ref);
    item.requestKey=item.requestURL.absoluteString;
    item.eligible = item.requestURL != nil;
    if (item.eligible) {
        struct in_addr raw;
        if (inet_pton(AF_INET, c.host.UTF8String, &raw) == 1 && !oneDrivePublicAddress(c.host))
            item.eligible = NO;
    }
    if (!item.eligible)
        [self.journal event:FDenied slot:item.slot attempts:0 failure:FPolicy];
    if (!item.eligible)
        item.reasonKey = @"download.blocked";
    self.imageJob.items[ref] = item;
    [self.imageJob.ordered addObject:item];
    return item;
}
- (void)ensureImageCache {
    FolioImageJob *job = self.imageJob;
    if (!job.cacheRoot) {
        job.cacheRoot = child([NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES],
                              [NSString stringWithFormat:@"Folio-images-%@", NSUUID.UUID.UUIDString]);
        NSError *e = nil;
        if (![NSFileManager.defaultManager createDirectoryAtURL:job.cacheRoot
                                    withIntermediateDirectories:NO
                                                     attributes:@{NSFilePosixPermissions : @0700}
                                                          error:&e])
            fail(e.localizedDescription);
    }
}
// A gallery can have fetched/failed the old cover before the user chose another.
// Keep its slot but do not count, download or offer retries for it unless the book uses it.
- (NSArray<FolioRemoteImage *> *)activeImages {
    if (!self.manualCover)
        return self.imageJob.ordered;
    NSMutableArray *result = [NSMutableArray array];
    for (FolioRemoteImage *item in self.imageJob.ordered)
        if (item.usedOutsideCover)
            [result addObject:item];
    return result;
}
// Copy only actual network state within this unchanged-source job. A numbered
// local replacement is bound to its own raw slot and never shared by URL.
- (void)synchronizeCanonicalTransfers {
    NSMutableDictionary<NSString *, NSMutableArray<FolioRemoteImage *> *> *groups=[NSMutableDictionary dictionary];
    for (FolioRemoteImage *item in self.imageJob.ordered) {
        if (!item.requestKey.length || item.offered) continue;
        NSMutableArray *group=groups[item.requestKey];
        if (!group) groups[item.requestKey]=group=[NSMutableArray array];
        [group addObject:item];
    }
    for (NSArray<FolioRemoteImage *> *group in groups.allValues) {
        if (group.count<2) continue;
        FolioRemoteImage *best=group.firstObject;
        for (FolioRemoteImage *item in group) {
            if (item.saved && !best.saved) best=item;
            else if (item.saved && best.saved && item.optimized && !best.optimized) best=item;
            else if (!best.saved && item.lastWave>best.lastWave) best=item;
        }
        for (FolioRemoteImage *item in group) {
            if (item==best) continue;
            item.saved=best.saved; item.ext=best.ext;
            item.optimized=best.optimized; item.optimizedType=best.optimizedType;
            item.lastWave=best.lastWave; item.lastAttempts=best.lastAttempts;
            item.lastFailure=best.lastFailure; item.eligible=best.eligible;
            item.status=best.status; item.reasonKey=best.reasonKey;
        }
    }
}
- (void)downloadPendingUntil:(NSTimeInterval)deadline freshOnly:(BOOL)fresh {
    [self validateCancelled];
    [self synchronizeCanonicalTransfers];
    FolioImageJob *job = self.imageJob;
    job.retryAvailable = NO;
    if (!self.network)
        return;
    NSMutableArray<FolioRemoteImage *> *pending = [NSMutableArray array];
    NSArray *active = [self activeImages];
    NSArray *candidates = [active sortedArrayUsingComparator:^NSComparisonResult(FolioRemoteImage *a,
                                                                                      FolioRemoteImage *b) {
        if (a.lastWave != b.lastWave)
            return a.lastWave < b.lastWave ? NSOrderedAscending : NSOrderedDescending;
        return a.slot < b.slot ? NSOrderedAscending : a.slot > b.slot ? NSOrderedDescending : NSOrderedSame;
    }];
    NSMutableDictionary<NSString *,NSNumber *> *weights=[NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *scheduled=[NSMutableSet set];
    for (FolioRemoteImage *i in candidates) {
        if (i.saved || i.offered || !i.eligible || !i.requestKey.length || (fresh && i.lastWave))
            continue;
        weights[i.requestKey]=@([weights[i.requestKey] unsignedIntegerValue]+1);
        if (pending.count < FolioBatchSize && ![scheduled containsObject:i.requestKey]) {
            [scheduled addObject:i.requestKey];
            [pending addObject:i];
        }
    }
    if (!pending.count)
        return;
    NSUInteger generation = ++job.generation;
    for (FolioRemoteImage *i in pending)
        i.lastWave = generation;
    [self ensureImageCache];
    FolioWave *wave = [FolioWave new];
    wave.deadline = deadline;
    job.wave = wave;
    if (job.cancelled)
        [wave cancel];
    NSOperationQueue *q = [NSOperationQueue new];
    q.maxConcurrentOperationCount = 3;
    q.qualityOfService = NSQualityOfServiceUserInitiated;
    NSObject *progressLock = [NSObject new];
    __block NSUInteger finished = 0;
    NSUInteger ready = 0;
    for (FolioRemoteImage *image in active)
        if (image.saved || image.offered)
            ready++;
    __block NSUInteger successes = ready;
    if (self.progress)
        self.progress((FolioProgress){ FolioImages, ready, active.count });
    // Interleave origins so a third worker need not wait behind two transfers
    // to the same host when other sites have work ready. Keep slot order intact.
    NSMutableDictionary *groups = [NSMutableDictionary dictionary];
    NSMutableArray *order = [NSMutableArray array];
    for (FolioRemoteImage *image in pending) {
        NSString *h = image.requestURL.host.lowercaseString ?: @"";
        if (!groups[h]) {
            groups[h] = [NSMutableArray array];
            [order addObject:h];
        }
        [groups[h] addObject:image];
    }
    NSMutableArray<FolioRemoteImage *> *schedule = [NSMutableArray array];
    for (NSUInteger i = 0; schedule.count < pending.count; i++) {
        for (NSString *h in order)
            if (i < [groups[h] count])
                [schedule addObject:groups[h][i]];
    }
    // Only one image decoder alongside the network queue. Capture file URLs,
    // never queued image bytes. A missed cache entry is rebuilt on export.
    NSOperationQueue *encoder = [NSOperationQueue new];
    encoder.maxConcurrentOperationCount = 1;
    encoder.qualityOfService = NSQualityOfServiceUserInitiated;
    for (FolioRemoteImage *item in schedule)
        [q addOperationWithBlock:^{
            @autoreleasepool {
                NSData *d = nil;
                NSString *ext = nil, *why = nil;
                NSInteger status = 0;
                NSUInteger attempts = 0;
                BOOL recorded = NO;
                BOOL blocked = NO, transient = NO;
                @try {
                    for (NSUInteger attempt = 0; attempt < 2 && !wave.cancelled; attempt++) {
                        if (monotonic() >= wave.deadline) {
                            [self.journal event:FTemporary slot:item.slot attempts:attempts failure:FLimit];
                            item.lastFailure = FLimit;
                            recorded = YES;
                            why = @"download.deadline";
                            break;
                        }
                        NSURL *u = item.requestURL;
                        if (!u) {
                            blocked = YES;
                            why = @"download.link";
                            break;
                        }
                        attempts++;
                        recorded = NO;
                        status = 0;
                        why = nil;
                        transient = NO;
                        NSTimeInterval retryAfter = -1;
#ifdef FOLIO_TEST_TRANSPORT
                        d = fixtureTransport(u, &ext, &status, &why, &blocked, &transient, &retryAfter, wave);
#else
                        if (oneDriveKnownHost(u.host.lowercaseString))
                            d = oneDriveImage(u, &ext, &status, &why, &blocked, &transient, &retryAfter, wave);
                        else
                            d = fetchImage(u,&ext,&status,&why,&blocked,&transient,&retryAfter,wave);
#endif
                        if (d || blocked || wave.cancelled)
                            break;
                        BOOL server = status == 500 || status == 502 || status == 503 || status == 504 ||
                                      (status == 429 && retryAfter >= 0);
                        BOOL retry = server || (!status && transient) || (status == 200 && transient) ||
                                     (status >= 300 && status < 400 && transient);
                        FFailure failure = status == 429 ? FRate : status >= 500 ? FServer :
                            status >= 400 ? FClient : transient ? FTransport : FResource;
                        [self.journal event:(retry || transient || status == 429) ? FTemporary : FDenied
                                       slot:item.slot attempts:attempts failure:failure];
                        item.lastFailure = failure;
                        recorded = YES;
                        NSTimeInterval delay = MAX(0.35, retryAfter);
                        if (!retry || attempt || monotonic() + delay + 0.5 >= wave.deadline ||
                            ![wave pauseFor:delay])
                            break;
                    }
                    if (d && !wave.cancelled) {
                        @synchronized(job) {
                            if (job.downloaded + d.length > FolioResourceLimit) {
                                job.overBudget = YES;
                                [wave cancel];
                                return;
                            }
                            job.downloaded += d.length;
                        }

                        NSURL *f = child(job.cacheRoot, [NSString stringWithFormat:@"source-%05lu",
                                                                                   (unsigned long)item.slot]);
                        NSError *e = nil;
                        if ([d writeToURL:f options:NSDataWritingAtomic error:&e]) {
                            item.saved = f;
                            item.ext = ext;
                            item.reasonKey = nil;
                            item.status = 0;
                            if (d.length >= 48 * 1024 || [ext isEqual:@"webp"] || [ext isEqual:@"avif"]) {
                                [encoder addOperationWithBlock:^{
                                    @autoreleasepool {
                                        if (wave.cancelled)
                                            return;
                                        @try {
                                            NSString *outputType = item.ext;
                                            NSData *input =
                                                [NSData dataWithContentsOfURL:f
                                                                      options:NSDataReadingMappedIfSafe
                                                                        error:NULL];
                                            if (!input.length)
                                                return;
                                            NSData *result = smallerImage(input, &outputType, NO);
                                            if (wave.cancelled)
                                                return;
                                            NSURL *cache = [f URLByAppendingPathExtension:@"optimized"];
                                            if (result == input)
                                                cache = f;
                                            else if (![result writeToURL:cache
                                                                 options:NSDataWritingAtomic
                                                                   error:NULL])
                                                return;
                                            item.optimizedType = outputType;
                                            item.optimized = cache;
                                        } @catch (NSException *exception) {
                                            return;
                                        }
                                    }
                                }];
                            }
                        } else {
                            why = @"download.cache";
                            d = nil;
                        }
                    }
                } @catch (NSException *e) {
                    why = @"download.failed";
                    d = nil;
                }
                item.lastAttempts = attempts;
                if (!recorded)
                    item.lastFailure = d ? FNone : blocked ? FPolicy : FResource;
                if (!wave.cancelled && !recorded)
                    [self.journal event:d ? FReceived : FDenied slot:item.slot attempts:attempts
                                failure:item.lastFailure];
                if (!d && !wave.cancelled) {
                    if (blocked)
                        item.eligible = NO;
                    // No full URL, response body, or credentials in the outcome.
                    item.status = status;
                    item.reasonKey = why;
                }
                @synchronized(progressLock) {
                    finished++;
                    if (item.saved)
                        successes += [weights[item.requestKey] unsignedIntegerValue];
                    if (self.progress && !wave.cancelled)
                        self.progress((FolioProgress){ FolioBatch, successes, active.count, finished, pending.count });
                }
            }
        }];
    [q waitUntilAllOperationsAreFinished];
    [encoder waitUntilAllOperationsAreFinished];
    [self synchronizeCanonicalTransfers];
    for (NSURLSession *session in wave.sessions.allValues)
        [session invalidateAndCancel];
    [wave.sessions removeAllObjects];
    job.wave = nil;
    if (job.overBudget)
        fail(FolioString(@"resource.limit"));
    [self validateCancelled];
    for (FolioRemoteImage *i in active)
        if (i.eligible && !i.saved && !i.offered) {
            job.retryAvailable = YES;
            break;
        }
}
- (void)resolveImages {
    [self synchronizeCanonicalTransfers];
    FolioImageJob *job = self.imageJob;
    NSArray *active = [self activeImages];
    for (FolioRemoteImage *item in active) {
        if (item.saved || item.offered)
            continue;
        if (!self.network || (job.preparedForExport && (item.lastWave || !item.eligible))) {
            FFailure category = !self.network ? FOffline : !item.eligible ? FPolicy : item.lastFailure;
            [self.journal event:FUnavailable slot:item.slot attempts:item.lastAttempts failure:category];
        }
    }
    do {
        NSTimeInterval deadline = monotonic() + FolioWaveSeconds;
        // The gallery already tried these URLs. Only retry failures on explicit request.
        BOOL freshOnly = job.preparedForExport;
        job.preparedForExport = NO;
        [self downloadPendingUntil:deadline freshOnly:freshOnly];
        if (freshOnly && self.network)
            for (FolioRemoteImage *item in active)
                if (item.eligible && !item.offered && !item.saved) {
                    job.retryAvailable = YES;
                    break;
                }
        for (NSUInteger batch = 1; self.network && batch < FolioMaxBatches && monotonic() < deadline;
             batch++) {
            BOOL more = NO;
            for (FolioRemoteImage *i in active)
                if (i.eligible && !i.offered && !i.saved && !i.lastWave) {
                    more = YES;
                    break;
                }
            if (!more)
                break;
            [self downloadPendingUntil:deadline freshOnly:YES];
        }
        [self validateCancelled];
        if (!self.reviewImages)
            return;
        FolioImageReview *review = [FolioImageReview new];
        NSMutableArray *missing = [NSMutableArray array];
        for (FolioRemoteImage *item in active) {
            if (item.saved || item.offered)
                continue;
            if (self.network && item.eligible && !item.lastWave)
                review.pending++;
            [missing addObject:[item missingImageWithNetwork:self.network]];
        }
        if (!missing.count)
            return;
        review.total = active.count;
        review.slotWarning = [self reservedSlotWarning];
        review.missing = missing;
        review.skipped = job.emptyImages;
        review.retryAvailable = job.retryAvailable;
        BOOL retry = self.reviewImages(review);
        [self validateCancelled];
        NSData *current = [NSData dataWithContentsOfURL:self.original
                                                options:NSDataReadingMappedIfSafe
                                                  error:NULL];
        if (!current || current.length > FolioHTMLLimit)
            fail(FolioString(@"engine.changed"));
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(current.bytes, (CC_LONG)current.length, digest);
        if (memcmp(digest, job.sourceHash.bytes, sizeof digest))
            fail(FolioString(@"engine.changed"));
        if (!retry || !job.retryAvailable) {
            self.reviewed = YES;
            return;
        }
        [self.journal stage:FRetry];
    } while (YES);
}

@end
