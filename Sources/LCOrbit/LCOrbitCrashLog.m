#import "LCOrbitCrashLog.h"
#import "LCOrbitHost.h"
#import "LCOrbitLog.h"
#import <execinfo.h>
#import <signal.h>
#import <fcntl.h>
#import <unistd.h>
#import <string.h>
#import <time.h>

#ifndef LCSTRENGTHEN_VERSION
#define LCSTRENGTHEN_VERSION "3.5"
#endif

static char CrashPath[1024];
static char PendingPath[1024];
static char CrumbPath[1024];
static NSUncaughtExceptionHandler *PreviousHandler;
static volatile sig_atomic_t InCrash;

static NSString *LogDir(void) {
    NSString *group=[LCOrbitHost appGroupPath];
    NSString *base=group.length?[group stringByAppendingPathComponent:@"LiveContainer/LC-SanHeYi"]
        :[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES).firstObject
          stringByAppendingPathComponent:@"LC-SanHeYi"];
    NSString *dir=[base stringByAppendingPathComponent:@"logs"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}
static NSString *CrashFile(void){ return [LogDir() stringByAppendingPathComponent:@"crash.log"]; }
static NSString *PendingFile(void){ return [LogDir() stringByAppendingPathComponent:@"crash-pending"]; }
static NSString *CrumbFile(void){ return [LogDir() stringByAppendingPathComponent:@"breadcrumbs.log"]; }

static void AppendText(NSString *path, NSString *text) {
    NSFileHandle *h=[NSFileHandle fileHandleForWritingAtPath:path];
    if(!h){ [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]; return; }
    [h seekToEndOfFile]; [h writeData:[text dataUsingEncoding:NSUTF8StringEncoding]]; [h closeFile];
    // 上限约 256KB，超了截尾保留最近
    NSDictionary *attrs=[NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    if(attrs.fileSize>262144){
        NSData *d=[NSData dataWithContentsOfFile:path];
        if(d.length>131072) [[d subdataWithRange:NSMakeRange(d.length-131072,131072)] writeToFile:path atomically:YES];
    }
}
static NSString *Now(void){
    NSDateFormatter *f=[NSDateFormatter new]; f.dateFormat=@"yyyy-MM-dd HH:mm:ss";
    return [f stringFromDate:NSDate.date];
}
static NSString *Crumbs(void){
    NSString *s=[NSString stringWithContentsOfFile:CrumbFile() encoding:NSUTF8StringEncoding error:nil];
    if(s.length>4096) s=[s substringFromIndex:s.length-4096];
    return s?:@"(无)";
}

static void ExceptionHandler(NSException *e){
    @try{
        NSString *rec=[NSString stringWithFormat:@"\n==== 闪退 %@ · LC-SanHeYi v%s ====\n异常: %@\n原因: %@\n调用栈:\n%@\n崩前步骤:\n%@\n",
            Now(),LCSTRENGTHEN_VERSION,e.name,e.reason,
            [e.callStackSymbols componentsJoinedByString:@"\n"],Crumbs()];
        AppendText(CrashFile(),rec);
        [NSData.data writeToFile:PendingFile() atomically:YES];
    }@catch(NSException *x){}
    if(PreviousHandler) PreviousHandler(e);
}

static void SignalHandler(int sig){
    if(InCrash) _exit(128+sig);
    InCrash=1;
    int fd=open(CrashPath,O_CREAT|O_WRONLY|O_APPEND,0600);
    if(fd>=0){
        char buf[256];
        time_t t=time(NULL); struct tm tmv; localtime_r(&t,&tmv);
        int n=snprintf(buf,sizeof buf,"\n==== 闪退 %04d-%02d-%02d %02d:%02d:%02d · LC-SanHeYi v%s ====\n信号: %d (%s)\n调用栈:\n",
            tmv.tm_year+1900,tmv.tm_mon+1,tmv.tm_mday,tmv.tm_hour,tmv.tm_min,tmv.tm_sec,
            LCSTRENGTHEN_VERSION,sig,strsignal(sig));
        write(fd,buf,n);
        void *frames[64]; int count=backtrace(frames,64);
        backtrace_symbols_fd(frames,count,fd);
        const char *tail="\n崩前步骤见 breadcrumbs.log\n";
        write(fd,tail,strlen(tail));
        close(fd);
    }
    int pf=open(PendingPath,O_CREAT|O_WRONLY|O_TRUNC,0600);
    if(pf>=0) close(pf);
    signal(sig,SIG_DFL);
    raise(sig);
}

@interface LCOrbitLogViewerVC : UIViewController
@end
@implementation LCOrbitLogViewerVC { UITextView *_text; }
- (NSString *)logText {
    NSMutableString *s=[NSMutableString string];
    NSString *crash=[NSString stringWithContentsOfFile:CrashFile() encoding:NSUTF8StringEncoding error:nil];
    [s appendFormat:@"【闪退日志】\n%@\n\n【崩前步骤】\n%@\n",crash.length?crash:@"(暂无闪退记录)",Crumbs()];
    NSString *runtime=[LCOrbitLog pathForKind:@"runtime"];
    NSString *rt=runtime?[NSString stringWithContentsOfFile:runtime encoding:NSUTF8StringEncoding error:nil]:nil;
    if(rt.length>16384) rt=[rt substringFromIndex:rt.length-16384];
    [s appendFormat:@"\n【运行日志(尾部)】\n%@",rt.length?rt:@"(无)"];
    return s;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title=@"日志";
    self.view.backgroundColor=UIColor.systemBackgroundColor;
    _text=[[UITextView alloc] initWithFrame:self.view.bounds];
    _text.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    _text.editable=NO; _text.font=[UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    _text.text=[self logText];
    [self.view addSubview:_text];
    UIBarButtonItem *copy=[[UIBarButtonItem alloc] initWithTitle:@"复制" style:UIBarButtonItemStylePlain target:self action:@selector(copyLog)];
    UIBarButtonItem *share=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction target:self action:@selector(shareLog)];
    UIBarButtonItem *clear=[[UIBarButtonItem alloc] initWithTitle:@"清空" style:UIBarButtonItemStylePlain target:self action:@selector(clearLog)];
    clear.tintColor=UIColor.systemRedColor;
    self.navigationItem.rightBarButtonItems=@[copy,share,clear];
    if(self.navigationController.viewControllers.firstObject==self)
        self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(close)];
}
- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)copyLog { UIPasteboard.generalPasteboard.string=_text.text; }
- (void)shareLog {
    UIActivityViewController *vc=[[UIActivityViewController alloc] initWithActivityItems:@[_text.text] applicationActivities:nil];
    vc.popoverPresentationController.barButtonItem=self.navigationItem.rightBarButtonItems[1];
    [self presentViewController:vc animated:YES completion:nil];
}
- (void)clearLog {
    UIAlertController *a=[UIAlertController alertControllerWithTitle:@"清空日志？" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weak=self;
    [a addAction:[UIAlertAction actionWithTitle:@"清空" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x){
        for(NSString *p in @[CrashFile(),PendingFile(),CrumbFile()])
            [NSFileManager.defaultManager removeItemAtPath:p error:nil];
        __strong typeof(self) strong=weak;
        if(strong) strong->_text.text=[strong logText];
    }]];
    [self presentViewController:a animated:YES completion:nil];
}
@end

@implementation LCOrbitCrashLog
+ (void)installIfHost {
    static dispatch_once_t once;
    dispatch_once(&once,^{
        @try{
            if(![LCOrbitHost isHostUI]) return;
            strlcpy(CrashPath,CrashFile().fileSystemRepresentation,sizeof CrashPath);
            strlcpy(PendingPath,PendingFile().fileSystemRepresentation,sizeof PendingPath);
            strlcpy(CrumbPath,CrumbFile().fileSystemRepresentation,sizeof CrumbPath);
            PreviousHandler=NSGetUncaughtExceptionHandler();
            NSSetUncaughtExceptionHandler(ExceptionHandler);
            for(int sig=SIGABRT;;){
                signal(sig,SignalHandler);
                if(sig==SIGABRT) sig=SIGSEGV; else if(sig==SIGSEGV) sig=SIGBUS;
                else if(sig==SIGBUS) sig=SIGILL; else if(sig==SIGILL) sig=SIGFPE;
                else if(sig==SIGFPE) sig=SIGTRAP; else break;
            }
            [self breadcrumb:@"插件装载"];
        }@catch(NSException *e){}
    });
}
+ (void)breadcrumb:(NSString *)step {
    @try{
        if(!CrumbPath[0]) return;
        AppendText(CrumbFile(),[NSString stringWithFormat:@"%@ %@\n",Now(),step]);
    }@catch(NSException *e){}
}
+ (BOOL)hasPendingCrash {
    return [NSFileManager.defaultManager fileExistsAtPath:PendingFile()];
}
+ (void)presentViewerFrom:(UIViewController *)presenter {
    LCOrbitLogViewerVC *vc=[LCOrbitLogViewerVC new];
    if(presenter.navigationController) [presenter.navigationController pushViewController:vc animated:YES];
    else [presenter presentViewController:[[UINavigationController alloc] initWithRootViewController:vc] animated:YES completion:nil];
}
+ (void)checkPendingCrashAndPrompt {
    static BOOL shown; if(shown) return;
    if(![self hasPendingCrash]) return;
    shown=YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        UIWindow *win=nil;
        for(UIWindowScene *sc in UIApplication.sharedApplication.connectedScenes)
            if([sc isKindOfClass:UIWindowScene.class])
                for(UIWindow *w in sc.windows) if(w.isKeyWindow) win=w;
        UIViewController *top=win.rootViewController;
        while(top.presentedViewController) top=top.presentedViewController;
        if(!top) return;
        UIAlertController *a=[UIAlertController alertControllerWithTitle:@"检测到闪退日志"
            message:@"上次运行发生闪退，已记录日志。可查看并复制发给作者排查。"
            preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"忽略" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x){
            [NSFileManager.defaultManager removeItemAtPath:PendingFile() error:nil];
        }]];
        [a addAction:[UIAlertAction actionWithTitle:@"查看日志" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){
            [NSFileManager.defaultManager removeItemAtPath:PendingFile() error:nil];
            [self presentViewerFrom:top];
        }]];
        [top presentViewController:a animated:YES completion:nil];
    });
}
@end
