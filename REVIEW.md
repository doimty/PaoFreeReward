# 代码审查 — PaoFreeReward v1.0.2

审查对象：`322ea12`（v1.0.2）
审查方式：静态阅读 + 与游戏二进制 `BreezeGame`（SHA256 `48c71b91…`）的实测数据交叉核对
审查结论：**架构正确，有 2 个 P0 级缺陷会导致实际使用出问题，建议合并前修复。**

---

## 总体判断

1.0.1 / 1.0.2 两个提交的关键改进方向正确，其中 `viewDidAppear` 作为主触发点解决了真问题。
但当前版本存在两条 P0 缺陷，第一条会让广告页卡在屏幕上关不掉，第二条改变了与广告网络的
交互性质。两条都建议合并前修复。

---

## P0-1 冷却跳过会打断轮询链，导致广告页卡死

**位置**：`Tweak.m` `PRPollAndGrant()` 内

```objc
CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
if (now - gLastGrant < PR_GRANT_COOLDOWN_S) {
    PRLog(@"[PaoFreeReward] skip: cooldown (aid=%lld)", aid);
    return;                        // ← 此处未续接 PRScheduleNext
}
```

**问题**：`PRStart()` 已用 associated object 把该实例标记为「已启动」：

```objc
if (objc_getAssociatedObject(vc, kPRStartedKey)) return;
objc_setAssociatedObject(vc, kPRStartedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
```

因此链一旦在此处断掉，该广告页实例**永远不会被重新处理**——不发奖、不关闭、不再进入任何分支，
用户只能手动点 X。

**触发条件**：两次领取间隔小于 `PR_GRANT_COOLDOWN_S`（3 秒）。
「再次抽奖」流程中容易出现：第一次约 0.33 秒完成并发起关闭，用户立刻再点一次即命中。

**建议修复**：

```objc
if (now - gLastGrant < PR_GRANT_COOLDOWN_S) {
    PRScheduleNext(vc, attempt);   // 继续等待，不丢链
    return;
}
```

轮询上限 50 × 80 ms = 4 秒，冷却 3 秒，留有余量。

---

## P0-2 `isPlayEnd = 1` 与 SDK 实际传值相反

**位置**：`Tweak.m` `PRCloseAd()`

```objc
cd[@"isPlayEnd"] = @(1);
cd[@"playTime"] = @(0);
```

**实测对照**：游戏自身调用 `rewardAd_closeRewardAd:` 时的参数，日志中 5 次采样全部为：

```
closeRewardAd | RewardAd | { isPlayEnd = 0; playTime = 7; }
closeRewardAd | RewardAd | { isPlayEnd = 0; playTime = 71; }
closeRewardAd | RewardAd | { isPlayEnd = 0; playTime = 97; }
closeRewardAd | RewardAd | { isPlayEnd = 0; playTime = 6; }
closeRewardAd | RewardAd | { isPlayEnd = 0; playTime = 1; }
```

`isPlayEnd = 1` 的语义是「视频已播放完毕」。GDT SDK 中存在
`reportVideoPlayThirdPartyMonitorUrlsWithPlayTime:`，播放完成是独立于发奖的第三方监测事件。
传 `1` 会把行为从「未点击广告」升级为「伪造播放完成」，性质不同。

**建议修复**：

```objc
cd[@"isPlayEnd"] = @(0);
cd[@"playTime"]   = @(0);
```

---

## P1 功能缺口

| # | 问题 | 依据 |
|---|---|---|
| 1 | `adIndex` 硬编码 0 | VC 有 `_adIndex` ivar（偏移 `0x480`）；`switchAdInfo` 切换广告位时 aid / adIndex 会错配 |
| 2 | `isAgainReward` 硬编码 0 | 再次奖励路径（`againRewardIndex`）不生效 |
| 3 | 未校验 `_hasRewarded` | VC 有 `_hasRewarded`（偏移 `0x412`），可用于二次确认、避免重复发奖 |
| 4 | `report_trigger_type` 恒为 1（CLICK） | 对应 JS：`report_trigger_type: n ? zo.DEFAULT(0) : zo.CLICK(1)`。未发生点击却上报 CLICK，语义不成立，建议改为 0 |
| 5 | 120Hz 的 `NSBundle` hook 未实现 | 分析报告 §8 列为待办，仓库中确实无对应代码 |

**建议读取 ivar 的通用写法**：

```objc
static long long PRReadLongIvar(id obj, const char *name) {
    Ivar iv = PRFindIvar(object_getClass(obj), name);
    if (!iv) return 0;
    long long *slot = (long long *)((char *)(__bridge void *)obj + ivar_getOffset(iv));
    return *slot;
}
// adIndex      → PRReadLongIvar(vc, "_adIndex")
// hasRewarded  → PRReadLongIvar(vc, "_hasRewarded")
```

---

## P1 架构一致性

**`Makefile` 为 `ARCHS = arm64`，`control` 为 `Architecture: iphoneos-arm64e`。**

这不是功能 bug，但存在语义错位：包声明面向 arm64e 设备，产物却是 arm64 单切片。

不过该选择本身是正确的——`BreezeGame` 主二进制 `cpusubtype = 0`（纯 arm64），
arm64 切片才是真正匹配的，v1.0.1 移除 arm64e 切片合理。

建议在 `control` 中补注释说明，避免后续误改回去：

```
# 包架构按 RootHide 的系统架构写 arm64e；dylib 实际为 arm64 单切片，
# 与 BreezeGame 主二进制的 cpusubtype=0 对齐。
```

另：`Depends: mobilesubstrate` 在 ElleKit 环境下建议写作
`Depends: mobilesubstrate | ellekit`。

---

## P2 工程卫生

1. **无 README / LICENSE**：仓库目前 5 个文件，缺少使用说明与许可证。
2. **CI 缺少架构校验**：此前的 `lipo -info` 步骤被移除，产物架构在日志中不可见。
3. **`find . -name '*.deb'`**：会扫到 `.theos/` 中间产物，建议改为 `packages/*.deb`。
4. **Release 构建仍有裸 `NSLog`**：`gave up waiting for adId` 未被 `PRLog` 包裹。
5. **缺少版本宏**：排障时无法从日志确认加载的是 1.0.1 还是 1.0.2。建议加
   `#define PR_VERSION "1.0.2"` 并在 `PRInit` 中打印。

---

## 做对的地方（建议保留）

- **`viewDidAppear:` 作为主触发点**：避开 SDK 预加载的后台实例，这是 v1.0.1 最有价值的改动。
- **`class_addMethod` 优先、保留原 IMP**：正确规避了「直接 `method_setImplementation` 污染父类」的经典问题。
  经核实，`TGGDTHippyRewardVideoViewController` 与其父类 `TGGDTHippyBaseViewController`
  **均未实现** `viewDidAppear:`，因此实际走的是 `class_addMethod` + `objc_msgSendSuper` 兜底路径，逻辑正确。
- **`__weak` 捕获替代强引用**：不会给已 dismiss 的页面续命。
- **每实例 associated object 去重**：比字典式去重更简洁、无泄漏风险。
- **`PRIsOnScreen` 的 `isViewLoaded && v.view.window`**：短路求值，不会意外触发 `loadView`。
- **Debug / Release 日志分级**。

---

## 合并前建议处理

```objc
// P0-1：冷却不丢链
if (now - gLastGrant < PR_GRANT_COOLDOWN_S) {
    PRScheduleNext(vc, attempt);
    return;
}

// P0-2：关闭参数与 SDK 实际调用一致
cd[@"isPlayEnd"] = @(0);
cd[@"playTime"]   = @(0);
```

P1 / P2 可作为后续迭代。
