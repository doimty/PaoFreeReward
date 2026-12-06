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

- 仅覆盖「DK / Hippy 动态广告页」这一路；其他广告位（开屏、插屏）不处理。
- 依赖 `TGGDTHippyRewardVideoViewController` 类名与 `_adModel` ivar 名，
  游戏大版本更新后可能失效。失效表现为广告页正常播放、不自动关闭，不会崩溃。
- 120Hz 解锁不在本插件范围内。
