#import "LCATJITManagerViewController.h"
#import "LCATGlassAlert.h"
#import "LCATCommon.h"
#import "LCATGlassAndDecor.h"
#import "LCATSpringBoardUI.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

typedef NS_ENUM(NSInteger, LCATJITFilterScope) {
    LCATJITFilterScopeAll = 0,
    LCATJITFilterScopeEnabled = 1,
    LCATJITFilterScopeDisabled = 2
};

@interface LCATJITManagerViewController () <UISearchResultsUpdating, UIDocumentPickerDelegate>
@property (nonatomic, copy) NSArray<LCATAppEntry *> *allEntries;
@property (nonatomic, copy) NSArray<LCATAppEntry *> *visibleEntries;
@property (nonatomic, strong) UISegmentedControl *filterControl;
@property (nonatomic, strong) UISearchController *searchController;
@property (nonatomic, strong, nullable) LCATAppEntry *pendingScriptEntry;
@property (nonatomic) LCATJITFilterScope filterScope;
@end

@implementation LCATJITManagerViewController

- (instancetype)initWithEntries:(NSArray<LCATAppEntry *> *)entries {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _allEntries = [entries copy] ?: @[];
        _visibleEntries = _allEntries;
        _filterScope = LCATJITFilterScopeAll;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"JIT 快捷开关";
    self.view.tintColor = [LCATSettingsStore.shared resolvedPrimaryColor];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(dismissSelf)];

    self.searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    self.searchController.searchResultsUpdater = self;
    self.searchController.obscuresBackgroundDuringPresentation = NO;
    self.searchController.searchBar.placeholder = @"搜索应用名称或 Bundle ID";
    self.navigationItem.searchController = self.searchController;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;

    UIView *headerWrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(320.0, self.view.bounds.size.width), 48.0)];
    self.filterControl = [[UISegmentedControl alloc] initWithItems:@[@"全部应用", @"已开 JIT", @"未开 JIT"]];
    self.filterControl.selectedSegmentIndex = 0;
    self.filterControl.translatesAutoresizingMaskIntoConstraints = NO;
    [self.filterControl addTarget:self action:@selector(filterChanged:) forControlEvents:UIControlEventValueChanged];
    [headerWrap addSubview:self.filterControl];
    [NSLayoutConstraint activateConstraints:@[
        [self.filterControl.leadingAnchor constraintEqualToAnchor:headerWrap.leadingAnchor constant:16.0],
        [self.filterControl.trailingAnchor constraintEqualToAnchor:headerWrap.trailingAnchor constant:-16.0],
        [self.filterControl.centerYAnchor constraintEqualToAnchor:headerWrap.centerYAnchor]
    ]];
    self.tableView.tableHeaderView = headerWrap;

    [self applyFilter];
}

- (void)dismissSelf {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSUInteger)enabledJITCount {
    NSUInteger count = 0;
    for (LCATAppEntry *e in self.allEntries) {
        if (e.isJITNeeded) count++;
    }
    return count;
}

- (NSUInteger)toggleableEnabledJITCount {
    NSUInteger count = 0;
    for (LCATAppEntry *e in self.allEntries) {
        if (e.isJITNeeded && !e.is32Bit) count++;
    }
    return count;
}

- (NSString *)displayNameForEntry:(LCATAppEntry *)entry {
    LCATGameCustomConfig *cfg = [[LCATSettingsStore shared] gameConfigForStorageKey:entry.storageKey];
    return cfg.customDisplayName.length ? cfg.customDisplayName : entry.originalName;
}

- (void)filterChanged:(UISegmentedControl *)seg {
    self.filterScope = (LCATJITFilterScope)seg.selectedSegmentIndex;
    [self applyFilter];
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    [self applyFilter];
}

- (void)applyFilter {
    NSString *q = [self.searchController.searchBar.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    NSMutableArray<LCATAppEntry *> *list = [NSMutableArray array];
    for (LCATAppEntry *e in self.allEntries) {
        if (self.filterScope == LCATJITFilterScopeEnabled && !e.isJITNeeded) continue;
        if (self.filterScope == LCATJITFilterScopeDisabled && e.isJITNeeded) continue;
        if (q.length > 0) {
            NSString *disp = [self displayNameForEntry:e];
            if (![disp localizedCaseInsensitiveContainsString:q] &&
                ![e.originalName localizedCaseInsensitiveContainsString:q] &&
                ![e.bundleId localizedCaseInsensitiveContainsString:q]) {
                continue;
            }
        }
        [list addObject:e];
    }
    self.visibleEntries = list;
    [self.tableView reloadData];
}

- (void)notifyChanged {
    if (self.onJITStateChanged) self.onJITStateChanged();
}

- (void)configurePopoverForAlert:(LCATGlassAlertController *)sheet sourceView:(nullable UIView *)sourceView {
    UIPopoverPresentationController *pop = sheet.popoverPresentationController;
    if (!pop) return;
    UIView *anchor = sourceView ?: self.view;
    pop.sourceView = anchor;
    if (sourceView) {
        pop.sourceRect = sourceView.bounds;
    } else {
        pop.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
        pop.permittedArrowDirections = 0;
    }
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return [self toggleableEnabledJITCount] > 0 ? 3 : 2;
    }
    return MAX(1, (NSInteger)self.visibleEntries.count);
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return @"JIT 运行状态概览";
    return [NSString stringWithFormat:@"应用列表（%lu 个 · 拨动开关立即生效，点击行可配脚本/模块）", (unsigned long)self.visibleEntries.count];
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return @"直接同步 LiveContainer 内存配置与 LCAppInfo.plist，开关后直接点击游戏即可生效，无需切回原版或重启。";
    }
    return nil;
}

- (UIImage *)roundedIconFromImage:(nullable UIImage *)img {
    UIImage *src = img ?: [UIImage systemImageNamed:@"app.fill"];
    CGSize sz = CGSizeMake(36.0, 36.0);
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:sz];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, sz.width, sz.height) cornerRadius:8.5] addClip];
        [src drawInRect:CGRectMake(0, 0, sz.width, sz.height)];
    }];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.imageView.image = [UIImage systemImageNamed:@"bolt.shield.fill"];
            cell.imageView.tintColor = [UIColor colorWithRed:0.94 green:0.55 blue:0.18 alpha:1.0];
            cell.textLabel.text = @"当前 JIT 引擎";
            cell.detailTextLabel.text = [LCATHostBridge currentJITEnablerDisplayName];
            return cell;
        }
        if (indexPath.row == 1) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.imageView.image = [UIImage systemImageNamed:@"bolt.circle.fill"];
            cell.imageView.tintColor = [UIColor colorWithRed:0.94 green:0.55 blue:0.18 alpha:1.0];
            cell.textLabel.text = @"已开启默认 JIT";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu / %lu 个应用",
                                         (unsigned long)[self enabledJITCount],
                                         (unsigned long)self.allEntries.count];
            return cell;
        }
        UITableViewCell *clearCell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        clearCell.textLabel.text = [NSString stringWithFormat:@"一键关闭全部应用的默认 JIT（%lu 个）", (unsigned long)[self toggleableEnabledJITCount]];
        clearCell.textLabel.textColor = UIColor.systemRedColor;
        clearCell.textLabel.textAlignment = NSTextAlignmentCenter;
        return clearCell;
    }

    if (self.visibleEntries.count == 0) {
        UITableViewCell *empty = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        empty.selectionStyle = UITableViewCellSelectionStyleNone;
        empty.textLabel.text = @"当前筛选条件下没有匹配的应用";
        empty.textLabel.font = [[LCATFontManager shared] fontOfSize:15.0 weight:UIFontWeightRegular];
        empty.textLabel.textColor = UIColor.secondaryLabelColor;
        empty.textLabel.textAlignment = NSTextAlignmentCenter;
        return empty;
    }

    static NSString *const kReuse = @"lcat_jit_app_cell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:kReuse];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:kReuse];
        cell.textLabel.font = [[LCATFontManager shared] fontOfSize:15.0 weight:UIFontWeightSemibold];
        cell.detailTextLabel.font = [[LCATFontManager shared] fontOfSize:12.0 weight:UIFontWeightRegular];
        cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    }

    LCATAppEntry *entry = self.visibleEntries[(NSUInteger)indexPath.row];
    LCATGameCustomConfig *cfg = [[LCATSettingsStore shared] gameConfigForStorageKey:entry.storageKey];
    cell.textLabel.text = cfg.customDisplayName.length ? cfg.customDisplayName : entry.originalName;

    NSMutableArray<NSString *> *subParts = [NSMutableArray array];
    if (entry.is32Bit) {
        [subParts addObject:@"32 位应用（必须开启 JIT）"];
    } else if (entry.isJITNeeded) {
        [subParts addObject:@"JIT 已开启"];
        [subParts addObject:[NSString stringWithFormat:@"脚本：%@", [LCATHostBridge displayLabelForJITScript:entry.jitLaunchScriptJs]]];
    } else {
        [subParts addObject:@"JIT 未开启"];
    }
    if (entry.tweakFolder.length > 0) {
        [subParts addObject:[NSString stringWithFormat:@"模块：%@", entry.tweakFolder]];
    }
    cell.detailTextLabel.text = [subParts componentsJoinedByString:@" · "];

    UIImage *icon = nil;
    NSString *customPath = [cfg fullPathForRelativeFile:cfg.customIconFile];
    if (customPath.length) icon = [UIImage imageWithContentsOfFile:customPath];
    BOOL darkMode = [LCATHostBridge isDarkModeIconEnabled];
    if (!icon) icon = [LCATHostBridge cachedNativeIconForEntry:entry darkMode:darkMode] ?: [LCATHostBridge fastBundleIconForEntry:entry darkMode:darkMode];
    cell.imageView.image = [self roundedIconFromImage:icon];

    if (!customPath.length && ![LCATHostBridge cachedNativeIconForEntry:entry darkMode:darkMode]) {
        NSString *expectedKey = entry.storageKey;
        __weak typeof(self) weakSelf = self;
        [LCATHostBridge loadNativeIconForEntry:entry darkMode:darkMode completion:^(UIImage * _Nullable nativeImg) {
            if (!weakSelf || !nativeImg) return;
            for (NSIndexPath *visIP in weakSelf.tableView.indexPathsForVisibleRows) {
                if (visIP.section == 1 && visIP.row < (NSInteger)weakSelf.visibleEntries.count &&
                    [weakSelf.visibleEntries[(NSUInteger)visIP.row].storageKey isEqualToString:expectedKey]) {
                    UITableViewCell *visCell = [weakSelf.tableView cellForRowAtIndexPath:visIP];
                    visCell.imageView.image = [weakSelf roundedIconFromImage:nativeImg];
                }
            }
        }];
    }

    UISwitch *sw = [cell.accessoryView isKindOfClass:UISwitch.class] ? (UISwitch *)cell.accessoryView : [UISwitch new];
    sw.on = entry.isJITNeeded;
    sw.enabled = !entry.is32Bit;
    sw.onTintColor = [UIColor colorWithRed:0.94 green:0.55 blue:0.18 alpha:1.0];
    sw.tag = indexPath.row;
    [sw removeTarget:nil action:NULL forControlEvents:UIControlEventAllEvents];
    [sw addTarget:self action:@selector(jitSwitchToggled:) forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = sw;

    return cell;
}

#pragma mark - Actions

- (void)jitSwitchToggled:(UISwitch *)sw {
    if (sw.tag < 0 || sw.tag >= (NSInteger)self.visibleEntries.count) return;
    LCATAppEntry *entry = self.visibleEntries[(NSUInteger)sw.tag];
    BOOL nextJIT = sw.on;
    NSError *err = nil;
    if ([LCATHostBridge setEntry:entry jitNeeded:nextJIT error:&err]) {
        [self notifyChanged];
        if (self.filterScope != LCATJITFilterScopeAll) {
            [self applyFilter];
        } else {
            [self.tableView reloadData];
        }
        NSString *name = [self displayNameForEntry:entry];
        [LCATToastBannerView showInView:self.navigationController.view ?: self.view
                             symbolName:nextJIT ? @"bolt.fill" : @"bolt.slash"
                                message:nextJIT ? [NSString stringWithFormat:@"已开启「%@」默认 JIT", name]
                                                : [NSString stringWithFormat:@"已关闭「%@」默认 JIT", name]];
    } else {
        sw.on = !nextJIT;
        LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:@"无法切换 JIT"
                                                                    message:err.localizedDescription ?: @"写入 LCAppInfo.plist 失败"
                                                             preferredStyle:LCATGlassAlertStyleAlert];
        [al addAction:[LCATGlassAlertAction actionWithTitle:@"好" style:LCATGlassAlertActionStyleCancel handler:nil]];
        [self presentViewController:al animated:YES completion:nil];
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        if (indexPath.row == 2 && [self toggleableEnabledJITCount] > 0) {
            [self confirmDisableAllJIT];
        }
        return;
    }
    if (self.visibleEntries.count == 0 || indexPath.row >= (NSInteger)self.visibleEntries.count) return;
    LCATAppEntry *entry = self.visibleEntries[(NSUInteger)indexPath.row];
    UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
    [self showActionSheetForEntry:entry sourceView:cell];
}

- (void)confirmDisableAllJIT {
    NSUInteger count = [self toggleableEnabledJITCount];
    LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:@"关闭全部默认 JIT？"
                                                                message:[NSString stringWithFormat:@"将关闭 %lu 个非 32 位应用的默认 JIT 开关\n（不影响 32 位应用）。", (unsigned long)count]
                                                         preferredStyle:LCATGlassAlertStyleAlert];
    __weak typeof(self) weakSelf = self;
    [al addAction:[LCATGlassAlertAction actionWithTitle:@"全部关闭" style:LCATGlassAlertActionStyleDestructive handler:^(LCATGlassAlertAction *a) {
        NSUInteger changed = 0;
        for (LCATAppEntry *e in weakSelf.allEntries) {
            if (e.isJITNeeded && !e.is32Bit) {
                if ([LCATHostBridge setEntry:e jitNeeded:NO error:nil]) changed++;
            }
        }
        [weakSelf notifyChanged];
        [weakSelf applyFilter];
        [LCATToastBannerView showInView:weakSelf.navigationController.view ?: weakSelf.view
                             symbolName:@"bolt.slash"
                                message:[NSString stringWithFormat:@"已关闭 %lu 个应用的默认 JIT", (unsigned long)changed]];
    }]];
    [al addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    [self presentViewController:al animated:YES completion:nil];
}

- (void)showActionSheetForEntry:(LCATAppEntry *)entry sourceView:(nullable UIView *)sourceView {
    NSString *name = [self displayNameForEntry:entry];
    NSString *msg = [NSString stringWithFormat:@"默认 JIT：%@\n脚本：%@\n模块：%@",
                     entry.isJITNeeded ? @"已开启" : @"已关闭",
                     [LCATHostBridge displayLabelForJITScript:entry.jitLaunchScriptJs],
                     entry.tweakFolder.length ? entry.tweakFolder : @"None"];
    LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:name message:msg preferredStyle:LCATGlassAlertStyleActionSheet];
    __weak typeof(self) weakSelf = self;

    if (!entry.is32Bit) {
        BOOL nextJIT = !entry.isJITNeeded;
        [sheet addAction:[LCATGlassAlertAction actionWithTitle:nextJIT ? @"开启默认 JIT" : @"关闭默认 JIT"
                                                  style:LCATGlassAlertActionStyleDefault
                                                handler:^(LCATGlassAlertAction *a) {
            if ([LCATHostBridge setEntry:entry jitNeeded:nextJIT error:nil]) {
                [weakSelf notifyChanged];
                [weakSelf applyFilter];
            }
        }]];
        [sheet addAction:[LCATGlassAlertAction actionWithTitle:[NSString stringWithFormat:@"选择 JIT 脚本（%@）", [LCATHostBridge displayLabelForJITScript:entry.jitLaunchScriptJs]]
                                                  style:LCATGlassAlertActionStyleDefault
                                                handler:^(LCATGlassAlertAction *a) {
            [weakSelf showJITScriptPickerForEntry:entry sourceView:sourceView];
        }]];
    } else {
        // 32-bit must keep JIT and cannot switch scripts, but a stale
        // custom script must still be clearable back to default.
        [sheet addAction:[LCATGlassAlertAction actionWithTitle:[NSString stringWithFormat:@"当前 JIT 脚本：%@", [LCATHostBridge displayLabelForJITScript:entry.jitLaunchScriptJs]]
                                                  style:LCATGlassAlertActionStyleDefault
                                                handler:nil]];
        if (entry.jitLaunchScriptJs.length) {
            [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"清除 JIT 脚本（恢复默认）"
                                                      style:LCATGlassAlertActionStyleDestructive
                                                    handler:^(LCATGlassAlertAction *a) {
                NSError *err = nil;
                if ([LCATHostBridge setEntry:entry jitLaunchScriptJs:nil error:&err]) {
                    [weakSelf notifyChanged];
                    [weakSelf applyFilter];
                    [LCATToastBannerView showInView:weakSelf.navigationController.view ?: weakSelf.view
                                         symbolName:@"doc.text.fill"
                                            message:@"JIT 脚本已清除，恢复默认"];
                }
            }]];
        }
    }

    [sheet addAction:[LCATGlassAlertAction actionWithTitle:[NSString stringWithFormat:@"选择模块文件夹（%@）", entry.tweakFolder.length ? entry.tweakFolder : @"None"]
                                              style:LCATGlassAlertActionStyleDefault
                                            handler:^(LCATGlassAlertAction *a) {
        [weakSelf showTweakFolderPickerForEntry:entry sourceView:sourceView];
    }]];

    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"立即以 JIT 模式启动"
                                              style:LCATGlassAlertActionStyleDefault
                                            handler:^(LCATGlassAlertAction *a) {
        [weakSelf dismissViewControllerAnimated:YES completion:^{
            if (weakSelf.onLaunchApp) weakSelf.onLaunchApp(entry, @YES);
        }];
    }]];

    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    [self configurePopoverForAlert:sheet sourceView:sourceView];
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showJITScriptPickerForEntry:(LCATAppEntry *)entry sourceView:(nullable UIView *)sourceView {
    NSString *name = [self displayNameForEntry:entry];
    LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:[NSString stringWithFormat:@"%@ · JIT 启动脚本", name]
                                                                   message:@"内置 StikJIT 会直接生效；\n外置 StikDebug 更改自定义脚本后若未刷新可重开一次 LiveContainer。"
                                                            preferredStyle:LCATGlassAlertStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    void (^applyScript)(NSString * _Nullable, NSString *) = ^(NSString * _Nullable val, NSString *label) {
        NSError *err = nil;
        if ([LCATHostBridge setEntry:entry jitLaunchScriptJs:val error:&err]) {
            [weakSelf notifyChanged];
            [weakSelf.tableView reloadData];
            [LCATToastBannerView showInView:weakSelf.navigationController.view ?: weakSelf.view
                                 symbolName:@"doc.text.fill"
                                    message:[NSString stringWithFormat:@"JIT 脚本已设为 %@", label]];
        }
    };

    NSString *cur = entry.jitLaunchScriptJs ?: @"";
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:(cur.length == 0 ? @"✓ 默认 (universal.js)" : @"默认 (universal.js)")
                                              style:LCATGlassAlertActionStyleDefault
                                            handler:^(LCATGlassAlertAction *a) { applyScript(nil, @"默认 (universal.js)"); }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:([cur isEqualToString:@"auto"] ? @"✓ 自动匹配 (StikDebug 规则)" : @"自动匹配 (StikDebug 规则)")
                                              style:LCATGlassAlertActionStyleDefault
                                            handler:^(LCATGlassAlertAction *a) { applyScript(@"auto", @"自动匹配 (StikDebug 规则)"); }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:([cur isEqualToString:@"/Frameworks/StikJIT.framework/universal.js"] ? @"✓ universal.js" : @"universal.js")
                                              style:LCATGlassAlertActionStyleDefault
                                            handler:^(LCATGlassAlertAction *a) { applyScript(@"/Frameworks/StikJIT.framework/universal.js", @"universal.js"); }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:([cur isEqualToString:@"/Frameworks/StikJIT.framework/legacy.js"] ? @"✓ legacy.js" : @"legacy.js")
                                              style:LCATGlassAlertActionStyleDefault
                                            handler:^(LCATGlassAlertAction *a) { applyScript(@"/Frameworks/StikJIT.framework/legacy.js", @"legacy.js"); }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:([cur isEqualToString:@"/Geode.js"] ? @"✓ Geode.js" : @"Geode.js")
                                              style:LCATGlassAlertActionStyleDefault
                                            handler:^(LCATGlassAlertAction *a) { applyScript(@"/Geode.js", @"Geode.js"); }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:([cur isEqualToString:@"/maciOS.js"] ? @"✓ maciOS.js" : @"maciOS.js")
                                              style:LCATGlassAlertActionStyleDefault
                                            handler:^(LCATGlassAlertAction *a) { applyScript(@"/maciOS.js", @"maciOS.js"); }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"从「文件」导入自定义 .js 脚本…"
                                              style:LCATGlassAlertActionStyleDefault
                                            handler:^(LCATGlassAlertAction *a) {
        weakSelf.pendingScriptEntry = entry;
        UIDocumentPickerViewController *doc = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeJavaScript] asCopy:YES];
        doc.allowsMultipleSelection = NO;
        doc.delegate = weakSelf;
        [weakSelf presentViewController:doc animated:YES completion:nil];
    }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    [self configurePopoverForAlert:sheet sourceView:sourceView];
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showTweakFolderPickerForEntry:(LCATAppEntry *)entry sourceView:(nullable UIView *)sourceView {
    NSArray<NSString *> *folders = [LCATHostBridge availableTweakFolders];
    LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:@"选择单游戏模块文件夹"
                                                                   message:@"这里与插件中心「按 App 分配插件」共用同一选择：插件中心分配的托管文件夹（Orbit- 开头）改选其他文件夹后，插件中心将不再接管，需改回 None 才能重新分配。"
                                                            preferredStyle:LCATGlassAlertStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    NSString *noneTitle = (entry.tweakFolder.length == 0) ? @"✓ None（不使用单游戏模块）" : @"None（不使用单游戏模块）";
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:noneTitle style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
        if ([LCATHostBridge setEntry:entry tweakFolder:nil error:nil]) {
            [weakSelf notifyChanged];
            [weakSelf.tableView reloadData];
            [LCATToastBannerView showInView:weakSelf.navigationController.view ?: weakSelf.view symbolName:@"wrench" message:@"已设为不使用模块文件夹"];
        }
    }]];
    for (NSString *tf in folders) {
        NSString *t = [tf isEqualToString:entry.tweakFolder] ? [@"✓ " stringByAppendingString:tf] : tf;
        [sheet addAction:[LCATGlassAlertAction actionWithTitle:t style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
            if ([LCATHostBridge setEntry:entry tweakFolder:tf error:nil]) {
                [weakSelf notifyChanged];
                [weakSelf.tableView reloadData];
                [LCATToastBannerView showInView:weakSelf.navigationController.view ?: weakSelf.view symbolName:@"wrench.and.screwdriver.fill" message:[NSString stringWithFormat:@"模块文件夹已设为「%@」", tf]];
            }
        }]];
    }
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    [self configurePopoverForAlert:sheet sourceView:sourceView];
    [self presentViewController:sheet animated:YES completion:nil];
}

#pragma mark - UIDocumentPickerDelegate

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    LCATAppEntry *entry = self.pendingScriptEntry;
    self.pendingScriptEntry = nil;
    NSURL *url = urls.firstObject;
    if (!entry || !url) return;
    NSError *err = nil;
    NSData *data = [NSData dataWithContentsOfURL:url options:0 error:&err];
    if (!data || data.length == 0) {
        LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:@"无法读取脚本" message:err.localizedDescription ?: @"文件内容为空" preferredStyle:LCATGlassAlertStyleAlert];
        [al addAction:[LCATGlassAlertAction actionWithTitle:@"好" style:LCATGlassAlertActionStyleCancel handler:nil]];
        [self presentViewController:al animated:YES completion:nil];
        return;
    }
    NSString *b64 = [data base64EncodedStringWithOptions:0];
    if ([LCATHostBridge setEntry:entry jitLaunchScriptJs:b64 error:&err]) {
        [self notifyChanged];
        [self.tableView reloadData];
        [LCATToastBannerView showInView:self.navigationController.view ?: self.view
                             symbolName:@"doc.text.fill"
                                message:[NSString stringWithFormat:@"已导入脚本「%@」", url.lastPathComponent]];
    }
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    self.pendingScriptEntry = nil;
}

@end
