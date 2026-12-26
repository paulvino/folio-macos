// Compiled into a separate test-only CLI. It never uses the production network.
static NSData*fixtureTransport(NSURL*u,NSString**format,NSInteger*http,NSString**why,BOOL*blocked,BOOL*transient,NSTimeInterval*retryAfter,FolioWave*wave){
 static NSMutableDictionary*counts;static NSObject*lock;static dispatch_once_t once;dispatch_once(&once,^{counts=[NSMutableDictionary dictionary];lock=[NSObject new];});
 NSString*name=u.lastPathComponent,*origin=u.host.lowercaseString;NSUInteger count=0;
 if(![origin hasSuffix:@".invalid"]){*blocked=YES;*why=@"fixture policy";return nil;}
 @synchronized(lock){count=[counts[name]unsignedIntegerValue]+1;counts[name]=@(count);}
 NSTimeInterval deadline=MIN(wave.deadline,monotonic()+2);NSString*media=@"media.invalid";
 if(![wave acquireHost:origin until:deadline])return nil;
 @synchronized(lock){printf("start %s %lu %s\n",name.UTF8String,(unsigned long)count,origin.UTF8String);fflush(stdout);}
 [wave pauseFor:.06];
 @synchronized(lock){printf("stop %s %lu %s\n",name.UTF8String,(unsigned long)count,origin.UTF8String);fflush(stdout);}
 [wave releaseHost:origin];
 if(![wave acquireHost:media until:deadline])return nil;
 @try{
  @synchronized(lock){printf("start %s %lu %s\n",name.UTF8String,(unsigned long)count,media.UTF8String);fflush(stdout);}
  if(![wave pauseFor:[name isEqual:@"late"]?.21:.07])return nil;
  if([name isEqual:@"blocked"]){*blocked=YES;*why=@"policy";return nil;}
  if([name isEqual:@"denied"]){*http=403;return nil;}
  if([name isEqual:@"missing"]){*http=404;return nil;}
  if([name isEqual:@"flaky"]&&count==1){*transient=YES;*why=@"timeout";return nil;}
  if([name isEqual:@"manual"]&&count<=5){*transient=YES;*why=@"timeout";return nil;}
  if([name isEqual:@"throttle"]&&count==1){*http=429;*retryAfter=.6;return nil;}
  if([name isEqual:@"bad-raster"]){*why=@"invalid raster";*http=200;return nil;}
  *http=200;*format=@"png";return placeholder();
 }@finally{
  @synchronized(lock){printf("stop %s %lu %s\n",name.UTF8String,(unsigned long)count,media.UTF8String);fflush(stdout);}
  [wave releaseHost:media];
 }
}
