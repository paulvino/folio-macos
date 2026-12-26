// Compiled only for the loopback staging pair. Drive Sparkle through its public UI protocol.
- (void)runUpdateTest {
    NSString *scenario = NSProcessInfo.processInfo.environment[@"FOLIO_UPDATE_SCENARIO"];
    NSBundle *app = NSBundle.mainBundle;
    fprintf(stderr, "START build=%s language=%s\n", [app.infoDictionary[@"CFBundleVersion"] UTF8String], FolioLanguage().UTF8String);
    if ([scenario isEqual:@"prefs"]) exit([FolioLanguage() isEqual:@"ru"] ? 0 : 1);
    if ([scenario isEqual:@"guards"]) {
        self.busy = YES;
        NSCAssert([self applicationShouldTerminate:NSApp] == NSTerminateCancel && !self.canRestartForUpdate, @"busy");
        self.busy = NO;
        self.cover = [NSURL fileURLWithPath:@"/synthetic.jpg"];
        NSCAssert(!self.canRestartForUpdate, @"cover");
        self.cover = nil;
        self.input = [NSURL fileURLWithPath:@"/synthetic.html"];
        NSCAssert(!self.canRestartForUpdate, @"selection");
        self.input = nil;
        NSCAssert(self.canRestartForUpdate, @"idle");
        self.updates = [[SPUStandardUpdaterController alloc] initWithStartingUpdater:YES updaterDelegate:self userDriverDelegate:nil];
        SPUUpdater *u = self.updates.updater;
        NSCAssert(!u.automaticallyChecksForUpdates && !u.automaticallyDownloadsUpdates, @"defaults");
        [self toggleChecks:nil];
        [self toggleDownloads:nil];
        NSCAssert(u.automaticallyChecksForUpdates && u.automaticallyDownloadsUpdates, @"opt in");
        [self toggleChecks:nil];
        NSCAssert(!u.automaticallyChecksForUpdates && !u.automaticallyDownloadsUpdates, @"opt out");
        FolioChooseLanguage(@"ru");
        [NSUserDefaults.standardUserDefaults synchronize];
        fprintf(stderr,"GUARDS OK\n");
        exit(0);
    }
    self.testUpdater = [[SPUUpdater alloc] initWithHostBundle:app applicationBundle:app
                                                 userDriver:(id<SPUUserDriver>)self delegate:self];
    NSError *error = nil;
    if (![self.testUpdater startUpdater:&error]) { NSLog(@"start %@",error); exit(1); }
    dispatch_async(dispatch_get_main_queue(), ^{ [self.testUpdater checkForUpdates]; });
}
- (void)showUpdatePermissionRequest:(SPUUpdatePermissionRequest *)request reply:(void (^)(SUUpdatePermissionResponse *))reply { exit(8); }
- (void)showUserInitiatedUpdateCheckWithCancellation:(void (^)(void))cancel {}
- (void)showUpdateFoundWithAppcastItem:(SUAppcastItem *)item state:(SPUUserUpdateState *)state reply:(void (^)(SPUUserUpdateChoice))reply {
    fprintf(stderr,"FOUND %s\n",item.versionString.UTF8String);
    reply(SPUUserUpdateChoiceInstall);
}
- (void)showUpdateReleaseNotesWithDownloadData:(SPUDownloadData *)data {}
- (void)showUpdateReleaseNotesFailedToDownloadWithError:(NSError *)error {}
- (void)showUpdateNotFoundWithError:(NSError *)error acknowledgement:(void (^)(void))ack {
    NSLog(@"NO_UPDATE %@",error); ack(); exit(3);
}
- (void)showUpdaterError:(NSError *)error acknowledgement:(void (^)(void))ack {
    NSLog(@"REJECT %@",error); ack(); exit(4);
}
- (void)showDownloadInitiatedWithCancellation:(void (^)(void))cancel { fprintf(stderr,"DOWNLOAD\n"); }
- (void)showDownloadDidReceiveExpectedContentLength:(uint64_t)length {}
- (void)showDownloadDidReceiveDataOfLength:(uint64_t)length {}
- (void)showDownloadDidStartExtractingUpdate { fprintf(stderr,"EXTRACT\n"); }
- (void)showExtractionReceivedProgress:(double)progress {}
- (void)showReadyToInstallAndRelaunch:(void (^)(SPUUserUpdateChoice))reply {
    fprintf(stderr,"READY\n"); reply(SPUUserUpdateChoiceInstall);
}
- (void)showInstallingUpdateWithApplicationTerminated:(BOOL)terminated retryTerminatingApplication:(void (^)(void))retry {
    fprintf(stderr,"INSTALL\n");
}
- (void)showUpdateInstalledAndRelaunched:(BOOL)relaunched acknowledgement:(void (^)(void))ack { ack(); }
- (void)dismissUpdateInstallation {}
- (void)showUpdateInFocus {}
