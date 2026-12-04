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

static const void *kPRHandledKey = &kPRHandledKey;
static CFAbsoluteTime gLastGrant = 0;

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
        NSLog(@"[PaoFreeReward] ad closed");
    } @catch (NSException *e) {
        NSLog(@"[PaoFreeReward] close failed: %@", e);
    }
}

static void PRPollAndGrant(id vc, int attempt) {
    if (attempt > PR_POLL_MAX_TRIES) {
        NSLog(@"[PaoFreeReward] gave up waiting for adId");
        return;
    }

    if (!PRIsOnScreen(vc)) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(PR_POLL_INTERVAL_MS * NSEC_PER_MSEC)),
                       dispatch_get_main_queue(), ^{
                           PRPollAndGrant(vc, attempt + 1);
                       });
        return;
    }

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

    if (aid > 0) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now - gLastGrant < PR_GRANT_COOLDOWN_S) {
            NSLog(@"[PaoFreeReward] skip: cooldown (aid=%lld)", aid);
            return;
        }
        gLastGrant = now;
        @try {
            NSDictionary *d = PRBuildRewardDict(aid, 0);
            [(TGGDTHippyRewardVideoViewController *)vc rewardAd_onUserEarnedReward:d];
            NSLog(@"[PaoFreeReward] reward granted aid=%lld (attempt %d)", aid, attempt);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(PR_CLOSE_DELAY_MS * NSEC_PER_MSEC)),
                           dispatch_get_main_queue(), ^{
                               PRCloseAd(vc);
                           });
        } @catch (NSException *e) {
            NSLog(@"[PaoFreeReward] grant failed: %@", e);
        }
        return;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(PR_POLL_INTERVAL_MS * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
                       PRPollAndGrant(vc, attempt + 1);
                   });
}

#pragma mark - Hook

static IMP gOrigCreateDynamicRootView = NULL;

static void PRCreateDynamicRootView(id self, SEL _cmd, id completion) {
    if (gOrigCreateDynamicRootView) {
        ((void (*)(id, SEL, id))gOrigCreateDynamicRootView)(self, _cmd, completion);
    }
    // 每个广告页实例只处理一次（createDynamicRootView 可能被多次调用）
    if (objc_getAssociatedObject(self, kPRHandledKey)) return;
    objc_setAssociatedObject(self, kPRHandledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // 广告页创建后开始轮询 adId
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
                       PRPollAndGrant(self, 0);
                   });
}

__attribute__((constructor))
static void PRInit(void) {
    @autoreleasepool {
        Class cls = objc_getClass("TGGDTHippyRewardVideoViewController");
        if (!cls) {
            NSLog(@"[PaoFreeReward] target class not found (app not loaded?)");
            return;
        }
        SEL sel = sel_registerName("createDynamicRootViewCompletion:");
        Method m = class_getInstanceMethod(cls, sel);
        if (!m) {
            NSLog(@"[PaoFreeReward] target method not found");
            return;
        }
        gOrigCreateDynamicRootView = method_getImplementation(m);
        method_setImplementation(m, (IMP)PRCreateDynamicRootView);
        NSLog(@"[PaoFreeReward] installed");
    }
}
