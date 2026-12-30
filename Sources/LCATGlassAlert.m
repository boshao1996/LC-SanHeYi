// LCATGlassAlert 实现：见头文件。弹窗样式直读设置文件 popupStyle
// （0 液态玻璃默认/1 深色磨砂/2 浅色清透/3 二次元星框），不引主题
// 单例，guest 内读不到设置时回退液态玻璃，宿主与 guest 均可呈现。
#import "LCATGlassAlert.h"
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>

// 浅色液态玻璃（长按菜单/顶部胶囊同款）+ 圆润系统字体。
static UIFont *LCATGlassRounded(UIFont *font) {
    UIFontDescriptor *d = [font.fontDescriptor
        fontDescriptorWithDesign:UIFontDescriptorSystemDesignRounded];
    return d ? [UIFont fontWithDescriptor:d size:font.pointSize] : font;
}
static UIFont *LCATGlassRoundedFont(CGFloat size, UIFontWeight weight) {
    return LCATGlassRounded([UIFont systemFontOfSize:size weight:weight]);
}
static void LCATGlassPin(UIView *view, UIView *host) {
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [view.leadingAnchor constraintEqualToAnchor:host.leadingAnchor],
        [view.trailingAnchor constraintEqualToAnchor:host.trailingAnchor],
        [view.topAnchor constraintEqualToAnchor:host.topAnchor],
        [view.bottomAnchor constraintEqualToAnchor:host.bottomAnchor],
    ]];
}
// iOS 原生液态玻璃：弹窗卡与按钮均用 UIGlassEffect Regular
// （卡片加厚、白色 tint 0.40，底下文字图标不透出，仍保留折射
// 高光边缘）；按钮 Regular + interactive 带按压形变。
// 旧系统退回浅色超薄模糊。
static UIVisualEffect *LCATGlassEffectStyled(UIColor *tint, BOOL interactive, BOOL dark) {
    if (@available(iOS 26.0, *)) {
        Class glassClass = NSClassFromString(@"UIGlassEffect");
        SEL factory = NSSelectorFromString(@"effectWithStyle:");
        if (glassClass && [glassClass respondsToSelector:factory]) {
            // UIGlassEffectStyleRegular == 0
            id glass = ((id (*)(id, SEL, NSInteger))objc_msgSend)(glassClass, factory, 0);
            if ([glass isKindOfClass:UIVisualEffect.class]) {
                SEL setTint = NSSelectorFromString(@"setTintColor:");
                if (tint && [glass respondsToSelector:setTint]) {
                    ((void (*)(id, SEL, id))objc_msgSend)(glass, setTint, tint);
                }
                SEL setInteractive = NSSelectorFromString(@"setInteractive:");
                if ([glass respondsToSelector:setInteractive]) {
                    ((void (*)(id, SEL, BOOL))objc_msgSend)(glass, setInteractive, interactive);
                }
                return (UIVisualEffect *)glass;
            }
        }
    }
    return [UIBlurEffect effectWithStyle:dark ? UIBlurEffectStyleSystemUltraThinMaterialDark
                                              : UIBlurEffectStyleSystemUltraThinMaterialLight];
}

// 弹窗样式（主题设置「弹窗样式」四选一）：直读 settings.json，
// 旧配置（configRevision<5）存的是未生效的旧默认，按液态玻璃处理，
// 与主题模型的一次性迁移一致；读不到（guest）同样回退 0。
static NSInteger LCATGlassPopupStyle(void) {
    // 只拼路径读文件，不建目录：guest 内无此文件即回退液态玻璃。
    // 插件数据统一在 Documents/LC-SanHeYi/LCAnimeTheme；旧
    // Application Support 位置只作未迁移时回退读。
    NSURL *docs = [NSFileManager.defaultManager
        URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSString *path = [[docs URLByAppendingPathComponent:@"LC-SanHeYi/LCAnimeTheme/settings.json"] path];
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) {
        NSURL *base = [NSFileManager.defaultManager
            URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
        data = [NSData dataWithContentsOfFile:
            [[base URLByAppendingPathComponent:@"LCAnimeTheme/settings.json"] path]];
    }
    if (!data) { return 0; }
    NSDictionary *d = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![d isKindOfClass:NSDictionary.class]) { return 0; }
    if ([d[@"configRevision"] integerValue] < 5) { return 0; }
    NSInteger style = [d[@"popupStyle"] integerValue];
    return (style >= 0 && style <= 3) ? style : 0;
}
static UIColor *LCATGlassRGB(CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    return [UIColor colorWithRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:a];
}
// 各样式配色：卡 tint/描边、标题、正文、按钮底/字、preferred 实心色。
static UIColor *LCATGlassCardTint(NSInteger s) {
    switch (s) {
        case 1: return [UIColor colorWithWhite:0.05 alpha:0.62];
        case 2: return [UIColor colorWithWhite:1.0 alpha:0.84];
        case 3: return LCATGlassRGB(255, 240, 246, 0.78);
        default: return [UIColor colorWithWhite:1.0 alpha:0.40];
    }
}
static UIColor *LCATGlassCardBorder(NSInteger s) {
    switch (s) {
        case 1: return [UIColor colorWithWhite:1.0 alpha:0.22];
        case 2: return [UIColor colorWithWhite:0.0 alpha:0.08];
        case 3: return LCATGlassRGB(255, 183, 213, 1.0);
        default: return [UIColor colorWithWhite:1.0 alpha:0.90];
    }
}
static UIColor *LCATGlassTitleColor(NSInteger s) {
    switch (s) {
        case 1: return UIColor.whiteColor;
        case 2: return [UIColor colorWithWhite:0.07 alpha:1.0];
        case 3: return LCATGlassRGB(231, 84, 128, 1.0);
        default: return UIColor.systemBlueColor;
    }
}
static UIColor *LCATGlassBodyColor(NSInteger s, CGFloat alpha) {
    switch (s) {
        case 1: return [UIColor colorWithWhite:1.0 alpha:alpha];
        case 3: return LCATGlassRGB(90, 58, 68, alpha + 0.13);
        default: return [UIColor colorWithWhite:0.12 alpha:alpha];
    }
}
static UIColor *LCATGlassPreferredColor(NSInteger s) {
    return s == 3 ? LCATGlassRGB(255, 122, 168, 1.0) : UIColor.systemBlueColor;
}
static UIColor *LCATGlassButtonTint(NSInteger s, BOOL destructive) {
    if (destructive) {
        return [UIColor.systemRedColor colorWithAlphaComponent:s == 1 ? 0.18 : 0.07];
    }
    switch (s) {
        case 1: return [UIColor colorWithWhite:1.0 alpha:0.12];
        case 2: return [UIColor colorWithWhite:0.0 alpha:0.04];
        case 3: return LCATGlassRGB(255, 122, 168, 0.12);
        default: return [UIColor colorWithWhite:1.0 alpha:0.10];
    }
}
static UIColor *LCATGlassButtonTitleColor(NSInteger s, BOOL destructive) {
    if (destructive) {
        return s == 1 ? LCATGlassRGB(255, 105, 97, 1.0) : UIColor.systemRedColor;
    }
    switch (s) {
        case 1: return UIColor.whiteColor;
        case 3: return LCATGlassRGB(194, 67, 123, 1.0);
        default: return [UIColor colorWithWhite:0.08 alpha:1.0];
    }
}
static UIColor *LCATGlassButtonBorder(NSInteger s) {
    switch (s) {
        case 1: return [UIColor colorWithWhite:1.0 alpha:0.22];
        case 2: return [UIColor colorWithWhite:0.0 alpha:0.08];
        case 3: return LCATGlassRGB(255, 183, 213, 0.85);
        default: return [UIColor colorWithWhite:1.0 alpha:0.90];
    }
}
// 顶部镜面高光：原生玻璃的折射亮边，旧系统靠它补清透感。
// 用 UIView 承载渐变层并以约束贴满宿主（CALayer.autoresizingMask
// 在 iOS 17 SDK 不可用），尺寸随宿主布局自动同步。
@interface LCATGlassSpecularView : UIView
@end
@implementation LCATGlassSpecularView
+ (Class)layerClass { return CAGradientLayer.class; }
@end
static void LCATGlassAddSpecular(UIView *host, CGFloat radius) {
    LCATGlassSpecularView *sheen = [[LCATGlassSpecularView alloc] init];
    CAGradientLayer *gradient = (CAGradientLayer *)sheen.layer;
    gradient.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.28].CGColor,
                        (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor];
    gradient.locations = @[@0.0, @0.45];
    gradient.cornerRadius = radius;
    gradient.cornerCurve = kCACornerCurveContinuous;
    gradient.masksToBounds = YES;
    sheen.userInteractionEnabled = NO;
    [host addSubview:sheen];
    LCATGlassPin(sheen, host);
}
// 调用方富文本多按旧深色卡写白字：近白灰阶色换黑字，彩色（链接等）保留；
// 字体统一圆润设计，保留原字号与粗细。
static NSAttributedString *LCATGlassNormalizedText(NSAttributedString *text, BOOL dark) {
    if (!text.length) { return text; }
    NSMutableAttributedString *result = [text mutableCopy];
    NSRange full = NSMakeRange(0, result.length);
    // 先收集再改，避免枚举中改属性。
    NSMutableArray<NSArray *> *changes = [NSMutableArray array];
    [result enumerateAttributesInRange:full options:0
        usingBlock:^(NSDictionary<NSAttributedStringKey, id> *attrs, NSRange range, BOOL *stop) {
        UIColor *color = attrs[NSForegroundColorAttributeName];
        CGFloat r = 0, g = 0, b = 0, a = 1;
        if ([color getRed:&r green:&g blue:&b alpha:&a]) {
            CGFloat hi = MAX(r, MAX(g, b)), lo = MIN(r, MIN(g, b));
            // 浅色卡：近白灰阶换黑字；深色卡反之，近黑灰阶换白字。
            // 彩色（红版本号/链接等）两种都不动。
            if (!dark && hi > 0.7 && hi - lo < 0.12) {
                [changes addObject:@[NSForegroundColorAttributeName,
                    [UIColor colorWithWhite:0.08 alpha:MAX(0.45, a * 0.88)],
                    [NSValue valueWithRange:range]]];
            } else if (dark && hi < 0.35 && hi - lo < 0.12) {
                [changes addObject:@[NSForegroundColorAttributeName,
                    [UIColor colorWithWhite:1.0 alpha:MAX(0.55, a * 0.92)],
                    [NSValue valueWithRange:range]]];
            }
        }
        UIFont *font = attrs[NSFontAttributeName];
        if (font) {
            [changes addObject:@[NSFontAttributeName, LCATGlassRounded(font),
                [NSValue valueWithRange:range]]];
        }
    }];
    for (NSArray *change in changes) {
        [result addAttribute:change[0] value:change[1]
                       range:[change[2] rangeValue]];
    }
    // 调用方已排好的段落样式（缩进/段距）保留，只给没样式的范围补默认。
    NSMutableParagraphStyle *paragraph = [[NSMutableParagraphStyle alloc] init];
    paragraph.lineSpacing = 4.0;
    paragraph.paragraphSpacing = 5.0;
    NSMutableArray<NSValue *> *plainRanges = [NSMutableArray array];
    [result enumerateAttribute:NSParagraphStyleAttributeName inRange:full options:0
        usingBlock:^(id value, NSRange range, BOOL *stop) {
        if (!value) { [plainRanges addObject:[NSValue valueWithRange:range]]; }
    }];
    for (NSValue *range in plainRanges) {
        [result addAttribute:NSParagraphStyleAttributeName value:paragraph
                       range:range.rangeValue];
    }
    // 恢复/更新弹窗：「请打开」起整段红字
    NSRange redStart = [result.string rangeOfString:@"请打开"];
    if (redStart.location != NSNotFound) {
        NSRange redEnd = [result.string rangeOfString:@"签名完成前，新版本不会被加载。"];
        NSUInteger redLimit = redEnd.location == NSNotFound ? result.length : NSMaxRange(redEnd);
        if (redLimit > redStart.location) {
            [result addAttribute:NSForegroundColorAttributeName
                           value:[UIColor colorWithRed:224/255.0 green:49/255.0 blue:49/255.0 alpha:1.0]
                           range:NSMakeRange(redStart.location, redLimit - redStart.location)];
        }
    }
    return result;
}

// 说明/简介类弹窗统一模板（同首次弹窗）：主标题蓝（标题色规则），
// 主要小标题红加粗加冒号，正文统一 • 小圆点条目。普通确认弹窗
// 不走这里，只保留蓝标题，不强加小标题。更新弹窗的简介正文整段
// 红字（含圆点与完整更新说明）；版本行、主标题、按钮颜色不变。
static UIColor *LCATGlassTemplateRed(void) {
    return [UIColor colorWithRed:224/255.0 green:49/255.0 blue:49/255.0 alpha:1.0];
}
static BOOL LCATGlassIsUpdatePopupTitle(NSString *title) {
    if (!title.length) { return NO; }
    NSArray<NSString *> *keys = @[@"发现插件更新", @"更新说明",
        @"Update Available", @"Release Notes"];
    for (NSString *key in keys) {
        if ([title containsString:key]) { return YES; }
    }
    return NO;
}
static BOOL LCATGlassIsExplanatoryTitle(NSString *title) {
    if (!title.length) { return NO; }
    NSArray<NSString *> *keys = @[@"说明", @"简介", @"诊断信息", @"更新内容",
        @"发现插件更新", @"源视图设置", @"Release Notes", @"Diagnostic",
        @"Update Available"];
    for (NSString *key in keys) {
        if ([title containsString:key]) { return YES; }
    }
    return NO;
}
static NSMutableParagraphStyle *LCATGlassTemplateHeadingStyle(BOOL first) {
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    style.lineSpacing = 3.0;
    style.paragraphSpacing = 8.0;
    style.paragraphSpacingBefore = first ? 0.0 : 14.0;
    return style;
}
static NSMutableParagraphStyle *LCATGlassTemplateBulletStyle(void) {
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    style.lineSpacing = 3.0;
    style.paragraphSpacing = 7.0;
    style.firstLineHeadIndent = 0.0;
    style.headIndent = 15.0;
    return style;
}
static BOOL LCATGlassLineIsHeading(NSString *line) {
    NSString *t = [line stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceCharacterSet]];
    if (!t.length || t.length > 28) { return NO; }
    if ([t hasPrefix:@"#"]) { return YES; }
    NSArray<NSString *> *known = @[@"本版更新", @"悬浮按钮使用说明", @"使用说明",
        @"更新内容", @"更新说明", @"诊断结果", @"说明", @"简介", @"What's Changed",
        @"What’s Changed", @"Changes", @"Features", @"Fixes"];
    for (NSString *k in known) {
        if ([t isEqualToString:k] || [t isEqualToString:[k stringByAppendingString:@"："]] ||
            [t isEqualToString:[k stringByAppendingString:@":"]]) { return YES; }
    }
    // 短行以冒号结尾且不含句号，视为小标题（如「新增：」）。
    return ([t hasSuffix:@"："] || [t hasSuffix:@":"]) &&
           ![t containsString:@"。"] && ![t containsString:@"http"];
}
static NSString *LCATGlassHeadingText(NSString *line) {
    NSString *t = [line stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceCharacterSet]];
    while ([t hasPrefix:@"#"]) { t = [t substringFromIndex:1]; }
    t = [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    while ([t hasSuffix:@"："] || [t hasSuffix:@":"]) {
        t = [t substringToIndex:t.length - 1];
    }
    return [t stringByAppendingString:
        [t canBeConvertedToEncoding:NSASCIIStringEncoding] ? @":" : @"："];
}
static NSString *LCATGlassBulletText(NSString *line) {
    NSString *t = [line stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceCharacterSet]];
    // 省略行（……等 N 项）不加圆点。
    if ([t hasPrefix:@"\u2026"]) { return t; }
    for (NSString *prefix in @[@"• ", @"•", @"- ", @"* ", @"· "]) {
        if ([t hasPrefix:prefix]) {
            t = [[t substringFromIndex:prefix.length]
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            break;
        }
    }
    // 有序列表统一改小圆点。
    NSUInteger i = 0;
    while (i < t.length && [t characterAtIndex:i] >= '0' &&
           [t characterAtIndex:i] <= '9') { i++; }
    if (i > 0 && i + 1 < t.length &&
        ([t characterAtIndex:i] == '.' || [t characterAtIndex:i] == 0x3001) &&
        [t characterAtIndex:i + 1] == ' ') {
        t = [[t substringFromIndex:i + 2]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    }
    return [@"• " stringByAppendingString:t];
}
static void LCATGlassAppendTemplateLine(NSMutableAttributedString *out,
                                        NSString *text, BOOL heading,
                                        BOOL first, NSInteger style,
                                        BOOL bodyRed) {
    if (out.length) {
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n"]];
    }
    UIFont *font = LCATGlassRoundedFont(heading ? 16.0 : 15.0,
        heading ? UIFontWeightBold : UIFontWeightRegular);
    UIColor *color = (heading || bodyRed) ? LCATGlassTemplateRed()
                                          : LCATGlassBodyColor(style, 0.88);
    NSParagraphStyle *para = heading ? LCATGlassTemplateHeadingStyle(first)
                                     : LCATGlassTemplateBulletStyle();
    [out appendAttributedString:[[NSAttributedString alloc] initWithString:text
        attributes:@{NSFontAttributeName: font,
                     NSForegroundColorAttributeName: color,
                     NSParagraphStyleAttributeName: para}]];
}
static NSAttributedString *LCATGlassTemplateText(NSString *text,
                                                 NSString *defaultHeading,
                                                 NSInteger style, BOOL bodyRed) {
    NSString *trimmed = [text stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!trimmed.length) { return nil; }
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *raw in [trimmed componentsSeparatedByString:@"\n"]) {
        NSString *line = [raw stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
        if (line.length) { [lines addObject:line]; }
    }
    BOOL hasHeading = NO;
    for (NSString *line in lines) {
        if (LCATGlassLineIsHeading(line)) { hasHeading = YES; break; }
    }
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
    if (!hasHeading && defaultHeading.length) {
        LCATGlassAppendTemplateLine(out, LCATGlassHeadingText(defaultHeading),
                                    YES, YES, style, bodyRed);
    }
    for (NSString *line in lines) {
        BOOL heading = LCATGlassLineIsHeading(line);
        LCATGlassAppendTemplateLine(out,
            heading ? LCATGlassHeadingText(line) : LCATGlassBulletText(line),
            heading, out.length == 0, style, bodyRed);
    }
    return out;
}
// 富文本说明（Markdown 更新说明等）：逐行套模板，保留行内加粗/链接；
// 大字号行或短冒号行识别为小标题。preserveFirstLine 用于
// 「发现插件更新」的版本行，版本行后补「更新说明：」小标题。
static NSAttributedString *LCATGlassTemplateAttributed(NSAttributedString *text,
                                                       NSString *defaultHeading,
                                                       BOOL preserveFirstLine,
                                                       NSInteger style,
                                                       BOOL bodyRed) {
    if (!text.length) { return text; }
    // 首次弹窗已是模板排版，不重复套。
    if ([text.string containsString:@"本版更新："] ||
        [text.string containsString:@"悬浮按钮使用说明："]) {
        return LCATGlassNormalizedText(text, style == 1);
    }
    NSMutableArray<NSAttributedString *> *lines = [NSMutableArray array];
    NSUInteger start = 0;
    for (NSUInteger i = 0; i <= text.length; i++) {
        if (i == text.length || [text.string characterAtIndex:i] == '\n') {
            NSAttributedString *line = [text attributedSubstringFromRange:
                NSMakeRange(start, i - start)];
            NSString *plain = [line.string stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceCharacterSet]];
            if (plain.length) { [lines addObject:line]; }
            start = i + 1;
        }
    }
    if (!lines.count) { return text; }
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
    NSUInteger index = 0;
    if (preserveFirstLine) {
        NSMutableAttributedString *first = [lines[0] mutableCopy];
        [first addAttribute:NSParagraphStyleAttributeName
                      value:LCATGlassTemplateBulletStyle()
                      range:NSMakeRange(0, first.length)];
        [out appendAttributedString:first];
        index = 1;
        if (lines.count > 1 && defaultHeading.length) {
            LCATGlassAppendTemplateLine(out, LCATGlassHeadingText(defaultHeading),
                                        YES, NO, style, bodyRed);
        }
    } else {
        BOOL hasHeading = NO;
        for (NSAttributedString *line in lines) {
            UIFont *font = [line attribute:NSFontAttributeName atIndex:0
                             effectiveRange:nil];
            if (LCATGlassLineIsHeading(line.string) ||
                (font && font.pointSize >= 17.0)) { hasHeading = YES; break; }
        }
        if (!hasHeading && defaultHeading.length) {
            LCATGlassAppendTemplateLine(out, LCATGlassHeadingText(defaultHeading),
                                        YES, YES, style, bodyRed);
        }
    }
    for (; index < lines.count; index++) {
        NSAttributedString *line = lines[index];
        NSString *plain = [line.string stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
        UIFont *font = [line attribute:NSFontAttributeName atIndex:0
                         effectiveRange:nil];
        BOOL heading = LCATGlassLineIsHeading(plain) ||
                       (font && font.pointSize >= 17.0 && plain.length <= 40);
        if (heading) {
            LCATGlassAppendTemplateLine(out, LCATGlassHeadingText(plain),
                                        YES, out.length == 0, style, bodyRed);
        } else {
            if (out.length) {
                [out appendAttributedString:[[NSAttributedString alloc]
                    initWithString:@"\n"]];
            }
            NSString *bullet = LCATGlassBulletText(plain);
            NSMutableAttributedString *body = [[NSMutableAttributedString alloc]
                initWithString:bullet attributes:@{
                    NSFontAttributeName: LCATGlassRoundedFont(15.0, UIFontWeightRegular),
                    NSForegroundColorAttributeName: bodyRed
                        ? LCATGlassTemplateRed()
                        : LCATGlassBodyColor(style, 0.88),
                    NSParagraphStyleAttributeName: LCATGlassTemplateBulletStyle(),
                }];
            // 保留原行内链接/加粗：把原属性按去前缀后的偏移叠回正文。
            NSString *core = [bullet substringFromIndex:2];
            NSRange coreRange = [plain rangeOfString:core];
            if (coreRange.location != NSNotFound && core.length) {
                [line enumerateAttributesInRange:coreRange options:0
                    usingBlock:^(NSDictionary *attrs, NSRange range, BOOL *stop) {
                    for (NSAttributedStringKey key in attrs) {
                        if ([key isEqualToString:NSParagraphStyleAttributeName]) continue;
                        if ([key isEqualToString:NSForegroundColorAttributeName]) {
                            // 更新弹窗简介整段红字：原行内颜色（摘录灰字/
                            // 链接色等）不叠回，加粗与链接属性仍保留。
                            if (bodyRed) continue;
                            UIColor *c = attrs[key];
                            CGFloat r=0,g=0,b=0,a=1;
                            // 近白灰阶是旧深色卡字色，浅色卡上换正文色。
                            if ([c getRed:&r green:&g blue:&b alpha:&a] &&
                                MAX(r,MAX(g,b)) - MIN(r,MIN(g,b)) < 0.12) continue;
                        }
                        if ([key isEqualToString:NSFontAttributeName]) {
                            UIFont *f = attrs[key];
                            BOOL bold = (f.fontDescriptor.symbolicTraits &
                                         UIFontDescriptorTraitBold) != 0;
                            if (!bold) continue;
                            [body addAttribute:key
                                value:LCATGlassRoundedFont(15.0, UIFontWeightBold)
                                range:NSMakeRange(range.location - coreRange.location + 2,
                                                  range.length)];
                            continue;
                        }
                        [body addAttribute:key value:attrs[key]
                            range:NSMakeRange(range.location - coreRange.location + 2,
                                              range.length)];
                    }
                }];
            }
            [out appendAttributedString:body];
        }
    }
    return out;
}
static NSString *LCATGlassDefaultHeading(NSString *title) {
    if ([title containsString:@"Diagnostic"]) { return @"Diagnostic Results"; }
    if ([title containsString:@"Update Available"] ||
        [title containsString:@"Release Notes"]) { return @"Release Notes"; }
    if ([title containsString:@"诊断"]) { return @"诊断结果"; }
    if ([title containsString:@"发现插件更新"]) { return @"更新内容"; }
    if ([title containsString:@"更新说明"] ||
        [title containsString:@"Release Notes"]) { return @"更新说明"; }
    if ([title containsString:@"简介"]) { return @"简介"; }
    return @"说明";
}

// 统一正文排版：长正文自动分段，短提示不动。按句（。！？与英文
// ". "）空行分段，分号后换行，短冒号引出长说明时冒号后换行，
// " · " 列表逐行（版本行含 → 的不拆），路径/链接单独一行。
// 已有换行的逐段处理，不破坏调用方排好的列表/版本行。
static NSString *LCATGlassReflowParagraph(NSString *para, BOOL wholeMessage) {
    if (para.length < 36) { return para; }
    NSMutableString *out = [NSMutableString stringWithCapacity:para.length + 16];
    NSUInteger len = para.length;
    BOOL colonBroken = NO;
    for (NSUInteger i = 0; i < len; i++) {
        unichar c = [para characterAtIndex:i];
        // 路径/链接单独一行：前面已有说明文字时在它前面换行。
        if ((c == '/' || c == 'h') && out.length >= 4 &&
            ![out hasSuffix:@"\n"]) {
            NSString *rest = [para substringFromIndex:i];
            BOOL isPath = [rest hasPrefix:@"/var/"] || [rest hasPrefix:@"/private/"] ||
                          [rest hasPrefix:@"/Applications/"];
            BOOL isURL = [rest hasPrefix:@"https://"] || [rest hasPrefix:@"http://"];
            unichar prev = [para characterAtIndex:i - 1];
            if ((isPath || isURL) && (prev == ' ' || prev == ':' || prev == 0xFF1A)) {
                if (prev == ' ') { [out deleteCharactersInRange:NSMakeRange(out.length - 1, 1)]; }
                [out appendString:@"\n"];
            }
        }
        [out appendFormat:@"%C", c];
        NSUInteger rest = len - i - 1;
        if (c == 0x3002 || c == 0xFF01 || c == 0xFF1F) { // 。！？
            // 句号分段：两侧都够长才空行，避免短句被拆碎。
            if (len >= 40 && i >= 8 && rest >= 10) {
                unichar next = [para characterAtIndex:i + 1];
                if (next != '\n' && next != 0x300D && next != 0xFF09 && next != 0x3002) {
                    [out appendString:@"\n\n"];
                    if (next == ' ') { i++; }
                }
            }
        } else if (c == 0xFF1B || c == ';') { // ；;
            if (i >= 8 && rest >= 8) {
                [out appendString:@"\n"];
                if (i + 1 < len && [para characterAtIndex:i + 1] == ' ') { i++; }
            }
        } else if (c == '.' && len >= 48 && i >= 12 && rest >= 14 &&
                   i + 2 < len && [para characterAtIndex:i + 1] == ' ') {
            // 英文句号：后接大写字母才分段，避开小数/缩写/文件名。
            unichar next = [para characterAtIndex:i + 2];
            unichar prev = [para characterAtIndex:i - 1];
            if (next >= 'A' && next <= 'Z' && prev >= 'a' && prev <= 'z') {
                [out appendString:@"\n\n"];
                i++; // 跳过句后空格
            }
        } else if ((c == 0xFF1A || c == ':') && !colonBroken &&
                   len >= 48 && i >= 2 && i <= 12 && rest >= 24 &&
                   ![para containsString:@" · "]) {
            // 短冒号引出长说明：冒号后换行。时间/路径/链接不拆
            // （路径链接由上面的单独一行规则处理）。
            unichar next = [para characterAtIndex:i + 1];
            BOOL digitTime = (c == ':' && next >= '0' && next <= '9');
            if (!digitTime && next != '/' && next != '\n') {
                [out appendString:@"\n"];
                colonBroken = YES;
                if (next == ' ') { i++; }
            }
        }
    }
    NSString *result = out;
    // " · " 列表逐行：仅整条消息单行且非版本行时拆。
    if (wholeMessage && ![result containsString:@"\n"] &&
        ![result containsString:@"→"] &&
        [result componentsSeparatedByString:@" · "].count >= 3) {
        result = [result stringByReplacingOccurrencesOfString:@"  ·  " withString:@"\n"];
        result = [result stringByReplacingOccurrencesOfString:@" · " withString:@"\n"];
    }
    return result;
}
static NSString *LCATGlassReflowedMessage(NSString *text) {
    if (!text.length) { return text; }
    NSString *trimmed = [text stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length < 36) { return trimmed; }
    BOOL whole = ![trimmed containsString:@"\n"];
    NSMutableArray<NSString *> *paras = [NSMutableArray array];
    for (NSString *para in [trimmed componentsSeparatedByString:@"\n"]) {
        NSString *p = [para stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
        [paras addObject:LCATGlassReflowParagraph(p, whole)];
    }
    NSString *joined = [paras componentsJoinedByString:@"\n"];
    // 连续空行最多保留一个。
    while ([joined containsString:@"\n\n\n"]) {
        joined = [joined stringByReplacingOccurrencesOfString:@"\n\n\n" withString:@"\n\n"];
    }
    return joined;
}
// 恢复默认确认弹窗（悬浮球「恢复所有默认设置？」/主题「恢复主题与布局默认？」）
// 正文整段红字警示；其它弹窗不走这里。
static BOOL LCATGlassIsRestoreDefaultsTitle(NSString *title) {
    return [title containsString:@"恢复"] && [title containsString:@"默认"];
}
static NSAttributedString *LCATGlassStyledText(NSString *text, UIFont *font,
                                               UIColor *color, CGFloat kern,
                                               BOOL forceRed) {
    if (!text.length) { return nil; }
    NSMutableParagraphStyle *paragraph = [[NSMutableParagraphStyle alloc] init];
    paragraph.lineSpacing = 4.0;
    paragraph.paragraphSpacing = 5.0;
    NSMutableAttributedString *result = [[NSMutableAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
        NSKernAttributeName: @(kern),
        NSParagraphStyleAttributeName: paragraph,
    }];
    if (forceRed) {
        [result addAttribute:NSForegroundColorAttributeName
                       value:[UIColor colorWithRed:224/255.0 green:49/255.0 blue:49/255.0 alpha:1.0]
                       range:NSMakeRange(0, result.length)];
        return result;
    }
    NSRange redStart = [text rangeOfString:@"请打开"];
    if (redStart.location != NSNotFound) {
        NSRange redEnd = [text rangeOfString:@"签名完成前，新版本不会被加载。"];
        NSUInteger redLimit = redEnd.location == NSNotFound ? text.length : NSMaxRange(redEnd);
        if (redLimit > redStart.location) {
            [result addAttribute:NSForegroundColorAttributeName
                           value:[UIColor colorWithRed:224/255.0 green:49/255.0 blue:49/255.0 alpha:1.0]
                           range:NSMakeRange(redStart.location, redLimit - redStart.location)];
        }
    }
    return result;
}

@interface LCATGlassAlertAction ()
@property (nonatomic, copy, readwrite, nullable) NSString *title;
@property (nonatomic, readwrite) LCATGlassAlertActionStyle style;
@property (nonatomic, copy, nullable) LCATGlassAlertActionHandler handler;
@end

@implementation LCATGlassAlertAction
+ (instancetype)actionWithTitle:(NSString *)title
                          style:(LCATGlassAlertActionStyle)style
                        handler:(LCATGlassAlertActionHandler)handler {
    LCATGlassAlertAction *action = [[self alloc] init];
    action.title = title;
    action.style = style;
    action.handler = handler;
    action.enabled = YES;
    return action;
}
@end

@interface LCATGlassAlertController () <UITextFieldDelegate>
@property (nonatomic, readwrite) LCATGlassAlertStyle preferredStyle;
@property (nonatomic, strong) NSMutableArray<LCATGlassAlertAction *> *mutableActions;
@property (nonatomic, strong) NSMutableArray<UITextField *> *mutableTextFields;
@property (nonatomic, strong, nullable) NSAttributedString *notesAttributedText;
@property (nonatomic, copy, nullable) NSString *notesPlainText;
@property (nonatomic, copy, nullable) NSString *notesDoneTitle;
@property (nonatomic, strong, nullable) UILabel *messageLabel;
@property (nonatomic, strong, nullable) UIView *cardView;
@property (nonatomic, strong, nullable) NSLayoutConstraint *cardCenterY;
@property (nonatomic, strong, nullable) UIStackView *contentStack;
@property (nonatomic, strong, nullable) UIView *actionAreaView;
@property (nonatomic) NSInteger popupStyleValue; // -1 未解析
- (void)rebuildActionArea;
@end

@implementation LCATGlassAlertController

+ (instancetype)alertControllerWithTitle:(NSString *)title
                                 message:(NSString *)message
                          preferredStyle:(LCATGlassAlertStyle)preferredStyle {
    LCATGlassAlertController *controller = [[self alloc] init];
    controller.title = title;
    controller.message = message;
    controller.preferredStyle = preferredStyle;
    return controller;
}

+ (instancetype)notesControllerWithTitle:(NSString *)title
                          attributedText:(NSAttributedString *)attributedText
                               plainText:(NSString *)plainText
                               doneTitle:(NSString *)doneTitle {
    LCATGlassAlertController *controller = [self alertControllerWithTitle:title
                                                                     message:nil
                                                              preferredStyle:LCATGlassAlertStyleAlert];
    controller.notesAttributedText = attributedText;
    controller.notesPlainText = plainText;
    controller.notesDoneTitle = doneTitle;
    return controller;
}

- (instancetype)init {
    if ((self = [super init])) {
        _popupStyleValue = -1;
        _mutableActions = [NSMutableArray array];
        _mutableTextFields = [NSMutableArray array];
        self.modalPresentationStyle = UIModalPresentationOverFullScreen;
        self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    }
    return self;
}

- (NSInteger)resolvedPopupStyle {
    if (self.popupStyleValue < 0) { self.popupStyleValue = LCATGlassPopupStyle(); }
    return self.popupStyleValue;
}
- (NSArray<LCATGlassAlertAction *> *)actions { return [self.mutableActions copy]; }
- (NSArray<UITextField *> *)textFields {
    return self.mutableTextFields.count ? [self.mutableTextFields copy] : nil;
}
- (void)addAction:(LCATGlassAlertAction *)action {
    if (!action) { return; }
    [self.mutableActions addObject:action];
    // 呈现后才加按钮（旧调用顺序）也要立刻显示，不能只进数组。
    if (self.isViewLoaded) { [self rebuildActionArea]; }
}
- (void)setShowsActivityIndicator:(BOOL)showsActivityIndicator {
    _showsActivityIndicator = showsActivityIndicator;
    if (self.isViewLoaded) { [self rebuildActionArea]; }
}
- (void)setPreferredAction:(LCATGlassAlertAction *)preferredAction {
    _preferredAction = preferredAction;
    if (self.isViewLoaded) { [self rebuildActionArea]; }
}
- (void)addTextFieldWithConfigurationHandler:(void (^)(UITextField *))configurationHandler {
    NSInteger style = [self resolvedPopupStyle];
    UITextField *field = [[UITextField alloc] init];
    field.borderStyle = UITextBorderStyleNone;
    field.backgroundColor = style == 1 ? [UIColor colorWithWhite:1.0 alpha:0.12]
        : style == 3 ? [UIColor colorWithWhite:1.0 alpha:0.55]
                     : [UIColor colorWithWhite:1.0 alpha:0.16];
    field.layer.borderWidth = 0.5;
    field.layer.borderColor = LCATGlassButtonBorder(style).CGColor;
    field.textColor = style == 1 ? UIColor.whiteColor
                                 : [UIColor colorWithWhite:0.08 alpha:1.0];
    field.tintColor = LCATGlassPreferredColor(style);
    field.layer.cornerRadius = 14.0;
    field.layer.cornerCurve = kCACornerCurveContinuous;
    field.font = LCATGlassRoundedFont(16.0, UIFontWeightRegular);
    field.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 14, 1)];
    field.leftViewMode = UITextFieldViewModeAlways;
    field.rightView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 14, 1)];
    field.rightViewMode = UITextFieldViewModeAlways;
    field.delegate = self;
    if (configurationHandler) { configurationHandler(field); }
    // 配置回调可能改了外观字段；按卡片深浅保证文字可见。
    if (style == 1) {
        if (!field.textColor || [field.textColor isEqual:UIColor.blackColor]) {
            field.textColor = UIColor.whiteColor;
        }
    } else if (!field.textColor || [field.textColor isEqual:UIColor.whiteColor]) {
        field.textColor = [UIColor colorWithWhite:0.08 alpha:1.0];
    }
    [self.mutableTextFields addObject:field];
}

- (void)setMessage:(NSString *)message {
    _message = [message copy];
    if (self.messageLabel && !self.attributedMessage) {
        NSInteger style = [self resolvedPopupStyle];
        self.messageLabel.attributedText = LCATGlassIsExplanatoryTitle(self.title)
            ? LCATGlassTemplateText(message, LCATGlassDefaultHeading(self.title), style,
                                    LCATGlassIsUpdatePopupTitle(self.title))
            : LCATGlassStyledText(LCATGlassReflowedMessage(message),
                LCATGlassRoundedFont(15.0, UIFontWeightRegular),
                LCATGlassBodyColor(style, 0.72), 0.2,
                LCATGlassIsRestoreDefaultsTitle(self.title));
    }
}
- (void)setAttributedMessage:(NSAttributedString *)attributedMessage {
    _attributedMessage = [attributedMessage copy];
    if (self.messageLabel && attributedMessage) {
        NSInteger style = [self resolvedPopupStyle];
        self.messageLabel.attributedText = LCATGlassIsExplanatoryTitle(self.title)
            ? LCATGlassTemplateAttributed(attributedMessage,
                LCATGlassDefaultHeading(self.title),
                ([self.title containsString:@"发现插件更新"] ||
                    [self.title containsString:@"Update Available"]), style,
                LCATGlassIsUpdatePopupTitle(self.title))
            : LCATGlassNormalizedText(attributedMessage, style == 1);
    }
}

#pragma mark - 呈现

- (void)viewDidLoad {
    [super viewDidLoad];
    NSInteger style = [self resolvedPopupStyle];
    BOOL dark = style == 1;
    self.view.backgroundColor = [UIColor colorWithWhite:0.0 alpha:dark ? 0.28 : 0.12];
    self.view.overrideUserInterfaceStyle = dark ? UIUserInterfaceStyleDark
                                                 : UIUserInterfaceStyleLight;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                          action:@selector(dimTapped:)];
    tap.cancelsTouchesInView = NO;
    [self.view addGestureRecognizer:tap];

    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.layer.cornerRadius = 28.0;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.layer.masksToBounds = NO;
    card.layer.borderWidth = style == 3 ? 1.5 : 0.75;
    card.backgroundColor = UIColor.clearColor;
    card.overrideUserInterfaceStyle = dark ? UIUserInterfaceStyleDark
                                           : UIUserInterfaceStyleLight;
    card.layer.borderColor = LCATGlassCardBorder(style).CGColor;
    card.layer.shadowColor = UIColor.blackColor.CGColor;
    card.layer.shadowOpacity = 0.14;
    card.layer.shadowRadius = 24.0;
    card.layer.shadowOffset = CGSizeMake(0, 10);
    [self.view addSubview:card];
    self.cardView = card;

    // 原生液态玻璃加厚：UIGlassEffect Regular + 样式 tint（液态玻璃
    // 白 0.40，底下文字与彩色图标不透出，边缘折射高光保留）。
    UIVisualEffect *effect = LCATGlassEffectStyled(LCATGlassCardTint(style), NO, dark);
    UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:effect];
    glass.backgroundColor = UIColor.clearColor;
    glass.layer.cornerRadius = 28.0;
    glass.layer.cornerCurve = kCACornerCurveContinuous;
    glass.layer.masksToBounds = YES;
    [card addSubview:glass];
    LCATGlassAddSpecular(glass.contentView, 28.0);
    LCATGlassPin(glass, card);

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12.0;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:stack];
    self.contentStack = stack;

    if (self.title.length) {
        UILabel *titleLabel = [[UILabel alloc] init];
        // 标题色随弹窗样式：液态玻璃系统蓝、深色磨砂白、
        // 浅色清透黑、二次元星框粉。
        titleLabel.attributedText = LCATGlassStyledText(self.title,
            LCATGlassRoundedFont(20.0, UIFontWeightBold),
            LCATGlassTitleColor(style), 0.3, NO);
        titleLabel.numberOfLines = 0;
        titleLabel.textAlignment = [self.title containsString:@"更新内容"] ? NSTextAlignmentCenter : NSTextAlignmentLeft;
        [stack addArrangedSubview:titleLabel];
    }

    BOOL isNotes = self.notesAttributedText.length || self.notesPlainText.length;
    if (isNotes) {
        UITextView *textView = [[UITextView alloc] init];
        textView.editable = NO;
        textView.selectable = YES;
        textView.backgroundColor = UIColor.clearColor;
        textView.textColor = LCATGlassBodyColor(style, 0.82);
        textView.font = LCATGlassRoundedFont(15.0, UIFontWeightRegular);
        textView.tintColor = LCATGlassPreferredColor(style);
        if (LCATGlassIsUpdatePopupTitle(self.title)) {
            // 完整更新说明整段红字，链接也红（保留下划线可点提示）。
            textView.linkTextAttributes = @{
                NSForegroundColorAttributeName: LCATGlassTemplateRed(),
                NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle),
            };
        }
        textView.textContainerInset = UIEdgeInsetsZero;
        textView.textContainer.lineFragmentPadding = 0;
        if (self.notesAttributedText.length) {
            textView.attributedText = LCATGlassTemplateAttributed(
                self.notesAttributedText, LCATGlassDefaultHeading(self.title),
                NO, style, LCATGlassIsUpdatePopupTitle(self.title));
        } else {
            textView.attributedText = LCATGlassTemplateText(
                self.notesPlainText, LCATGlassDefaultHeading(self.title), style,
                LCATGlassIsUpdatePopupTitle(self.title));
        }
        // 按内容定高：只给 min/max 时 stack 会把正文压到最低 60，
        // 十条更新内容只露两行、要在小窗口里滑。量出正文实际高度
        // 后定高（封顶 420，超长才滚动），一次看全。
        CGFloat notesWidth = MIN(360.0, UIScreen.mainScreen.bounds.size.width - 40.0) - 44.0;
        CGFloat fitHeight = ceil([textView.attributedText
            boundingRectWithSize:CGSizeMake(notesWidth, CGFLOAT_MAX)
                         options:NSStringDrawingUsesLineFragmentOrigin |
                                 NSStringDrawingUsesFontLeading
                         context:nil].size.height);
        CGFloat notesHeight = MIN(420.0, MAX(60.0, fitHeight));
        textView.scrollEnabled = fitHeight > 420.0;
        textView.bounces = textView.scrollEnabled;
        [textView.heightAnchor constraintEqualToConstant:notesHeight].active = YES;
        [stack addArrangedSubview:textView];
    } else if (self.message.length || self.attributedMessage.length) {
        UILabel *messageLabel = [[UILabel alloc] init];
        messageLabel.numberOfLines = 0;
        messageLabel.textAlignment = NSTextAlignmentLeft;
        if (self.attributedMessage.length) {
            messageLabel.attributedText = LCATGlassIsExplanatoryTitle(self.title)
                ? LCATGlassTemplateAttributed(self.attributedMessage,
                    LCATGlassDefaultHeading(self.title),
                    ([self.title containsString:@"发现插件更新"] ||
                    [self.title containsString:@"Update Available"]), style,
                    LCATGlassIsUpdatePopupTitle(self.title))
                : LCATGlassNormalizedText(self.attributedMessage, dark);
        } else if (LCATGlassIsExplanatoryTitle(self.title)) {
            messageLabel.attributedText = LCATGlassTemplateText(
                self.message, LCATGlassDefaultHeading(self.title), style,
                LCATGlassIsUpdatePopupTitle(self.title));
        } else {
            messageLabel.attributedText = LCATGlassStyledText(LCATGlassReflowedMessage(self.message),
                LCATGlassRoundedFont(15.0, UIFontWeightRegular),
                LCATGlassBodyColor(style, 0.72), 0.2,
                LCATGlassIsRestoreDefaultsTitle(self.title));
        }
        self.messageLabel = messageLabel;
        UIScrollView *scroll = [[UIScrollView alloc] init];
        messageLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [scroll addSubview:messageLabel];
        [NSLayoutConstraint activateConstraints:@[
            [messageLabel.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
            [messageLabel.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
            [messageLabel.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
            [messageLabel.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
            [messageLabel.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor],
            // ScrollView 无固有高度：按正文实测高度定高，否则正文会被压没。
            [scroll.heightAnchor constraintEqualToConstant:
                MIN(300.0, ceil([messageLabel sizeThatFits:CGSizeMake(
                    MIN(360.0, UIScreen.mainScreen.bounds.size.width - 40.0) - 44.0,
                    CGFLOAT_MAX)].height))],
        ]];
        [stack addArrangedSubview:scroll];
    }

    for (UITextField *field in self.mutableTextFields) {
        field.translatesAutoresizingMaskIntoConstraints = NO;
        [field.heightAnchor constraintEqualToConstant:48.0].active = YES;
        [stack addArrangedSubview:field];
    }

    [self rebuildActionArea];

    CGFloat width = MIN(360.0, UIScreen.mainScreen.bounds.size.width - 40.0);
    self.cardCenterY = [card.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor];
    [NSLayoutConstraint activateConstraints:@[
        [card.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        self.cardCenterY,
        [card.widthAnchor constraintEqualToConstant:width],
        [card.topAnchor constraintGreaterThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:20.0],
        [card.bottomAnchor constraintLessThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-20.0],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:22.0],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-22.0],
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:22.0],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-22.0],
    ]];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(keyboardWillChangeFrame:)
                                                 name:UIKeyboardWillChangeFrameNotification
                                               object:nil];
}

- (void)rebuildActionArea {
    if (!self.contentStack) { return; }
    [self.actionAreaView removeFromSuperview];
    self.actionAreaView = nil;
    BOOL isNotes = self.notesAttributedText.length || self.notesPlainText.length;
    UIView *area = nil;
    if (self.showsActivityIndicator && !isNotes) {
        // 只有明确等待才转圈；调用方负责完成后 dismiss。
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
            initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        spinner.color = LCATGlassBodyColor([self resolvedPopupStyle], 0.8);
        [spinner startAnimating];
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[spinner]];
        row.alignment = UIStackViewAlignmentLeading;
        area = row;
    } else {
        UIStackView *buttons = [[UIStackView alloc] init];
        buttons.axis = UILayoutConstraintAxisVertical;
        buttons.spacing = 10.0;
        NSMutableArray<LCATGlassAlertAction *> *ordered = [NSMutableArray array];
        LCATGlassAlertAction *cancel = nil;
        for (LCATGlassAlertAction *action in self.mutableActions) {
            if (action == self.preferredAction) {
                // 默认选中项（如立即更新）排第一，蓝底白字实心胶囊。
                [ordered insertObject:action atIndex:0];
            } else if (action.style == LCATGlassAlertActionStyleCancel && !cancel) {
                cancel = action;
            } else {
                [ordered addObject:action];
            }
        }
        if (cancel) { [ordered addObject:cancel]; }
        if (isNotes) {
            [ordered addObject:[LCATGlassAlertAction
                actionWithTitle:self.notesDoneTitle.length ? self.notesDoneTitle : @"完成"
                          style:LCATGlassAlertActionStyleDefault handler:nil]];
        }
        if (!ordered.count) {
            // 非等待又无按钮（如已复制提示）：自动补「好」，绝不卡死。
            [ordered addObject:[LCATGlassAlertAction actionWithTitle:@"好"
                style:LCATGlassAlertActionStyleDefault handler:nil]];
        }
        for (LCATGlassAlertAction *action in ordered) {
            [buttons addArrangedSubview:[self buttonForAction:action]];
        }
        UIScrollView *buttonScroll = [[UIScrollView alloc] init];
        buttons.translatesAutoresizingMaskIntoConstraints = NO;
        [buttonScroll addSubview:buttons];
        [NSLayoutConstraint activateConstraints:@[
            [buttons.leadingAnchor constraintEqualToAnchor:buttonScroll.contentLayoutGuide.leadingAnchor],
            [buttons.trailingAnchor constraintEqualToAnchor:buttonScroll.contentLayoutGuide.trailingAnchor],
            [buttons.topAnchor constraintEqualToAnchor:buttonScroll.contentLayoutGuide.topAnchor],
            [buttons.bottomAnchor constraintEqualToAnchor:buttonScroll.contentLayoutGuide.bottomAnchor],
            [buttons.widthAnchor constraintEqualToAnchor:buttonScroll.frameLayoutGuide.widthAnchor],
            [buttonScroll.heightAnchor constraintEqualToConstant:
                MIN(360.0, ordered.count * 52.0 + (ordered.count - 1) * 10.0)],
        ]];
        area = buttonScroll;
    }
    self.actionAreaView = area;
    [self.contentStack addArrangedSubview:area];
}

- (UIButton *)buttonForAction:(LCATGlassAlertAction *)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    [button setTitle:action.title forState:UIControlStateNormal];
    button.titleLabel.font = LCATGlassRoundedFont(17.0, UIFontWeightSemibold);
    button.titleLabel.numberOfLines = 2;
    button.titleLabel.textAlignment = NSTextAlignmentCenter;
    button.contentEdgeInsets = UIEdgeInsetsMake(6, 16, 6, 16);
    button.layer.cornerRadius = 26.0;
    button.layer.cornerCurve = kCACornerCurveContinuous;
    NSInteger style = [self resolvedPopupStyle];
    button.layer.borderWidth = style == 3 ? 1.0 : 0.75;
    button.layer.borderColor = LCATGlassButtonBorder(style).CGColor;
    button.layer.shadowColor = UIColor.blackColor.CGColor;
    button.layer.shadowOpacity = 0.07;
    button.layer.shadowRadius = 8.0;
    button.layer.shadowOffset = CGSizeMake(0, 3);
    button.enabled = action.enabled;
    BOOL isPreferred = (action == self.preferredAction);
    // 默认选中项真蓝底白字实心胶囊（非蓝玻璃蓝字）；其余清透玻璃胶囊。
    UIColor *tint = nil;
    UIColor *titleColor = nil;
    if (isPreferred) {
        titleColor = UIColor.whiteColor;
        button.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.35].CGColor;
        // 按钮层无背景时阴影按矩形 bounds 投影，胶囊外会露出方形浅底；
        // 实心蓝胶囊不用投影，并裁圆角兜底。
        button.layer.shadowOpacity = 0.0;
        button.clipsToBounds = YES;
    } else if (action.style == LCATGlassAlertActionStyleDestructive) {
        tint = LCATGlassButtonTint(style, YES);
        titleColor = LCATGlassButtonTitleColor(style, YES);
    } else {
        tint = LCATGlassButtonTint(style, NO);
        titleColor = LCATGlassButtonTitleColor(style, NO);
    }
    if (isPreferred) {
        // 实心蓝底单独一层裁圆角，按钮自身阴影不被裁掉。
        UIView *solid = [[UIView alloc] init];
        solid.backgroundColor = LCATGlassPreferredColor(style);
        solid.userInteractionEnabled = NO;
        solid.layer.cornerRadius = 26.0;
        solid.layer.cornerCurve = kCACornerCurveContinuous;
        solid.layer.masksToBounds = YES;
        solid.clipsToBounds = YES;
        LCATGlassAddSpecular(solid, 26.0);
        [button insertSubview:solid atIndex:0];
        LCATGlassPin(solid, button);
    } else {
        UIVisualEffectView *capsule = [[UIVisualEffectView alloc]
            initWithEffect:LCATGlassEffectStyled(tint, YES, style == 1)];
        capsule.userInteractionEnabled = NO;
        capsule.layer.cornerRadius = 26.0;
        capsule.layer.cornerCurve = kCACornerCurveContinuous;
        capsule.layer.masksToBounds = YES;
        LCATGlassAddSpecular(capsule.contentView, 26.0);
        [button insertSubview:capsule atIndex:0];
        LCATGlassPin(capsule, button);
    }
    [button setTitleColor:titleColor forState:UIControlStateNormal];
    [button setTitleColor:isPreferred || style == 1
                              ? [UIColor colorWithWhite:1.0 alpha:0.50]
                              : [UIColor colorWithWhite:0.08 alpha:0.30]
                 forState:UIControlStateDisabled];
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:52.0].active = YES;
    __weak __typeof(self) weakSelf = self;
    [button addAction:[UIAction actionWithHandler:^(__unused UIAction *uiAction) {
        [weakSelf finishWithAction:action];
    }] forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)finishWithAction:(LCATGlassAlertAction *)action {
    [self.view endEditing:YES];
    LCATGlassAlertActionHandler handler = action.handler;
    [self dismissViewControllerAnimated:YES completion:^{
        if (handler) { handler(action); }
    }];
}

- (void)dimTapped:(UITapGestureRecognizer *)tap {
    // 与系统一致：actionSheet 点外面 = 取消；alert 不消失。
    if (self.preferredStyle != LCATGlassAlertStyleActionSheet) { return; }
    CGPoint point = [tap locationInView:self.view];
    if (CGRectContainsPoint(self.cardView.frame, point)) { return; }
    for (LCATGlassAlertAction *action in self.mutableActions) {
        if (action.style == LCATGlassAlertActionStyleCancel) {
            [self finishWithAction:action];
            return;
        }
    }
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)keyboardWillChangeFrame:(NSNotification *)note {
    CGRect end = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGFloat overlap = MAX(0.0, CGRectGetMaxY(self.view.bounds) - CGRectGetMinY(end));
    self.cardCenterY.constant = overlap > 0 ? -overlap / 2.0 : 0.0;
    [UIView animateWithDuration:0.25 animations:^{ [self.view layoutIfNeeded]; }];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.cardView.transform = CGAffineTransformMakeScale(0.92, 0.92);
    self.cardView.alpha = 0.0;
    [UIView animateWithDuration:0.28 delay:0
         usingSpringWithDamping:0.86 initialSpringVelocity:0.3
                        options:UIViewAnimationOptionCurveEaseOut animations:^{
        self.cardView.transform = CGAffineTransformIdentity;
        self.cardView.alpha = 1.0;
    } completion:nil];
    if (self.mutableTextFields.count) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.mutableTextFields.firstObject becomeFirstResponder];
        });
    }
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
@end
