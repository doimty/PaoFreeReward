// PaoFreeReward — 天天酷跑（com.tencent.pao）广告位拦截
//
// v1.1.1 依据审查意见修正：
//   P1-1 继承 Hook 递归：安装时保存父类 IMP，回调不再按实例类反查
//   P1-2 签名与 ivar 类型校验：不匹配即跳过该 Hook，保留宿主原行为
//   P1-3 延迟任务校验页面存活：对象不在屏上则放弃并清除标记
//   P2   配置类型校验与文件通道、日志计数与容量上限、安装数统计
//
// 覆盖：
//   激励(Hippy) 发奖+关闭 / 激励(旧版) 秒关不发奖 / 插屏 closeButtonClicked /
//   开屏 splashViewDismissAnimated: / 原生信息流不渲染
//   另有两处仅记录日志。
//
// 原理：JS 的「必须点击」只是发奖前置条件，实际发奖是
//   -[TGGDTHippyRewardVideoViewController rewardAd_onUserEarnedReward:]
// 其 aid 来自广告模型的 adId，广告加载完成即存在。

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>
#import <CoreFoundation/CoreFoundation.h>
#import <string.h>

#define PR_VERSION @"1.1.1"

#if DEBUG
#define PRLog(...) NSLog(__VA_ARGS__)
#else
#define PRLog(...) do {} while (0)
#endif

#define PR_LOG_MAX_BYTES (256 * 1024)

#pragma mark - 私有接口

@interface TGGDTAdBaseModel : NSObject
- (NSString *)adId;
@end

@interface TGGDTHippyRewardVideoViewController : NSObject
- (void)rewardAd_onUserEarnedReward:(NSDictionary *)dict;
- (void)rewardAd_closeRewardAd:(NSDictionary *)dict;
- (NSInteger)adIndex;
- (BOOL)hasRewarded;
- (double)currentVideoTime;
@end

#pragma mark - 配置

// 优先读取宿主沙盒内的 Documents/paofreereward.plist（不依赖偏好域可读性），
// 其次 CFPreferences。类型不符一律回落到缺省值。
static NSDictionary *gConfig = nil;
static BOOL gLogEnabled = YES;

static void PRLoadConfig(void) {
    @try {
        NSString *dir = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
        if (!dir) return;
        NSString *path = [dir stringByAppendingPathComponent:@"paofreereward.plist"];
        NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:path];
        if ([d isKindOfClass:[NSDictionary class]]) gConfig = d;
    } @catch (NSException *e) {}
}

static BOOL PRSwitch(NSString *key, BOOL def) {
    id v = nil;
    @try { v = gConfig[key]; } @catch (NSException *e) {}

    if ([v isKindOfClass:[NSNumber class]]) return [v boolValue];
    if ([v isKindOfClass:[NSString class]]) {
        NSString *s = (NSString *)v;
        if ([s caseInsensitiveCompare:@"true"] == NSOrderedSame || [s isEqualToString:@"1"]) return YES;
        if ([s caseInsensitiveCompare:@"false"] == NSOrderedSame || [s isEqualToString:@"0"]) return NO;
        return def;
    }

    CFPropertyListRef r = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                    CFSTR("com.doimty.paofreereward"));
    if (!r) return def;

    BOOL result = def;
    BOOL valid = NO;
    CFTypeID t = CFGetTypeID(r);
    if (t == CFBooleanGetTypeID()) {
        result = CFBooleanGetValue((CFBooleanRef)r);
        valid = YES;
    } else if (t == CFNumberGetTypeID()) {
        int i = 0;
        if (CFNumberGetValue((CFNumberRef)r, kCFNumberIntType, &i)) {
            result = (i != 0);
            valid = YES;
        }
    } else if (t == CFStringGetTypeID()) {
        NSString *s = (__bridge NSString *)r;
        if ([s caseInsensitiveCompare:@"true"] == NSOrderedSame || [s isEqualToString:@"1"]) {
            result = YES; valid = YES;
        } else if ([s caseInsensitiveCompare:@"false"] == NSOrderedSame || [s isEqualToString:@"0"]) {
            result = NO; valid = YES;
        }
    }
    CFRelease(r);
    return valid ? result : def;
}

#pragma mark - 文件日志

static void PRFileLog(NSString *fmt, ...) {
    if (!gLogEnabled) return;
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);

    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        q = dispatch_queue_create("com.doimty.paofreereward.log", DISPATCH_QUEUE_SERIAL);
    });
    dispatch_async(q, ^{
        @autoreleasepool {
            NSString *dir = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
            if (!dir) return;
            NSString *path = [dir stringByAppendingPathComponent:@"paofreereward.log"];
            NSFileManager *fm = [NSFileManager defaultManager];

            // 超过上限则轮转一次，避免无界增长
            NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
            if (attrs && [attrs fileSize] > (unsigned long long)PR_LOG_MAX_BYTES) {
                NSString *bak = [path stringByAppendingString:@".1"];
                [fm removeItemAtPath:bak error:nil];
                [fm moveItemAtPath:path toPath:bak error:nil];
            }

            NSDateFormatter *df = [[NSDateFormatter alloc] init];
            df.dateFormat = @"MM-dd HH:mm:ss.SSS";
            NSString *line = [NSString stringWithFormat:@"[%@] %@\n", [df stringFromDate:[NSDate date]], msg];
            NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
            if (![fm fileExistsAtPath:path]) {
                [data writeToFile:path atomically:YES];
            } else {
                NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
                if (fh) {
                    @try { [fh seekToEndOfFile]; [fh writeData:data]; } @catch (NSException *e) {}
                    [fh closeFile];
                }
            }
        }
    });
}

#pragma mark - 类型校验

static BOOL PRCharIsBool(char c) { return c == 'B' || c == 'c'; }

// 比较返回类型与参数类型，忽略帧长与偏移
static BOOL PRMethodMatches(Method m, char ret, const char *args) {
    if (!m) return NO;
    char buf[64];
    method_getReturnType(m, buf, sizeof(buf));
    if (buf[0] != ret && !(PRCharIsBool(ret) && PRCharIsBool(buf[0]))) return NO;

    unsigned n = method_getNumberOfArguments(m);
    size_t len = strlen(args);
    if (n != len + 2) return NO;
    for (unsigned i = 2; i < n; i++) {
        method_getArgumentType(m, i, buf, sizeof(buf));
        char e = args[i - 2];
        if (buf[0] != e && !(PRCharIsBool(e) && PRCharIsBool(buf[0]))) return NO;
    }
    return YES;
}

static BOOL PRCanCall(id obj, NSString *selName, char ret, const char *args) {
    @try {
        SEL sel = NSSelectorFromString(selName);
        if (!sel || ![obj respondsToSelector:sel]) return NO;
        Method m = class_getInstanceMethod(object_getClass(obj), sel);
        return PRMethodMatches(m, ret, args);
    } @catch (NSException *e) {
        return NO;
    }
}

static Ivar PRFindIvar(Class cls, const char *name) {
    Class c = cls;
    while (c) {
        Ivar iv = class_getInstanceVariable(c, name);
        if (iv) return iv;
        c = class_getSuperclass(c);
    }
    return NULL;
}

// 只接受对象类型的 ivar，避免把任意内存当指针解引用
static Ivar PRFindObjectIvar(Class cls, const char *name) {
    Ivar iv = PRFindIvar(cls, name);
    if (!iv) return NULL;
    const char *t = ivar_getTypeEncoding(iv);
    if (!t || t[0] != '@') return NULL;
    return iv;
}

static id PRGetObjectIvar(id obj, const char *name) {
    Ivar iv = PRFindObjectIvar(object_getClass(obj), name);
    if (!iv) return nil;
    @try { return object_getIvar(obj, iv); } @catch (NSException *e) { return nil; }
}

static BOOL PRIsLive(id obj) {
    if (!obj) return NO;
    if (![obj isKindOfClass:[UIViewController class]]) return YES;
    UIViewController *v = (UIViewController *)obj;
    return v.isViewLoaded && v.view.window != nil;
}

static void PRClearMarker(id obj, const void *key) {
    if (obj) objc_setAssociatedObject(obj, key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

#pragma mark - Hook 安装

// 继承方法走 class_addMethod，并在安装时就把父类 IMP 取出来存好。
// 回调只调用这个存下的 IMP，绝不在运行期按实例类反查父类，
// 否则实例是 Hook 类的子类时会再次命中自己，递归到栈溢出。
static BOOL PRInstall(Class cls, SEL sel, IMP newImp, IMP *outOrig) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;

    unsigned int n = 0;
    Method *list = class_copyMethodList(cls, &n);
    BOOL own = NO;
    for (unsigned int i = 0; i < n; i++) {
        if (method_getName(list[i]) == sel) { own = YES; break; }
    }
    if (list) free(list);

    if (!own) {
        Class sup = class_getSuperclass(cls);
        IMP supImp = sup ? class_getMethodImplementation(sup, sel) : NULL;
        if (!supImp || supImp == newImp) return NO;
        if (!class_addMethod(cls, sel, newImp, method_getTypeEncoding(m))) return NO;
        if (outOrig) *outOrig = supImp;
        return YES;
    }

    IMP old = method_setImplementation(m, newImp);
    if (!old || old == newImp) return NO;
    if (outOrig) *outOrig = old;
    return YES;
}

#pragma mark - 激励视频（Hippy）

static NSInteger PRGetAdIndex(id vc) {
    if (!PRCanCall(vc, @"adIndex", 'q', "")) return 0;
    @try { return [(TGGDTHippyRewardVideoViewController *)vc adIndex]; } @catch (NSException *e) { return 0; }
}

static BOOL PRGetHasRewarded(id vc) {
    if (!PRCanCall(vc, @"hasRewarded", 'B', "")) return NO;
    @try { return [(TGGDTHippyRewardVideoViewController *)vc hasRewarded]; } @catch (NSException *e) { return NO; }
}

static double PRGetCurrentVideoTime(id vc) {
    if (!PRCanCall(vc, @"currentVideoTime", 'd', "")) return 0;
    @try { return [(TGGDTHippyRewardVideoViewController *)vc currentVideoTime]; } @catch (NSException *e) { return 0; }
}

static NSDictionary *PRBuildRewardDict(long long aid, NSInteger adIndex) {
    NSMutableDictionary *params = [NSMutableDictionary dictionary];
    params[@"adIndex"] = @(adIndex);
    params[@"aid"] = @(aid);
    params[@"isAgainReward"] = @(0);
    params[@"type"] = @(0);

    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"againRewardEnabled"] = @(0);
    d[@"isDirectUnlocked"] = @(1);
    d[@"params"] = params;
    // report_trigger_type: 0 = DEFAULT（非点击触发）
    d[@"reportParams"] =
        @"{\"trigger_infos\":[{\"earn_reward_type\":0,\"report_trigger_type\":0,\"is_double_reward\":false}]}";
    d[@"rewardStage"] = @(1);
    d[@"stageRewardType"] = @(0);
    return d;
}

#define PR_POLL_INTERVAL_MS 80
#define PR_POLL_MAX_TRIES   50
#define PR_CLOSE_DELAY_MS   250
#define PR_GRANT_COOLDOWN_S 3.0

static const void *kPRStartedKey = &kPRStartedKey;
static CFAbsoluteTime gLastGrant = 0;

static void PRCloseAd(id vc) {
    if (!PRIsLive(vc)) { PRFileLog(@"reward: page gone before close, skip"); return; }
    if (!PRCanCall(vc, @"rewardAd_closeRewardAd:", 'v', "@")) {
        PRFileLog(@"reward: close selector signature mismatch, skip");
        return;
    }
    @try {
        NSMutableDictionary *cd = [NSMutableDictionary dictionary];
        cd[@"isPlayEnd"] = @(0);
        cd[@"playTime"] = @(PRGetCurrentVideoTime(vc));
        [(TGGDTHippyRewardVideoViewController *)vc rewardAd_closeRewardAd:cd];
        PRFileLog(@"reward: ad closed");
    } @catch (NSException *e) {
        PRFileLog(@"reward: close failed %@", e);
    }
}

static long long PRReadAdId(id vc) {
    Ivar iv = PRFindObjectIvar(object_getClass(vc), "_adModel");
    if (!iv) return 0;

    long long aid = 0;
    @try {
        id model = object_getIvar(vc, iv);
        if (!model) return 0;
        if (!PRCanCall(model, @"adId", '@', "")) return 0;
        NSString *adId = [(TGGDTAdBaseModel *)model adId];
        if ([adId isKindOfClass:[NSString class]] && adId.length) {
            aid = [adId longLongValue];
        }
    } @catch (NSException *e) {
        return 0;
    }
    return aid;
}

static void PRPollAndGrant(id vc, int attempt);

static void PRScheduleNext(id vc, int attempt) {
    __weak id weakVc = vc;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(PR_POLL_INTERVAL_MS * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
                       id strongVc = weakVc;
                       if (strongVc) PRPollAndGrant(strongVc, attempt + 1);
                   });
}

static void PRPollAndGrant(id vc, int attempt) {
    if (!PRIsLive(vc)) {
        PRFileLog(@"reward: page gone, poll stopped");
        PRClearMarker(vc, kPRStartedKey);
        return;
    }
    if (attempt > PR_POLL_MAX_TRIES) {
        PRFileLog(@"reward: gave up waiting for adId");
        // 放弃后清除标记，后续再次出现可重新尝试，而不是永久卡死
        PRClearMarker(vc, kPRStartedKey);
        return;
    }
    if (PRGetHasRewarded(vc)) {
        PRFileLog(@"reward: already rewarded by SDK, skip");
        return;
    }

    long long aid = PRReadAdId(vc);
    if (aid <= 0) { PRScheduleNext(vc, attempt); return; }

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - gLastGrant < PR_GRANT_COOLDOWN_S) {
        PRFileLog(@"reward: cooldown, retry later (aid=%lld)", aid);
        PRScheduleNext(vc, attempt);
        return;
    }

    if (!PRCanCall(vc, @"rewardAd_onUserEarnedReward:", 'v', "@")) {
        PRFileLog(@"reward: grant selector signature mismatch, skip");
        PRClearMarker(vc, kPRStartedKey);
        return;
    }

    gLastGrant = now;
    @try {
        NSDictionary *d = PRBuildRewardDict(aid, PRGetAdIndex(vc));
        [(TGGDTHippyRewardVideoViewController *)vc rewardAd_onUserEarnedReward:d];
        PRFileLog(@"reward: granted aid=%lld attempt=%d", aid, attempt);
        __weak id weakVc = vc;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(PR_CLOSE_DELAY_MS * NSEC_PER_MSEC)),
                       dispatch_get_main_queue(), ^{
                           id strongVc = weakVc;
                           if (strongVc) PRCloseAd(strongVc);
                       });
    } @catch (NSException *e) {
        PRFileLog(@"reward: grant failed %@", e);
        PRClearMarker(vc, kPRStartedKey);
    }
}

static void PRStart(id vc) {
    if (objc_getAssociatedObject(vc, kPRStartedKey)) return;
    objc_setAssociatedObject(vc, kPRStartedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    PRPollAndGrant(vc, 0);
}

static IMP gHippyOrigAppear = NULL;

static void PRHippyDidAppear(id self, SEL _cmd, BOOL animated) {
    if (gHippyOrigAppear) ((void (*)(id, SEL, BOOL))gHippyOrigAppear)(self, _cmd, animated);
    if (!PRSwitch(@"Reward", YES)) return;
    PRStart(self);
}

#pragma mark - 开屏

static IMP gSplashOrigAppear = NULL;
static const void *kPRSplashDone = &kPRSplashDone;

static void PRSplashDidAppear(id self, SEL _cmd, BOOL animated) {
    if (gSplashOrigAppear) ((void (*)(id, SEL, BOOL))gSplashOrigAppear)(self, _cmd, animated);
    PRFileLog(@"splash: appeared");
    if (!PRSwitch(@"Splash", YES)) return;
    if (objc_getAssociatedObject(self, kPRSplashDone)) return;
    objc_setAssociatedObject(self, kPRSplashDone, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    __weak id weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(60 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        id s = weakSelf;
        if (!PRIsLive(s)) {
            PRClearMarker(s, kPRSplashDone);
            PRFileLog(@"splash: gone before dismiss");
            return;
        }
        if (PRCanCall(s, @"splashViewDismissAnimated:completion:", 'v', "B@")) {
            ((void (*)(id, SEL, BOOL, id))objc_msgSend)(s,
                NSSelectorFromString(@"splashViewDismissAnimated:completion:"), NO, nil);
            PRFileLog(@"splash: dismissed");
            return;
        }
        if ([s isKindOfClass:[UIViewController class]]) {
            [(UIViewController *)s dismissViewControllerAnimated:NO completion:nil];
            PRFileLog(@"splash: fallback dismiss");
            return;
        }
        PRClearMarker(s, kPRSplashDone);
        PRFileLog(@"splash: no usable dismiss entry");
    });
}

#pragma mark - 插屏

static IMP gInterstitialOrigPresent = NULL;

static void PRInterstitialPresent(id self, SEL _cmd, id rootVC) {
    PRFileLog(@"interstitial: present requested");
    if (gInterstitialOrigPresent) ((void (*)(id, SEL, id))gInterstitialOrigPresent)(self, _cmd, rootVC);
}

static IMP gInterstitialVCOrigAppear = NULL;
static const void *kPRInterstitialDone = &kPRInterstitialDone;

static void PRInterstitialVCDidAppear(id self, SEL _cmd, BOOL animated) {
    if (gInterstitialVCOrigAppear) ((void (*)(id, SEL, BOOL))gInterstitialVCOrigAppear)(self, _cmd, animated);
    PRFileLog(@"interstitial: appeared");
    if (!PRSwitch(@"Interstitial", YES)) return;
    if (objc_getAssociatedObject(self, kPRInterstitialDone)) return;
    objc_setAssociatedObject(self, kPRInterstitialDone, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    __weak id weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(100 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        id s = weakSelf;
        if (!PRIsLive(s)) {
            PRClearMarker(s, kPRInterstitialDone);
            PRFileLog(@"interstitial: gone before close");
            return;
        }
        if (PRCanCall(s, @"closeButtonClicked", 'v', "")) {
            ((void (*)(id, SEL))objc_msgSend)(s, NSSelectorFromString(@"closeButtonClicked"));
            PRFileLog(@"interstitial: closeButtonClicked");
        }
        // 兜底：250ms 后仍在屏上则直接 dismiss
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(250 * NSEC_PER_MSEC)),
                       dispatch_get_main_queue(), ^{
            id t = weakSelf;
            if (!PRIsLive(t)) return;
            if ([t isKindOfClass:[UIViewController class]]) {
                [(UIViewController *)t dismissViewControllerAnimated:NO completion:nil];
                PRFileLog(@"interstitial: fallback dismiss");
            }
        });
    });
}

#pragma mark - 原生信息流

static IMP gNativeOrigRegister = NULL;

static void PRNativeRegister(id self, SEL _cmd, id dataObject, id clickableViews) {
    PRFileLog(@"native: register requested");
    // 与其它广告位一致：先放行原实现，再做隐藏。
    // 注意：原实现会先执行，广告视图可能短暂可见，之后才被隐藏。
    if (gNativeOrigRegister) ((void (*)(id, SEL, id, id))gNativeOrigRegister)(self, _cmd, dataObject, clickableViews);
    if (!PRSwitch(@"Native", YES)) return;
    id host = PRGetObjectIvar(self, "_unifiedNativeAdView");
    if (!host) host = PRGetObjectIvar(self, "unifiedNativeAdView");
    if (!host) host = PRGetObjectIvar(self, "_unifiedNativeRewardAdView");
    if (host && [host isKindOfClass:[UIView class]]) {
        ((UIView *)host).hidden = YES;
    }
    PRFileLog(@"native: blocked");
}

#pragma mark - 旧版激励页

static IMP gLegacyOrigAppear = NULL;
static const void *kPRLegacyDone = &kPRLegacyDone;

static void PRLegacyDidAppear(id self, SEL _cmd, BOOL animated) {
    if (gLegacyOrigAppear) ((void (*)(id, SEL, BOOL))gLegacyOrigAppear)(self, _cmd, animated);
    PRFileLog(@"reward.legacy: appeared");
    if (!PRSwitch(@"RewardLegacy", YES)) return;
    if (objc_getAssociatedObject(self, kPRLegacyDone)) return;
    objc_setAssociatedObject(self, kPRLegacyDone, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    // 该实现未暴露奖励回调，只关闭不发放，避免伪造未知协议
    __weak id weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(120 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        id s = weakSelf;
        if (!PRIsLive(s)) {
            PRClearMarker(s, kPRLegacyDone);
            PRFileLog(@"reward.legacy: gone before close");
            return;
        }
        if (PRCanCall(s, @"closeStyleDefaultWithPlayTime:userClick:", 'v', "qB")) {
            ((void (*)(id, SEL, long long, BOOL))objc_msgSend)(s,
                NSSelectorFromString(@"closeStyleDefaultWithPlayTime:userClick:"), 0LL, YES);
            PRFileLog(@"reward.legacy: closed");
            return;
        }
        if (PRCanCall(s, @"dismissCurrentVCWithPlayTime:completion:", 'v', "q@")) {
            ((void (*)(id, SEL, long long, id))objc_msgSend)(s,
                NSSelectorFromString(@"dismissCurrentVCWithPlayTime:completion:"), 0LL, nil);
            PRFileLog(@"reward.legacy: dismissed");
            return;
        }
        PRClearMarker(s, kPRLegacyDone);
        PRFileLog(@"reward.legacy: no usable close entry");
    });
}

#pragma mark - 仅观测

static IMP gTGOrigShow = NULL;

static BOOL PRTGShow(id self, SEL _cmd, id rootVC) {
    PRFileLog(@"reward.tg: show requested");
    if (gTGOrigShow) return ((BOOL (*)(id, SEL, id))gTGOrigShow)(self, _cmd, rootVC);
    return NO;
}

static IMP gNativeRewardOrigLoad = NULL;

static void PRNativeRewardLoad(id self, SEL _cmd) {
    PRFileLog(@"reward.native: load requested");
    if (gNativeRewardOrigLoad) ((void (*)(id, SEL))gNativeRewardOrigLoad)(self, _cmd);
}

#pragma mark - 安装

static int gInstalled = 0;
static int gSkipped = 0;
static NSMutableArray<NSString *> *gSkipReasons = nil;

static void PRSkip(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    gSkipped++;
    if (!gSkipReasons) gSkipReasons = [NSMutableArray array];
    [gSkipReasons addObject:s];
    PRFileLog(@"skip: %@", s);
}

// expected: 返回类型 + 参数类型串，如 ('v', "B")
static void PRInstallSlot(const char *clsName, const char *selName, char ret, const char *args,
                          IMP imp, IMP *orig, const char *slot) {
    Class cls = objc_getClass(clsName);
    if (!cls) { PRSkip(@"%s: class %s missing", slot, clsName); return; }

    SEL sel = NSSelectorFromString([NSString stringWithUTF8String:selName]);
    Method m = sel ? class_getInstanceMethod(cls, sel) : NULL;
    if (!m) { PRSkip(@"%s: selector %s missing", slot, selName); return; }

    if (!PRMethodMatches(m, ret, args)) {
        char buf[64];
        method_getReturnType(m, buf, sizeof(buf));
        PRSkip(@"%s: signature mismatch on %s (ret=%c args)", slot, selName, buf[0]);
        return;
    }

    if (PRInstall(cls, sel, imp, orig)) {
        gInstalled++;
        PRFileLog(@"install %s: ok", slot);
    } else {
        PRSkip(@"%s: install failed", slot);
    }
}

__attribute__((constructor))
static void PRInit(void) {
    @autoreleasepool {
        PRLoadConfig();
        gLogEnabled = PRSwitch(@"Log", YES);
        PRFileLog(@"=== PaoFreeReward %@ init ===", PR_VERSION);

        if (!PRSwitch(@"Enable", YES)) {
            PRFileLog(@"disabled by preference; installed=0 skipped=0");
            NSLog(@"[PaoFreeReward] %@ disabled by preference", PR_VERSION);
            return;
        }

        // 1. 激励 Hippy：唯一发奖路径
        PRInstallSlot("TGGDTHippyRewardVideoViewController", "viewDidAppear:", 'v', "B",
                      (IMP)PRHippyDidAppear, &gHippyOrigAppear, "Reward(hippy)");

        // 2. 开屏
        PRInstallSlot("TGGDTSplashViewController", "viewDidAppear:", 'v', "B",
                      (IMP)PRSplashDidAppear, &gSplashOrigAppear, "Splash");

        // 3. 插屏
        PRInstallSlot("TGGDTUnifiedInterstitialAdImp", "presentAdFromRootViewController:", 'v', "@",
                      (IMP)PRInterstitialPresent, &gInterstitialOrigPresent, "Interstitial");
        PRInstallSlot("TGGDTInterstitialFullScreenViewController", "viewDidAppear:", 'v', "B",
                      (IMP)PRInterstitialVCDidAppear, &gInterstitialVCOrigAppear, "InterstitialVC");

        // 4. 原生信息流
        PRInstallSlot("TGGDTUnifiedNativeAdViewImp", "registerDataObject:clickableViews:", 'v', "@@",
                      (IMP)PRNativeRegister, &gNativeOrigRegister, "Native");

        // 5. 旧版激励页
        PRInstallSlot("TGGDTRewardVideoViewController", "viewDidAppear:", 'v', "B",
                      (IMP)PRLegacyDidAppear, &gLegacyOrigAppear, "RewardLegacy");

        // 6. 仅观测
        PRInstallSlot("TGGDTTGRewardAdImp", "showAdFromRootViewController:", 'B', "@",
                      (IMP)PRTGShow, &gTGOrigShow, "ObserveTG");
        PRInstallSlot("TGGDTUnifiedNativeRewardAdImp", "loadAd", 'v', "",
                      (IMP)PRNativeRewardLoad, &gNativeRewardOrigLoad, "ObserveNativeReward");

        NSString *reasons = gSkipReasons.count ? [gSkipReasons componentsJoinedByString:@"; "] : @"-";
        PRFileLog(@"installed=%d skipped=%d reasons=%@", gInstalled, gSkipped, reasons);
        NSLog(@"[PaoFreeReward] %@ installed=%d skipped=%d", PR_VERSION, gInstalled, gSkipped);
    }
}
