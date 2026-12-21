#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <IOKit/pwr_mgt/IOPMLibDefs.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#include <sqlite3.h>
#include <libproc.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/proc.h>
#include <sys/wait.h>
#include <signal.h>
#include <poll.h>
#include <spawn.h>
#include <unistd.h>
#include <errno.h>
#include <time.h>
extern char **environ;
static NSString *base,*executable;
static BOOL managed=NO;
// One fixed frame per reader heartbeat, small enough for an atomic pipe write.
typedef struct {
    int count, codex, claude, percent, thermal;
    BOOL ac, closed, external;
    char reason[96];
} Snapshot;
static volatile sig_atomic_t stopping;
static void endSignal(int sig) {stopping=1;}
static NSString *path(NSString *leaf) {return [base stringByAppendingPathComponent:leaf];}
static void record(NSString *line) {
    NSString *row=[NSString stringWithFormat:@"%@  %@\n", [NSDate date],line];
    int fd=open(path(@"activity.log").fileSystemRepresentation,O_WRONLY|O_APPEND|O_CREAT|O_NOFOLLOW,0600);
    if(fd>=0) {const char *s=row.UTF8String; (void)write(fd,s,strlen(s)); close(fd);}
}
static NSDictionary *settings(void) {
    return [NSDictionary dictionaryWithContentsOfURL:[NSURL fileURLWithPath:path(@"settings.plist")] error:nil];
}
static BOOL lidClosed(void){
    io_service_t service=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("IOPMrootDomain"));
    if(!service) return NO;
    NSNumber *v=CFBridgingRelease(IORegistryEntryCreateCFProperty(service,CFSTR("AppleClamshellState"),kCFAllocatorDefault,0));
    IOObjectRelease(service);
    return v.boolValue;
}
static BOOL externalScreen(void) {
    CGDirectDisplayID displays[32]; uint32_t n=0;
    if(CGGetOnlineDisplayList(32,displays,&n)!=kCGErrorSuccess)return YES;
    for(uint32_t i=0;i<n;i++) if(!CGDisplayIsBuiltin(displays[i]))return YES;
    return NO;
}
static kern_return_t setLid(BOOL enabled) {
    io_connect_t c=IOPMFindPowerManagement(kIOMainPortDefault);
    if(!c)return kIOReturnNoDevice;
    uint64_t in=enabled?1:0;
    kern_return_t r=IOConnectCallScalarMethod(c,kPMSetClamshellSleepState,&in,1,NULL,NULL);
    IOServiceClose(c);
    return r;
}
typedef struct {int percent; BOOL ac; NSInteger thermal;} Power;
static Power power(void) {
    Power p={-1,NO,NSProcessInfo.processInfo.thermalState};
    CFTypeRef info=IOPSCopyPowerSourcesInfo();
    if (!info) return p;
    NSArray *sources=CFBridgingRelease(IOPSCopyPowerSourcesList(info));
    for(id handle in sources){
        NSDictionary *d=(__bridge NSDictionary *)IOPSGetPowerSourceDescription(info,(__bridge CFTypeRef)handle);
        if(![d[(__bridge NSString *)CFSTR(kIOPSTypeKey)] isEqualToString:@kIOPSInternalBatteryType])continue;
        int max=[d[@kIOPSMaxCapacityKey] intValue];
        if(max>0)p.percent=[d[@kIOPSCurrentCapacityKey] intValue]*100/max;
        p.ac=[d[@kIOPSPowerSourceStateKey] isEqualToString:@kIOPSACPowerValue]; break;
    }
    CFRelease(info); return p;
}
// Count only the latest running turns with a recently updated, still-open local session.
// Neither database is opened for writing. Never select or log message contents.
static BOOL heldByCodex(const char *file, long long start){
    struct stat session;
    if(stat(file,&session)!=0 || !S_ISREG(session.st_mode) || session.st_uid!=getuid())return NO;
    int bytes=proc_listpids(PROC_UID_ONLY,getuid(),NULL,0);
    if(bytes<=0)return NO;
    NSMutableData *list=[NSMutableData dataWithLength:bytes+4096];
    pid_t *pids=list.mutableBytes;
    int n=proc_listpids(PROC_UID_ONLY,getuid(),pids,(int)list.length);
    for(int i=0;i<n/(int)sizeof(pid_t);i++){
        char name[128]={0}; struct proc_bsdinfo b={0};
        if(pids[i]<=0 || proc_name(pids[i],name,sizeof(name))<=0 || strcasecmp(name,"codex") ||
           proc_pidinfo(pids[i],PROC_PIDTBSDINFO,0,&b,sizeof(b))!=sizeof(b) ||
           b.pbi_uid!=getuid() || (long long)b.pbi_start_tvsec>start)continue;
        int cap=proc_pidinfo(pids[i],PROC_PIDLISTFDS,0,NULL,0);
        if(cap<=0)continue;
        NSMutableData *filelist=[NSMutableData dataWithLength:cap+1024];
        struct proc_fdinfo *fds=filelist.mutableBytes;
        int len=proc_pidinfo(pids[i],PROC_PIDLISTFDS,0,fds,(int)filelist.length);
        for(int j=0;j<len/(int)sizeof(*fds);j++) {
            struct vnode_fdinfo info={0};
            if(fds[j].proc_fdtype==PROX_FDTYPE_VNODE &&
               proc_pidfdinfo(pids[i],fds[j].proc_fd,PROC_PIDFDVNODEINFO,&info,sizeof(info))==sizeof(info)
               && info.pvi.vi_stat.vst_ino==session.st_ino && info.pvi.vi_stat.vst_dev==session.st_dev)return YES;
        }
    }
    return NO;
}
static int activeCount(int minutes, int seconds){
    NSString *home=[NSHomeDirectory() stringByAppendingPathComponent:@".codex"];
    NSString *sessions=[home stringByAppendingString:@"/sessions/"];
    sqlite3 *db=NULL; sqlite3_stmt *q=NULL;
    int result=-1;
    if(sqlite3_open_v2([home stringByAppendingString:@"/state_5.sqlite"].fileSystemRepresentation,&db,SQLITE_OPEN_READONLY|SQLITE_OPEN_URI,NULL)!=SQLITE_OK)goto finish;
    sqlite3_busy_timeout(db,seconds*1000);
    if(sqlite3_exec(db,"PRAGMA query_only=ON; PRAGMA trusted_schema=OFF;",NULL,NULL,NULL)!=SQLITE_OK)goto finish;
    if(sqlite3_prepare_v2(db,"ATTACH DATABASE ? AS history",-1,&q,NULL)!=SQLITE_OK)goto finish;
    sqlite3_bind_text(q,1,[[NSString stringWithFormat:@"file:%@/thread_history_1.sqlite?mode=ro",home] UTF8String],-1,SQLITE_TRANSIENT);
    if(sqlite3_step(q)!=SQLITE_DONE)goto finish;
    sqlite3_finalize(q);q=NULL;
    if(sqlite3_prepare_v2(db,
       "SELECT s.rollout_path,t.started_at FROM threads s JOIN history.thread_turns t ON t.thread_id=s.id "
       "AND t.rollout_ordinal=(SELECT max(rollout_ordinal) FROM history.thread_turns WHERE thread_id=s.id) "
       "WHERE s.archived IS NOT 1 AND s.updated_at_ms>=? AND t.status='inProgress' AND t.completed_at IS NULL "
       "ORDER BY s.updated_at_ms DESC",-1,&q,NULL)!=SQLITE_OK)goto finish;
    sqlite3_bind_int64(q,1,((long long)time(NULL)-60LL*minutes)*1000);
    result=0;
    for(;;){
        int rc=sqlite3_step(q);
        if(rc==SQLITE_DONE)break;
        if(rc!=SQLITE_ROW){result=-1;break;}
        const char *f=(const char *)sqlite3_column_text(q,0);
        if(f && !strncmp(f,sessions.fileSystemRepresentation,strlen(sessions.fileSystemRepresentation)) &&
           heldByCodex(f,sqlite3_column_int64(q,1)))result++;
    }
finish:
    if(q)sqlite3_finalize(q);
    if(db)sqlite3_close(db);
    return result;
}
// Desktop's local Code sessions (including scheduled runs) and the native CLI
// publish one metadata file per worker. The desktop app and its idle workers
// can be open for days. Only the exact live, busy process may request a hold.
static BOOL claudeWorker(NSDictionary *entry, int pid) {
    struct proc_bsdinfo proc={0};
    if(proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&proc,sizeof(proc))!=sizeof(proc) ||
       proc.pbi_uid!=getuid() || proc.pbi_status==SZOMB)return NO;
    char pathBuffer[PROC_PIDPATHINFO_MAXSIZE]={0};
    if(proc_pidpath(pid,pathBuffer,sizeof(pathBuffer))<=0)return NO;
    NSString *binary=[NSString stringWithUTF8String:pathBuffer];
    NSString *leaf=binary.lastPathComponent;
    if(!([leaf isEqualToString:@"claude"] || [leaf isEqualToString:@"claude.exe"] ||
         ([binary containsString:@"/claude/versions/"] && [leaf rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet].location==0)))return NO;
    // Guard against stale records and a reused PID. Claude writes its process
    // start in the C locale (normally UTC). Older versions supply a Unix time.
    time_t start=(time_t)proc.pbi_start_tvsec;
    NSString *stamp=entry[@"procStart"];
    NSNumber *ms=entry[@"startedAt"];
    if([ms isKindOfClass:NSNumber.class] && ms.longLongValue/1000<start)return NO;
    if([stamp isKindOfClass:NSString.class] && stamp.length){
        struct tm utc={0},local={0};
        gmtime_r(&start,&utc); localtime_r(&start,&local);
        for(int i=0;i<2;i++){
            char date[64];
            strftime(date,sizeof(date),"%a %b %e %H:%M:%S %Y",i==0?&utc:&local);
            NSString *expected=[NSString stringWithUTF8String:date];
            if([[expected stringByReplacingOccurrencesOfString:@"  " withString:@" "]
                isEqualToString:[stamp stringByReplacingOccurrencesOfString:@"  " withString:@" "]])return YES;
        }
        return NO;
    }
    return [ms isKindOfClass:NSNumber.class] && ms.longLongValue/1000>=start;
}
static BOOL recentSessionActivity(NSString *root,NSString *session,time_t cutoff) {
    // A long-running task can remain "busy" without rewriting its status.
    // Only check modification times, never open the conversation files.
    if(![session isKindOfClass:NSString.class] || ![[NSUUID alloc] initWithUUIDString:session])return NO;
    NSString *projects=[root stringByAppendingPathComponent:@"projects"];
    NSString *filename=[session stringByAppendingPathExtension:@"jsonl"];
    for(NSString *folder in [NSFileManager.defaultManager contentsOfDirectoryAtPath:projects error:nil]){
        NSString *file=[[projects stringByAppendingPathComponent:folder] stringByAppendingPathComponent:filename];
        struct stat info;
        if(lstat(file.fileSystemRepresentation,&info)==0 && S_ISREG(info.st_mode) &&
           info.st_uid==getuid() && info.st_mtime>=cutoff)return YES;
    }
    return NO;
}
static int activeClaude(int minutes) {
    NSString *root=[NSHomeDirectory() stringByAppendingPathComponent:@".claude"];
    NSString *dir=[root stringByAppendingPathComponent:@"sessions"];
    NSError *error=nil;
    NSArray *entries=[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:&error];
    if(!entries)return error.code==NSFileReadNoSuchFileError ? 0 : -1;
    time_t cutoff=time(NULL)-minutes*60LL;
    int count=0;
    for(NSString *filename in entries) @autoreleasepool {
        int pid=filename.intValue;
        if(pid<=0 || ![filename isEqualToString:[NSString stringWithFormat:@"%d.json",pid]])continue;
        NSString *file=[dir stringByAppendingPathComponent:filename];
        struct stat info;
        if(lstat(file.fileSystemRepresentation,&info)!=0 || !S_ISREG(info.st_mode) || info.st_uid!=getuid())continue;
        NSData *data=[NSData dataWithContentsOfFile:file];
        if(!data.length)continue;
        NSDictionary *entry=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if(![entry isKindOfClass:NSDictionary.class] || ![entry[@"pid"] isEqual:@(pid)] ||
           ![entry[@"status"] isEqual:@"busy"] || !claudeWorker(entry,pid))continue;
        NSNumber *updated=entry[@"updatedAt"];
        time_t last=[updated isKindOfClass:NSNumber.class] ? updated.longLongValue/1000 : info.st_mtime;
        if(last>=cutoff || recentSessionActivity(root,entry[@"sessionId"],cutoff))count++;
    }
    return count;
}
static BOOL follows(NSDictionary *cfg,NSString *key) {
    // Migrate 1.0 preferences without overwriting any existing setting.
    return cfg[key]==nil || [cfg[key] boolValue];
}
static int combinedCount(int codex,int claude) {
    int total=MAX(0,codex)+MAX(0,claude);
    if(!total && (codex<0 || claude<0))return -1;
    return total;
}
static NSString *decision(NSDictionary *cfg,Power p,int tasks,BOOL external){
    if(![cfg[@"Enabled"] boolValue])return @"paused";
    if(!follows(cfg,@"MonitorCodex") && !follows(cfg,@"MonitorClaude"))return @"no apps selected";
    if(p.percent<0 || p.percent>100)return @"battery unavailable";
    if(!p.ac && p.percent<=[cfg[@"BatteryReservePercent"] intValue])return @"battery reserve";
    if(p.thermal>=[cfg[@"ThermalLimit"] integerValue])return @"thermal limit";
    if(p.ac && external)return @"external display on power";
    if(tasks<0)return @"task status unavailable";
    if(tasks==0)return @"no active tasks";
    return nil;
}
static void displayOff(void){
    NSTask *t=[NSTask new];t.executableURL=[NSURL fileURLWithPath:@"/usr/bin/pmset"];t.arguments=@[@"displaysleepnow"];
    if(![t launchAndReturnError:nil])record(@"Could not request display sleep");
}
static BOOL valid(NSDictionary *cfg) {
    for(NSString *key in @[@"Enabled",@"BatteryReservePercent",@"InactivityMinutes",@"ThermalLimit",@"CheckSeconds",@"WatchdogSeconds"])
        if(![cfg[key] isKindOfClass:NSNumber.class])return NO;
    for(NSString *key in @[@"MonitorCodex",@"MonitorClaude"])
        if(cfg[key] && ![cfg[key] isKindOfClass:NSNumber.class])return NO;
    int reserve=[cfg[@"BatteryReservePercent"] intValue], age=[cfg[@"InactivityMinutes"] intValue];
    int thermal=[cfg[@"ThermalLimit"] intValue], tick=[cfg[@"CheckSeconds"] intValue], guard=[cfg[@"WatchdogSeconds"] intValue];
    return cfg[@"BatteryReservePercent"] && reserve>0 && reserve<=100 && age>0 && thermal>0 && thermal<=2 &&
           tick>0 && tick<=10 && guard>tick && guard<=60;
}
static int watchTasks(BOOL once) {
    NSString *previous=nil;
    [NSNotificationCenter.defaultCenter addObserverForName:NSProcessInfoThermalStateDidChangeNotification
        object:nil queue:nil usingBlock:^(NSNotification *n){(void)NSProcessInfo.processInfo.thermalState;}];
    double closedSince=0,uptime=0;
    int checks=0;
    while(!stopping) @autoreleasepool {
        NSDictionary *cfg=settings(); BOOL ok=valid(cfg); Power p=power(); BOOL ext=externalScreen();
        BOOL monitor=ok && [cfg[@"Enabled"] boolValue];
        int minutes=ok?[cfg[@"InactivityMinutes"] intValue]:0;
        int codex=monitor && follows(cfg,@"MonitorCodex") ? activeCount(minutes,[cfg[@"CheckSeconds"] intValue]) : 0;
        int claude=monitor && follows(cfg,@"MonitorClaude") ? activeClaude(minutes) : 0;
        int count=combinedCount(codex,claude);
        NSString *why=ok?decision(cfg,p,count,ext):@"invalid settings";
        BOOL closed=lidClosed();
        if(!once && closed && !why){
            if(!closedSince){closedSince=NSDate.date.timeIntervalSince1970;uptime=NSProcessInfo.processInfo.systemUptime;}
            checks++;
        } else if(closedSince) {
            record([NSString stringWithFormat:@"Lid interval %.1fs elapsed, %.1fs awake, %d active checks",
                   NSDate.date.timeIntervalSince1970-closedSince,NSProcessInfo.processInfo.systemUptime-uptime,checks]);
            closedSince=0;checks=0;
        }
        NSString *state=[NSString stringWithFormat:@"%@ | %d task(s) | Codex %d | Claude %d | lid %@ | %@",
            why?:@"requesting lid override",count,codex,claude,closed?@"closed":@"open",p.ac?@"AC":@"battery"];
        NSString *detail=[NSString stringWithFormat:@"%@ %d%% | thermal %ld",state,p.percent,(long)p.thermal];
        if(once) {puts(detail.UTF8String);return count<0?1:0;}
        if(![state isEqual:previous]){record(detail);previous=state;}
        Snapshot stateFrame={.count=count,.codex=codex,.claude=claude,.percent=p.percent,.thermal=(int)p.thermal,.ac=p.ac,.closed=closed,.external=ext};
        strlcpy(stateFrame.reason,why.UTF8String?:"",sizeof(stateFrame.reason));
        if(write(STDOUT_FILENO,&stateFrame,sizeof(stateFrame))!=sizeof(stateFrame))return 1;
        sleep(ok?[cfg[@"CheckSeconds"] intValue]:2);
    }
    return 0;
}
static IOPMAssertionID idle=0;
static BOOL held=NO, dark=NO;
static BOOL releaseHold(void) {
    if(idle){IOPMAssertionRelease(idle);idle=0;}
    if(!held)return YES;
    kern_return_t r=setLid(NO);
    if(r!=KERN_SUCCESS){record([NSString stringWithFormat:@"Release failed 0x%x, retrying",r]);return NO;}
    held=NO;dark=NO;
    unlink(path(@"armed").fileSystemRepresentation);
    record(@"Released lid override and idle assertion");
    return YES;
}
static BOOL requestHold(BOOL turnOffDisplay) {
    if(!idle && IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep,kIOPMAssertionLevelOn,
       CFSTR("Stay On: local AI task in progress"),&idle)!=kIOReturnSuccess){record(@"Idle assertion unavailable");return NO;}
    BOOL first=!held;
    if(first){
        if(![@"active\n" writeToFile:path(@"armed") atomically:YES encoding:NSUTF8StringEncoding error:nil])return NO;
        held=YES;
    }
    kern_return_t r=setLid(YES);
    if(r!=KERN_SUCCESS){record([NSString stringWithFormat:@"Lid override failed 0x%x",r]);return NO;}
    if(first)record(@"Lid override and idle assertion accepted");
    if(turnOffDisplay && !dark && lidClosed() && !externalScreen())displayOff();
    dark=turnOffDisplay;
    return YES;
}
// A separate reader sends renewable requests. Loss of the reader or heartbeat releases the hold.
// A disconnect from the menu app also releases the hold. On restart the saved marker
// is cleared before new work begins. Only the supervisor touches the lid control.
static int serve(void) {
    pid_t parent=getppid();
    if(managed && parent<=1)return 1;
    int lock=open(path(@"supervisor.lock").fileSystemRepresentation,O_RDWR|O_CREAT|O_CLOEXEC|O_NOFOLLOW,0600);
    if(lock<0||flock(lock,LOCK_EX|LOCK_NB)!=0)return 73;
    held=[NSFileManager.defaultManager fileExistsAtPath:path(@"armed")];
    if(held && !releaseHold())return 1;
    int fds[2]; if(pipe(fds))return 1;
    posix_spawn_file_actions_t actions; posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_adddup2(&actions,fds[1],STDOUT_FILENO);
    posix_spawn_file_actions_addclose(&actions,fds[0]);posix_spawn_file_actions_addclose(&actions,fds[1]);
    const char *prog=executable.fileSystemRepresentation;
    char *args[]={(char *)prog,managed?"--read-app":"--reader",NULL}; pid_t child;
    int err=posix_spawn(&child,prog,&actions,NULL,args,environ);posix_spawn_file_actions_destroy(&actions);close(fds[1]);
    if(err)return 1;
    record(@"Supervisor started");
    struct pollfd fd[2]={{.fd=fds[0],.events=POLLIN},{.fd=STDIN_FILENO,.events=POLLIN}};
    signal(SIGPIPE,SIG_IGN);
    while(!stopping) @autoreleasepool{
        NSDictionary *cfg=settings();
        int seconds=valid(cfg)?[cfg[@"WatchdogSeconds"] intValue]:15;
        int n=poll(fd,managed?2:1,1000*seconds);
        if(stopping)break;
        if(n<0 && errno==EINTR)continue;
        if(n<=0){record(@"Reader timeout"); break;}
        if(managed && (getppid()!=parent || fd[1].revents))break;
        Snapshot frame;
        if(read(fds[0],&frame,sizeof(frame))!=sizeof(frame))break;
        cfg=settings();
        NSString *reason=[NSString stringWithUTF8String:frame.reason]?:@"task status unavailable";
        if(!valid(cfg))reason=@"invalid settings";
        else if(![cfg[@"Enabled"] boolValue])reason=@"paused";
        if(!reason.length){
            if(!requestHold(frame.closed && !frame.external))break;
        } else if(!releaseHold())break;
        if(managed) {
            NSDictionary *status=@{@"active":@(held),@"reason":reason,@"tasks":@(frame.count),
                @"codex":@(frame.codex),@"claude":@(frame.claude),
                @"percent":@(frame.percent),@"ac":@(frame.ac),@"thermal":@(frame.thermal),@"closed":@(frame.closed)};
            NSMutableData *row=[[NSJSONSerialization dataWithJSONObject:status options:0 error:nil] mutableCopy];
            if(!row)break;
            [row appendBytes:"\n" length:1];
            if(write(STDOUT_FILENO,row.bytes,row.length)!=(ssize_t)row.length)break;
        }
    }
    close(fds[0]);
    kill(child,SIGTERM);
    if(!releaseHold())return 1;
    record(@"Supervisor stopped");
    return stopping?0:1;
}
static int tests(void) {
    NSDictionary *cfg=settings();
    if(!valid(cfg))return 2;
    Power p={80,NO,NSProcessInfoThermalStateNominal};
    NSCAssert(decision(cfg,p,1,NO)==nil,@"battery");
    NSCAssert(decision(cfg,p,0,NO)!=nil,@"idle");
    NSCAssert(decision(cfg,p,-1,NO)!=nil,@"error");
    p.percent=[cfg[@"BatteryReservePercent"] intValue];
    NSCAssert(decision(cfg,p,2,NO)!=nil,@"battery reserve");
    p.ac=YES;
    NSCAssert(decision(cfg,p,2,NO)==nil,@"on AC");
    NSCAssert(decision(cfg,p,2,YES)!=nil,@"docked");
    p.thermal=NSProcessInfoThermalStateSerious;
    NSCAssert(decision(cfg,p,1,NO)!=nil,@"thermal");
    p.thermal=NSProcessInfoThermalStateNominal;
    NSCAssert(decision(@{@"Enabled":@NO},p,1,NO)!=nil,@"paused");
    NSCAssert(combinedCount(2,3)==5,@"mixed");
    NSCAssert(combinedCount(-1,2)==2,@"Claude only when Codex data unavailable");
    NSCAssert(combinedCount(1,-1)==1,@"Codex only when Claude data unavailable");
    NSCAssert(combinedCount(0,0)==0,@"both idle");
    NSCAssert(combinedCount(0,-1)==-1,@"failed check");
    NSCAssert(follows(@{},@"MonitorClaude") && follows(@{},@"MonitorCodex"),@"migrated defaults");
    NSCAssert(!follows(@{@"MonitorClaude":@NO},@"MonitorClaude"),@"opt out");
    puts("15 policy checks passed");return 0;
}
int main(int argc,char **argv) {
    @autoreleasepool {
        executable=[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[0]]].URLByResolvingSymlinksInPath.path;
        managed=argc==2 && (!strcmp(argv[1],"--app")||!strcmp(argv[1],"--read-app")||!strcmp(argv[1],"--status"));
        base=managed ? [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Stay On"] :
             executable.stringByDeletingLastPathComponent;
        umask(0077);
        struct sigaction sa={0}; sa.sa_handler=endSignal; sigemptyset(&sa.sa_mask);
        sigaction(SIGTERM,&sa,NULL);sigaction(SIGINT,&sa,NULL);sigaction(SIGHUP,&sa,NULL);
        if(argc==2 && (!strcmp(argv[1],"--serve")||!strcmp(argv[1],"--app")))return serve();
        if(argc==2 && (!strcmp(argv[1],"--reader")||!strcmp(argv[1],"--read-app")))return watchTasks(NO);
        if(argc==2 && !strcmp(argv[1],"--test"))return tests();
        return watchTasks(YES);
    }
}
