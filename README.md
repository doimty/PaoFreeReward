# PaoFreeReward

天天酷跑（`com.tencent.pao`）激励广告免观看、免点击领取奖励。

## 原理

广告 SDK（腾讯 GDT / DK 动态引擎）的奖励页是 Hippy 渲染的 JS 页面。JS 在用户
**看完或点击广告后**，通过 DK 桥调用原生方法完成发奖：

```
JS onUserEarnedReward
  → DKMethodDispatcher invoke:nameSpace:params:callback:
  → TGGDTDynamicEngine rewardAd_onUserEarnedReward:
  → TGGDTHippyRewardVideoViewController rewardAd_onUserEarnedReward:
```

参数里的 `aid` 来自广告模型：

```javascript
Id = e => e?.extendInfo?.baseInfo?.adId || ""
```

`adId` 在**广告加载完成时就已存在**，与是否点击无关。因此本插件在广告页显示后
直接投递该回调，跳过观看与点击。

服务端按 `aid` 校验，奖励正常入账、抽奖次数正常扣减。

## 安装

### 通过 TrollFools（推荐）

把 deb 解包，取 `Library/MobileSubstrate/DynamicLibraries/PaoFreeReward.dylib`
注入 `BreezeGame.app`。

### 通过 dpkg（RootHide / rootless）

```bash
scp com.doimty.paofreereward_1.0.3_iphoneos-arm64e.deb root:/tmp/
ssh root '/var/jb/usr/bin/dpkg -i /tmp/com.doimty.paofreereward_1.0.3_iphoneos-arm64e.deb'
```

## 使用

进入「幸运转盘」→ 点「观看视频免费抽奖」。广告页显示后约 0.3 秒内自动关闭，
奖励直接结算。

## 构建

依赖 Theos 与 ldid。

```bash
make package FINALPACKAGE=1 DEBUG=0
```

产物在 `packages/`。

## 源码结构

| 文件 | 作用 |
|---|---|
| `Tweak.m` | 全部 hook 与发奖逻辑 |
| `Makefile` | Theos 构建配置 |
| `control` | deb 元数据 |
| `PaoFreeReward.plist` | MobileSubstrate 过滤器（仅注入 com.tencent.pao） |

## 已知边界

- 覆盖开屏、插屏、原生信息流，以及两套激励页；`TGGDTTGRewardAdImp` 与
  `TGGDTUnifiedNativeRewardAdImp` 仅记录日志，不改变行为。
- 旧版激励页（`TGGDTRewardVideoViewController`）只关闭不发奖：该实现未暴露
  奖励回调，伪造未知协议的风险高于收益。
- 依赖以下类名与 selector，游戏大版本更新后可能失效。失效表现为广告照常展示、
  不自动关闭，不会崩溃：

  | 广告位 | 类 | selector |
  |---|---|---|
  | 激励(Hippy) | `TGGDTHippyRewardVideoViewController` | `viewDidAppear:` |
  | 开屏 | `TGGDTSplashViewController` | `viewDidAppear:` |
  | 插屏 | `TGGDTUnifiedInterstitialAdImp` | `presentAdFromRootViewController:` |
  | 原生 | `TGGDTUnifiedNativeAdViewImp` | `registerDataObject:clickableViews:` |
  | 激励(旧版) | `TGGDTRewardVideoViewController` | `viewDidAppear:` |

## 广告位开关

每个广告位可单独关闭。写入 `com.doimty.paofreereward` 域，缺省全开：

| 键 | 缺省 | 作用 |
|---|---|---|
| `Enable` | `YES` | 总开关，关闭后不安装任何 hook |
| `Reward` | `YES` | 激励视频（Hippy）发奖 + 关闭 |
| `RewardLegacy` | `YES` | 旧版激励页秒关 |
| `Splash` | `YES` | 开屏关闭 |
| `Interstitial` | `YES` | 插屏拦截 |
| `Native` | `YES` | 原生信息流不渲染 |

```bash
# 例：只关开屏
cfprefsd_pid=$(pgrep cfprefsd | head -1)
defaults write /var/mobile/Library/Preferences/com.doimty.paofreereward.plist Splash -bool false
kill -9 $cfprefsd_pid
```

## 日志

运行时写到游戏沙盒：

```
/var/mobile/Containers/Data/Application/<UUID>/Documents/paofreereward.log
```

每行带毫秒时间戳，记录各广告位的实际触发情况。定位不到广告位时先看这个文件。

