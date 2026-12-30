#import <UIKit/UIKit.h>
#import <objc/runtime.h>

// SquidKeyboard - keyboard toolbar tweak (SquidExtender core clone)
// Hooks UIInputViewController / UIKeyboardImpl to attach toolbar above keyboard.
// Buttons: paste, selectAll, copy, cut, cursor left/right, line start/end, dismiss.

static BOOL gEnabled = YES;
static const CGFloat kToolbarHeight = 44.0;

static void loadPrefs(void) {
    NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:
        @"/var/mobile/Library/Preferences/com.kai.squidkeyboard.plist"];
    if (prefs[@"enabled"]) gEnabled = [prefs[@"enabled"] boolValue];
}

// Find current first responder text input
static id<UITextInput> currentTextInput(void) {
    UIWindow *key = nil;
    for (UIWindowScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive) {
            for (UIWindow *w in scene.windows) if (w.isKeyWindow) key = w;
        }
    }
    if (!key) key = UIApplication.sharedApplication.keyWindow;
    UIView *fr = nil;
    // BFS for first responder
    NSMutableArray *queue = [NSMutableArray arrayWithObject:key ?: @""];
    while (queue.count) {
        id obj = queue.firstObject; [queue removeObjectAtIndex:0];
        if (![obj isKindOfClass:[UIView class]]) continue;
        UIView *v = obj;
        if (v.isFirstResponder) { fr = v; break; }
        [queue addObjectsFromArray:v.subviews];
    }
    if ([fr conformsToProtocol:@protocol(UITextInput)]) return (id<UITextInput>)fr;
    return nil;
}

@interface SQToolbar : UIView
@end
@implementation SQToolbar
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor colorWithWhite:0.95 alpha:0.95];
        if (@available(iOS 13.0, *)) self.backgroundColor = UIColor.systemGray6Color;
        UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:self.bounds];
        scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        scroll.showsHorizontalScrollIndicator = NO;
        [self addSubview:scroll];
        NSArray *titles = @[@"粘贴",@"全选",@"复制",@"剪切",@"◀",@"▶",@"行首",@"行尾",@"收起"];
        NSArray *sels = @[@"sqPaste",@"sqSelectAll",@"sqCopy",@"sqCut",@"sqLeft",@"sqRight",@"sqLineStart",@"sqLineEnd",@"sqDismiss"];
        CGFloat x = 6;
        for (NSUInteger i = 0; i < titles.count; i++) {
            UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
            b.frame = CGRectMake(x, 6, 52, 32);
            [b setTitle:titles[i] forState:UIControlStateNormal];
            b.titleLabel.font = [UIFont systemFontOfSize:14];
            b.backgroundColor = [UIColor colorWithWhite:1 alpha:0.9];
            b.layer.cornerRadius = 8;
            [b addTarget:self action:NSSelectorFromString(sels[i]) forControlEvents:UIControlEventTouchUpInside];
            [scroll addSubview:b];
            x += 58;
        }
        scroll.contentSize = CGSizeMake(x, kToolbarHeight);
    }
    return self;
}
- (void)sqPaste { id<UITextInput> t = currentTextInput(); NSString *s = UIPasteboard.generalPasteboard.string; if (t && s) [t insertText:s]; }
- (void)sqSelectAll { id<UITextInput> t = currentTextInput(); if (t) t.selectedTextRange = [t textRangeFromPosition:t.beginningOfDocument toPosition:t.endOfDocument]; }
- (void)sqCopy { id<UITextInput> t = currentTextInput(); if (t && t.selectedTextRange) { NSString *s = [t textInRange:t.selectedTextRange]; if (s) UIPasteboard.generalPasteboard.string = s; } }
- (void)sqCut { [self sqCopy]; id<UITextInput> t = currentTextInput(); if (t) [t replaceRange:t.selectedTextRange withText:@""]; }
- (void)moveCursor:(NSInteger)offset {
    id<UITextInput> t = currentTextInput(); if (!t) return;
    UITextPosition *pos = t.selectedTextRange.start;
    UITextPosition *np = [t positionFromPosition:pos offset:offset];
    if (np) t.selectedTextRange = [t textRangeFromPosition:np toPosition:np];
}
- (void)sqLeft { [self moveCursor:-1]; }
- (void)sqRight { [self moveCursor:1]; }
- (void)sqLineStart {
    id<UITextInput> t = currentTextInput(); if (!t) return;
    // Move left until newline or beginning (bounded)
    for (int i = 0; i < 2000; i++) {
        UITextPosition *pos = t.selectedTextRange.start;
        UITextPosition *prev = [t positionFromPosition:pos offset:-1];
        if (!prev) break;
        NSString *ch = [t textInRange:[t textRangeFromPosition:prev toPosition:pos]];
        if ([ch isEqualToString:@"\n"]) break;
        t.selectedTextRange = [t textRangeFromPosition:prev toPosition:prev];
    }
}
- (void)sqLineEnd {
    id<UITextInput> t = currentTextInput(); if (!t) return;
    for (int i = 0; i < 2000; i++) {
        UITextPosition *pos = t.selectedTextRange.start;
        UITextPosition *next = [t positionFromPosition:pos offset:1];
        if (!next) break;
        NSString *ch = [t textInRange:[t textRangeFromPosition:pos toPosition:next]];
        if ([ch isEqualToString:@"\n"]) break;
        t.selectedTextRange = [t textRangeFromPosition:next toPosition:next];
    }
}
- (void)sqDismiss { [[UIApplication sharedApplication] sendAction:@selector(resignFirstResponder) to:nil from:nil forEvent:nil]; }
@end

// Attach as inputAccessoryView via swizzling becomeFirstResponder on text views/fields
static void attachToolbar(UIView *view) {
    if (!gEnabled) return;
    if ([view isKindOfClass:[UITextField class]]) {
        UITextField *tf = (UITextField *)view;
        if (!tf.inputAccessoryView) tf.inputAccessoryView = [[SQToolbar alloc] initWithFrame:CGRectMake(0,0,UIScreen.mainScreen.bounds.size.width,kToolbarHeight)];
    } else if ([view isKindOfClass:[UITextView class]]) {
        UITextView *tv = (UITextView *)view;
        if (!tv.inputAccessoryView) tv.inputAccessoryView = [[SQToolbar alloc] initWithFrame:CGRectMake(0,0,UIScreen.mainScreen.bounds.size.width,kToolbarHeight)];
    }
}

%hook UITextField
- (BOOL)becomeFirstResponder { attachToolbar(self); return %orig; }
%end

%hook UITextView
- (BOOL)becomeFirstResponder { attachToolbar(self); return %orig; }
%end

%ctor {
    loadPrefs();
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
        (CFNotificationCallback)loadPrefs,
        CFSTR("com.kai.squidkeyboard/prefs"), NULL, CFNotificationSuspensionBehaviorCoalesce);
}
