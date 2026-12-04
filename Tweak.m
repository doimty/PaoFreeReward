// PaoFreeReward — 天天酷跑（com.tencent.pao）免广告领取奖励
//
// 原理
//   「必须点击广告」只是 JS 层发奖的前置条件；实际发奖动作是 JS 通过 DK 桥调用
//     -[TGGDTHippyRewardVideoViewController rewardAd_onUserEarnedReward:]
//   其参数 aid == 广告模型 TGGDTAdBaseModel.adId，广告加载完成即存在，无需点击。
//   本插件在同一进程内直接投递该回调，随后立刻关闭广告页。
//   服务端按 aid 校验，奖励正常入账、抽奖次数正常扣减。

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>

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
@end

#pragma mark - 工具

static Ivar PRFindIvar(Class cls, const char *name) {
    Class c = cls;
    while (c) {
        Ivar iv = class_getInstanceVariable(c, name);
        if (iv) return iv;
        c = class_getSuperclass(c);
    }
    return NULL;
}

static NSDictionary *PRBuildRewardDict(long long aid, long long adIndex) {
    NSMutableDictionary *params = [NSMutableDictionary dictionary];
    params[@"adIndex"] = @(adIndex);
    params[@"aid"] = @(aid);
    params[@"isAgainReward"] = @(0);
    params[@"type"] = @(0);

    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"againRewardEnabled"] = @(0);
    d[@"isDirectUnlocked"] = @(1);
    d[@"params"] = params;
    d[@"reportParams"] =
        @"{\"trigger_infos\":[{\"earn_reward_type\":0,\"report_trigger_type\":1,\"is_double_reward\":false}]}";
    d[@"rewardStage"] = @(1);
    d[@"stageRewardType"] = @(0);
    return d;
}

#pragma mark - 核心

#define PR_POLL_INTERVAL_MS 80   // adId 轮询间隔
#define PR_POLL_MAX_TRIES   50   // 最多等 4 秒
#define PR_CLOSE_DELAY_MS   250  // 发奖后关闭广告页的延迟
#define PR_GRANT_COOLDOWN_S 3.0  // 两次发奖最小间隔，防止 关闭→重载→再发奖 循环

static const void *kPRStartedKey = &kPRStartedKey;
static CFAbsoluteTime gLastGrant = 0;
static Class gTargetClass = Nil;
static BOOL gIsViewController = NO;

// 只处理真正挂在窗口上的广告页（SDK 预加载 / 后台实例不处理）
// 若目标类不是 UIViewController 子类，无法判断，按已显示处理
static BOOL PRIsOnScreen(id vc) {
    if (![vc isKindOfClass:[UIViewController class]]) return YES;
    UIViewController *v = (UIViewController *)vc;
    return v.isViewLoaded && v.view.window != nil;
}

static void PRCloseAd(id vc) {
    @try {
        NSMutableDictionary *cd = [NSMutableDictionary dictionary];
        cd[@"isPlayEnd"] = @(1);
        cd[@"playTime"] = @(0);
        [(TGGDTHippyRewardVideoViewController *)vc rewardAd_closeRewardAd:cd];
        PRLog(@"[PaoFreeReward] ad closed");
    } @catch (NSException *e) {
        NSLog(@"[PaoFreeReward] close failed: %@", e);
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

// 下一次轮询只弱引用广告页：页面被释放就自然停止，不再续命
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
        NSLog(@"[PaoFreeReward] gave up waiting for adId");
        return;
    }
    if (!PRIsOnScreen(vc)) { PRScheduleNext(vc, attempt); return; }

    long long aid = PRReadAdId(vc);
    if (aid <= 0) { PRScheduleNext(vc, attempt); return; }

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - gLastGrant < PR_GRANT_COOLDOWN_S) {
        PRLog(@"[PaoFreeReward] skip: cooldown (aid=%lld)", aid);
        return;
    }
    gLastGrant = now;
    @try {
        NSDictionary *d = PRBuildRewardDict(aid, 0);
        [(TGGDTHippyRewardVideoViewController *)vc rewardAd_onUserEarnedReward:d];
        PRLog(@"[PaoFreeReward] reward granted aid=%lld (attempt %d)", aid, attempt);
        __weak id weakVc = vc;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(PR_CLOSE_DELAY_MS * NSEC_PER_MSEC)),
                       dispatch_get_main_queue(), ^{
                           id strongVc = weakVc;
                           if (strongVc) PRCloseAd(strongVc);
                       });
    } @catch (NSException *e) {
        NSLog(@"[PaoFreeReward] grant failed: %@", e);
    }
}

// 每个广告页实例只启动一次流程
static void PRStart(id vc) {
    if (objc_getAssociatedObject(vc, kPRStartedKey)) return;
    objc_setAssociatedObject(vc, kPRStartedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    PRPollAndGrant(vc, 0);
}

#pragma mark - Hook

// 主路径：广告页真正显示（viewDidAppear:）时才开始，预加载的后台实例完全不碰
static IMP gOrigViewDidAppear = NULL;

static void PRViewDidAppear(id self, SEL _cmd, BOOL animated) {
    if (gOrigViewDidAppear) {
        ((void (*)(id, SEL, BOOL))gOrigViewDidAppear)(self, _cmd, animated);
    } else {
        struct objc_super sup = { self, class_getSuperclass(gTargetClass) };
        ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(&sup, _cmd, animated);
    }
    PRStart(self);
}

// 兜底路径：目标类不是 UIViewController 子类时，沿用创建后轮询
static IMP gOrigCreateDynamicRootView = NULL;

static void PRCreateDynamicRootView(id self, SEL _cmd, id completion) {
    if (gOrigCreateDynamicRootView) {
        ((void (*)(id, SEL, id))gOrigCreateDynamicRootView)(self, _cmd, completion);
    }
    if (gIsViewController) return;
    __weak id weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
                       id strongSelf = weakSelf;
                       if (strongSelf) PRStart(strongSelf);
                   });
}

static BOOL PRInstallViewDidAppear(Class cls) {
    SEL sel = @selector(viewDidAppear:);
    // 目标类自己没实现：直接加一个，内部转调父类
    if (class_addMethod(cls, sel, (IMP)PRViewDidAppear, "v@:B")) {
        gOrigViewDidAppear = NULL;
        return YES;
    }
    // 目标类自己实现了：替换并保留原实现
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    gOrigViewDidAppear = method_setImplementation(m, (IMP)PRViewDidAppear);
    return YES;
}

__attribute__((constructor))
static void PRInit(void) {
    @autoreleasepool {
        Class cls = objc_getClass("TGGDTHippyRewardVideoViewController");
        if (!cls) {
            NSLog(@"[PaoFreeReward] target class not found (app not loaded?)");
            return;
        }
        gTargetClass = cls;
        gIsViewController = [cls isSubclassOfClass:[UIViewController class]];

        BOOL viaAppear = gIsViewController && PRInstallViewDidAppear(cls);
        if (!viaAppear) gIsViewController = NO;

        SEL sel = sel_registerName("createDynamicRootViewCompletion:");
        Method m = class_getInstanceMethod(cls, sel);
        if (m) {
            gOrigCreateDynamicRootView = method_setImplementation(m, (IMP)PRCreateDynamicRootView);
        } else if (!viaAppear) {
            NSLog(@"[PaoFreeReward] target method not found");
            return;
        }
        NSLog(@"[PaoFreeReward] installed (%s)", viaAppear ? "viewDidAppear" : "create+poll");
    }
}
