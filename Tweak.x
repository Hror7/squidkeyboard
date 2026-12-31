#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <AudioToolbox/AudioToolbox.h>
#import <JavaScriptCore/JavaScriptCore.h>

// 键盘增强 KeyboardEnhance 0.3.2
//
// Mounting (redone after 0.2.0 field feedback: a second toolbar appeared at
// the top of the screen and the toolbar covered the first keyboard row):
//  - The toolbar is a SINGLE global instance. It is only ever added as a
//    subview of UIKeyboardLayoutStar (the keyboard layout view itself).
//    We never search windows and never attach to UIInputSetHostView or any
//    other view, so it cannot show up at the top of the screen or twice.
//  - The keyboard is grown by panelHeight via the BOTTOM inset of
//    +[UIKeyboardImpl deviceSpecificPaddingForInterfaceOrientation:
//    inputMode:] — the same mechanism Little12/LittleXS/Poseidon/Barmoji
//    use to create dock space, and the one inset that reliably increases
//    total keyboard height. 0.3.1 added to the TOP inset instead: the
//    toolbar and keys landed correctly (KEShiftKeyboardContent moved the
//    keyplane down), but total height did not grow, so the dock
//    (globe/clipboard icons) was pushed past the bottom edge and cut in
//    half. With bottom padding the host grows upward by panelHeight,
//    KEShiftKeyboardContent moves the keyplane down into the added
//    space, and keys/dock keep their original absolute positions; only
//    the candidate bar + toolbar sit higher. A UIKeyboardDockView hook
//    additionally self-corrects icon position/frame overflow based on
//    actual frames, in case the dock layout anchors icons to its top.
//  - Text operations go through [[UIKeyboardImpl activeInstance]
//    inputDelegate], the UITextInput object the system is already editing.
//  - Buttons are driven by an actions model (tap / 4-direction swipe /
//    long-press submenu) stored in the com.kai.keyboardenhance preferences
//    domain, editable from the settings page, hot-reloaded via Darwin
//    notification.

static NSString *const kKEDomain = @"com.kai.keyboardenhance";
static NSString *const kKEPrefsNotification = @"com.kai.keyboardenhance/prefs";

#pragma mark - Preferences

typedef struct {
    BOOL enabled;
    BOOL disableInSecure;
    BOOL haptic;
    BOOL sound;
    BOOL animate;
    CGFloat panelHeight;
    CGFloat panelTopMargin;
    CGFloat panelLeftMargin;
    NSInteger buttonNumber;      // 0 = fixed width, scrollable
    CGFloat buttonRadius;
    CGFloat buttonFontSize;
    CGFloat buttonMarginH;
    CGFloat buttonMarginV;
} KEPrefs;

static KEPrefs gPrefs;
static NSString *gPanelColorLight, *gPanelColorDark;
static NSString *gButtonColorLight, *gButtonColorDark;
static NSString *gTextColorLight, *gTextColorDark;
static NSString *gAIBaseURL, *gAIModel, *gAIKey, *gAIPrompt;
static NSArray<NSDictionary *> *gActions;
static NSDictionary<NSString *, NSString *> *gScripts;
static __weak id<UITextInput> gCachedDelegate = nil;
static NSString *gLastCleared = nil;

static NSDictionary *KEAllPrefs(void) {
    NSMutableDictionary *merged = [NSMutableDictionary dictionary];
    for (NSString *path in @[@"/var/mobile/Library/Preferences/com.kai.keyboardenhance.plist",
                             @"/var/jb/var/mobile/Library/Preferences/com.kai.keyboardenhance.plist"]) {
        NSDictionary *file = [NSDictionary dictionaryWithContentsOfFile:path];
        if (file) [merged addEntriesFromDictionary:file];
    }
    CFArrayRef keys = CFPreferencesCopyKeyList((__bridge CFStringRef)kKEDomain,
                                               kCFPreferencesCurrentUser,
                                               kCFPreferencesAnyHost);
    if (keys) {
        CFDictionaryRef values = CFPreferencesCopyMultiple(
            keys, (__bridge CFStringRef)kKEDomain,
            kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        if (values) {
            [merged addEntriesFromDictionary:(__bridge NSDictionary *)values];
            CFRelease(values);
        }
        CFRelease(keys);
    }
    return merged;
}

static void KESetPrefValue(NSString *key, id value) {
    CFPreferencesSetAppValue((__bridge CFStringRef)key,
                             (__bridge CFPropertyListRef)value,
                             (__bridge CFStringRef)kKEDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)kKEDomain);
}

static BOOL KEBoolPref(NSDictionary *p, NSString *key, BOOL def) {
    id v = p[key];
    return v ? [v boolValue] : def;
}
static CGFloat KEFloatPref(NSDictionary *p, NSString *key, CGFloat def) {
    id v = p[key];
    return v ? [v doubleValue] : def;
}
static NSString *KEStringPref(NSDictionary *p, NSString *key, NSString *def) {
    id v = p[key];
    return [v isKindOfClass:[NSString class]] && [v length] ? v : def;
}

#pragma mark - Default actions / scripts

static NSDictionary *KESub(NSString *title, NSString *action, NSString *value) {
    NSMutableDictionary *d = [@{@"title": title, @"action": action} mutableCopy];
    if (value) d[@"value"] = value;
    return d;
}
static NSDictionary *KEBtn(NSString *title, NSString *image, NSString *action,
                           NSString *up, NSString *down, NSString *left,
                           NSString *right, NSArray *subs) {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"title"] = title ?: @"";
    d[@"image"] = image ?: @"";
    d[@"action"] = action ?: @"none";
    d[@"up"] = up ?: @"none";
    d[@"down"] = down ?: @"none";
    d[@"left"] = left ?: @"none";
    d[@"right"] = right ?: @"none";
    d[@"subs"] = subs ?: @[];
    d[@"enable"] = @YES;
    return d;
}

static NSArray<NSDictionary *> *KEDefaultActions(void) {
    return @[
        KEBtn(@"粘贴", @"", @"paste", @"pasteReplaceAll", @"clipboardHistory",
              @"copy", @"cut",
              @[KESub(@"粘贴", @"paste", nil),
                KESub(@"剪贴板历史", @"clipboardHistory", nil),
                KESub(@"全选粘贴", @"pasteReplaceAll", nil)]),
        KEBtn(@"全选", @"", @"selectAll", @"selectLine", @"selectParagraph",
              @"selectWord", @"selectSentence",
              @[KESub(@"选词", @"selectWord", nil),
                KESub(@"选行", @"selectLine", nil),
                KESub(@"选句", @"selectSentence", nil),
                KESub(@"选段", @"selectParagraph", nil),
                KESub(@"全选", @"selectAll", nil)]),
        KEBtn(@"复制", @"", @"copy", @"cut", @"copyAll", @"selectAll", @"paste",
              @[KESub(@"复制", @"copy", nil),
                KESub(@"复制全部", @"copyAll", nil),
                KESub(@"剪切", @"cut", nil),
                KESub(@"剪切全部", @"cutAll", nil)]),
        KEBtn(@"剪切", @"", @"cut", @"cutAll", @"clear", @"undo", @"redo",
              @[KESub(@"清空", @"clear", nil),
                KESub(@"恢复清空", @"restoreCleared", nil)]),
        KEBtn(@"撤销", @"", @"undo", @"redo", @"undo", @"undo", @"redo",
              @[KESub(@"撤销", @"undo", nil), KESub(@"重做", @"redo", nil)]),
        KEBtn(@"", @"chevron.left", @"cursorLeft", @"cursorUp", @"cursorDown",
              @"lineStart", @"lineEnd",
              @[KESub(@"行首", @"lineStart", nil),
                KESub(@"文首", @"docStart", nil),
                KESub(@"选区扩大", @"expandSelection", nil),
                KESub(@"选区缩小", @"shrinkSelection", nil)]),
        KEBtn(@"", @"chevron.right", @"cursorRight", @"cursorUp", @"cursorDown",
              @"lineStart", @"lineEnd",
              @[KESub(@"行尾", @"lineEnd", nil),
                KESub(@"文尾", @"docEnd", nil),
                KESub(@"选区扩大", @"expandSelection", nil),
                KESub(@"选区缩小", @"shrinkSelection", nil)]),
        KEBtn(@"行首", @"", @"lineStart", @"docStart", @"docEnd",
              @"cursorLeft", @"cursorRight", nil),
        KEBtn(@"行尾", @"", @"lineEnd", @"docEnd", @"docStart",
              @"cursorLeft", @"cursorRight", nil),
        KEBtn(@"AI", @"sparkles", @"ai", @"ai", @"translate", @"none", @"none",
              @[KESub(@"AI 处理", @"ai", nil),
                KESub(@"AI 润色", @"ai", @"润色下面的文字，只输出润色后的结果："),
                KESub(@"AI 续写", @"ai", @"续写下面的文字，只输出续写部分："),
                KESub(@"AI 总结", @"ai", @"总结下面的文字，只输出总结："),
                KESub(@"翻译", @"translate", nil)]),
        KEBtn(@"翻译", @"", @"translate", @"convertChinese", @"translate",
              @"none", @"none",
              @[KESub(@"翻译", @"translate", nil),
                KESub(@"简繁转换", @"convertChinese", nil)]),
        KEBtn(@"更多", @"ellipsis", @"none", @"calculator", @"clipboardHistory",
              @"none", @"none",
              @[KESub(@"计算器", @"calculator", nil),
                KESub(@"JS 脚本", @"scriptMenu", nil),
                KESub(@"简繁转换", @"convertChinese", nil),
                KESub(@"加粗", @"bold", nil),
                KESub(@"斜体", @"italic", nil),
                KESub(@"下划线", @"underline", nil),
                KESub(@"插入模板", @"insert", @"{{SELECTION}}{{CURSOR}}"),
                KESub(@"回车", @"return", nil),
                KESub(@"发送", @"send", nil),
                KESub(@"地球键", @"globe", nil),
                KESub(@"听写", @"dictation", nil),
                KESub(@"清空", @"clear", nil),
                KESub(@"恢复清空", @"restoreCleared", nil)]),
        KEBtn(@"", @"keyboard.chevron.compact.down", @"dismiss", @"dismiss",
              @"dismiss", @"none", @"none", nil),
    ];
}

static NSDictionary<NSString *, NSString *> *KEDefaultScripts(void) {
    return @{
        @"反转文字": @"function main(str){return str.split('').reverse().join('');}",
        @"去空格": @"function main(str){return str.replace(/\\s+/g,'');}",
        @"MD 清单": @"function main(str){return str.split('\\n').map(function(l){return l.trim()?'- '+l.trim():l;}).join('\\n');}",
        @"大写": @"function main(str){return str.toUpperCase();}",
        @"小写": @"function main(str){return str.toLowerCase();}",
    };
}

static void KELoadPrefs(void) {
    NSDictionary *p = KEAllPrefs();
    gPrefs.enabled = KEBoolPref(p, @"enabled", YES);
    gPrefs.disableInSecure = KEBoolPref(p, @"disableInSecure", YES);
    gPrefs.haptic = KEBoolPref(p, @"hapticEnabled", YES);
    gPrefs.sound = KEBoolPref(p, @"soundEnabled", NO);
    gPrefs.animate = KEBoolPref(p, @"animateEnabled", YES);
    gPrefs.panelHeight = MAX(30, KEFloatPref(p, @"panelHeight", 44));
    gPrefs.panelTopMargin = KEFloatPref(p, @"panelTopMargin", 0);
    gPrefs.panelLeftMargin = KEFloatPref(p, @"panelLeftMargin", 0);
    gPrefs.buttonNumber = (NSInteger)KEFloatPref(p, @"buttonNumber", 0);
    gPrefs.buttonRadius = KEFloatPref(p, @"buttonRadius", 8);
    gPrefs.buttonFontSize = KEFloatPref(p, @"buttonTextSize", 14);
    gPrefs.buttonMarginH = KEFloatPref(p, @"buttonMarginH", 6);
    gPrefs.buttonMarginV = KEFloatPref(p, @"buttonMarginV", 6);

    gPanelColorLight = KEStringPref(p, @"panelColorLight", nil);
    gPanelColorDark = KEStringPref(p, @"panelColorDark", nil);
    gButtonColorLight = KEStringPref(p, @"buttonColorLight", nil);
    gButtonColorDark = KEStringPref(p, @"buttonColorDark", nil);
    gTextColorLight = KEStringPref(p, @"textColorLight", nil);
    gTextColorDark = KEStringPref(p, @"textColorDark", nil);

    gAIBaseURL = KEStringPref(p, @"aiBaseURL", @"https://api.openai.com/v1");
    gAIModel = KEStringPref(p, @"aiModel", @"gpt-4o-mini");
    gAIKey = KEStringPref(p, @"aiKey", nil);
    gAIPrompt = KEStringPref(p, @"aiPrompt",
        @"处理下面的文字，只输出处理后的结果，不要解释：");

    id actions = p[@"actions"];
    gActions = [actions isKindOfClass:[NSArray class]] && [actions count]
        ? actions : KEDefaultActions();
    id scripts = p[@"scripts"];
    gScripts = [scripts isKindOfClass:[NSDictionary class]] && [scripts count]
        ? scripts : KEDefaultScripts();
}

static UIColor *KEColorFromHex(NSString *hex) {
    if (!hex.length) return nil;
    NSString *s = [hex stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceCharacterSet]];
    if ([s hasPrefix:@"#"]) s = [s substringFromIndex:1];
    if (s.length != 6 && s.length != 8) return nil;
    unsigned int value = 0;
    if (![[NSScanner scannerWithString:s] scanHexInt:&value]) return nil;
    CGFloat a = s.length == 8 ? ((value >> 24) & 0xFF) / 255.0 : 1.0;
    return [UIColor colorWithRed:((value >> 16) & 0xFF) / 255.0
                           green:((value >> 8) & 0xFF) / 255.0
                            blue:(value & 0xFF) / 255.0 alpha:a];
}

static UIColor *KEDynamicColor(NSString *lightHex, NSString *darkHex,
                               UIColor *fallback) {
    UIColor *light = KEColorFromHex(lightHex);
    UIColor *dark = KEColorFromHex(darkHex);
    if (!light && !dark) return fallback;
    if (@available(iOS 13.0, *)) {
        return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) {
            if (t.userInterfaceStyle == UIUserInterfaceStyleDark)
                return dark ?: light ?: fallback;
            return light ?: dark ?: fallback;
        }];
    }
    return light ?: fallback;
}

#pragma mark - Private keyboard interfaces

@interface UIKeyboardImpl : NSObject
@end
@interface UIKeyboardLayoutStar : UIView
@end
@interface UIKeyboardDockView : UIView
@end

@protocol KEKeyboardImpl <NSObject>
@optional
- (id<UITextInput>)inputDelegate;
- (void)moveCursorLeftShifted:(BOOL)shifted;
- (void)moveCursorRightShifted:(BOOL)shifted;
- (void)_moveToStartOfDocument:(BOOL)arg1 withHistory:(BOOL)arg2;
- (void)_moveToEndOfDocument:(BOOL)arg1 withHistory:(BOOL)arg2;
@end

static id<KEKeyboardImpl> KEKeyboardImplInstance(void) {
    Class cls = objc_getClass("UIKeyboardImpl");
    if (!cls || ![cls respondsToSelector:@selector(activeInstance)]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(cls, @selector(activeInstance));
}

static id<UITextInput> KECurrentInputDelegate(void) {
    id<KEKeyboardImpl> impl = KEKeyboardImplInstance();
    if (impl && [impl respondsToSelector:@selector(inputDelegate)]) {
        id<UITextInput> delegate = [impl inputDelegate];
        if (delegate) {
            gCachedDelegate = delegate;
            return delegate;
        }
    }
    return gCachedDelegate;
}

static BOOL KEIsSecureInput(void) {
    if (!gPrefs.disableInSecure) return NO;
    id<UITextInput> delegate = KECurrentInputDelegate();
    if ([delegate isKindOfClass:[UITextField class]])
        return [(UITextField *)delegate isSecureTextEntry];
    return NO;
}

static BOOL KEToolbarShouldShow(void) {
    return gPrefs.enabled && !KEIsSecureInput();
}

#pragma mark - Text helpers (offset based, work on any UITextInput)

static NSString *KEFullText(id<UITextInput> d) {
    if (!d) return @"";
    UITextRange *all = [d textRangeFromPosition:d.beginningOfDocument
                                     toPosition:d.endOfDocument];
    return all ? ([d textInRange:all] ?: @"") : @"";
}

static NSRange KESelectionOffsets(id<UITextInput> d) {
    if (!d || !d.selectedTextRange) return NSMakeRange(NSNotFound, 0);
    NSInteger start = [d offsetFromPosition:d.beginningOfDocument
                                 toPosition:d.selectedTextRange.start];
    NSInteger end = [d offsetFromPosition:d.beginningOfDocument
                               toPosition:d.selectedTextRange.end];
    if (start < 0) start = 0;
    if (end < start) end = start;
    return NSMakeRange((NSUInteger)start, (NSUInteger)(end - start));
}

static void KESetSelectionOffsets(id<UITextInput> d, NSUInteger start,
                                  NSUInteger length) {
    if (!d) return;
    UITextPosition *s = [d positionFromPosition:d.beginningOfDocument
                                         offset:(NSInteger)start];
    UITextPosition *e = [d positionFromPosition:d.beginningOfDocument
                                         offset:(NSInteger)(start + length)];
    if (s && e) d.selectedTextRange = [d textRangeFromPosition:s toPosition:e];
}

static NSString *KESelectedText(id<UITextInput> d) {
    if (!d || !d.selectedTextRange) return @"";
    return [d textInRange:d.selectedTextRange] ?: @"";
}

// Text an action operates on: selection if any, otherwise whole document.
static NSString *KETargetText(id<UITextInput> d, BOOL *usedSelection) {
    NSString *sel = KESelectedText(d);
    if (sel.length) {
        if (usedSelection) *usedSelection = YES;
        return sel;
    }
    if (usedSelection) *usedSelection = NO;
    return KEFullText(d);
}

static void KEReplaceTarget(id<UITextInput> d, BOOL usedSelection,
                            NSString *replacement) {
    if (!d) return;
    if (usedSelection && d.selectedTextRange) {
        [d replaceRange:d.selectedTextRange withText:replacement];
    } else {
        UITextRange *all = [d textRangeFromPosition:d.beginningOfDocument
                                         toPosition:d.endOfDocument];
        if (all) [d replaceRange:all withText:replacement];
        else [d insertText:replacement];
    }
}

static BOOL KEIsWordChar(unichar c) {
    return [[NSCharacterSet alphanumericCharacterSet] characterIsMember:c] ||
           (c >= 0x4E00 && c <= 0x9FFF);
}

#pragma mark - Simplified / Traditional conversion (common characters)

static NSString *KEConvertChinese(NSString *text) {
    // Pairs: simplified traditional simplified traditional ...
    static NSString *pairs =
        @"爱愛国國这這个個为為来來时時过過还還进進远遠运運达達选選边邊连連里裡后後发發干幹"
        @"开開关關门門问問间間闻聞阳陽阴陰队隊阶階随隨难難云雲电電风風飞飛饭飯馆館马馬龙龍"
        @"鸟鳥鱼魚鸡雞鸭鴨猫貓书書画畫话話语語说說读讀写寫听聽认認识識记記讲講课課谁誰谢謝"
        @"请請让讓给給带帶帮幫点點热熱没沒现現实實应應当當对對错錯长長头頭脸臉齿齒颈頸体體"
        @"动動静靜见見观觀觉覺梦夢欢歡乐樂气氣车車轮輪转轉轻輕钟鐘钱錢银銀铁鐵铜銅钢鋼墙牆"
        @"桥橋楼樓层層厅廳厨廚卫衛卧臥台臺园園场場厂廠药藥医醫疗療伤傷痒癢烧燒烫燙湿濕净淨"
        @"脏髒旧舊买買卖賣贵貴贱賤宽寬东東周週学學习習师師亲親红紅绿綠蓝藍黄黃叶葉树樹面麵"
        @"盐鹽酱醬饺餃惧懼惊驚经經纬緯线線网網络絡页頁码碼号號称稱谓謂范範围圍复復杂雜单單"
        @"双雙标標准準确確际際历歷传傳统統纪紀录錄载載产產业業农農术術设設计計划劃图圖据據"
        @"证證审審许許诺諾约約责責职職务務员員领領导導环環护護资資优優势勢强強总總结結论論"
        @"题題释釋别別区區类類种種属屬于於联聯系繫响響节節费費贷貸税稅规規则則监監检檢军軍"
        @"战戰争爭权權义義么麼吗嗎";
    NSMutableDictionary *s2t = [NSMutableDictionary dictionary];
    NSMutableDictionary *t2s = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i + 1 < pairs.length; i += 2) {
        NSString *s = [pairs substringWithRange:NSMakeRange(i, 1)];
        NSString *t = [pairs substringWithRange:NSMakeRange(i + 1, 1)];
        if (![s isEqualToString:t]) {
            if (!s2t[s]) s2t[s] = t;
            if (!t2s[t]) t2s[t] = s;
        }
    }
    // Decide direction by which side matches more characters.
    NSUInteger sHits = 0, tHits = 0;
    for (NSUInteger i = 0; i < text.length; i++) {
        NSString *c = [text substringWithRange:NSMakeRange(i, 1)];
        if (s2t[c]) sHits++;
        if (t2s[c]) tHits++;
    }
    NSDictionary *map = tHits > sHits ? t2s : s2t;
    NSMutableString *out = [NSMutableString stringWithCapacity:text.length];
    for (NSUInteger i = 0; i < text.length; i++) {
        NSString *c = [text substringWithRange:NSMakeRange(i, 1)];
        [out appendString:map[c] ?: c];
    }
    return out;
}

#pragma mark - Toolbar

@interface KEToolbar : UIView
- (void)rebuild;
- (void)performAction:(NSString *)action value:(NSString *)value;
@end

static KEToolbar *gToolbar = nil;          // single instance, ever
static __weak UIView *gToolbarHost = nil;   // the layout view hosting it
static BOOL gAttaching = NO;

@implementation KEToolbar {
    UIScrollView *_scroll;
    UILabel *_toast;
    UIView *_overlay;
    NSArray<NSDictionary *> *_buttons;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _scroll = [[UIScrollView alloc] initWithFrame:self.bounds];
        _scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                   UIViewAutoresizingFlexibleHeight;
        _scroll.showsHorizontalScrollIndicator = NO;
        _scroll.alwaysBounceHorizontal = YES;
        [self addSubview:_scroll];
        [self rebuild];
    }
    return self;
}

- (void)rebuild {
    for (UIView *v in [_scroll.subviews copy]) [v removeFromSuperview];
    self.backgroundColor = KEDynamicColor(gPanelColorLight, gPanelColorDark,
                                          UIColor.systemGray6Color);
    NSMutableArray *enabled = [NSMutableArray array];
    for (NSDictionary *b in gActions)
        if ([b isKindOfClass:[NSDictionary class]] &&
            (!b[@"enable"] || [b[@"enable"] boolValue]))
            [enabled addObject:b];
    _buttons = enabled;

    CGFloat height = gPrefs.panelHeight;
    CGFloat marginH = gPrefs.buttonMarginH;
    CGFloat marginV = gPrefs.buttonMarginV;
    CGFloat width = self.bounds.size.width;
    CGFloat buttonWidth = 54;
    if (gPrefs.buttonNumber > 0 && width > 0) {
        buttonWidth = (width - gPrefs.panelLeftMargin * 2 -
                       marginH * (gPrefs.buttonNumber + 1)) /
                      gPrefs.buttonNumber;
        buttonWidth = MAX(36, buttonWidth);
    }
    UIColor *buttonColor = KEDynamicColor(gButtonColorLight, gButtonColorDark,
                                          UIColor.secondarySystemBackgroundColor);
    UIColor *textColor = KEDynamicColor(gTextColorLight, gTextColorDark,
                                        UIColor.labelColor);
    CGFloat x = marginH + gPrefs.panelLeftMargin;
    for (NSUInteger i = 0; i < _buttons.count; i++) {
        NSDictionary *spec = _buttons[i];
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.frame = CGRectMake(x, gPrefs.panelTopMargin + marginV,
                                  buttonWidth,
                                  MAX(24, height - marginV * 2 -
                                          gPrefs.panelTopMargin));
        button.tag = (NSInteger)i;
        button.backgroundColor = buttonColor;
        button.layer.cornerRadius = gPrefs.buttonRadius;
        button.tintColor = textColor;
        [button setTitleColor:textColor forState:UIControlStateNormal];
        NSString *image = spec[@"image"];
        NSString *title = spec[@"title"];
        if ([image isKindOfClass:[NSString class]] && image.length) {
            [button setImage:[UIImage systemImageNamed:image]
                    forState:UIControlStateNormal];
        }
        if ([title isKindOfClass:[NSString class]] && title.length) {
            [button setTitle:title forState:UIControlStateNormal];
            button.titleLabel.font =
                [UIFont systemFontOfSize:gPrefs.buttonFontSize];
            button.titleLabel.adjustsFontSizeToFitWidth = YES;
            button.titleLabel.minimumScaleFactor = 0.6;
        }
        [button addTarget:self action:@selector(keTap:)
         forControlEvents:UIControlEventTouchUpInside];
        for (NSNumber *dir in @[@(UISwipeGestureRecognizerDirectionUp),
                                @(UISwipeGestureRecognizerDirectionDown),
                                @(UISwipeGestureRecognizerDirectionLeft),
                                @(UISwipeGestureRecognizerDirectionRight)]) {
            UISwipeGestureRecognizer *swipe = [[UISwipeGestureRecognizer alloc]
                initWithTarget:self action:@selector(keSwipe:)];
            swipe.direction = (UISwipeGestureRecognizerDirection)[dir unsignedIntegerValue];
            [button addGestureRecognizer:swipe];
        }
        UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc]
            initWithTarget:self action:@selector(keLongPress:)];
        press.minimumPressDuration = 0.35;
        [button addGestureRecognizer:press];
        [_scroll addSubview:button];
        x += buttonWidth + marginH;
    }
    _scroll.contentSize = CGSizeMake(x + gPrefs.panelLeftMargin, height);
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _scroll.frame = self.bounds;
    if (_toast) {
        _toast.frame = CGRectMake(0, 0, self.bounds.size.width,
                                  self.bounds.size.height);
    }
}

- (void)keFeedback:(UIButton *)button {
    if (gPrefs.haptic) {
        static UIImpactFeedbackGenerator *gen = nil;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            gen = [[UIImpactFeedbackGenerator alloc]
                initWithStyle:UIImpactFeedbackStyleLight];
        });
        [gen prepare];
        [gen impactOccurred];
    }
    if (gPrefs.sound) AudioServicesPlaySystemSound(1104);
    if (gPrefs.animate && button) {
        [UIView animateWithDuration:0.08 animations:^{
            button.transform = CGAffineTransformMakeScale(0.92, 0.92);
        } completion:^(__unused BOOL finished) {
            [UIView animateWithDuration:0.12 animations:^{
                button.transform = CGAffineTransformIdentity;
            }];
        }];
    }
}

- (void)keToast:(NSString *)message {
    if (!_toast) {
        _toast = [[UILabel alloc] init];
        _toast.textAlignment = NSTextAlignmentCenter;
        _toast.font = [UIFont systemFontOfSize:13];
        _toast.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.75];
        _toast.textColor = UIColor.whiteColor;
        _toast.userInteractionEnabled = NO;
        [self addSubview:_toast];
    }
    _toast.text = message;
    _toast.alpha = 1;
    [self bringSubviewToFront:_toast];
    [self setNeedsLayout];
    [UIView animateWithDuration:0.4 delay:1.4 options:0 animations:^{
        self->_toast.alpha = 0;
    } completion:nil];
}

- (NSDictionary *)keSpecForButton:(UIButton *)button {
    if (button.tag < 0 || (NSUInteger)button.tag >= _buttons.count) return nil;
    return _buttons[(NSUInteger)button.tag];
}

- (void)keTap:(UIButton *)sender {
    [self keFeedback:sender];
    NSDictionary *spec = [self keSpecForButton:sender];
    NSString *action = spec[@"action"];
    if (!action.length || [action isEqualToString:@"none"]) {
        [self keShowSubs:spec];
        return;
    }
    [self performAction:action value:spec[@"value"]];
}

- (void)keSwipe:(UISwipeGestureRecognizer *)gesture {
    UIButton *button = (UIButton *)gesture.view;
    [self keFeedback:button];
    NSDictionary *spec = [self keSpecForButton:button];
    NSString *key = nil;
    switch (gesture.direction) {
        case UISwipeGestureRecognizerDirectionUp: key = @"up"; break;
        case UISwipeGestureRecognizerDirectionDown: key = @"down"; break;
        case UISwipeGestureRecognizerDirectionLeft: key = @"left"; break;
        case UISwipeGestureRecognizerDirectionRight: key = @"right"; break;
    }
    NSString *action = key ? spec[key] : nil;
    if (action.length && ![action isEqualToString:@"none"])
        [self performAction:action value:spec[@"value"]];
}

- (void)keLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    UIButton *button = (UIButton *)gesture.view;
    [self keFeedback:button];
    [self keShowSubs:[self keSpecForButton:button]];
}

#pragma mark Popup menus (submenu / clipboard history / scripts)

- (void)keDismissPopup {
    [_overlay removeFromSuperview];
    _overlay = nil;
}

// items: array of @{title, action, value}
- (void)keShowPopupWithItems:(NSArray<NSDictionary *> *)items {
    [self keDismissPopup];
    UIWindow *window = self.window;
    if (!window || !items.count) return;
    _overlay = [[UIView alloc] initWithFrame:window.bounds];
    _overlay.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.15];
    _overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                UIViewAutoresizingFlexibleHeight;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
        initWithTarget:self action:@selector(keDismissPopup)];
    [_overlay addGestureRecognizer:tap];

    CGRect barFrame = [self convertRect:self.bounds toView:window];
    const NSInteger columns = 4;
    const CGFloat itemH = 40, gap = 8, pad = 10;
    CGFloat panelW = MIN(window.bounds.size.width - 16, 360);
    CGFloat itemW = (panelW - pad * 2 - gap * (columns - 1)) / columns;
    NSInteger rows = (NSInteger)ceil((double)items.count / columns);
    CGFloat panelH = pad * 2 + rows * itemH + (rows - 1) * gap;
    CGFloat panelY = MAX(8, barFrame.origin.y - panelH - 6);
    UIView *panel = [[UIView alloc] initWithFrame:
        CGRectMake((window.bounds.size.width - panelW) / 2, panelY,
                   panelW, panelH)];
    panel.backgroundColor = KEDynamicColor(gPanelColorLight, gPanelColorDark,
                                           UIColor.systemBackgroundColor);
    panel.layer.cornerRadius = 12;
    panel.layer.shadowColor = UIColor.blackColor.CGColor;
    panel.layer.shadowOpacity = 0.2;
    panel.layer.shadowRadius = 8;
    [_overlay addSubview:panel];

    UIColor *buttonColor = KEDynamicColor(gButtonColorLight, gButtonColorDark,
                                          UIColor.secondarySystemBackgroundColor);
    UIColor *textColor = KEDynamicColor(gTextColorLight, gTextColorDark,
                                        UIColor.labelColor);
    for (NSUInteger i = 0; i < items.count; i++) {
        NSDictionary *item = items[i];
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        CGFloat bx = pad + (i % columns) * (itemW + gap);
        CGFloat by = pad + (i / columns) * (itemH + gap);
        b.frame = CGRectMake(bx, by, itemW, itemH);
        b.backgroundColor = buttonColor;
        b.layer.cornerRadius = gPrefs.buttonRadius;
        [b setTitle:item[@"title"] forState:UIControlStateNormal];
        [b setTitleColor:textColor forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:13];
        b.titleLabel.adjustsFontSizeToFitWidth = YES;
        b.titleLabel.minimumScaleFactor = 0.5;
        b.titleLabel.numberOfLines = 2;
        objc_setAssociatedObject(b, @selector(kePopupTap:), item,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [b addTarget:self action:@selector(kePopupTap:)
         forControlEvents:UIControlEventTouchUpInside];
        [panel addSubview:b];
    }
    [window addSubview:_overlay];
}

- (void)kePopupTap:(UIButton *)sender {
    NSDictionary *item = objc_getAssociatedObject(sender, @selector(kePopupTap:));
    [self keDismissPopup];
    [self keFeedback:nil];
    if (item) [self performAction:item[@"action"] value:item[@"value"]];
}

- (void)keShowSubs:(NSDictionary *)spec {
    NSArray *subs = spec[@"subs"];
    if ([subs isKindOfClass:[NSArray class]] && subs.count)
        [self keShowPopupWithItems:subs];
}

#pragma mark Clipboard history

- (NSMutableArray<NSString *> *)keClipboardHistory {
    id stored = KEAllPrefs()[@"clipboardHistory"];
    NSMutableArray *history = [NSMutableArray array];
    if ([stored isKindOfClass:[NSArray class]])
        for (id s in stored)
            if ([s isKindOfClass:[NSString class]] && [s length])
                [history addObject:s];
    return history;
}

- (void)keRecordClipboard:(NSString *)string {
    if (!string.length) return;
    NSMutableArray *history = [self keClipboardHistory];
    [history removeObject:string];
    [history insertObject:string atIndex:0];
    while (history.count > 30) [history removeLastObject];
    KESetPrefValue(@"clipboardHistory", history);
}

- (void)keShowClipboardHistory {
    NSString *current = UIPasteboard.generalPasteboard.string;
    if (current.length) [self keRecordClipboard:current];
    NSMutableArray *items = [NSMutableArray array];
    for (NSString *s in [self keClipboardHistory]) {
        NSString *title = s.length > 24
            ? [[s substringToIndex:24] stringByAppendingString:@"…"] : s;
        title = [title stringByReplacingOccurrencesOfString:@"\n"
                                                 withString:@" "];
        [items addObject:@{@"title": title, @"action": @"pasteText",
                           @"value": s}];
    }
    if (!items.count) {
        [self keToast:@"剪贴板历史为空"];
        return;
    }
    [items addObject:@{@"title": @"清空历史", @"action": @"clearClipboardHistory"}];
    [self keShowPopupWithItems:items];
}

#pragma mark Action dispatcher

- (void)keSelectRangeInText:(NSString *)text delegate:(id<UITextInput>)d
                       kind:(NSString *)kind {
    NSRange sel = KESelectionOffsets(d);
    if (sel.location == NSNotFound) return;
    NSUInteger caret = sel.location + sel.length;
    NSUInteger len = text.length;
    if (caret > len) caret = len;
    NSUInteger start = caret, end = caret;
    if ([kind isEqualToString:@"word"]) {
        while (start > 0 && KEIsWordChar([text characterAtIndex:start - 1]))
            start--;
        while (end < len && KEIsWordChar([text characterAtIndex:end])) end++;
    } else if ([kind isEqualToString:@"line"] ||
               [kind isEqualToString:@"paragraph"]) {
        NSString *sep = [kind isEqualToString:@"line"] ? @"\n" : @"\n\n";
        NSRange before = [text rangeOfString:sep options:NSBackwardsSearch
                                       range:NSMakeRange(0, caret)];
        start = before.location == NSNotFound
            ? 0 : before.location + before.length;
        NSRange after = [text rangeOfString:sep options:0
                                      range:NSMakeRange(caret, len - caret)];
        end = after.location == NSNotFound ? len : after.location;
    } else if ([kind isEqualToString:@"sentence"]) {
        NSCharacterSet *stops =
            [NSCharacterSet characterSetWithCharactersInString:@"。！？.!?\n"];
        start = caret;
        while (start > 0 &&
               ![stops characterIsMember:[text characterAtIndex:start - 1]])
            start--;
        end = caret;
        while (end < len &&
               ![stops characterIsMember:[text characterAtIndex:end]])
            end++;
        if (end < len) end++; // include the stop punctuation
    }
    KESetSelectionOffsets(d, start, end - start);
}

- (void)keMoveCursorVertical:(BOOL)up delegate:(id<UITextInput>)d {
    if ([(id)d respondsToSelector:up ? @selector(moveUp:) : @selector(moveDown:)]) {
        ((void (*)(id, SEL, id))objc_msgSend)(
            d, up ? @selector(moveUp:) : @selector(moveDown:), nil);
        return;
    }
    NSString *text = KEFullText(d);
    NSRange sel = KESelectionOffsets(d);
    if (sel.location == NSNotFound) return;
    NSUInteger caret = sel.location;
    NSRange lineStartRange = [text rangeOfString:@"\n"
                                         options:NSBackwardsSearch
                                           range:NSMakeRange(0, caret)];
    NSUInteger lineStart = lineStartRange.location == NSNotFound
        ? 0 : lineStartRange.location + 1;
    NSUInteger column = caret - lineStart;
    NSUInteger target;
    if (up) {
        if (lineStart == 0) { target = 0; }
        else {
            NSUInteger prevEnd = lineStart - 1;
            NSRange prev = [text rangeOfString:@"\n"
                                       options:NSBackwardsSearch
                                         range:NSMakeRange(0, prevEnd)];
            NSUInteger prevStart = prev.location == NSNotFound
                ? 0 : prev.location + 1;
            target = MIN(prevStart + column, prevEnd);
        }
    } else {
        NSRange next = [text rangeOfString:@"\n" options:0
                                     range:NSMakeRange(caret,
                                                       text.length - caret)];
        if (next.location == NSNotFound) { target = text.length; }
        else {
            NSUInteger nextStart = next.location + 1;
            NSRange nextEndRange = [text rangeOfString:@"\n" options:0
                                                 range:NSMakeRange(nextStart,
                                                     text.length - nextStart)];
            NSUInteger nextEnd = nextEndRange.location == NSNotFound
                ? text.length : nextEndRange.location;
            target = MIN(nextStart + column, nextEnd);
        }
    }
    KESetSelectionOffsets(d, target, 0);
}

- (void)keWrapSelection:(NSString *)prefix suffix:(NSString *)suffix
               delegate:(id<UITextInput>)d {
    NSString *sel = KESelectedText(d);
    NSRange range = KESelectionOffsets(d);
    [d insertText:[NSString stringWithFormat:@"%@%@%@", prefix, sel, suffix]];
    if (range.location != NSNotFound)
        KESetSelectionOffsets(d, range.location + prefix.length, sel.length);
}

- (void)keInsertTemplate:(NSString *)template delegate:(id<UITextInput>)d {
    NSString *sel = KESelectedText(d);
    NSString *clip = UIPasteboard.generalPasteboard.string ?: @"";
    NSString *result = template ?: @"";
    result = [result stringByReplacingOccurrencesOfString:@"{{SELECTION}}"
                                               withString:sel];
    result = [result stringByReplacingOccurrencesOfString:@"{{PASTEBOARD}}"
                                               withString:clip];
    NSRange marker = [result rangeOfString:@"{{CURSOR}}"];
    NSInteger cursorOffset = marker.location == NSNotFound
        ? (NSInteger)result.length : (NSInteger)marker.location;
    result = [result stringByReplacingOccurrencesOfString:@"{{CURSOR}}"
                                               withString:@""];
    NSRange range = KESelectionOffsets(d);
    [d insertText:result];
    if (range.location != NSNotFound)
        KESetSelectionOffsets(d, range.location + (NSUInteger)cursorOffset, 0);
}

- (void)keRunScriptNamed:(NSString *)name delegate:(id<UITextInput>)d {
    NSString *code = gScripts[name];
    if (!code.length) {
        [self keToast:@"脚本不存在"];
        return;
    }
    BOOL usedSelection = NO;
    NSString *input = KETargetText(d, &usedSelection);
    JSContext *context = [[JSContext alloc] init];
    __block BOOL finished = NO;
    context.exceptionHandler = ^(JSContext *ctx, JSValue *exception) {
        (void)ctx; (void)exception;
        if (!finished) {
            finished = YES;
            dispatch_async(dispatch_get_main_queue(), ^{
                [self keToast:@"脚本出错"];
            });
        }
    };
    [context evaluateScript:code];
    JSValue *mainFn = context[@"main"];
    if (![mainFn isObject]) {
        [self keToast:@"脚本缺少 main 函数"];
        return;
    }
    JSValue *result = [mainFn callWithArguments:@[input ?: @""]];
    void (^apply)(NSString *) = ^(NSString *output) {
        if (finished) return;
        finished = YES;
        if (output) KEReplaceTarget(d, usedSelection, output);
    };
    if (result && [result isObject] &&
        ![result[@"then"] isUndefined]) {
        JSValue *then = result[@"then"];
        JSValue *onFulfilled = [JSValue valueWithObject:^void(JSValue *value) {
            NSString *output = [value isString] ? [value toString] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{ apply(output); });
        } inContext:context];
        [then callWithArguments:@[onFulfilled]];
    } else if (result && [result isString]) {
        apply([result toString]);
    }
}

- (void)keShowScriptMenu {
    NSMutableArray *items = [NSMutableArray array];
    for (NSString *name in [gScripts.allKeys
             sortedArrayUsingSelector:@selector(compare:)])
        [items addObject:@{@"title": name, @"action": @"script",
                           @"value": name}];
    if (!items.count) {
        [self keToast:@"没有脚本，去设置里添加"];
        return;
    }
    [self keShowPopupWithItems:items];
}

- (void)keCalculator:(id<UITextInput>)d {
    BOOL usedSelection = NO;
    NSString *input = [KETargetText(d, &usedSelection)
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *expr = input;
    expr = [expr stringByReplacingOccurrencesOfString:@"×" withString:@"*"];
    expr = [expr stringByReplacingOccurrencesOfString:@"÷" withString:@"/"];
    expr = [expr stringByReplacingOccurrencesOfString:@"，" withString:@"."];
    NSCharacterSet *allowed = [NSCharacterSet
        characterSetWithCharactersInString:@"0123456789.+-*/() %"];
    if (!expr.length ||
        [expr rangeOfCharacterFromSet:allowed.invertedSet].location != NSNotFound) {
        [self keToast:@"选中算式再点计算器"];
        return;
    }
    @try {
        NSExpression *expression = [NSExpression expressionWithFormat:expr];
        NSNumber *value = [expression expressionValueWithObject:nil
                                                        context:nil];
        if (![value isKindOfClass:[NSNumber class]]) {
            [self keToast:@"算不出来"];
            return;
        }
        double v = [value doubleValue];
        NSString *result = (v == floor(v) && fabs(v) < 1e15)
            ? [NSString stringWithFormat:@"%.0f", v]
            : [NSString stringWithFormat:@"%g", v];
        KEReplaceTarget(d, usedSelection,
                        [NSString stringWithFormat:@"%@=%@", input, result]);
    } @catch (__unused NSException *e) {
        [self keToast:@"算不出来"];
    }
}

#pragma mark AI / translate

- (void)keAIRequestWithPrompt:(NSString *)prompt text:(NSString *)text
                   completion:(void (^)(NSString *result, NSString *error))done {
    if (!gAIKey.length) {
        done(nil, @"先去设置里填 AI Key");
        return;
    }
    NSString *base = [gAIBaseURL hasSuffix:@"/"]
        ? [gAIBaseURL substringToIndex:gAIBaseURL.length - 1] : gAIBaseURL;
    NSURL *url = [NSURL URLWithString:
        [base stringByAppendingString:@"/chat/completions"]];
    if (!url) {
        done(nil, @"AI 地址不对");
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 60;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:[@"Bearer " stringByAppendingString:gAIKey]
        forHTTPHeaderField:@"Authorization"];
    NSDictionary *body = @{
        @"model": gAIModel ?: @"gpt-4o-mini",
        @"messages": @[
            @{@"role": @"system",
              @"content": @"你是一个文字处理助手，只输出处理结果。"},
            @{@"role": @"user",
              @"content": [NSString stringWithFormat:@"%@\n\n%@",
                           prompt ?: @"", text ?: @""]},
        ],
    };
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body
                                                       options:0 error:nil];
    [[[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response,
                            NSError *error) {
        NSString *result = nil, *message = nil;
        if (error || !data) {
            message = @"AI 请求失败";
        } else {
            id json = [NSJSONSerialization JSONObjectWithData:data
                                                      options:0 error:nil];
            @try {
                result = json[@"choices"][0][@"message"][@"content"];
                if (![result isKindOfClass:[NSString class]] || !result.length) {
                    result = nil;
                    message = json[@"error"][@"message"] ?: @"AI 没返回内容";
                    if (![message isKindOfClass:[NSString class]])
                        message = @"AI 没返回内容";
                }
            } @catch (__unused NSException *e) {
                message = @"AI 返回解析失败";
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{ done(result, message); });
    }] resume];
}

- (void)keAI:(NSString *)promptOverride delegate:(id<UITextInput>)d {
    BOOL usedSelection = NO;
    NSString *input = KETargetText(d, &usedSelection);
    if (!input.length) {
        [self keToast:@"没有文字"];
        return;
    }
    [self keToast:@"AI 处理中…"];
    __weak id<UITextInput> weakDelegate = d;
    [self keAIRequestWithPrompt:promptOverride.length ? promptOverride : gAIPrompt
                           text:input
                     completion:^(NSString *result, NSString *error) {
        if (result.length && weakDelegate) {
            KEReplaceTarget(weakDelegate, usedSelection,
                [result stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceAndNewlineCharacterSet]]);
            [self keToast:@"AI 完成"];
        } else {
            [self keToast:error ?: @"AI 失败"];
        }
    }];
}

- (void)keTranslate:(id<UITextInput>)d {
    BOOL usedSelection = NO;
    NSString *input = KETargetText(d, &usedSelection);
    if (!input.length) {
        [self keToast:@"没有文字"];
        return;
    }
    if (gAIKey.length) {
        [self keAI:@"把下面的文字翻译成另一种语言（中文译英文，英文译中文），只输出译文："
          delegate:d];
        return;
    }
    // No AI key: free MyMemory endpoint.
    BOOL hasCJK = NO;
    for (NSUInteger i = 0; i < input.length; i++) {
        unichar c = [input characterAtIndex:i];
        if (c >= 0x4E00 && c <= 0x9FFF) { hasCJK = YES; break; }
    }
    NSString *pair = hasCJK ? @"zh-CN|en" : @"en|zh-CN";
    NSString *encoded = [input stringByAddingPercentEncodingWithAllowedCharacters:
        [NSCharacterSet URLQueryAllowedCharacterSet]];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:
        @"https://api.mymemory.translated.net/get?q=%@&langpair=%@",
        encoded, pair]];
    [self keToast:@"翻译中…"];
    __weak id<UITextInput> weakDelegate = d;
    [[[NSURLSession sharedSession] dataTaskWithURL:url
        completionHandler:^(NSData *data, NSURLResponse *response,
                            NSError *error) {
        NSString *result = nil;
        if (data && !error) {
            id json = [NSJSONSerialization JSONObjectWithData:data
                                                      options:0 error:nil];
            @try { result = json[@"responseData"][@"translatedText"]; }
            @catch (__unused NSException *e) {}
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([result isKindOfClass:[NSString class]] && result.length &&
                weakDelegate) {
                KEReplaceTarget(weakDelegate, usedSelection, result);
                [self keToast:@"翻译完成"];
            } else {
                [self keToast:@"翻译失败"];
            }
        });
    }] resume];
}

- (BOOL)keTrySelectors:(NSArray<NSString *> *)names on:(id)target {
    for (NSString *name in names) {
        SEL sel = NSSelectorFromString(name);
        if (target && [target respondsToSelector:sel]) {
            ((void (*)(id, SEL))objc_msgSend)(target, sel);
            return YES;
        }
    }
    return NO;
}

- (void)performAction:(NSString *)action value:(NSString *)value {
    if (!action.length || [action isEqualToString:@"none"]) return;
    id<KEKeyboardImpl> impl = KEKeyboardImplInstance();
    id<UITextInput> d = KECurrentInputDelegate();

    if ([action isEqualToString:@"paste"] ||
        [action isEqualToString:@"pasteText"]) {
        NSString *string = [action isEqualToString:@"pasteText"]
            ? value : UIPasteboard.generalPasteboard.string;
        if (d && string.length) {
            [d insertText:string];
            [self keRecordClipboard:string];
        }
    } else if ([action isEqualToString:@"pasteReplaceAll"]) {
        NSString *string = UIPasteboard.generalPasteboard.string;
        if (d && string.length) KEReplaceTarget(d, NO, string);
    } else if ([action isEqualToString:@"clipboardHistory"]) {
        [self keShowClipboardHistory];
    } else if ([action isEqualToString:@"clearClipboardHistory"]) {
        KESetPrefValue(@"clipboardHistory", @[]);
        [self keToast:@"历史已清空"];
    } else if ([action isEqualToString:@"selectAll"]) {
        if (d) KESetSelectionOffsets(d, 0, KEFullText(d).length);
    } else if ([action isEqualToString:@"selectWord"]) {
        [self keSelectRangeInText:KEFullText(d) delegate:d kind:@"word"];
    } else if ([action isEqualToString:@"selectLine"]) {
        [self keSelectRangeInText:KEFullText(d) delegate:d kind:@"line"];
    } else if ([action isEqualToString:@"selectSentence"]) {
        [self keSelectRangeInText:KEFullText(d) delegate:d kind:@"sentence"];
    } else if ([action isEqualToString:@"selectParagraph"]) {
        [self keSelectRangeInText:KEFullText(d) delegate:d kind:@"paragraph"];
    } else if ([action isEqualToString:@"copy"] ||
               [action isEqualToString:@"copyAll"]) {
        NSString *string = [action isEqualToString:@"copyAll"]
            ? KEFullText(d) : KESelectedText(d);
        if (string.length) {
            UIPasteboard.generalPasteboard.string = string;
            [self keRecordClipboard:string];
            [self keToast:@"已复制"];
        }
    } else if ([action isEqualToString:@"cut"] ||
               [action isEqualToString:@"cutAll"]) {
        BOOL all = [action isEqualToString:@"cutAll"];
        NSString *string = all ? KEFullText(d) : KESelectedText(d);
        if (d && string.length) {
            UIPasteboard.generalPasteboard.string = string;
            [self keRecordClipboard:string];
            KEReplaceTarget(d, !all, @"");
        }
    } else if ([action isEqualToString:@"undo"] ||
               [action isEqualToString:@"redo"]) {
        if ([d isKindOfClass:[UIResponder class]]) {
            NSUndoManager *manager = [(UIResponder *)d undoManager];
            if ([action isEqualToString:@"undo"]) [manager undo];
            else [manager redo];
        }
    } else if ([action isEqualToString:@"clear"]) {
        NSString *all = KEFullText(d);
        if (d && all.length) {
            gLastCleared = all;
            KESetPrefValue(@"lastCleared", all);
            KEReplaceTarget(d, NO, @"");
        }
    } else if ([action isEqualToString:@"restoreCleared"]) {
        NSString *saved = gLastCleared ?: KEAllPrefs()[@"lastCleared"];
        if (d && [saved isKindOfClass:[NSString class]] && saved.length)
            KEReplaceTarget(d, NO, saved);
        else [self keToast:@"没有可恢复的内容"];
    } else if ([action isEqualToString:@"expandSelection"] ||
               [action isEqualToString:@"shrinkSelection"]) {
        NSRange sel = KESelectionOffsets(d);
        NSUInteger total = KEFullText(d).length;
        if (sel.location != NSNotFound) {
            if ([action isEqualToString:@"expandSelection"]) {
                NSUInteger start = sel.location > 0 ? sel.location - 1 : 0;
                NSUInteger end = MIN(total, sel.location + sel.length + 1);
                KESetSelectionOffsets(d, start, end - start);
            } else if (sel.length > 0) {
                KESetSelectionOffsets(d, sel.location + 1,
                                      sel.length > 1 ? sel.length - 2 : 0);
            }
        }
    } else if ([action isEqualToString:@"cursorLeft"]) {
        if (impl && [impl respondsToSelector:@selector(moveCursorLeftShifted:)])
            [impl moveCursorLeftShifted:NO];
        else {
            NSRange sel = KESelectionOffsets(d);
            if (sel.location != NSNotFound && sel.location > 0)
                KESetSelectionOffsets(d, sel.location - 1, 0);
        }
    } else if ([action isEqualToString:@"cursorRight"]) {
        if (impl && [impl respondsToSelector:@selector(moveCursorRightShifted:)])
            [impl moveCursorRightShifted:NO];
        else {
            NSRange sel = KESelectionOffsets(d);
            NSUInteger total = KEFullText(d).length;
            if (sel.location != NSNotFound)
                KESetSelectionOffsets(d,
                    MIN(total, sel.location + sel.length + 1), 0);
        }
    } else if ([action isEqualToString:@"cursorUp"]) {
        [self keMoveCursorVertical:YES delegate:d];
    } else if ([action isEqualToString:@"cursorDown"]) {
        [self keMoveCursorVertical:NO delegate:d];
    } else if ([action isEqualToString:@"lineStart"] ||
               [action isEqualToString:@"lineEnd"]) {
        NSString *text = KEFullText(d);
        NSRange sel = KESelectionOffsets(d);
        if (sel.location != NSNotFound) {
            NSUInteger caret = [action isEqualToString:@"lineStart"]
                ? sel.location : sel.location + sel.length;
            if ([action isEqualToString:@"lineStart"]) {
                NSRange r = [text rangeOfString:@"\n"
                                        options:NSBackwardsSearch
                                          range:NSMakeRange(0, caret)];
                KESetSelectionOffsets(d,
                    r.location == NSNotFound ? 0 : r.location + 1, 0);
            } else {
                NSRange r = [text rangeOfString:@"\n" options:0
                                          range:NSMakeRange(caret,
                                              text.length - caret)];
                KESetSelectionOffsets(d,
                    r.location == NSNotFound ? text.length : r.location, 0);
            }
        }
    } else if ([action isEqualToString:@"docStart"]) {
        if (impl && [impl respondsToSelector:
                @selector(_moveToStartOfDocument:withHistory:)])
            [impl _moveToStartOfDocument:NO withHistory:YES];
        else KESetSelectionOffsets(d, 0, 0);
    } else if ([action isEqualToString:@"docEnd"]) {
        if (impl && [impl respondsToSelector:
                @selector(_moveToEndOfDocument:withHistory:)])
            [impl _moveToEndOfDocument:NO withHistory:YES];
        else KESetSelectionOffsets(d, KEFullText(d).length, 0);
    } else if ([action isEqualToString:@"insert"]) {
        if (d) [self keInsertTemplate:value ?: @"" delegate:d];
    } else if ([action isEqualToString:@"return"]) {
        if (![self keTrySelectors:@[@"handleReturnKey", @"_handleReturnKey"]
                               on:impl] && d)
            [d insertText:@"\n"];
    } else if ([action isEqualToString:@"send"]) {
        BOOL sent = [self keTrySelectors:
            @[@"handleReturnKey", @"_handleReturnKey",
              @"performReturn"] on:impl];
        if (!sent && d) {
            // Many chat apps send on return; fall back to newline insert
            // through the delegate so shouldChangeText hooks can intercept.
            if ([d isKindOfClass:[UITextField class]] &&
                [(UITextField *)d delegate] &&
                [[(UITextField *)d delegate]
                    respondsToSelector:@selector(textFieldShouldReturn:)]) {
                [[(UITextField *)d delegate]
                    textFieldShouldReturn:(UITextField *)d];
            } else {
                [d insertText:@"\n"];
            }
        }
    } else if ([action isEqualToString:@"dismiss"]) {
        if ([d isKindOfClass:[UIResponder class]])
            [(UIResponder *)d resignFirstResponder];
        else
            [[UIApplication sharedApplication]
                sendAction:@selector(resignFirstResponder)
                        to:nil from:nil forEvent:nil];
    } else if ([action isEqualToString:@"globe"]) {
        BOOL ok = [self keTrySelectors:
            @[@"advanceToNextInputMode", @"switchToNextInputMode",
              @"toggleKeyboard", @"handleGlobeKey", @"_handleGlobeKey"]
            on:impl];
        if (!ok) ok = [self keTrySelectors:@[@"advanceToNextInputMode"] on:d];
        if (!ok) [self keToast:@"地球键切换失败"];
    } else if ([action isEqualToString:@"dictation"]) {
        BOOL ok = [self keTrySelectors:
            @[@"toggleDictation", @"startDictation", @"handleDictationKey",
              @"_toggleDictation"] on:impl];
        if (!ok) [self keToast:@"听写不可用"];
    } else if ([action isEqualToString:@"convertChinese"]) {
        BOOL usedSelection = NO;
        NSString *input = KETargetText(d, &usedSelection);
        if (d && input.length)
            KEReplaceTarget(d, usedSelection, KEConvertChinese(input));
    } else if ([action isEqualToString:@"bold"]) {
        if (d) [self keWrapSelection:@"**" suffix:@"**" delegate:d];
    } else if ([action isEqualToString:@"italic"]) {
        if (d) [self keWrapSelection:@"*" suffix:@"*" delegate:d];
    } else if ([action isEqualToString:@"underline"]) {
        if (d) [self keWrapSelection:@"<u>" suffix:@"</u>" delegate:d];
    } else if ([action isEqualToString:@"calculator"]) {
        if (d) [self keCalculator:d];
    } else if ([action isEqualToString:@"scriptMenu"]) {
        [self keShowScriptMenu];
    } else if ([action isEqualToString:@"script"]) {
        if (d) [self keRunScriptNamed:value delegate:d];
    } else if ([action isEqualToString:@"ai"]) {
        if (d) [self keAI:value delegate:d];
    } else if ([action isEqualToString:@"translate"]) {
        if (d) [self keTranslate:d];
    }
}

@end

#pragma mark - Mounting: toolbar lives ONLY inside UIKeyboardLayoutStar

// Attach the single toolbar instance to this keyboard layout view.
// Never called for any other view class; never searches windows.
static void KEAttachToLayout(UIView *layoutView) {
    if (!layoutView || gAttaching) return;
    Class layoutClass = objc_getClass("UIKeyboardLayoutStar");
    if (!layoutClass || ![layoutView isKindOfClass:layoutClass]) return;
    gAttaching = YES;
    @try {
        if (!KEToolbarShouldShow()) {
            [gToolbar removeFromSuperview];
            gToolbarHost = nil;
            return;
        }
        if (!gToolbar) {
            gToolbar = [[KEToolbar alloc] initWithFrame:
                CGRectMake(0, 0, layoutView.bounds.size.width,
                           gPrefs.panelHeight)];
        }
        if (gToolbar.superview != layoutView) {
            [gToolbar removeFromSuperview]; // leave any previous host first
            [layoutView addSubview:gToolbar];
        }
        gToolbarHost = layoutView;
        gToolbar.frame = CGRectMake(0, 0, layoutView.bounds.size.width,
                                    gPrefs.panelHeight);
        gToolbar.hidden = NO;
        [layoutView bringSubviewToFront:gToolbar];
    } @finally {
        gAttaching = NO;
    }
}

static void KEAttachAsync(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gToolbarHost) KEAttachToLayout(gToolbarHost);
    });
}

// After the system lays out the keyboard, shift its own content down by
// panelHeight so the toolbar occupies the space at the top instead of
// covering the candidate bar / first key row. The added bottom padding
// (see the UIKeyboardImpl hook below) has already grown the keyboard by
// panelHeight, so the shifted content lands exactly where it would have
// been without the toolbar. Subviews already at or below panelHeight
// are left alone, so repeated layout passes are stable; if the system
// resets frames, they get shifted again. Full-bounds background /
// dimming / backdrop views are not shifted: they must keep covering the
// whole layout, including behind the toolbar.
static void KEShiftKeyboardContent(UIView *layoutView) {
    if (!KEToolbarShouldShow()) return;
    CGFloat panel = gPrefs.panelHeight;
    for (UIView *subview in layoutView.subviews) {
        if (subview == gToolbar || subview.hidden) continue;
        NSString *className = NSStringFromClass([subview class]);
        if ([className containsString:@"Background"] ||
            [className containsString:@"Dimming"] ||
            [className containsString:@"Backdrop"])
            continue;
        CGRect frame = subview.frame;
        if (frame.size.height <= 0) continue;
        // Only shift content that starts in the toolbar's band and is
        // tall enough to be keyboard content (keyplane / candidate bar),
        // not small decorations.
        if (frame.origin.y < panel - 0.5 && frame.size.height > panel) {
            frame.origin.y += panel;
            subview.frame = frame;
        }
    }
}

#pragma mark - Hooks

%hook UIKeyboardImpl

// Grow the keyboard by panelHeight. This is a UIKeyboardImpl CLASS
// method in UIKit. The BOTTOM inset is the one that increases total
// keyboard height (dock space; cf. Little12/LittleXS/Poseidon setting
// orig.bottom). Adding to the top inset (0.3.1) did not grow the
// keyboard, so shifting the keyplane down pushed the dock off-screen.
// KEShiftKeyboardContent moves the keyplane down into the added bottom
// space, leaving keys and dock at their original absolute positions.
+ (UIEdgeInsets)deviceSpecificPaddingForInterfaceOrientation:(__unused long long)orientation
                                                    inputMode:(__unused id)inputMode {
    UIEdgeInsets insets = %orig;
    if (KEToolbarShouldShow()) insets.bottom += gPrefs.panelHeight;
    return insets;
}

- (void)setInputDelegate:(id)delegate {
    %orig;
    if (delegate) gCachedDelegate = delegate;
    KEAttachAsync();
}

%end

%hook UIKeyboardLayoutStar

- (void)didMoveToWindow {
    %orig;
    if (self.window) {
        KEAttachToLayout(self);
    } else if (gToolbarHost == self) {
        [gToolbar removeFromSuperview];
        gToolbarHost = nil;
    }
}

- (void)layoutSubviews {
    %orig;
    if (gAttaching) return;
    if (!KEToolbarShouldShow()) {
        if (gToolbar.superview == self) [gToolbar removeFromSuperview];
        return;
    }
    KEAttachToLayout(self);
    KEShiftKeyboardContent(self);
    if (gToolbar.superview == self) {
        gToolbar.frame = CGRectMake(0, 0, self.bounds.size.width,
                                    gPrefs.panelHeight);
        [self bringSubviewToFront:gToolbar];
    }
}

%end

%hook UIKeyboardDockView

// Self-correct the dock (globe / dictation / clipboard icons) from its
// actual frames, whatever the system layout did with the added bottom
// padding: if the dock frame extends past the window's bottom edge,
// pull it back up; if its icon buttons are anchored to the top of a
// dock that grew by panelHeight (which would overlap the bottom key
// row), push them down to the dock's bottom. Both checks are no-ops
// when the system already placed everything correctly, and stable
// across repeated layout passes.
- (void)layoutSubviews {
    %orig;
    if (!KEToolbarShouldShow() || !self.window) return;

    CGRect frameInWindow = [self convertRect:self.bounds toView:nil];
    CGFloat overflow = CGRectGetMaxY(frameInWindow) -
                       self.window.bounds.size.height;
    if (overflow > 0.5) {
        CGRect frame = self.frame;
        frame.origin.y -= overflow;
        self.frame = frame;
    }

    CGFloat boundsHeight = self.bounds.size.height;
    CGFloat maxIconBottom = 0;
    for (UIView *subview in self.subviews) {
        if (subview.hidden) continue;
        CGRect f = subview.frame;
        // Icon buttons only: skip full-width bars (e.g. Barmoji) and
        // full-bounds backgrounds.
        if (f.size.height <= 0 || f.size.height > 60 ||
            f.size.width > self.bounds.size.width * 0.5)
            continue;
        maxIconBottom = MAX(maxIconBottom, CGRectGetMaxY(f));
    }
    CGFloat desiredBottom = boundsHeight - 14;
    if (maxIconBottom > 0 && maxIconBottom < desiredBottom - 20) {
        CGFloat delta = desiredBottom - maxIconBottom;
        for (UIView *subview in self.subviews) {
            if (subview.hidden) continue;
            CGRect f = subview.frame;
            if (f.size.height <= 0 || f.size.height > 60 ||
                f.size.width > self.bounds.size.width * 0.5)
                continue;
            f.origin.y += delta;
            subview.frame = f;
        }
    }
}

%end

#pragma mark - Constructor

static void KEPrefsChanged(CFNotificationCenterRef center, void *observer,
                           CFStringRef name, const void *object,
                           CFDictionaryRef userInfo) {
    (void)center; (void)observer; (void)name; (void)object; (void)userInfo;
    KELoadPrefs();
    dispatch_async(dispatch_get_main_queue(), ^{
        [gToolbar rebuild];
        if (gToolbarHost) {
            KEAttachToLayout(gToolbarHost);
            [gToolbarHost setNeedsLayout];
        }
    });
}

%ctor {
    KELoadPrefs();

    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), NULL, KEPrefsChanged,
        (__bridge CFStringRef)kKEPrefsNotification, NULL,
        CFNotificationSuspensionBehaviorCoalesce);

    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserverForName:@"UITextInputResponderDidChangeNotification"
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(__unused NSNotification *note) {
                        (void)KECurrentInputDelegate();
                        // Refresh visibility (e.g. secure fields) on the
                        // existing host only; mounting stays layout-only.
                        if (gToolbarHost) {
                            KEAttachToLayout(gToolbarHost);
                            [gToolbarHost setNeedsLayout];
                        }
                    }];
    [center addObserverForName:UIKeyboardDidShowNotification
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(__unused NSNotification *note) {
                        KEAttachAsync();
                    }];
}
