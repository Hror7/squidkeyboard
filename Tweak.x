#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

// 键盘增强 KeyboardEnhance
//
// Mechanism (rewritten after analysing how keyboard-toolbar tweaks work):
//  - No inputAccessoryView, no first-responder hunting.
//  - The toolbar is added as a subview of the keyboard layout view itself,
//    so it shows up in every app / input field, including custom ones.
//  - Extra top padding is added to the keyboard layout so the system makes
//    the keyboard taller instead of the toolbar covering the candidate bar.
//  - Text operations go through [[UIKeyboardImpl activeInstance] inputDelegate],
//    the UITextInput object the system is already editing.

static BOOL gEnabled = YES;
static const CGFloat kKEToolbarHeight = 44.0;
static const void *kKEToolbarAssocKey = &kKEToolbarAssocKey;
static __weak id<UITextInput> gCachedDelegate = nil;

#pragma mark - Private class declarations

@interface UIKeyboardImpl : NSObject
@end

@interface UIKeyboardLayoutStar : UIView
@end

#pragma mark - Private UIKeyboardImpl interface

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
    id<UITextInput> delegate = KECurrentInputDelegate();
    if ([delegate isKindOfClass:[UITextField class]]) {
        return [(UITextField *)delegate isSecureTextEntry];
    }
    return NO;
}

#pragma mark - Preferences

static void KELoadPrefs(void) {
    CFPropertyListRef value = CFPreferencesCopyAppValue(
        CFSTR("enabled"), CFSTR("com.kai.keyboardenhance"));
    if (value) {
        if (CFGetTypeID(value) == CFBooleanGetTypeID()) {
            gEnabled = CFBooleanGetValue((CFBooleanRef)value);
        }
        CFRelease(value);
        return;
    }
    for (NSString *path in @[@"/var/mobile/Library/Preferences/com.kai.keyboardenhance.plist",
                             @"/var/jb/var/mobile/Library/Preferences/com.kai.keyboardenhance.plist"]) {
        NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:path];
        if (prefs[@"enabled"]) {
            gEnabled = [prefs[@"enabled"] boolValue];
            return;
        }
    }
}

#pragma mark - Toolbar view

typedef NS_ENUM(NSInteger, KEAction) {
    KEActionPaste = 0,
    KEActionSelectAll,
    KEActionCopy,
    KEActionCut,
    KEActionUndo,
    KEActionCursorLeft,
    KEActionCursorRight,
    KEActionLineStart,
    KEActionLineEnd,
    KEActionDismiss,
};

@interface KEToolbar : UIView
@end

@implementation KEToolbar

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.systemGray6Color;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                UIViewAutoresizingFlexibleBottomMargin;

        UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:self.bounds];
        scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                  UIViewAutoresizingFlexibleHeight;
        scroll.showsHorizontalScrollIndicator = NO;
        scroll.alwaysBounceHorizontal = YES;
        [self addSubview:scroll];

        NSArray<NSString *> *titles = @[@"粘贴", @"全选", @"复制", @"剪切", @"撤销",
                                        @"", @"", @"行首", @"行尾", @""];
        NSArray<NSString *> *symbols = @[@"", @"", @"", @"", @"",
                                         @"chevron.left", @"chevron.right",
                                         @"", @"", @"keyboard.chevron.compact.down"];
        const CGFloat buttonWidth = 54.0;
        const CGFloat spacing = 6.0;
        CGFloat x = spacing;
        for (NSUInteger i = 0; i < titles.count; i++) {
            UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
            button.frame = CGRectMake(x, 6, buttonWidth, kKEToolbarHeight - 12);
            button.tag = (NSInteger)i;
            button.backgroundColor = UIColor.secondarySystemBackgroundColor;
            button.layer.cornerRadius = 8;
            button.tintColor = UIColor.labelColor;
            [button setTitleColor:UIColor.labelColor forState:UIControlStateNormal];
            if (symbols[i].length > 0) {
                UIImage *image = [UIImage systemImageNamed:symbols[i]];
                [button setImage:image forState:UIControlStateNormal];
            } else {
                [button setTitle:titles[i] forState:UIControlStateNormal];
                button.titleLabel.font = [UIFont systemFontOfSize:14];
            }
            [button addTarget:self
                       action:@selector(keButtonTapped:)
             forControlEvents:UIControlEventTouchUpInside];
            [scroll addSubview:button];
            x += buttonWidth + spacing;
        }
        scroll.contentSize = CGSizeMake(x, kKEToolbarHeight);

        UIView *separator = [[UIView alloc] initWithFrame:
            CGRectMake(0, kKEToolbarHeight - 0.5, frame.size.width, 0.5)];
        separator.backgroundColor = UIColor.separatorColor;
        separator.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                     UIViewAutoresizingFlexibleTopMargin;
        [self addSubview:separator];
    }
    return self;
}

- (void)keHaptic {
    static UIImpactFeedbackGenerator *generator = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        generator = [[UIImpactFeedbackGenerator alloc]
            initWithStyle:UIImpactFeedbackStyleLight];
    });
    [generator prepare];
    [generator impactOccurred];
}

- (void)keButtonTapped:(UIButton *)sender {
    [self keHaptic];
    id<KEKeyboardImpl> impl = KEKeyboardImplInstance();
    id<UITextInput> delegate = KECurrentInputDelegate();

    switch ((KEAction)sender.tag) {
        case KEActionPaste: {
            NSString *string = UIPasteboard.generalPasteboard.string;
            if (delegate && string.length > 0) [delegate insertText:string];
            break;
        }
        case KEActionSelectAll: {
            if (!delegate) break;
            UITextRange *all = [delegate textRangeFromPosition:delegate.beginningOfDocument
                                                     toPosition:delegate.endOfDocument];
            if (all) {
                delegate.selectedTextRange = all;
            } else if ([(id)delegate respondsToSelector:@selector(selectAll:)]) {
                ((void (*)(id, SEL, id))objc_msgSend)(
                    delegate, @selector(selectAll:), nil);
            }
            break;
        }
        case KEActionCopy: {
            if (!delegate || !delegate.selectedTextRange) break;
            NSString *string = [delegate textInRange:delegate.selectedTextRange];
            if (string.length > 0) UIPasteboard.generalPasteboard.string = string;
            break;
        }
        case KEActionCut: {
            if (!delegate || !delegate.selectedTextRange) break;
            NSString *string = [delegate textInRange:delegate.selectedTextRange];
            if (string.length > 0) {
                UIPasteboard.generalPasteboard.string = string;
                [delegate replaceRange:delegate.selectedTextRange withText:@""];
            }
            break;
        }
        case KEActionUndo: {
            if ([delegate isKindOfClass:[UIResponder class]]) {
                [[(UIResponder *)delegate undoManager] undo];
            }
            break;
        }
        case KEActionCursorLeft: {
            if (impl && [impl respondsToSelector:@selector(moveCursorLeftShifted:)]) {
                [impl moveCursorLeftShifted:NO];
            } else {
                [self keMoveCursorByOffset:-1 delegate:delegate];
            }
            break;
        }
        case KEActionCursorRight: {
            if (impl && [impl respondsToSelector:@selector(moveCursorRightShifted:)]) {
                [impl moveCursorRightShifted:NO];
            } else {
                [self keMoveCursorByOffset:1 delegate:delegate];
            }
            break;
        }
        case KEActionLineStart: {
            if (![self keMoveToLineBoundaryStart:YES delegate:delegate] &&
                impl && [impl respondsToSelector:@selector(_moveToStartOfDocument:withHistory:)]) {
                [impl _moveToStartOfDocument:NO withHistory:YES];
            }
            break;
        }
        case KEActionLineEnd: {
            if (![self keMoveToLineBoundaryStart:NO delegate:delegate] &&
                impl && [impl respondsToSelector:@selector(_moveToEndOfDocument:withHistory:)]) {
                [impl _moveToEndOfDocument:NO withHistory:YES];
            }
            break;
        }
        case KEActionDismiss: {
            if ([delegate isKindOfClass:[UIResponder class]]) {
                [(UIResponder *)delegate resignFirstResponder];
            } else {
                [[UIApplication sharedApplication]
                    sendAction:@selector(resignFirstResponder)
                            to:nil from:nil forEvent:nil];
            }
            break;
        }
    }
}

- (void)keMoveCursorByOffset:(NSInteger)offset delegate:(id<UITextInput>)delegate {
    if (!delegate || !delegate.selectedTextRange) return;
    UITextPosition *position = delegate.selectedTextRange.start;
    UITextPosition *newPosition = [delegate positionFromPosition:position offset:offset];
    if (newPosition) {
        delegate.selectedTextRange =
            [delegate textRangeFromPosition:newPosition toPosition:newPosition];
    }
}

// Move caret to the start/end of the current line. Returns NO when the
// delegate does not expose a usable text range (caller falls back to the
// private document-boundary methods).
- (BOOL)keMoveToLineBoundaryStart:(BOOL)toStart delegate:(id<UITextInput>)delegate {
    if (!delegate || !delegate.selectedTextRange) return NO;
    UITextPosition *position = toStart ? delegate.selectedTextRange.start
                                       : delegate.selectedTextRange.end;
    if (!position) return NO;
    const NSInteger step = toStart ? -1 : 1;
    for (NSInteger i = 0; i < 10000; i++) {
        UITextPosition *next = [delegate positionFromPosition:position offset:step];
        if (!next) break;
        UITextRange *range = toStart
            ? [delegate textRangeFromPosition:next toPosition:position]
            : [delegate textRangeFromPosition:position toPosition:next];
        NSString *character = range ? [delegate textInRange:range] : nil;
        if ([character isEqualToString:@"\n"]) break;
        if ([delegate comparePosition:next toPosition:position] == NSOrderedSame) break;
        position = next;
    }
    delegate.selectedTextRange =
        [delegate textRangeFromPosition:position toPosition:position];
    return YES;
}

@end

#pragma mark - Attaching the toolbar to the keyboard

static UIView *KEFindKeyboardLayoutViewInView(UIView *view) {
    Class layoutClass = objc_getClass("UIKeyboardLayoutStar");
    Class hostClass = objc_getClass("UIInputSetHostView");
    if ((layoutClass && [view isKindOfClass:layoutClass]) ||
        (hostClass && [view isKindOfClass:hostClass])) {
        return view;
    }
    for (UIView *subview in view.subviews) {
        UIView *found = KEFindKeyboardLayoutViewInView(subview);
        if (found) return found;
    }
    return nil;
}

static UIView *KEKeyboardLayoutView(void) {
    id<KEKeyboardImpl> impl = KEKeyboardImplInstance();
    if (impl) {
        for (NSString *key in @[@"layout", @"_layout"]) {
            @try {
                id value = [(id)impl valueForKey:key];
                if ([value isKindOfClass:[UIView class]]) return value;
            } @catch (__unused NSException *exception) {
            }
        }
    }
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            UIView *found = KEFindKeyboardLayoutViewInView(window);
            if (found) return found;
        }
    }
    return nil;
}

static void KEAttachToolbar(void) {
    UIView *layoutView = KEKeyboardLayoutView();
    if (!layoutView) return;

    KEToolbar *toolbar = objc_getAssociatedObject(layoutView, kKEToolbarAssocKey);
    if (!gEnabled) {
        [toolbar removeFromSuperview];
        return;
    }
    if (!toolbar) {
        toolbar = [[KEToolbar alloc] initWithFrame:
            CGRectMake(0, 0, layoutView.bounds.size.width, kKEToolbarHeight)];
        objc_setAssociatedObject(layoutView, kKEToolbarAssocKey, toolbar,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (toolbar.superview != layoutView) {
        [layoutView addSubview:toolbar];
    }
    toolbar.frame = CGRectMake(0, 0, layoutView.bounds.size.width, kKEToolbarHeight);
    toolbar.hidden = KEIsSecureInput();
    [layoutView bringSubviewToFront:toolbar];
}

static void KEAttachToolbarAsync(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        KEAttachToolbar();
    });
}

#pragma mark - Hooks

%hook UIKeyboardImpl

- (void)setInputDelegate:(id)delegate {
    %orig;
    if (delegate) gCachedDelegate = delegate;
    KEAttachToolbarAsync();
}

%end

%hook UIKeyboardLayoutStar

// Make room for the toolbar: extra top padding grows the keyboard instead
// of letting the toolbar cover the candidate bar.
- (UIEdgeInsets)deviceSpecificPaddingForInterfaceOrientation:(__unused long long)orientation
                                                    inputMode:(__unused id)inputMode {
    UIEdgeInsets insets = %orig;
    if (gEnabled && !KEIsSecureInput()) {
        insets.top += kKEToolbarHeight;
    }
    return insets;
}

- (void)didMoveToWindow {
    %orig;
    if (self.window) KEAttachToolbarAsync();
}

- (void)layoutSubviews {
    %orig;
    KEToolbar *toolbar = objc_getAssociatedObject(self, kKEToolbarAssocKey);
    if (toolbar && toolbar.superview == self) {
        toolbar.frame = CGRectMake(0, 0, self.bounds.size.width, kKEToolbarHeight);
        toolbar.hidden = !gEnabled || KEIsSecureInput();
        [self bringSubviewToFront:toolbar];
    }
}

%end

#pragma mark - Constructor

static void KEPrefsChanged(CFNotificationCenterRef center, void *observer,
                           CFStringRef name, const void *object,
                           CFDictionaryRef userInfo) {
    KELoadPrefs();
    KEAttachToolbarAsync();
}

%ctor {
    KELoadPrefs();

    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), NULL, KEPrefsChanged,
        CFSTR("com.kai.keyboardenhance/prefs"), NULL,
        CFNotificationSuspensionBehaviorCoalesce);

    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserverForName:UIKeyboardDidShowNotification
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(__unused NSNotification *note) {
                        KEAttachToolbar();
                    }];
    [center addObserverForName:UIKeyboardWillChangeFrameNotification
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(__unused NSNotification *note) {
                        KEAttachToolbarAsync();
                    }];
    [center addObserverForName:@"UITextInputResponderDidChangeNotification"
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(__unused NSNotification *note) {
                        (void)KECurrentInputDelegate();
                        KEAttachToolbar();
                    }];
}
