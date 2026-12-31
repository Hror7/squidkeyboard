#import <UIKit/UIKit.h>
#import <objc/runtime.h>

// 键盘增强 settings bundle (PreferenceLoader).
// Writes the com.kai.keyboardenhance domain and posts the Darwin
// notification com.kai.keyboardenhance/prefs so the tweak hot-reloads.

static NSString *const kKEDomain = @"com.kai.keyboardenhance";
static NSString *const kKEPrefsNotification = @"com.kai.keyboardenhance/prefs";

#pragma mark - Minimal Preferences framework declarations

typedef NS_ENUM(NSInteger, KEPSCellType) {
    KEPSGroupCell = 0,
    KEPSLinkCell = 1,
    KEPSListItemCell = 2,
    KEPSTitleValueCell = 4,
    KEPSSliderCell = 5,
    KEPSSwitchCell = 6,
    KEPSStaticTextCell = 7,
    KEPSEditTextCell = 8,
    KEPSSegmentCell = 9,
    KEPSSecureEditTextCell = 12,
    KEPSButtonCell = 13,
};

@interface PSSpecifier : NSObject {
@public
    // action is a public ivar in the real Preferences framework, NOT a
    // property: there is no setAction:. Declaring it as a property made
    // s.action = ... send the nonexistent setAction: and crash Settings
    // while building the root specifiers (0.3.0/0.3.1). The non-fragile
    // ABI resolves this ivar's offset by name at load time, matching the
    // theos Preferences headers.
    SEL action;
}
+ (instancetype)preferenceSpecifierNamed:(NSString *)name
                                  target:(id)target
                                     set:(SEL)set
                                     get:(SEL)get
                                  detail:(Class)detail
                                    cell:(NSInteger)cell
                                    edit:(Class)edit;
- (void)setProperty:(id)value forKey:(NSString *)key;
- (id)propertyForKey:(NSString *)key;
@end

@interface PSListController : UIViewController <UITableViewDataSource,
                                                UITableViewDelegate>
@property (nonatomic, strong) NSMutableArray *specifiers;
- (id)readPreferenceValue:(PSSpecifier *)specifier;
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier;
- (void)reloadSpecifiers;
@end

#pragma mark - Shared storage helpers

static id KEStoredValue(NSString *key) {
    CFPropertyListRef value = CFPreferencesCopyAppValue(
        (__bridge CFStringRef)key, (__bridge CFStringRef)kKEDomain);
    return value ? CFBridgingRelease(value) : nil;
}

static void KEStoreValue(NSString *key, id value) {
    CFPreferencesSetAppValue((__bridge CFStringRef)key,
                             (__bridge CFPropertyListRef)value,
                             (__bridge CFStringRef)kKEDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)kKEDomain);
    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)kKEPrefsNotification, NULL, NULL, YES);
}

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



static NSMutableArray<NSMutableDictionary *> *KELoadActionsForEdit(void) {
    id stored = KEStoredValue(@"actions");
    NSArray *source = [stored isKindOfClass:[NSArray class]] && [stored count]
        ? stored : KEDefaultActions();
    NSMutableArray<NSMutableDictionary *> *result = [NSMutableArray array];
    for (NSDictionary *b in source)
        if ([b isKindOfClass:[NSDictionary class]])
            [result addObject:[b mutableCopy]];
    return result;
}

static NSMutableDictionary<NSString *, NSString *> *KELoadScriptsForEdit(void) {
    id stored = KEStoredValue(@"scripts");
    NSDictionary *source =
        [stored isKindOfClass:[NSDictionary class]] && [stored count]
            ? stored : KEDefaultScripts();
    return [source mutableCopy];
}

#pragma mark - Specifier factories

@interface KEBaseListController : PSListController
@end

@implementation KEBaseListController

- (PSSpecifier *)keGroup:(NSString *)title footer:(NSString *)footer {
    PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:title
                                                   target:self set:nil get:nil
                                                   detail:nil
                                                     cell:KEPSGroupCell
                                                     edit:nil];
    if (footer) [s setProperty:footer forKey:@"footerText"];
    return s;
}

- (PSSpecifier *)keSwitch:(NSString *)title key:(NSString *)key
                  default:(BOOL)def {
    PSSpecifier *s = [PSSpecifier
        preferenceSpecifierNamed:title target:self
                             set:@selector(setPreferenceValue:specifier:)
                             get:@selector(readPreferenceValue:)
                          detail:nil cell:KEPSSwitchCell edit:nil];
    [s setProperty:key forKey:@"key"];
    [s setProperty:kKEDomain forKey:@"defaults"];
    [s setProperty:@(def) forKey:@"default"];
    [s setProperty:kKEPrefsNotification forKey:@"PostNotification"];
    return s;
}

- (PSSpecifier *)keSlider:(NSString *)title key:(NSString *)key
                  default:(double)def min:(double)min max:(double)max {
    PSSpecifier *s = [PSSpecifier
        preferenceSpecifierNamed:title target:self
                             set:@selector(setPreferenceValue:specifier:)
                             get:@selector(readPreferenceValue:)
                          detail:nil cell:KEPSSliderCell edit:nil];
    [s setProperty:key forKey:@"key"];
    [s setProperty:kKEDomain forKey:@"defaults"];
    [s setProperty:@(def) forKey:@"default"];
    [s setProperty:@(min) forKey:@"min"];
    [s setProperty:@(max) forKey:@"max"];
    [s setProperty:@YES forKey:@"showValue"];
    [s setProperty:kKEPrefsNotification forKey:@"PostNotification"];
    return s;
}

- (PSSpecifier *)keText:(NSString *)title key:(NSString *)key
                default:(NSString *)def secure:(BOOL)secure {
    PSSpecifier *s = [PSSpecifier
        preferenceSpecifierNamed:title target:self
                             set:@selector(setPreferenceValue:specifier:)
                             get:@selector(readPreferenceValue:)
                          detail:nil
                            cell:secure ? KEPSSecureEditTextCell
                                        : KEPSEditTextCell
                            edit:nil];
    [s setProperty:key forKey:@"key"];
    [s setProperty:kKEDomain forKey:@"defaults"];
    if (def) [s setProperty:def forKey:@"default"];
    [s setProperty:kKEPrefsNotification forKey:@"PostNotification"];
    return s;
}

- (PSSpecifier *)keLink:(NSString *)title detail:(Class)detail {
    PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:title
                                                   target:self set:nil get:nil
                                                   detail:detail
                                                     cell:KEPSLinkCell
                                                     edit:nil];
    [s setProperty:@YES forKey:@"isController"];
    return s;
}

- (PSSpecifier *)keButton:(NSString *)title action:(SEL)action {
    PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:title
                                                   target:self set:nil get:nil
                                                   detail:nil
                                                     cell:KEPSButtonCell
                                                     edit:nil];
    s->action = action;
    return s;
}

@end

@class KEButtonsListController, KELayoutListController, KEAiListController,
       KEScriptsListController;

#pragma mark - Root

@interface KERootListController : KEBaseListController
@end

@implementation KERootListController

- (NSMutableArray *)specifiers {
    NSMutableArray *specifiers = objc_getAssociatedObject(self, _cmd);
    if (!specifiers) {
        specifiers = [NSMutableArray arrayWithArray:@[
            [self keGroup:@"键盘增强" footer:
                @"工具栏挂在键盘上方；点按执行动作，四向滑动执行对应动作，长按打开子菜单。修改后立即生效，不用注销。"],
            [self keSwitch:@"启用键盘增强" key:@"enabled" default:YES],
            [self keSwitch:@"密码输入框内停用" key:@"disableInSecure"
                   default:YES],
            [self keGroup:@"反馈" footer:nil],
            [self keSwitch:@"触感反馈" key:@"hapticEnabled" default:YES],
            [self keSwitch:@"按键音效" key:@"soundEnabled" default:NO],
            [self keSwitch:@"按钮动画" key:@"animateEnabled" default:YES],
            [self keGroup:@"设置" footer:nil],
            [self keLink:@"按钮与动作"
                  detail:NSClassFromString(@"KEButtonsListController")],
            [self keLink:@"面板布局与颜色"
                  detail:NSClassFromString(@"KELayoutListController")],
            [self keLink:@"AI 与翻译"
                  detail:NSClassFromString(@"KEAiListController")],
            [self keLink:@"JS 脚本"
                  detail:NSClassFromString(@"KEScriptsListController")],
            [self keGroup:@"试试键盘" footer:
                @"点下面输入框，键盘上方应出现工具栏。"],
            [self keText:@"测试输入" key:@"testInput" default:nil secure:NO],
            [self keGroup:@"" footer:@"键盘增强 0.3.3"],
            [self keButton:@"恢复全部默认" action:@selector(keResetAll)],
        ]];
        objc_setAssociatedObject(self, _cmd, specifiers,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self setSpecifiers:specifiers];
    }
    return specifiers;
}

- (void)keResetAll {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"恢复全部默认？"
                         message:@"按钮、脚本、AI 和布局设置都会清空。"
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"恢复"
                                              style:UIAlertActionStyleDestructive
                                            handler:^(__unused UIAlertAction *a) {
        CFArrayRef keys = CFPreferencesCopyKeyList(
            (__bridge CFStringRef)kKEDomain, kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost);
        if (keys) {
            for (NSString *key in (__bridge NSArray *)keys)
                CFPreferencesSetAppValue((__bridge CFStringRef)key, NULL,
                                         (__bridge CFStringRef)kKEDomain);
            CFRelease(keys);
        }
        CFPreferencesAppSynchronize((__bridge CFStringRef)kKEDomain);
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            (__bridge CFStringRef)kKEPrefsNotification, NULL, NULL, YES);
        [self reloadSpecifiers];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end

#pragma mark - Layout & colors

@interface KELayoutListController : KEBaseListController
@end

@implementation KELayoutListController

- (NSMutableArray *)specifiers {
    NSMutableArray *specifiers = objc_getAssociatedObject(self, _cmd);
    if (!specifiers) {
        specifiers = [NSMutableArray arrayWithArray:@[
            [self keGroup:@"面板" footer:
                @"面板高度修改后，收起键盘再打开生效。按钮数量为 0 时固定宽度可横向滑动。"],
            [self keSlider:@"面板高度" key:@"panelHeight" default:44
                       min:30 max:80],
            [self keSlider:@"上边距" key:@"panelTopMargin" default:0
                       min:0 max:20],
            [self keSlider:@"左右边距" key:@"panelLeftMargin" default:0
                       min:0 max:30],
            [self keGroup:@"按钮" footer:nil],
            [self keSlider:@"每行按钮数量（0=滑动）" key:@"buttonNumber"
                   default:0 min:0 max:12],
            [self keSlider:@"按钮圆角" key:@"buttonRadius" default:8
                       min:0 max:20],
            [self keSlider:@"按钮字号" key:@"buttonTextSize" default:14
                       min:10 max:20],
            [self keSlider:@"按钮横向间距" key:@"buttonMarginH" default:6
                       min:0 max:16],
            [self keSlider:@"按钮纵向间距" key:@"buttonMarginV" default:6
                       min:0 max:16],
            [self keGroup:@"颜色（十六进制，如 #FF9500，留空跟随系统）"
                   footer:nil],
            [self keText:@"面板浅色" key:@"panelColorLight" default:nil
                  secure:NO],
            [self keText:@"面板深色" key:@"panelColorDark" default:nil
                  secure:NO],
            [self keText:@"按钮浅色" key:@"buttonColorLight" default:nil
                  secure:NO],
            [self keText:@"按钮深色" key:@"buttonColorDark" default:nil
                  secure:NO],
            [self keText:@"文字浅色" key:@"textColorLight" default:nil
                  secure:NO],
            [self keText:@"文字深色" key:@"textColorDark" default:nil
                  secure:NO],
        ]];
        objc_setAssociatedObject(self, _cmd, specifiers,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self setSpecifiers:specifiers];
    }
    return specifiers;
}

@end

#pragma mark - AI

@interface KEAiListController : KEBaseListController
@end

@implementation KEAiListController

- (NSMutableArray *)specifiers {
    NSMutableArray *specifiers = objc_getAssociatedObject(self, _cmd);
    if (!specifiers) {
        specifiers = [NSMutableArray arrayWithArray:@[
            [self keGroup:@"AI（ChatGPT 兼容接口）" footer:
                @"填服务器地址、模型和 Key 后，工具栏 AI 按钮处理选中文字（没选中处理全文），结果替换原文。翻译在有 Key 时走 AI，没 Key 时走免费翻译接口。"],
            [self keText:@"服务器地址" key:@"aiBaseURL"
                 default:@"https://api.openai.com/v1" secure:NO],
            [self keText:@"模型" key:@"aiModel" default:@"gpt-4o-mini"
                  secure:NO],
            [self keText:@"API Key" key:@"aiKey" default:nil secure:YES],
            [self keText:@"默认提示词" key:@"aiPrompt"
                 default:@"处理下面的文字，只输出处理后的结果，不要解释："
                  secure:NO],
        ]];
        objc_setAssociatedObject(self, _cmd, specifiers,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self setSpecifiers:specifiers];
    }
    return specifiers;
}

@end

#pragma mark - Buttons & actions editing

static NSString *const kKEActionHelp =
    @"可用动作：paste 粘贴 / pasteReplaceAll 全选粘贴 / copy 复制 / "
    @"copyAll 复制全部 / cut 剪切 / cutAll 剪切全部 / selectAll 全选 / "
    @"selectWord 选词 / selectLine 选行 / selectSentence 选句 / "
    @"selectParagraph 选段 / undo 撤销 / redo 重做 / clear 清空 / "
    @"restoreCleared 恢复清空 / expandSelection 选区扩大 / "
    @"shrinkSelection 选区缩小 / cursorLeft/Right/Up/Down 光标移动 / "
    @"lineStart 行首 / lineEnd 行尾 / docStart 文首 / docEnd 文尾 / "
    @"insert 插入模板（值可用 {{CURSOR}} {{SELECTION}} {{PASTEBOARD}}）/ "
    @"return 回车 / send 发送 / dismiss 收键盘 / globe 地球键 / "
    @"dictation 听写 / convertChinese 简繁转换 / bold 加粗 / "
    @"italic 斜体 / underline 下划线 / calculator 计算器 / "
    @"clipboardHistory 剪贴板历史 / scriptMenu 脚本菜单 / "
    @"script 脚本（值为脚本名）/ ai AI（值为提示词）/ translate 翻译 / "
    @"none 无";

@interface KEButtonEditController : UITableViewController
@property (nonatomic, strong) NSMutableDictionary *button;
@property (nonatomic, copy) void (^onSave)(void);
@property (nonatomic, strong) NSMutableDictionary<NSString *, UITextField *> *fields;
@property (nonatomic, strong) UITextView *subsView;
@property (nonatomic, strong) UISwitch *enableSwitch;
@end

@interface KEButtonsListController : UITableViewController
@property (nonatomic, strong) NSMutableArray<NSMutableDictionary *> *actions;
// PreferenceLoader/PSListController set (and may read back) these on the
// detail controller it pushes; plain UITableViewController has none of
// them, so provide real storage instead of empty setters.
@property (nonatomic, strong) id specifier;
@property (nonatomic, strong) id parentController;
@property (nonatomic, strong) id rootController;
@end

@implementation KEButtonsListController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"按钮与动作";
    self.actions = KELoadActionsForEdit();
    UIBarButtonItem *addItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:
            UIBarButtonSystemItemAdd target:self action:@selector(keAdd)];
    // Edit goes on the right: assigning leftBarButtonItem would
    // replace the system back button.
    self.navigationItem.rightBarButtonItems =
        @[addItem, self.editButtonItem];
    UIBarButtonItem *reset = [[UIBarButtonItem alloc]
        initWithTitle:@"恢复默认" style:UIBarButtonItemStylePlain
               target:self action:@selector(keReset)];
    self.toolbarItems = @[reset];
    self.navigationController.toolbarHidden = NO;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.navigationController.toolbarHidden = NO;
    [self.tableView reloadData];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    self.navigationController.toolbarHidden = YES;
}

- (void)keSave {
    KEStoreValue(@"actions", self.actions);
}

- (void)keAdd {
    NSMutableDictionary *button = [KEBtn(@"新按钮", @"", @"paste",
                                         @"none", @"none", @"none",
                                         @"none", @[]) mutableCopy];
    [self.actions addObject:button];
    [self keSave];
    [self.tableView reloadData];
    [self keEditAtIndex:self.actions.count - 1];
}

- (void)keReset {
    self.actions = [NSMutableArray array];
    for (NSDictionary *b in KEDefaultActions())
        [self.actions addObject:[b mutableCopy]];
    [self keSave];
    [self.tableView reloadData];
}

- (void)keEditAtIndex:(NSUInteger)index {
    KEButtonEditController *editor =
        [[NSClassFromString(@"KEButtonEditController") alloc] init];
    [editor setValue:self.actions[index] forKey:@"button"];
    __weak KEButtonsListController *weakSelf = self;
    [editor setValue:^{ [weakSelf keSave]; } forKey:@"onSave"];
    [self.navigationController pushViewController:editor animated:YES];
}

- (NSInteger)tableView:(UITableView *)tableView
 numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.actions.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView
        dequeueReusableCellWithIdentifier:@"button"];
    if (!cell)
        cell = [[UITableViewCell alloc]
            initWithStyle:UITableViewCellStyleSubtitle
          reuseIdentifier:@"button"];
    NSDictionary *b = self.actions[(NSUInteger)indexPath.row];
    NSString *title = b[@"title"];
    cell.textLabel.text = title.length ? title : (b[@"image"] ?: @"按钮");
    cell.detailTextLabel.text = [NSString stringWithFormat:
        @"点按 %@ · 上滑 %@ · 下滑 %@ · 长按 %lu 项%@",
        b[@"action"] ?: @"none", b[@"up"] ?: @"none",
        b[@"down"] ?: @"none",
        (unsigned long)[b[@"subs"] count],
        [b[@"enable"] boolValue] ? @"" : @" · 已停用"];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [self keEditAtIndex:(NSUInteger)indexPath.row];
}

- (void)tableView:(UITableView *)tableView
    commitEditingStyle:(UITableViewCellEditingStyle)style
     forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (style == UITableViewCellEditingStyleDelete) {
        [self.actions removeObjectAtIndex:(NSUInteger)indexPath.row];
        [self keSave];
        [tableView deleteRowsAtIndexPaths:@[indexPath]
                         withRowAnimation:UITableViewRowAnimationAutomatic];
    }
}

- (void)tableView:(UITableView *)tableView
    moveRowAtIndexPath:(NSIndexPath *)from
           toIndexPath:(NSIndexPath *)to {
    NSMutableDictionary *button = self.actions[(NSUInteger)from.row];
    [self.actions removeObjectAtIndex:(NSUInteger)from.row];
    [self.actions insertObject:button atIndex:(NSUInteger)to.row];
    [self keSave];
}

@end

@implementation KEButtonEditController

- (NSArray<NSArray<NSString *> *> *)keRows {
    return @[
        @[@"标题", @"title"], @[@"SF Symbol 图标名", @"image"],
        @[@"点按动作", @"action"], @[@"上滑动作", @"up"],
        @[@"下滑动作", @"down"], @[@"左滑动作", @"left"],
        @[@"右滑动作", @"right"], @[@"值（模板/提示词/脚本名）", @"value"],
    ];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"编辑按钮";
    self.fields = [NSMutableDictionary dictionary];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemSave
                             target:self action:@selector(keSave)];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}

- (NSInteger)tableView:(UITableView *)tableView
 numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return (NSInteger)[self keRows].count;
    return 1;
}

- (NSString *)tableView:(UITableView *)tableView
    titleForHeaderInSection:(NSInteger)section {
    if (section == 1) return @"长按子菜单（每行：标题=动作 或 标题=动作:值）";
    if (section == 2) return @"启用";
    return kKEActionHelp;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc]
        initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (indexPath.section == 0) {
        NSArray *row = [self keRows][(NSUInteger)indexPath.row];
        UILabel *label = [[UILabel alloc] initWithFrame:
            CGRectMake(16, 0, 130, 44)];
        label.text = row[0];
        label.font = [UIFont systemFontOfSize:13];
        [cell.contentView addSubview:label];
        UITextField *field = [[UITextField alloc] initWithFrame:
            CGRectMake(150, 0, cell.bounds.size.width - 166, 44)];
        field.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        field.text = self.button[row[1]] ?: @"";
        field.font = [UIFont systemFontOfSize:14];
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        self.fields[row[1]] = field;
        [cell.contentView addSubview:field];
    } else if (indexPath.section == 1) {
        if (!self.subsView) {
            self.subsView = [[UITextView alloc] initWithFrame:
                CGRectMake(8, 4, cell.bounds.size.width - 16, 132)];
            self.subsView.autoresizingMask =
                UIViewAutoresizingFlexibleWidth;
            self.subsView.font = [UIFont systemFontOfSize:13];
            NSMutableArray *lines = [NSMutableArray array];
            for (NSDictionary *sub in self.button[@"subs"] ?: @[]) {
                NSString *line = [NSString stringWithFormat:@"%@=%@",
                                  sub[@"title"] ?: @"",
                                  sub[@"action"] ?: @"none"];
                if ([sub[@"value"] length])
                    line = [line stringByAppendingFormat:@":%@",
                            sub[@"value"]];
                [lines addObject:line];
            }
            self.subsView.text = [lines componentsJoinedByString:@"\n"];
        }
        [cell.contentView addSubview:self.subsView];
    } else {
        cell.textLabel.text = @"启用这个按钮";
        if (!self.enableSwitch) {
            self.enableSwitch = [[UISwitch alloc] init];
            self.enableSwitch.on = !self.button[@"enable"] ||
                                   [self.button[@"enable"] boolValue];
        }
        cell.accessoryView = self.enableSwitch;
    }
    return cell;
}

- (CGFloat)tableView:(UITableView *)tableView
    heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    return indexPath.section == 1 ? 140 : 44;
}

- (void)keSave {
    for (NSString *key in self.fields)
        self.button[key] = self.fields[key].text ?: @"";
    NSMutableArray *subs = [NSMutableArray array];
    for (NSString *line in [self.subsView.text
             componentsSeparatedByString:@"\n"]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
        if (!trimmed.length) continue;
        NSRange eq = [trimmed rangeOfString:@"="];
        if (eq.location == NSNotFound) continue;
        NSString *title = [trimmed substringToIndex:eq.location];
        NSString *rest = [trimmed substringFromIndex:eq.location + 1];
        NSString *action = rest, *value = nil;
        NSRange colon = [rest rangeOfString:@":"];
        if (colon.location != NSNotFound) {
            action = [rest substringToIndex:colon.location];
            value = [rest substringFromIndex:colon.location + 1];
        }
        NSMutableDictionary *sub = [@{@"title": title,
                                      @"action": action} mutableCopy];
        if (value.length) sub[@"value"] = value;
        [subs addObject:sub];
    }
    self.button[@"subs"] = subs;
    self.button[@"enable"] = @(self.enableSwitch.on);
    if (self.onSave) self.onSave();
    [self.navigationController popViewControllerAnimated:YES];
}

@end

#pragma mark - Scripts editing

@interface KEScriptEditController : UIViewController
@property (nonatomic, strong) NSString *scriptName;
@property (nonatomic, strong) NSString *code;
@property (nonatomic, copy) void (^onSave)(NSString *, NSString *);
@property (nonatomic, strong) UITextField *nameField;
@property (nonatomic, strong) UITextView *codeView;
@end

@interface KEScriptsListController : UITableViewController
@property (nonatomic, strong)
    NSMutableDictionary<NSString *, NSString *> *scripts;
@property (nonatomic, strong) id specifier;
@property (nonatomic, strong) id parentController;
@property (nonatomic, strong) id rootController;
@end

@implementation KEScriptsListController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"JS 脚本";
    self.scripts = KELoadScriptsForEdit();
    UIBarButtonItem *addItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:
            UIBarButtonSystemItemAdd target:self action:@selector(keAdd)];
    self.navigationItem.rightBarButtonItems =
        @[addItem, self.editButtonItem];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.tableView reloadData];
}

- (NSArray<NSString *> *)keNames {
    return [self.scripts.allKeys sortedArrayUsingSelector:@selector(compare:)];
}

- (void)keSave {
    KEStoreValue(@"scripts", self.scripts);
}

- (void)keAdd {
    NSString *name = @"新脚本";
    NSInteger i = 2;
    while (self.scripts[name])
        name = [NSString stringWithFormat:@"新脚本 %ld", (long)i++];
    self.scripts[name] =
        @"function main(str){ return str; }";
    [self keSave];
    [self.tableView reloadData];
}

- (void)keEditName:(NSString *)name {
    KEScriptEditController *editor =
        [[NSClassFromString(@"KEScriptEditController") alloc] init];
    [editor setValue:name forKey:@"scriptName"];
    [editor setValue:self.scripts[name] forKey:@"code"];
    __weak KEScriptsListController *weakSelf = self;
    [editor setValue:^(NSString *newName, NSString *code) {
        if (![newName isEqualToString:name])
            [weakSelf.scripts removeObjectForKey:name];
        if (newName.length) weakSelf.scripts[newName] = code ?: @"";
        [weakSelf keSave];
    } forKey:@"onSave"];
    [self.navigationController pushViewController:editor animated:YES];
}

- (NSInteger)tableView:(UITableView *)tableView
 numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)[self keNames].count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView
        dequeueReusableCellWithIdentifier:@"script"];
    if (!cell)
        cell = [[UITableViewCell alloc]
            initWithStyle:UITableViewCellStyleSubtitle
          reuseIdentifier:@"script"];
    NSString *name = [self keNames][(NSUInteger)indexPath.row];
    cell.textLabel.text = name;
    cell.detailTextLabel.text = self.scripts[name];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [self keEditName:[self keNames][(NSUInteger)indexPath.row]];
}

- (void)tableView:(UITableView *)tableView
    commitEditingStyle:(UITableViewCellEditingStyle)style
     forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (style == UITableViewCellEditingStyleDelete) {
        [self.scripts removeObjectForKey:
            [self keNames][(NSUInteger)indexPath.row]];
        [self keSave];
        [tableView deleteRowsAtIndexPaths:@[indexPath]
                         withRowAnimation:UITableViewRowAnimationAutomatic];
    }
}

@end

@implementation KEScriptEditController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"编辑脚本";
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemSave
                             target:self action:@selector(keSave)];
    self.nameField = [[UITextField alloc] initWithFrame:
        CGRectMake(16, 100, self.view.bounds.size.width - 32, 40)];
    self.nameField.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    self.nameField.text = self.scriptName;
    self.nameField.placeholder = @"脚本名";
    self.nameField.borderStyle = UITextBorderStyleRoundedRect;
    [self.view addSubview:self.nameField];

    UILabel *hint = [[UILabel alloc] initWithFrame:
        CGRectMake(16, 148, self.view.bounds.size.width - 32, 36)];
    hint.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    hint.text = @"写 function main(str){ return 处理后的文字; }，"
                @"也可以 async function main(str){...}";
    hint.font = [UIFont systemFontOfSize:12];
    hint.textColor = UIColor.secondaryLabelColor;
    hint.numberOfLines = 2;
    [self.view addSubview:hint];

    self.codeView = [[UITextView alloc] initWithFrame:
        CGRectMake(16, 190, self.view.bounds.size.width - 32,
                   self.view.bounds.size.height - 220)];
    self.codeView.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                     UIViewAutoresizingFlexibleHeight;
    self.codeView.text = self.code;
    self.codeView.font = [UIFont fontWithName:@"Menlo" size:13] ?:
                         [UIFont systemFontOfSize:13];
    self.codeView.layer.borderColor = UIColor.separatorColor.CGColor;
    self.codeView.layer.borderWidth = 0.5;
    self.codeView.layer.cornerRadius = 8;
    self.codeView.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.codeView.autocorrectionType = UITextAutocorrectionTypeNo;
    [self.view addSubview:self.codeView];
}

- (void)keSave {
    if (self.onSave)
        self.onSave([self.nameField.text stringByTrimmingCharactersInSet:
                        [NSCharacterSet whitespaceCharacterSet]],
                    self.codeView.text);
    [self.navigationController popViewControllerAnimated:YES];
}

@end
