// PaoFreeReward — 天天酷跑（com.tencent.pao）广告位全拦
//
// 覆盖范围（v1.1.0）
//   1. 激励视频 Hippy 动态页  TGGDTHippyRewardVideoViewController
//        — 直接投递 rewardAd_onUserEarnedReward: 并关闭（已验证可入账）
//   2. 激励视频旧版原生页      TGGDTRewardVideoViewController
//        — 秒关，不发奖（该实现没有暴露奖励回调，未验证）
//   3. 插屏                   TGGDTUnifiedInterstitialAdImp
//        — presentAdFromRootViewController: 直接拦截
//   4. 开屏                   TGGDTSplashViewController
//        — viewDidAppear 后调用 splashViewDismissAnimated:completion:
//   5. 原生信息流             TGGDTUnifiedNativeAdViewImp
//        — 跳过 registerDataObject:clickableViews:，广告不渲染
//   6. 原生模板激励 / TG 激励  仅观测记录，不改变行为
//
// 每个广告位独立开关，键名见 PRSwitch 调用处，默认全开。
// 关闭任一开关只需写入 com.doimty.paofreereward 域下对应布尔值。
//
// 原理
//   「必须点击广告」只是 JS 层发奖的前置条件；实际发奖动作是 JS 通过 DK 桥调用
//     -[TGGDTHippyRewardVideoViewController rewardAd_onUserEarnedReward:]
//   其参数 aid == 广告模型 TGGDTAdBaseModel.adId，广告加载完成即存在，无需点击。

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>
#import <CoreFoundation/CoreFoundation.h>

#define PR_VERSION @"1.1.0"

// 常规日志只在 DEBUG 构建输出；失败类日志始终输出
#if DEBUG
#define PRLog(...) NSLog(__VA_ARGS__)
#else
#define PRLog(...) do {} while (0)
#endif

#pragma mark - 私有接口

@interface TGGDTAdBaseModel : NSObject
- (NSString *)adId;
@end

@interface TGGDTHippyRewardVideoViewController : NSObject
- (void)createDynamicRootViewCompletion:(id)completion;
- (void)rewardAd_onUserEarnedReward:(NSDictionary *)dict;
- (void)rewardAd_closeRewardAd:(NSDictionary *)dict;
- (NSInteger)adIndex;
- (BOOL)hasRewarded;
- (double)currentVideoTime;
@end

#pragma mark - 文件日志

// 游戏沙盒内 Documents/paofreereward.log，便于真机取证据
static void PRFileLog(NSString *fmt, ...) {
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
            NSDateFormatter *df = [[NSDateFormatter alloc] init];
            df.dateFormat = @"MM-dd HH:mm:ss.SSS";
            NSString *line = [NSString stringWithFormat:@"[%@] %@\n", [df stringFromDate:[NSDate date]], msg];
            NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
            NSFileManager *fm = [NSFileManager defaultManager];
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

#pragma mark - 开关

// 读取 CFPreferences（域 com.doimty.paofreereward），缺省返回 def
static BOOL PRSwitch(NSString *key, BOOL def) {
    @try {
        CFPropertyListRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                        CFSTR("com.doimty.paofreereward"));
        if (!v) return def;
        BOOL b = [(__bridge id)v boolValue];
        CFRelease(v);
        return b;
    } @catch (NSException *e) {
        return def;
    }
}

#pragma mark - 通用 hook 安装

// 继承方法必须走 class_addMethod，否则 method_setImplementation 会改到父类，
// 污染所有 UIViewController（这是上一版踩过的真实 bug）。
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
        if (!class_addMethod(cls, sel, newImp, method_getTypeEncoding(m))) return NO;
        if (outOrig) *outOrig = NULL;   // 原实现由调用方通过父类获取
        return YES;
    }
    if (outOrig) *outOrig = method_setImplementation(m, newImp);
    return YES;
}

// 取父类对同一 selector 的实现
static IMP PRSuperImp(id self, SEL sel) {
    Class sup = class_getSuperclass(object_getClass(self));
    return sup ? class_getMethodImplementation(sup, sel) : NULL;
}

static id PRGetIvar(id obj, const char *name) {
    Ivar iv = class_getInstanceVariable(object_getClass(obj), name);
    if (!iv) {
        Class c = class_getSuperclass(object_getClass(obj));
        while (c && !iv) { iv = class_getInstanceVariable(c, name); c = class_getSuperclass(c); }
    }
    if (!iv) return nil;
    return object_getIvar(obj, iv);
}

#pragma mark - 激励视频（Hippy 动态页）

static NSInteger PRGetAdIndex(id vc) {
    @try {
        if ([vc respondsToSelector:@selector(adIndex)]) {
            return [(TGGDTHippyRewardVideoViewController *)vc adIndex];
        }
    } @catch (NSException *e) {}
    return 0;
}

static BOOL PRGetHasRewarded(id vc) {
    @try {
        if ([vc respondsToSelector:@selector(hasRewarded)]) {
            return [(TGGDTHippyRewardVideoViewController *)vc hasRewarded];
        }
    } @catch (NSException *e) {}
    return NO;
}

static double PRGetCurrentVideoTime(id vc) {
    @try {
        if ([vc respondsToSelector:@selector(currentVideoTime)]) {
            return [(TGGDTHippyRewardVideoViewController *)vc currentVideoTime];
        }
    } @catch (NSException *e) {}
    return 0;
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
    // report_trigger_type: 0 = DEFAULT（非点击触发），1 = CLICK。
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
static Class gHippyClass = Nil;

static BOOL PRIsOnScreen(id vc) {
    if (![vc isKindOfClass:[UIViewController class]]) return YES;
    UIViewController *v = (UIViewController *)vc;
    return v.isViewLoaded && v.view.window != nil;
}

static void PRCloseAd(id vc) {
    @try {
        NSMutableDictionary *cd = [NSMutableDictionary dictionary];
        // 与 SDK 真实调用一致：isPlayEnd 恒为 0。
        cd[@"isPlayEnd"] = @(0);
        cd[@"playTime"] = @(PRGetCurrentVideoTime(vc));
        [(TGGDTHippyRewardVideoViewController *)vc rewardAd_closeRewardAd:cd];
        PRFileLog(@"reward: ad closed");
    } @catch (NSException *e) {
        PRFileLog(@"reward: close failed %@", e);
    }
}

static long long PRReadAdId(id vc) {
    long long aid = 0;
    @autoreleasepool {
        Ivar iv = PRFindIvar(object_getClass(vc), "_adModel");
        if (iv) {
            void **slot = (void **)((char *)(__bridge void *)vc + ivar_getOffset(iv));
            id model = (__bridge id)*slot;
            if (model) {
                @try {
                    NSString *adId = [(TGGDTAdBaseModel *)model adId];
                    if ([adId isKindOfClass:[NSString class]] && adId.length) {
                        aid = [adId longLongValue];
                    }
                } @catch (NSException *e) {}
            }
        }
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
    if (attempt > PR_POLL_MAX_TRIES) {
        PRFileLog(@"reward: gave up waiting for adId");
        return;
    }
    if (!PRIsOnScreen(vc)) { PRScheduleNext(vc, attempt); return; }

    if (PRGetHasRewarded(vc)) {
        PRFileLog(@"reward: already rewarded by SDK, skip");
        return;
    }

    long long aid = PRReadAdId(vc);
    if (aid <= 0) { PRScheduleNext(vc, attempt); return; }

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - gLastGrant < PR_GRANT_COOLDOWN_S) {
        PRFileLog(@"reward: cooldown, retry later (aid=%lld)", aid);
        // 必须续接轮询，否则 associated object 标记会让该页永久卡住
        PRScheduleNext(vc, attempt);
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
    }
}

static void PRStart(id vc) {
    if (objc_getAssociatedObject(vc, kPRStartedKey)) return;
    objc_setAssociatedObject(vc, kPRStartedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    PRPollAndGrant(vc, 0);
}

static IMP gHippyOrigAppear = NULL;

static void PRHippyDidAppear(id self, SEL _cmd, BOOL animated) {
    if (gHippyOrigAppear) {
        ((void (*)(id, SEL, BOOL))gHippyOrigAppear)(self, _cmd, animated);
    } else {
        IMP o = PRSuperImp(self, _cmd);
        if (o) ((void (*)(id, SEL, BOOL))o)(self, _cmd, animated);
    }
    if (!PRSwitch(@"Reward", YES)) return;
    PRStart(self);
}

#pragma mark - 开屏

static IMP gSplashOrigAppear = NULL;
static const void *kPRSplashDone = &kPRSplashDone;

static void PRSplashDidAppear(id self, SEL _cmd, BOOL animated) {
    if (gSplashOrigAppear) {
        ((void (*)(id, SEL, BOOL))gSplashOrigAppear)(self, _cmd, animated);
    } else {
        IMP o = PRSuperImp(self, _cmd);
        if (o) ((void (*)(id, SEL, BOOL))o)(self, _cmd, animated);
    }
    PRFileLog(@"splash: appeared");
    if (!PRSwitch(@"Splash", YES)) return;
    if (objc_getAssociatedObject(self, kPRSplashDone)) return;
    objc_setAssociatedObject(self, kPRSplashDone, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    __weak id weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(60 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        id s = weakSelf;
        if (!s) return;
        SEL dismiss = NSSelectorFromString(@"splashViewDismissAnimated:completion:");
        if ([s respondsToSelector:dismiss]) {
            ((void (*)(id, SEL, BOOL, id))objc_msgSend)(s, dismiss, NO, nil);
            PRFileLog(@"splash: dismissed via splashViewDismissAnimated:");
        } else if ([s isKindOfClass:[UIViewController class]]) {
            [(UIViewController *)s dismissViewControllerAnimated:NO completion:nil];
            PRFileLog(@"splash: fallback dismissViewController");
        } else {
            PRFileLog(@"splash: no dismiss entry");
        }
    });
}

#pragma mark - 插屏

// 只观测展示请求；真正的关闭在 viewDidAppear 之后走 SDK 自己的 closeButtonClicked，
// 保留 delegate 回调链，避免业务等待 dismiss 而卡住。
static IMP gInterstitialOrigPresent = NULL;

static void PRInterstitialPresent(id self, SEL _cmd, id rootVC) {
    PRFileLog(@"interstitial: present requested");
    if (gInterstitialOrigPresent) {
        ((void (*)(id, SEL, id))gInterstitialOrigPresent)(self, _cmd, rootVC);
    } else {
        IMP o = PRSuperImp(self, _cmd);
        if (o) ((void (*)(id, SEL, id))o)(self, _cmd, rootVC);
    }
}

static IMP gInterstitialVCOrigAppear = NULL;
static const void *kPRInterstitialDone = &kPRInterstitialDone;

static void PRInterstitialVCDidAppear(id self, SEL _cmd, BOOL animated) {
    if (gInterstitialVCOrigAppear) {
        ((void (*)(id, SEL, BOOL))gInterstitialVCOrigAppear)(self, _cmd, animated);
    } else {
        IMP o = PRSuperImp(self, _cmd);
        if (o) ((void (*)(id, SEL, BOOL))o)(self, _cmd, animated);
    }
    PRFileLog(@"interstitial: appeared");
    if (!PRSwitch(@"Interstitial", YES)) return;
    if (objc_getAssociatedObject(self, kPRInterstitialDone)) return;
    objc_setAssociatedObject(self, kPRInterstitialDone, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    __weak id weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(100 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        id s = weakSelf;
        if (!s) return;
        SEL close = NSSelectorFromString(@"closeButtonClicked");
        if ([s respondsToSelector:close]) {
            ((void (*)(id, SEL))objc_msgSend)(s, close);
            PRFileLog(@"interstitial: closeButtonClicked");
        }
        // 兜底：若 250ms 后仍在屏上，直接 dismiss
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(250 * NSEC_PER_MSEC)),
                       dispatch_get_main_queue(), ^{
            id t = weakSelf;
            if (!t) return;
            if ([t isKindOfClass:[UIViewController class]]) {
                UIViewController *v = (UIViewController *)t;
                if (v.viewLoaded && v.view.window) {
                    [v dismissViewControllerAnimated:NO completion:nil];
                    PRFileLog(@"interstitial: fallback dismiss");
                }
            }
        });
    });
}

#pragma mark - 原生信息流

static IMP gNativeOrigRegister = NULL;

static void PRNativeRegister(id self, SEL _cmd, id dataObject, id clickableViews) {
    PRFileLog(@"native: register requested");
    if (!PRSwitch(@"Native", YES)) {
        if (gNativeOrigRegister) {
            ((void (*)(id, SEL, id, id))gNativeOrigRegister)(self, _cmd, dataObject, clickableViews);
        } else {
            IMP o = PRSuperImp(self, _cmd);
            if (o) ((void (*)(id, SEL, id, id))o)(self, _cmd, dataObject, clickableViews);
        }
        return;
    }
    // 不注册数据对象，广告内容不会渲染；同时隐藏宿主 view 避免留白。
    id host = PRGetIvar(self, "_unifiedNativeAdView");
    if (!host) host = PRGetIvar(self, "unifiedNativeAdView");
    if (!host) host = PRGetIvar(self, "_unifiedNativeRewardAdView");
    if (host && [host respondsToSelector:@selector(setHidden:)]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(host, @selector(setHidden:), YES);
    }
    PRFileLog(@"native: blocked");
}

#pragma mark - 旧版激励页

static IMP gLegacyOrigAppear = NULL;
static const void *kPRLegacyDone = &kPRLegacyDone;

static void PRLegacyDidAppear(id self, SEL _cmd, BOOL animated) {
    if (gLegacyOrigAppear) {
        ((void (*)(id, SEL, BOOL))gLegacyOrigAppear)(self, _cmd, animated);
    } else {
        IMP o = PRSuperImp(self, _cmd);
        if (o) ((void (*)(id, SEL, BOOL))o)(self, _cmd, animated);
    }
    PRFileLog(@"reward.legacy: appeared");
    if (!PRSwitch(@"RewardLegacy", YES)) return;
    if (objc_getAssociatedObject(self, kPRLegacyDone)) return;
    objc_setAssociatedObject(self, kPRLegacyDone, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    // 该实现未暴露奖励回调，只关闭不发放，避免伪造未知协议
    __weak id weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(120 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        id s = weakSelf;
        if (!s) return;
        SEL close1 = NSSelectorFromString(@"closeStyleDefaultWithPlayTime:userClick:");
        SEL close2 = NSSelectorFromString(@"dismissCurrentVCWithPlayTime:completion:");
        if ([s respondsToSelector:close1]) {
            ((void (*)(id, SEL, long long, BOOL))objc_msgSend)(s, close1, 0LL, YES);
            PRFileLog(@"reward.legacy: closed");
        } else if ([s respondsToSelector:close2]) {
            ((void (*)(id, SEL, long long, id))objc_msgSend)(s, close2, 0LL, nil);
            PRFileLog(@"reward.legacy: dismissed");
        } else {
            PRFileLog(@"reward.legacy: no close entry");
        }
    });
}

#pragma mark - 仅观测

static IMP gTGOrigShow = NULL;

static BOOL PRTGShow(id self, SEL _cmd, id rootVC) {
    PRFileLog(@"reward.tg: show requested");
    if (gTGOrigShow) return ((BOOL (*)(id, SEL, id))gTGOrigShow)(self, _cmd, rootVC);
    IMP o = PRSuperImp(self, _cmd);
    if (o) return ((BOOL (*)(id, SEL, id))o)(self, _cmd, rootVC);
    return NO;
}

static IMP gNativeRewardOrigLoad = NULL;

static void PRNativeRewardLoad(id self, SEL _cmd) {
    PRFileLog(@"reward.native: load requested");
    if (gNativeRewardOrigLoad) {
        ((void (*)(id, SEL))gNativeRewardOrigLoad)(self, _cmd);
    } else {
        IMP o = PRSuperImp(self, _cmd);
        if (o) ((void (*)(id, SEL))o)(self, _cmd);
    }
}

#pragma mark - 安装

static void PRInstallSlot(const char *clsName, const char *selName, IMP imp, IMP *orig, const char *slot) {
    Class cls = objc_getClass(clsName);
    if (!cls) { PRFileLog(@"install %s: class missing", slot); return; }
    SEL sel = NSSelectorFromString([NSString stringWithUTF8String:selName]);
    if (!sel || !PRInstall(cls, sel, imp, orig)) {
        PRFileLog(@"install %s: selector %s missing", slot, selName);
        return;
    }
    PRFileLog(@"install %s: ok", slot);
}

__attribute__((constructor))
static void PRInit(void) {
    @autoreleasepool {
        PRFileLog(@"=== PaoFreeReward %@ init ===", PR_VERSION);
        if (!PRSwitch(@"Enable", YES)) {
            PRFileLog(@"disabled by preference");
            return;
        }

        // 1. 激励 Hippy
        Class hippy = objc_getClass("TGGDTHippyRewardVideoViewController");
        if (hippy) {
            gHippyClass = hippy;
            if (PRInstall(hippy, @selector(viewDidAppear:), (IMP)PRHippyDidAppear, &gHippyOrigAppear)) {
                PRFileLog(@"install Reward(hippy): ok");
            } else {
                PRFileLog(@"install Reward(hippy): failed");
            }
        } else {
            PRFileLog(@"install Reward(hippy): class missing");
        }

        // 2. 开屏
        PRInstallSlot("TGGDTSplashViewController", "viewDidAppear:",
                      (IMP)PRSplashDidAppear, &gSplashOrigAppear, "Splash");

        // 3. 插屏：展示请求只记录，关闭走全屏 VC 自己的 closeButtonClicked
        PRInstallSlot("TGGDTUnifiedInterstitialAdImp", "presentAdFromRootViewController:",
                      (IMP)PRInterstitialPresent, &gInterstitialOrigPresent, "Interstitial");
        PRInstallSlot("TGGDTInterstitialFullScreenViewController", "viewDidAppear:",
                      (IMP)PRInterstitialVCDidAppear, &gInterstitialVCOrigAppear, "InterstitialVC");

        // 4. 原生信息流
        PRInstallSlot("TGGDTUnifiedNativeAdViewImp", "registerDataObject:clickableViews:",
                      (IMP)PRNativeRegister, &gNativeOrigRegister, "Native");

        // 5. 旧版激励页
        PRInstallSlot("TGGDTRewardVideoViewController", "viewDidAppear:",
                      (IMP)PRLegacyDidAppear, &gLegacyOrigAppear, "RewardLegacy");

        // 6. 仅观测
        PRInstallSlot("TGGDTTGRewardAdImp", "showAdFromRootViewController:",
                      (IMP)PRTGShow, &gTGOrigShow, "ObserveTG");
        PRInstallSlot("TGGDTUnifiedNativeRewardAdImp", "loadAd",
                      (IMP)PRNativeRewardLoad, &gNativeRewardOrigLoad, "ObserveNativeReward");

        NSLog(@"[PaoFreeReward] %@ installed", PR_VERSION);
    }
}
