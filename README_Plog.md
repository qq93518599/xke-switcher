# Plog 跨平台登录探针说明

产物：`libPlog.dylib`（arm64，iPhoneOS 13.0+，注入 指尖1 即 `com.tencent.tmgp.jx3m1`）

## 目前版本做了什么

只读观察，不改游戏逻辑，日志写到沙盒 `Documents/plog.log`：

1. 启动 5 秒后开始，等 App 进入活跃态且满 8 秒再开始；只调用校验过开头的
   `PlatformLogin.get_Instance()`（RVA 0x2C14940），其余全部按字段偏移直读。
2. 记录：`platformType`(0xA8)、`osType`(0xAC)、`regChannel`(0x98)、
   `loginChannel`(0x9C)、`isLogin`(0x8A)、`runEnv`(0x13C)、`puid`(0xA0)、
   配置名/`platAddr`/`loginAddr`、服务器列表、`m_UParams`(0x70)、
   `m_loginRet`(0x58) 的 pf/pf_key/open_id/user_id。
3. 抓网络：`NSURLSession` 两个 `dataTask` 方法、`NSURLConnection`、
   fishhook 的 `send`/`sendto`、`SSLWrite`（HTTPS 明文）。命中关键字
   (login/partition/platid/acctype/areaid/openid) 才写日志，前缀 `NET`/`SOCK`/`SSL`。

## 已确证的 iOS 端事实（2026-12-26 日志）

- 登录前：`platformType=2(QQ)`、`osType=0(iOS)`、`regChannel=-2`、`isLogin=0`
- 登录成功后：`regChannel=1001`、`loginChannel=1001`、`isLogin=1`、`runEnv=1`
- `cfg=qq不删档`，`platAddr=http://qqlogin.jx3m.qq.com:6000`，
  `loginAddr=https://qqlogin.jx3m.qq.com:20000`，服务器列表 57 个（20001 梦江南…）

## 静态分析新增结论（12-26 上午）

- 登录主流程：`Lua2CS.LoginPlatform(int platform,...)` → `LoginModule.LoginPlatform(PlatformLoginType,...)`
  → `PlatformLogin.Login(platformType,...)`；Lua 层可直接传平台类型。
- `setPlatformLoginType(p)` 的映射：101/103(WX) → `m_platfromLoginType=1`；102/104(QQ) → `2`。
- `setOsType(p)`：101/102(AndroidWX/AndroidQQ) → `m_osType=1`；103/104 → 0。
- `PlatformLogin.get_Pf()`：`osType==1`(Android) 时**原样返回** `m_loginRet.pf`；
  `osType==0`(iOS) 时调用 `String.Replace(旧,新)`（常量在 `0x7E22500`/`0x7E22508` 的静态槽里，
  探针已加入读取这两个常量的日志）。
- 游戏登录到 `qqlogin.jx3m.qq.com:20000` 的 body 模板（元数据 string literal 25984）：
  `{timestamp, sig, appid, openid, accesstoken, paytoken, pf, pfkey, cs, gamecenter, pv, iv, cv, rv}` —
  **不含 partition/platid**；`partition/platid/acctype` 那串模板是 Pandora SDK 上报用的。
- `sig` 由客户端本地计算：`MD5(appKey + 某参数)`（`MakeLoginServerParam` 开头，platformType==7 时用
  MSDK_KEY 代替 appKey），不是服务端签名。
- 服务器列表接口：`get_server_list?uid=&pv=&iv=`；分平台配置 `jx3-IOS` / `jx3-Android` /
  `jx3-IOS-100` / `jx3-Android-100`（`GetServerConfig` 按平台类型+review 分支选）。
- 全局 `PandoraSettings.IsAndroidPlatform` = `Application.platform == 11`，`IsIOSPlatform` = `== 8`
  （当前 iOS 上 `Application.platform` 返回 8）。
- 元数据中另有一条**安卓专用** MSDK 串 `desktop_m_qq-73213123-android-00000000-qq-100703379-...`
  与 `-android--iap-login?areaType=&platType=`，iOS 包里没有 `-ios--iap-login` 对应串。
  → 服务端是否按 pf 里的 `-ios-`/`-android-` 拒绝，只能靠实测。

## 待实测（等新版 plog.log）

- `NET`/`SOCK`/`SSL` 行里登录请求的真实 URL/body。
- `pfOld`/`pfNew` 槽位的值，确认 iOS pf 的替换规则。

