#import <Foundation/Foundation.h>
@class UIViewController;

NS_ASSUME_NONNULL_BEGIN
#pragma mark - GitHub 加速（代理列表/测速/候选，设置与下载共用）

/// GitHub 加速开关（默认开）：只对 github.com /
/// raw.githubusercontent.com 的下载生效，其他链接直连。
BOOL LCSHGitHubProxyEnabled(void);
void LCSHGitHubProxySetEnabled(BOOL enabled);
/// 自动轮换（默认开）：按测速顺序用代理，失败或速度低于
/// 200 KB/s 自动换下一个，最后直连。手动选代理后自动关。
BOOL LCSHGitHubProxyAutoRotate(void);
void LCSHGitHubProxySetAutoRotate(BOOL autoRotate);
/// 代理列表（远程列表缓存优先、无缓存用内置兜底），已排序：
/// 实测可达按速度降序在前，未测按公布速度，实测不可达沉底。
/// 每项键：base/label/pathPrefix/publishedSpeed(MB/s)/
/// publishedLatency(ms)/measuredSpeed(KB/s)/measuredLatency(ms)/
/// hasMeasured/measuredOK。
NSArray<NSDictionary *> *LCSHGitHubProxyList(void);
/// 当前代理 base（自动轮换取排序第一，手动取所选），无则 nil。
NSString *_Nullable LCSHGitHubProxyCurrentBase(void);
/// 手动选代理：记住选择并关自动轮换。
void LCSHGitHubProxySelectBase(NSString *base);
/// 刷新远程镜像列表：有缓存且 4 小时内不重复拉（force 除外），
/// 无缓存必拉（旧失败时间戳不锁死）；拉失败保留现有列表且不记
/// 成功时间，下次进页/测速可重试。并发调用合并为一次拉取。
/// completion 在主线程，带是否更新。
void LCSHGitHubProxyRefreshList(BOOL force,
    void (^_Nullable completion)(BOOL updated));
/// 测速全部代理（Range 探针自家 Release 包，封顶 256KB，
/// 4 路并发），结果逐个落盘；item 在主线程逐个回调：testing=YES
/// 为该代理开始测（done 为已完成数），testing=NO 为测完（done
/// 已含本个，带 ok/速度 KB/s/延迟 ms）。completion 在主线程。
void LCSHGitHubProxySpeedTest(
    void (^_Nullable item)(NSInteger done, NSInteger total,
                           NSString *base, BOOL testing, BOOL ok,
                           double speedKBs, double latencyMs),
    void (^_Nullable completion)(void));
BOOL LCSHGitHubProxySpeedTesting(void);
/// 下载候选计划：代理（当前/排序顺序，封顶 12 个）+ 直连原址
/// 最后。非 GitHub/raw 地址或加速关闭返回空（调用方直连）。
NSArray<NSString *> *LCSHGitHubProxyCandidateURLs(NSString *original);


NSString *LCSHGitHubProxyCurrentDetail(void);
void LCSHGitHubProxyPresentList(UIViewController *presenter);

NS_ASSUME_NONNULL_END
