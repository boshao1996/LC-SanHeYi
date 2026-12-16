#import "LCATGameDetailEditor.h"
#import "LCATGlassAlert.h"
#import "LCATCommon.h"
#import "LCATGlassAndDecor.h"
#import "LCATImageCropViewController.h"
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

typedef NS_ENUM(NSInteger, LCATGameAssetSlot) {
    LCATGameAssetSlotIcon = 0,
    LCATGameAssetSlotPortraitCover = 1,
    LCATGameAssetSlotLandscapeCover = 2,
    LCATGameAssetSlotDetailBackground = 3
};

@interface LCATGameDetailEditorViewController () <PHPickerViewControllerDelegate, UIDocumentPickerDelegate, UIColorPickerViewControllerDelegate>
@property (nonatomic, strong) LCATAppEntry *entry;
@property (nonatomic, strong) LCATGameCustomConfig *config;
@property (nonatomic, copy, nullable) void (^launchAction)(NSString * _Nullable, NSNumber * _Nullable);
@property (nonatomic) LCATGameAssetSlot pendingSlot;
@end

@implementation LCATGameDetailEditorViewController

- (instancetype)initWithAppEntry:(LCATAppEntry *)entry
                  onLaunchAction:(nullable void (^)(NSString * _Nullable, NSNumber * _Nullable))launchAction {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _entry = entry;
        _config = [[LCATSettingsStore shared] gameConfigForStorageKey:entry.storageKey];
        _launchAction = [launchAction copy];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"游戏专属外观";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(dismissSelf)];
}

- (void)dismissSelf {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 4;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case 0: return 5; // Quick Launch / Default JIT Switch / One-shot JIT Launch / Container Launch / Open Data Folder
        case 1: return 3; // Custom Display Name / Game Bio / Theme Color
        case 2: return 4; // Icon / Portrait Cover / Landscape Cover / Detail Background
        case 3: return 1; // Reset Game Overrides
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case 0: return [NSString stringWithFormat:@"%@ (%@)", self.entry.originalName, self.entry.bundleId];
        case 1: return @"基础展示信息（不修改原 IPA / Bundle ID / 存档）";
        case 2: return @"独立封面与图标素材";
        case 3: return @"管理";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    switch (section) {
        case 1: return @"简介在卡片、横向封面、海报布局与详情页显示；桌面网格与极简模式只显示图标和名称，不显示简介。";
        case 2: return @"封面在卡片、横向封面、海报布局与详情页显示；桌面网格与极简模式只显示图标（自定义图标在所有布局生效），不显示封面。";
        default: return nil;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.textLabel.font = [[LCATFontManager shared] fontOfSize:15.0 weight:UIFontWeightRegular];
    cell.detailTextLabel.font = [[LCATFontManager shared] fontOfSize:14.0 weight:UIFontWeightRegular];

    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            cell.textLabel.text = @"立即启动游戏";
            cell.textLabel.textColor = [LCATSettingsStore.shared resolvedPrimaryColor];
            cell.imageView.image = [UIImage systemImageNamed:@"play.circle.fill"];
            cell.imageView.tintColor = [LCATSettingsStore.shared resolvedPrimaryColor];
            cell.detailTextLabel.text = self.entry.isShared ? @"共享应用" : @"私有应用";
        } else if (indexPath.row == 1) {
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.accessoryType = UITableViewCellAccessoryNone;
            cell.textLabel.text = self.entry.is32Bit ? @"默认以 JIT 启动（32位必需）" : @"默认以 JIT 启动";
            cell.imageView.image = [UIImage systemImageNamed:@"bolt.circle.fill"];
            cell.imageView.tintColor = UIColor.systemOrangeColor;
            UISwitch *sw = [UISwitch new];
            sw.on = self.entry.isJITNeeded;
            sw.enabled = !self.entry.is32Bit;
            sw.onTintColor = [UIColor colorWithRed:0.94 green:0.55 blue:0.18 alpha:1.0];
            [sw addTarget:self action:@selector(defaultJITSwitchChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
        } else if (indexPath.row == 2) {
            cell.textLabel.text = @"单次以 JIT 模式启动";
            cell.imageView.image = [UIImage systemImageNamed:@"bolt.fill"];
            cell.imageView.tintColor = UIColor.systemOrangeColor;
            cell.detailTextLabel.text = self.entry.isJITNeeded ? @"已开默认 JIT" : @"临时强制 JIT";
        } else if (indexPath.row == 3) {
            cell.textLabel.text = @"选择数据容器启动";
            cell.imageView.image = [UIImage systemImageNamed:@"shippingbox.fill"];
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu 个容器", (unsigned long)self.entry.containers.count];
        } else {
            cell.textLabel.text = @"打开数据文件夹";
            cell.imageView.image = [UIImage systemImageNamed:@"folder.fill"];
            cell.imageView.tintColor = [LCATSettingsStore.shared resolvedPrimaryColor];
            cell.detailTextLabel.text = self.entry.isShared ? @"共享容器" : @"系统文件";
        }
    } else if (indexPath.section == 1) {
        if (indexPath.row == 0) {
            cell.textLabel.text = @"自定义显示名称";
            cell.detailTextLabel.text = self.config.customDisplayName.length ? self.config.customDisplayName : @"默认";
        } else if (indexPath.row == 1) {
            cell.textLabel.text = @"游戏简介";
            cell.detailTextLabel.text = self.config.gameBio.length ? self.config.gameBio : @"未设置";
        } else {
            cell.textLabel.text = @"游戏专属主题色";
            cell.detailTextLabel.text = self.config.themeColorHex.length ? self.config.themeColorHex : @"跟随全局";
            if (self.config.themeColorHex.length) {
                UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 22, 22)];
                dot.layer.cornerRadius = 11;
                dot.backgroundColor = [LCATSettingsStore colorFromHex:self.config.themeColorHex fallback:UIColor.systemGreenColor];
                dot.layer.borderWidth = 1;
                dot.layer.borderColor = UIColor.separatorColor.CGColor;
                cell.accessoryView = dot;
            }
        }
    } else if (indexPath.section == 2) {
        NSArray *titles = @[@"自定义应用图标", @"竖版游戏封面", @"横版游戏封面", @"游戏详情背景"];
        NSArray *files = @[
            self.config.customIconFile ?: @"",
            self.config.portraitCoverFile ?: @"",
            self.config.landscapeCoverFile ?: @"",
            self.config.detailBackgroundFile ?: @""
        ];
        cell.textLabel.text = titles[(NSUInteger)indexPath.row];
        NSString *f = files[(NSUInteger)indexPath.row];
        cell.detailTextLabel.text = f.length ? @"已设置" : @"默认";
    } else {
        cell.textLabel.text = @"恢复该游戏默认外观";
        cell.textLabel.textColor = UIColor.systemRedColor;
        cell.accessoryType = UITableViewCellAccessoryNone;
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];

    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            [self dismissViewControllerAnimated:YES completion:^{
                if (self.launchAction) self.launchAction(nil, nil);
            }];
        } else if (indexPath.row == 1) {
            return;
        } else if (indexPath.row == 2) {
            [self dismissViewControllerAnimated:YES completion:^{
                if (self.launchAction) self.launchAction(nil, @YES);
            }];
        } else if (indexPath.row == 3) {
            [self pickContainerToLaunch];
        } else {
            [LCATHostBridge openDataFolderForEntry:self.entry containerUUID:nil completion:^(BOOL opened, NSString * _Nullable message, NSString * _Nullable folderPath) {
                if (opened) return;
                LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:@"数据文件夹" message:message ?: @"无法打开" preferredStyle:LCATGlassAlertStyleAlert];
                if (folderPath.length) {
                    [al addAction:[LCATGlassAlertAction actionWithTitle:@"复制路径" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
                        UIPasteboard.generalPasteboard.string = folderPath;
                    }]];
                }
                [al addAction:[LCATGlassAlertAction actionWithTitle:@"好" style:LCATGlassAlertActionStyleCancel handler:nil]];
                [self presentViewController:al animated:YES completion:nil];
            }];
        }
    } else if (indexPath.section == 1) {
        if (indexPath.row == 0) [self promptTextForTitle:@"自定义显示名称" current:self.config.customDisplayName placeholder:self.entry.originalName handler:^(NSString *val) {
            self.config.customDisplayName = val.length ? val : nil;
            [[LCATSettingsStore shared] saveGameConfig:self.config];
            [self.tableView reloadData];
        }];
        else if (indexPath.row == 1) [self promptTextForTitle:@"游戏简介" current:self.config.gameBio placeholder:@"例如：开放世界动作 RPG / 60帧补丁" handler:^(NSString *val) {
            self.config.gameBio = val.length ? val : nil;
            [[LCATSettingsStore shared] saveGameConfig:self.config];
            [self.tableView reloadData];
        }];
        else [self pickGameThemeColor];
    } else if (indexPath.section == 2) {
        [self chooseAssetSourceForSlot:(LCATGameAssetSlot)indexPath.row];
    } else if (indexPath.section == 3) {
        NSString *name = self.config.customDisplayName.length ? self.config.customDisplayName : self.entry.originalName;
        LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:[NSString stringWithFormat:@"恢复「%@」默认外观？", name]
            message:@"将删除该应用的全部自定义：自定义名称、图标/封面、主题色、简介，分类标签与置顶也会一并清除，游玩次数与最近游玩记录同样删除。此操作不可恢复（不影响应用本体与存档）。"
            preferredStyle:LCATGlassAlertStyleAlert];
        __weak typeof(self) weakSelf = self;
        [al addAction:[LCATGlassAlertAction actionWithTitle:@"恢复默认外观" style:LCATGlassAlertActionStyleDestructive handler:^(LCATGlassAlertAction *a) {
            [[LCATSettingsStore shared] resetGameConfigForStorageKey:weakSelf.entry.storageKey];
            weakSelf.config = [[LCATSettingsStore shared] gameConfigForStorageKey:weakSelf.entry.storageKey];
            if (weakSelf.onStateChanged) weakSelf.onStateChanged();
            [weakSelf.tableView reloadData];
        }]];
        [al addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
        [self presentViewController:al animated:YES completion:nil];
    }
}

- (void)defaultJITSwitchChanged:(UISwitch *)sw {
    BOOL nextJIT = sw.on;
    NSError *err = nil;
    if ([LCATHostBridge setEntry:self.entry jitNeeded:nextJIT error:&err]) {
        if (self.onStateChanged) self.onStateChanged();
        [self.tableView reloadData];
    } else {
        sw.on = !nextJIT;
        LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:@"无法切换 JIT"
                                                                    message:err.localizedDescription ?: @"写入失败"
                                                             preferredStyle:LCATGlassAlertStyleAlert];
        [al addAction:[LCATGlassAlertAction actionWithTitle:@"好" style:LCATGlassAlertActionStyleCancel handler:nil]];
        [self presentViewController:al animated:YES completion:nil];
    }
}

- (void)pickContainerToLaunch {
    if (self.entry.containers.count == 0) {
        LCATGlassAlertController *a = [LCATGlassAlertController alertControllerWithTitle:@"无额外数据容器" message:@"该应用尚未在 LiveContainer 中创建多容器，\n直接点击「立即启动」即可。" preferredStyle:LCATGlassAlertStyleAlert];
        [a addAction:[LCATGlassAlertAction actionWithTitle:@"好" style:LCATGlassAlertActionStyleCancel handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }
    LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:@"选择数据容器" message:nil preferredStyle:LCATGlassAlertStyleActionSheet];
    for (NSDictionary *c in self.entry.containers) {
        if (![c isKindOfClass:NSDictionary.class]) continue;
        NSString *name = [c[@"name"] isKindOfClass:NSString.class] ? c[@"name"] : @"容器";
        NSString *folder = [c[@"folderName"] isKindOfClass:NSString.class] ? c[@"folderName"] : nil;
        if (folder.length == 0) continue;
        [sheet addAction:[LCATGlassAlertAction actionWithTitle:name style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *act) {
            [self dismissViewControllerAnimated:YES completion:^{
                if (self.launchAction) self.launchAction(folder, nil);
            }];
        }]];
    }
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)promptTextForTitle:(NSString *)title current:(nullable NSString *)current placeholder:(NSString *)ph handler:(void (^)(NSString *))handler {
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:title message:@"留空可恢复默认" preferredStyle:LCATGlassAlertStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = current;
        tf.placeholder = ph;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:@"保存" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *act) {
        NSString *text = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
        handler(text);
    }]];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)pickGameThemeColor {
    LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:@"游戏主题色" message:nil preferredStyle:LCATGlassAlertStyleActionSheet];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"从调色板选取" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *act) {
        UIColorPickerViewController *picker = [UIColorPickerViewController new];
        picker.delegate = self;
        picker.supportsAlpha = NO;
        picker.selectedColor = [LCATSettingsStore colorFromHex:self.config.themeColorHex fallback:[LCATSettingsStore.shared resolvedPrimaryColor]];
        [self presentViewController:picker animated:YES completion:nil];
    }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"恢复跟随全局主题" style:LCATGlassAlertActionStyleDestructive handler:^(LCATGlassAlertAction *act) {
        self.config.themeColorHex = nil;
        [[LCATSettingsStore shared] saveGameConfig:self.config];
        [self.tableView reloadData];
    }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)colorPickerViewControllerDidSelectColor:(UIColorPickerViewController *)viewController {
    self.config.themeColorHex = [LCATSettingsStore hexFromColor:viewController.selectedColor];
    [[LCATSettingsStore shared] saveGameConfig:self.config];
    [self.tableView reloadData];
}

- (void)chooseAssetSourceForSlot:(LCATGameAssetSlot)slot {
    self.pendingSlot = slot;
    LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:@"选择素材来源" message:nil preferredStyle:LCATGlassAlertStyleActionSheet];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"从相册选择图片" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *act) {
        PHPickerConfiguration *cfg = [[PHPickerConfiguration alloc] init];
        cfg.filter = [PHPickerFilter imagesFilter];
        cfg.selectionLimit = 1;
        PHPickerViewController *p = [[PHPickerViewController alloc] initWithConfiguration:cfg];
        p.delegate = self;
        [self presentViewController:p animated:YES completion:nil];
    }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"从文件导入图片" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *act) {
        UIDocumentPickerViewController *doc = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeImage] asCopy:YES];
        doc.delegate = self;
        [self presentViewController:doc animated:YES completion:nil];
    }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"清除此素材" style:LCATGlassAlertActionStyleDestructive handler:^(LCATGlassAlertAction *act) {
        [self saveRelativeFilename:nil forSlot:slot];
    }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (NSString *)filenameForSlot:(LCATGameAssetSlot)slot ext:(NSString *)ext {
    NSString *base = @"asset";
    switch (slot) {
        case LCATGameAssetSlotIcon: base = @"custom_icon"; break;
        case LCATGameAssetSlotPortraitCover: base = @"portrait_cover"; break;
        case LCATGameAssetSlotLandscapeCover: base = @"landscape_cover"; break;
        case LCATGameAssetSlotDetailBackground: base = @"detail_bg"; break;
    }
    return [NSString stringWithFormat:@"%@.%@", base, ext.length ? ext : @"jpg"];
}

- (void)saveRelativeFilename:(nullable NSString *)filename forSlot:(LCATGameAssetSlot)slot {
    switch (slot) {
        case LCATGameAssetSlotIcon: self.config.customIconFile = filename; break;
        case LCATGameAssetSlotPortraitCover: self.config.portraitCoverFile = filename; break;
        case LCATGameAssetSlotLandscapeCover: self.config.landscapeCoverFile = filename; break;
        case LCATGameAssetSlotDetailBackground: self.config.detailBackgroundFile = filename; break;
    }
    [[LCATSettingsStore shared] saveGameConfig:self.config];
    [self.tableView reloadData];
}

- (void)presentCropperForImage:(nullable UIImage *)image slot:(LCATGameAssetSlot)slot {
    if (!image) return;
    LCATCropAspectPreset preset = LCATCropAspectPresetPortraitScreen;
    CGFloat maxPx = 1800.0;
    NSString *title = @"裁剪图片";
    switch (slot) {
        case LCATGameAssetSlotIcon:
            preset = LCATCropAspectPresetRatio1x1;
            maxPx = 512.0;
            title = @"裁剪应用图标";
            break;
        case LCATGameAssetSlotPortraitCover:
            preset = LCATCropAspectPresetRatio3x4;
            maxPx = 1800.0;
            title = @"裁剪竖版封面";
            break;
        case LCATGameAssetSlotLandscapeCover:
            preset = LCATCropAspectPresetRatio16x10;
            maxPx = 1800.0;
            title = @"裁剪横版封面";
            break;
        case LCATGameAssetSlotDetailBackground:
            preset = LCATCropAspectPresetPortraitScreen;
            maxPx = 1800.0;
            title = @"裁剪详情背景";
            break;
    }
    LCATImageCropViewController *crop = [[LCATImageCropViewController alloc] initWithImage:image
                                                                                       title:title
                                                                                defaultRatio:preset
                                                                             maxOutputPixels:maxPx];
    __weak typeof(self) weakSelf = self;
    crop.onCropComplete = ^(UIImage *croppedImage) {
        [weakSelf saveImage:croppedImage forSlot:slot];
    };
    void (^presentBlock)(void) = ^{
        [weakSelf presentViewController:crop animated:YES completion:nil];
    };
    if (self.presentedViewController) {
        [self dismissViewControllerAnimated:YES completion:presentBlock];
    } else {
        presentBlock();
    }
}

- (void)saveImage:(UIImage *)image forSlot:(LCATGameAssetSlot)slot {
    if (!image) return;
    CGFloat maxSide = (slot == LCATGameAssetSlotIcon) ? 512.0 : 1800.0;
    CGSize sz = image.size;
    CGFloat ratio = MIN(1.0, maxSide / MAX(1.0, MAX(sz.width, sz.height)));
    if (ratio < 1.0) {
        CGSize target = CGSizeMake(round(sz.width * ratio), round(sz.height * ratio));
        UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:target];
        image = [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            [image drawInRect:CGRectMake(0, 0, target.width, target.height)];
        }];
    }
    NSString *fname = [self filenameForSlot:slot ext:(slot == LCATGameAssetSlotIcon ? @"png" : @"jpg")];
    NSData *data = (slot == LCATGameAssetSlotIcon) ? UIImagePNGRepresentation(image) : UIImageJPEGRepresentation(image, 0.88);
    NSString *dir = [[LCATSettingsStore shared] directoryForGameStorageKey:self.entry.storageKey];
    if (data && [data writeToFile:[dir stringByAppendingPathComponent:fname] atomically:YES]) {
        [self saveRelativeFilename:fname forSlot:slot];
    }
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    NSItemProvider *prov = results.firstObject.itemProvider;
    if (!prov || ![prov canLoadObjectOfClass:UIImage.class]) {
        [picker dismissViewControllerAnimated:YES completion:nil];
        return;
    }
    LCATGameAssetSlot slot = self.pendingSlot;
    __weak typeof(self) weakSelf = self;
    [prov loadObjectOfClass:UIImage.class completionHandler:^(id<NSItemProviderReading> obj, NSError *err) {
        UIImage *img = [obj isKindOfClass:UIImage.class] ? (UIImage *)obj : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (picker.presentingViewController) {
                [picker dismissViewControllerAnimated:YES completion:^{
                    [weakSelf presentCropperForImage:img slot:slot];
                }];
            } else {
                [weakSelf presentCropperForImage:img slot:slot];
            }
        });
    }];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) return;
    UIImage *img = [UIImage imageWithContentsOfFile:url.path];
    LCATGameAssetSlot slot = self.pendingSlot;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf presentCropperForImage:img slot:slot];
    });
}

@end
