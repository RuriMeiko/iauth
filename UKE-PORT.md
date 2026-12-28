# UKE-PORT — Đưa iAuth (M5) vào UniXNU-uke

Tài liệu bàn giao cho subagent `iauth-port` / lead M5. Nguồn: repo `RuriMeiko/iauth`
(`dev.idroid.ext.appleauth` **0.6.0**, viết cho iDroid iOS 27.2.1 / 24B156 / iPhone14,7)
và cây `repos/UniXNU`, `repos/UniXNU-uke` tại workspace `unixnu-uke-allinone`.
Thư mục [`uke/`](uke/) chứa plist/script/patch **đề xuất** kèm theo.

Trạng thái của tài liệu này:

- Đã đọc source/build/launchd/framework hook của iAuth, `owner-compat-inject.patch`,
  `ios-auth-compat-addon-mount.patch`, `macos-addon-sbin.patch`, UKE AppSync/launchd
  cache/board/runtime.
- **Chưa build hoặc test trên thiết bị** trong phiên này (môi trường là Linux, không
  có Xcode/macOS SDK). Các script trong `uke/` mới được kiểm syntax/lint và unit test
  merge plist; mọi bước đánh dấu "cần chạy trên macOS/thiết bị" vẫn là việc của M5.

Đích đến:

| | iPadOS (ưu tiên M5) | macOS (M5 sau / song song nếu đủ thời gian) |
| --- | --- | --- |
| OS profile | `ipados-27.0.1-24A446` | `macos-27.3-uke` (board mỏng, dùng identity upstream `macos-27.3-26C5035r`, build 26C5035r) |
| Build / thiết bị | 24A446, iPad17,3 (J820AP), XNU 12377.121.6 | 26C5035r, Mac17,11, XNU 12377 |
| Page size | 4 KiB (4096) | 16 KiB (16384) |
| AppSync | có, `unixnu-appinst FILE.ipa` | không dùng cho app iOS UIKit |
| Trạng thái hiện tại | `[payload.runtime] enabled=false`, runtime addon chuẩn bị thủ công | `[payload.runtime] enabled=false`, `tool=scripts/build-boot-runtime.py`, `target=macos27` (bật khi seed/owner-root sẵn sàng) |

---

## 1. Tóm tắt điều hành & kiến trúc iAuth

### 1.1 Thành phần giao

Package rootless Sileo hiện cài dưới `/var/jb`; UKE giữ layout tương thích này trên
Data volume, không cần Sileo/dpkg.

| Thành phần | Arch | Cổng/nhiệm vụ | State/log chính |
| --- | --- | --- | --- |
| `idroid-anisetted` | arm64e | `127.0.0.1:6969`: GSA Anisette/Store AMD, per-DSID MD, KBSYNC, SAP-200; dùng `apple-auth` v0.1.3 + MbedTLS 3.6.2 | `/var/jb/var/db/idroid-auth/{identity.json,gsa_profile.bin,store_profile.bin,md_<dsid>.bin,configurator_session.json}`; log `/var/jb/tmp/anisetted.log` |
| `idroid-nacd` | arm64 non-PAC | `127.0.0.1:19836`: Absinthe/NAC bằng Unicorn 2.1.1 (W^X mprotect, 32 MiB code buffer, no MAP_JIT); tải on-demand `AppleAccount_26A434` (~55 MB, SHA-256 `3ce4f8abcfadbd1728983b7f55b23098ef2ac14a3ea6f821d43e47dd79bbd145`, 4.771.992 B) từ `UniversalMac_27.0.1_26A434_Restore.ipsw`; đọc `identity.json` | `AppleAccount_26A434` cache trong state; log `nacd.log` |
| `idroid-fairplayd` | arm64 non-PAC | `127.0.0.1:6968`: offline FairPlay decrypt; đọc `.fpauth` (IPATFPA1) hoặc credential 16 byte; SINF injection; asset server loopback; registry SHA-256 TTL 15 phút; CLI `import/status/erase/decrypt` | `fairplay/authorization.fpauth`, `fairplay/credentials/*.bin`, `fairplay/work/`; log `fairplayd.log` |
| `TweakInject.dylib` | arm64e | `DYLD_INTERPOSE` `SecItemAdd/Update` (`akpu`→`cku`), FairPlay Mach/XPC short-circuit; loader quét `/var/jb/usr/lib/TweakInject/*.plist`, `dlopen` dylib cùng tên | không state riêng |
| `AuthCompat.dylib` | arm64e | Hook ObjC AuthKit/AppleAccount/Keychain/CDP/MobileActivation/AMS/Store/installd; nói 3 daemon qua POSIX socket (không NSURLSession) | log `/var/jb/tmp/auth-compat.log` (rotate 512 KB, `0666`) |
| `AuthCompat.plist` | plist | Filter allowlist bundle/executable cho loader | `/var/jb/usr/lib/TweakInject/AuthCompat.plist` |
| `AppleAuthImporter.app` | arm64e UIKit | App iAuth browse file trong máy, POST localhost:6968 (import/status/erase) | app container; không bắt buộc cho daemon |
| `idroid-auth-selftest` | arm64e | Tự chạy 12 s sau anisetted nếu có `/var/jb/tmp/.run-auth-selftest`; ghi `/var/jb/tmp/auth-selftest.log`; entitlements `com.apple.authkit.client`, `.private`, `.internal` | log riêng |

- State root `/var/jb/var/db/idroid-auth` (`0755`), `configurator_session.json` `0600`,
  `fairplay/` private (`0700`), `tmp/` phải `1777` vì AuthCompat chạy trong nhiều
  process/UID và ghi chung `auth-compat.log`.
- Logs daemon rotate 512 KiB; **zero PII** (không email/mật khẩu/cookie/token/khóa
  FairPlay). Plist đặt stdout/stderr ra `/var/jb/tmp/*-stdout.log` / `*-stderr.log`.
- Daemon CLI: `--port`, `--state-dir`, `--test-once`, `--fetch-only`; fairplayd thêm
  `import/status/erase/decrypt`. Daemon tự `mkdir("/var/jb/var")`,
  `/var/jb/var/db`, `state_dir` nhưng **không tạo `/var/jb`** và `log_open()` im lặng
  nếu `/var/jb/tmp` chưa có → bootstrap UKE phải tạo toàn bộ cây trước.
- Dependency pins (giữ nguyên trong `fetch_deps.sh`):
  - `apple-auth` v0.1.3, commit `98c862f7bebc8283a9b87f1578e703f0765dc81d`, +
    `patches/apple-auth-per-dsid.patch`
  - `iOSStore` commit `9883225cbacb7af257477d009eaa2ef1dda2abba`
  - `unicorn` v2.1.1 commit `d568885d64c89db5b9a722f0c1bef05aa92f84ca`
    (patch strict W^X mprotect, code buffer 32 MiB, no MAP_JIT)
  - MbedTLS 3.6.2 SHA-256 `8b54fb9bcf4d5a7078028e0520acddefb7900b3e66fec7f7175bb5b7d85ccdca`
- Không ship Apple binary: `AppleAccount_26A434` tải từ restore archive của Apple,
  verify SHA-256 trên thiết bị rồi cache trong state; không commit IPSW/state/identity.

### 1.2 Build hiện tại

`build.sh` dùng `xcrun --sdk iphoneos`; `IOS_MIN_VER` mặc định `27.0` nếu SDK major ≥ 27,
ngược lại `<major>.0`. `anisetted`, `TweakInject`, `AuthCompat`, `selftest`, importer
biên dịch `-arch arm64e`; `nacd`/`fairplayd` dùng `-target arm64-apple-ios${IOS_MIN_VER}`
(pure arm64 non-PAC). Hiện `build.sh` ký ad-hoc `codesign -f -s -`, **chưa** truyền
`--pagesize` và **chưa** gắn entitlement `no-container` cho daemon; selftest có
entitlements riêng. `deploy.sh` chỉ dành cho iDroid `adb`/dpkg; UKE cần staging riêng
(`uke/scripts/`).

---

## 2. Đánh giá ABI / tương thích và rủi ro

### 2.1 Bảng ABI/version

| Hạng mục | iAuth đã kiểm chứng | UKE iPadOS 27.0.1 | UKE macOS 27.3 |
| --- | --- | --- | --- |
| OS | iOS 27.2.1 (24B156) | iPadOS 27.0.1 (24A446) | macOS 27.3 (26C5035r) |
| Thiết bị | iPhone14,7 | iPad17,3 / J820AP | Mac17,11 |
| XNU | — | 12377.121.6 | 12377 |
| Page size | 4 KiB (iOS) | 4 KiB | 16 KiB |
| Userland | iOS 27.2.1 | iPadOS 27.0.1 | macOS 27.3 |
| Rootless | `/var/jb` Sileo | Data `/private/var/jb` tự tạo | Data `/private/var/jb` tự tạo |
| Build binary | iphoneos SDK 27+ | iphoneos SDK 27+ (dùng lại) | **phải build macosx SDK riêng** |

Cùng major 27 nhưng khác minor OS/build; chưa có bằng chứng runtime hai chiều. Mọi
selector private framework phải được coi là "có thể lệch" cho đến khi log/self-test
chứng minh trên từng target.

### 2.2 Tương thích kiến trúc & cơ chế

- `idroid-anisetted`, `TweakInject`, `AuthCompat`, `selftest`, importer là `arm64e`;
  `nacd`/`fairplayd` là pure arm64 non-PAC để Unicorn chạy JIT dưới W^X mprotect.
  Khi build cho macOS, vẫn giữ split này (Unicorn/mprotect chạy được trên arm64 Apple
  Silicon; cân nhắc SDK/platform thay vì trộn binary iOS).
- Không có Sileo/dpkg trên UniXNU: mọi hardcoded `/var/jb/...` phải được bootstrap
  bằng symlink/dir thật trên Data volume. `/var` là symlink tới `private/var` trên cả
  iPadOS và macOS.
- Root filesystem sealed/read-only; chỉ Data (`/private/var`, `/private/var/ngpu`,
  `/Library/...` theo cơ chế owner) ghi được. Addon materialize file vào
  `/private/var/ngpu/...` mỗi boot; state/identity nằm `/private/var/jb` trên Data nên
  tồn tại qua reboot (owner data persist).
- Daemon giao tiếp qua POSIX socket loopback; không phụ thuộc sandbox/entitlement SEP
  ngoài selftest. `AuthKit`/`AppleAccount` hooks chạy trong process Apple platform nên
  cần inject + AMFI policy (xem §3.4).
- `com.apple.private.security.no-container` cho daemon root: suite UniXNU dùng cho
  `unixnu-anisetted`; iAuth gốc chưa có trong `build.sh`. UKE nên thêm khi re-sign
  (xem `uke/entitlements/iauth-no-container.entitlements`).

### 2.3 Rủi ro lệch selector/framework (cao)

`AuthCompat.mm` dùng `hook_method` bỏ qua nếu class/selector không tồn tại, nên lỗi
điển hình là **mất chức năng âm thầm**, không crash. Cần log
`installed %d ObjC hooks (...)` trong từng process và đối chiếu expected; chạy
self-test cùng luồng thật.

Nhóm selector/class cần theo dõi khi test 24A446/26C5035r:

- **AuthKit/BAA**: `AKNativeAnisetteService`,
  `AKAnisetteProvisioningService`, `AKAnisetteProvisioningController`,
  `AKDevice.isStrongDeviceIdentitySupported`,
  `AKStrongDeviceIdentitySigner._shouldExcludeBAAForProcessName:requestHostName:completion:`,
  `AKBAAAttestationData`, `AIASSession requestWithURL:data:clientInfo:...`.
- **AppleAccount/iCloud**: `AAAbsintheSigner`, `AAURLSessionContext`,
  `AADeviceProvisioningSession`, `AASignOutFlowController`,
  `AAUIDeviceLocatorService`, `AAFeatureFlags`, `AAUIFeatureFlags`,
  `AAUISignOutController._dataclassOptions`, `IDSSignInController`,
  `AIDAServiceOwnersManager`, `AALoginDelegatesRequest`,
  `AALoginAccountRequest`, `AAResponse`.
- **CDP**: `CDPDClientHandler`, `CDPDStateMachine`.
- **Keychain**: `ACDKeychain`, `ACDKeychainManager`;
  `SecItemAdd/Update` interpose trong `TweakInject`.
- **MobileActivation**: `MobileActivationDaemon`, `DeviceType`.
- **AMS/App Store**: `AMSDefaults`, `AMSURLProtocolHandler`, `AMSURLRequestEncoder`,
  `AMSDevice`, `SSDevice`, `ACDDatabaseConnection`, `ACDAccountNotifier`,
  `ACDAccountStore`, `BRAccountNotificationPlugin`, `AMSUserAgent`,
  `AMSURLSession createDataTaskWithRequest:...`, `AMSAuthenticateTask`, `AMSBag*`,
  `AMSMediaTokenService`, `AMSURLResult`, `AMSPurchaseRequestEncoder`,
  `ASDPurchaseManager`, `AMSPurchaseProtocolHandler`, `PerformPurchaseTask`,
  `FailPurchaseTask`, `PurchaseImportTask`, `AppInstallDownloadTask`,
  `AppInstallInstallTask`, `ISAMSBagShim`, `AMSFairPlayContext`, `AMSKeybag`,
  `SSVFairPlay*`, `NSXPCConnection initWithMachServiceName:options:`.
- **installd**: `MICodeSigningVerifier`.

Ngoài hook, các hành vi sau cũng phụ thuộc version/OS và cần test:
- Hardcoded path `/var/jb/...`, `/var/mobile/Media/iDroidShare`,
  `/private/var/mobile/Downloads`, `/private/var/mobile/Documents` (importer);
  `/var/mobile` tồn tại trên iPadOS, cần kiểm tra trên macOS/không có user mobile.
- Synthetic identity cho NAC: `Mac14,2`, `J413`, `26A434`, `27.0.1`; `identity.json`
  do anisetted tạo và nacd đọc. Đây là identity phần mềm, không phải identity thật của
  iPad; cần giữ nhất quán giữa anisetted/nacd và state xóa sạch khi reset.
- `AuthCompat` nhận diện process bằng `getprogname()`:
  `akd, accountsd, appleaccountd, cdpd, mobileactivationd, Preferences, Setup,
  PurpleBuddy, cloudd, apsd, ind, identityservicesd, familycircled, AppStore,
  appstored, amsaccountsd, itunesstored, amsengagementd, storekitd, jetpackassetd,
  MobileStore, Weather, weatherd, WeatherWidget, Stocks, Music, installd`.
- macOS khác biệt lớn hơn: UI Apple ID/App Store là `System Settings` / `App Store`
  (executable/bundle id khác `Preferences`/`AppStore`), daemon có thể tên khác
  (`appstoreagent`, `storeuid`, ...), selector UI iOS-specific (`AAUISignOut*`,
  `IDSSignInController`, `AIDAServiceOwnersManager`, `RUIHTTPRequest`), path
  `/var/mobile`, không có UIKit. Vì vậy **ưu tiên iPadOS trước**; macOS cần port/validate
  riêng (kể cả sửa nhỏ `pName`/bundle map trong AuthCompat nếu cần).

### 2.4 AppleAccount pin 26A434 và macOS 27.3

`idroid-nacd` chạy `AppleAccount.framework` của **macOS 27.0.1 (26A434)** trong
Unicorn, không phụ thuộc kernel/userland host ngoài việc cấp CPU/memory/mprotect và
POSIX/NSURLSession. Vì vậy giữ pin `26A434` ban đầu cho cả iPadOS 27.0.1 và macOS
27.3 là hợp lý; không tự động đổi sang `26C5035r`.

- Lần đầu cần mạng DNS/HTTPS tới Apple restore CDN (~55 MB), tải theo HTTP Range,
  verify SHA-256; sau đó đọc cache `/var/jb/var/db/idroid-auth/AppleAccount_26A434`
  (có thể pre-seed file đã verify để test offline).
- Không có RTC wall-clock service trên macOS UKE (chrony/network time đến sau khi
  boot); 2FA/OTP/Anisette nhạy thời gian → test phải chờ network time sync trước khi
  đăng nhập, và ghi rõ lỗi nếu thời gian lệch.
- Nếu Apple từ chối pin hoặc cần bump `26C5035r`: phải sửa **đồng thời** URL restore/
  `PinnedRestore` và `kAppleAccountSha256` trong iOSStore/nacd, rồi kiểm tra shims/
  exported symbols (`_KxmB0CKvgWt`, `_nDYmeMqvWb`, `_t1BoNctgaUu66`, `_IW1PcFszqNK`,
  `_Be81a395Bf0`) và shim `sysctl`/`MGCopyAnswer`; chỉ đổi path file là chưa đủ.
  Đây là thay đổi nguồn (source), nên làm sau khi M5 ổn định với 26A434.

### 2.5 FairPlay — giới hạn cần ghi rõ

- `idroid-fairplayd` không tự sinh authorization. Cần `.fpauth` (IPATFPA1) từ Apple
  Silicon Mac cùng Apple ID, hoặc credential 16 byte từ iPhone jailbreak, import qua
  app/CLI. App đã `cryptid=1` cần import rồi cài lại/decrypt; app universal/không mã
  hóa (`cryptid=0`) chạy không cần import. `dp=0` trong response không có nghĩa là IPA
  unencrypted — phải kiểm `cryptid`/SINF thực tế.
- FairPlay là **tùy chọn** trong tiêu chí M5; M5 gate chính là Apple Account + 2FA,
  iCloud, App Store tìm/mua/cài app universal, IPA và sign-out sạch.

### 2.6 Xung đột với suite `apple-auth-compat` sẵn có của UniXNU

- `repos/UniXNU/scripts/apple-auth-compat/` có `libunixnu_ios_auth_compat.dylib`,
  `unixnu-anisetted` (cũng cổng 6969), `org.unixnu.anisetted.plist`, và
  `owner-compat-inject.patch` nhánh iOS inject dylib này cho 16 daemon Apple ID/
  iCloud/APNs. `runtime.py` mặc định `apple_auth_compat = true` cho target khác
  `macos27`; `build-boot-runtime.py` chỉ build khi `target != macos27`.
- UKE iPadOS hiện đặt `[payload.runtime] enabled=false`, `appsync=true` và chuẩn bị
  runtime thủ công (`build-appsync-runtime.py`, Bluetooth/WiFi builders), nên **phải
  kiểm tra `gpuaddon.bin`/`owner-trust.bundle` thực tế** xem có `bin/unixnu-anisetted`,
  `lib/libunixnu_ios_auth_compat.dylib`/job `org.unixnu.anisetted` hay không trước khi
  thêm iAuth. Nếu có:
  - tắt `apple_auth_compat` (board/spec + mọi builder gọi `build-boot-runtime`), hoặc
    bỏ các entry/job cũ khỏi runtime UKE;
  - nếu vẫn dùng cả hai, phải tránh trùng cổng 6969 (chỉ chạy một anisetted) và tránh
    hai dylib hook cùng class/selector.
- Khuyến nghị M5: dùng trọn bộ iAuth (`idroid-anisetted` + `TweakInject`/
  `AuthCompat` + `nacd`/`fairplayd`), đặt `apple_auth_compat=false` và thêm boot arg
  `ios-auth-compat=0` trên iPadOS hoặc bỏ rule cũ khi patch XNU; giữ suite cũ như
  fallback nếu cần. Nếu giữ suite cũ cho APNs/iCloud, phải viết adapter/kiểm tra API
  vì `AuthCompat` gọi HTTP `/v1/...` của anisetted iAuth, không phải endpoint của
  `unixnu-anisetted`.

---

## 3. Thiết kế tích hợp UKE

### 3.1 Nguyên tắc

1. **Không Sileo/dpkg**: giữ prefix tương thích `/private/var/jb` trên Data; bootstrap
   idempotent tạo cây và symlink mỗi boot.
2. **Addon là nguồn binary duy nhất**: stage binary/dylib/app/script/plist vào
   `gpuaddon.bin` dưới prefix riêng (`iauth-bin/`, `lib/`, `iauth/`) → kernel ghi ra
   `/private/var/ngpu/...`; append CDHash Mach-O vào `owner-trust.bundle`.
3. **Inject bằng kernel `owner-compat-inject`** (đã chứng minh trên UniXNU), không
   patch dyld cache; chỉ thêm allowlist + CSID của target OS.
4. **Launchd owner job** label `org.unixnu.iauth.*`, gộp vào launchd cache chuẩn và ký
   detached đúng pagesize; nhờ wrapper chờ bootstrap để không race `/var/jb`.
5. **Không ship bí mật/Apple binary**: `AppleAccount_26A434` tải on-device; identity/
   credentials/state chỉ nằm trên Data; log zero PII.

### 3.2 Layout trên Data/addon

Addon (`gpuaddon.bin`) thêm các entry (prefix trong ngoặc là prefix `addon-add-dir.py`):

```text
lib/libiauth_tweak.dylib                 -> /private/var/ngpu/lib/libiauth_tweak.dylib
                                             (đã có mount /private/var/ngpu/lib -> /usr/lib)
iauth-bin/idroid-anisetted               -> /private/var/ngpu/iauth-bin/...
iauth-bin/idroid-nacd
iauth-bin/idroid-fairplayd
iauth-bin/idroid-auth-selftest
iauth/lib/TweakInject.dylib
iauth/lib/AuthCompat.dylib
iauth/lib/AuthCompat.plist
iauth/app/AppleAuthImporter.app/...      (iPadOS; macOS có thể bỏ qua ban đầu)
iauth/scripts/iauth-jb-bootstrap.sh
iauth/scripts/iauth-launch-daemon.sh
iauth/daemons/org.unixnu.iauth.bootstrap.plist
iauth/daemons/org.unixnu.iauth.anisetted.plist
iauth/daemons/org.unixnu.iauth.nacd.plist
iauth/daemons/org.unixnu.iauth.fairplayd.plist
```

Mount `/private/var/ngpu/iauth-bin` lên `/usr/libexec` (MNT_UNION, probe
`/usr/libexec/launchd_cache_loader`, own `/usr/libexec/idroid-anisetted`) để xpcproxy
thấy chương trình daemon trên system path. Core đã mount `/private/var/ngpu/lib` lên
`/usr/lib` (iOS `ios-auth-compat-addon-mount.patch`, macOS `macos-addon-sbin.patch`);
không cần mount lib lần nữa. Chú ý UKE đã có mount `wifi-bin` cùng điểm `/usr/libexec`;
các mount MNT_UNION xếp lớp, dùng tên file `idroid-*` riêng và kiểm tra log boot.

Bootstrap tạo:

```text
/private/var/jb/ (root:wheel 0755)
├── usr/libexec/idroid-{anisetted,nacd,fairplayd,auth-selftest}
│       -> /usr/libexec/... (qua addon mount iauth-bin)
├── usr/lib/TweakInject.dylib -> /private/var/ngpu/iauth/lib/TweakInject.dylib
├── usr/lib/TweakInject/AuthCompat.dylib -> .../iauth/lib/AuthCompat.dylib
├── usr/lib/TweakInject/AuthCompat.plist -> .../iauth/lib/AuthCompat.plist
├── Applications/AppleAuthImporter.app -> .../iauth/app/AppleAuthImporter.app
├── usr/libexec/idroid-auth-selftest -> /usr/libexec/idroid-auth-selftest
├── var/db/idroid-auth/ (0755)
│   ├── identity.json, gsa_profile.bin, store_profile.bin, md_<dsid>.bin
│   ├── configurator_session.json (0600, daemon tạo)
│   ├── storefront.txt, auth_native_mode.txt (đọc optional; mặc định fallback)
│   ├── AppleAccount_26A434 (cache do nacd tải)
│   └── fairplay/ (0700) + authorization.fpauth + credentials/ (0700) + work/ (0700)
└── tmp/ (1777; *.log, *-stdout.log, *-stderr.log, .run-auth-selftest, .iauth-ready)
```

- Không tạo symlink ngược từ system `/usr/libexec` vào Data; mount addon chịu trách
  nhiệm path system. Bootstrap chỉ ghi `/private/var/jb` (Data) và không đụng root
  sealed.
- `auth_native_mode.txt`/`storefront.txt` chỉ được `AuthCompat` đọc (không tự tạo);
  thiếu file dùng mặc định (`MacFast`, storefront CN `143465-19,29`). Có thể ghi đè
  trên Data khi test nếu cần debug, nhưng nhớ xóa trước khi phát hành.
- `fairplay/credentials/work` để `0700` vì chứa credential/plaintext tạm; chỉ
  `idroid-fairplayd` root đọc/ghi; importer tương tác qua HTTP localhost.

### 3.3 Luồng boot & thứ tự

1. Kernel owner Data/addon mount; addon ghi `/private/var/ngpu/{iauth-bin,lib,iauth}`;
   mount `iauth-bin` → `/usr/libexec`, `lib` → `/usr/lib`; launchd đọc launchd cache.
2. Launchd start 4 owner job:
   - `org.unixnu.iauth.bootstrap` (`/bin/sh .../iauth-jb-bootstrap.sh`, one-shot,
     `KeepAlive=false`, `RunAtLoad=true`): tạo cây `/var/jb`, symlink, quyền, marker
     `/var/jb/tmp/.iauth-ready` (xoá marker cũ đầu tiên).
   - 3 daemon job (`KeepAlive=true`, `ThrottleInterval=1`, `RunAtLoad=true`,
     `UserName=root`, `EnablePressuredExit=false`) chạy wrapper
     `iauth-launch-daemon.sh idroid-* PORT`: chờ marker tối đa 60 s, rồi `exec`
     `/usr/libexec/idroid-* --port ... --state-dir /private/var/jb/var/db/idroid-auth`.
     `exec` giữ `getprogname()` đúng tên daemon.
3. `anisetted` init state (tạo `identity.json` nếu chưa có) → sẵn sàng 6969.
   `nacd` ready 19836, background prefetch `AppleAccount_26A434` sau 6 s (cần mạng);
   `fairplayd` ready 6968.
4. Kernel inject `TweakInject` + AMFI flags cho process Apple trong allowlist; launchd
   spawn `akd`/`accountsd`/...; `TweakInject` đọc plist trong `/var/jb/usr/lib/TweakInject`
   và dlopen `AuthCompat.dylib` khi process khớp; AuthCompat hook + gọi 3 daemon.
5. Settings/App Store đăng nhập/dùng; importer app (nếu đã cài qua AppSync) hoặc CLI
   fairplayd import `.fpauth`.

Lưu ý race stdout của launchd: `StandardOutPath=/var/jb/tmp/...` có thể mở trước khi
bootstrap tạo `tmp`; daemon vẫn tự mở log riêng bằng `log_open()` sau khi ready nên
không ảnh hưởng chức năng. Nếu muốn sạch log launchd, chuyển stdout plist sang
`/private/var/ngpu/iauth/logs/` và tạo sẵn dir trong addon (không bắt buộc M5).

### 3.4 Cơ chế inject & allowlist

**Khuyến nghị:** mở rộng `owner-compat-inject.patch` (hoặc patch thiết bị mới áp sau nó)
với rule `iauth-compat` (default on, tắt bằng `iauth-compat=0`) inject
`DYLD_INSERT_LIBRARIES=/usr/lib/libiauth_tweak.dylib`; AMFI flags `0xbf` cấp cho
platform binary có CSID trong allowlist. `TweakInject` tự dlopen `AuthCompat.dylib`
theo filter `/var/jb/usr/lib/TweakInject/AuthCompat.plist` (giữ đúng thiết kế iDroid).

Lý do chọn kernel inject thay vì launchd EnvironmentVariables hoặc patch dyld cache:

- `EnvironmentVariables` trong launchd plist dễ bị AMFI/hardened runtime bỏ qua nếu
  process platform không có quyền nhận `DYLD_INSERT_LIBRARIES`; owner-compat-inject
  cấp flags `0xbf` + kiểm tra `vnode_lookup` file dylib tồn tại, đã chạy trên UniXNU.
- Patch dyld shared cache xâm lấn, phải re-sign cache theo pagesize/OS build, khó
  rollback; không cần cho M5.

Việc cần làm chính xác:

1. Thêm mount `iauth-bin` (xem `uke/patches/owner-compat-inject-iauth.md`).
2. Thêm `kIauthNames` (basename process) + `kIauthCsids` cho đủ list ở §2.3, gồm cả
   store/UI/`installd`/`mobileactivationd`, không chỉ 16 daemon auth/iCloud cũ. Nếu
   `want_insert` của rule cũ đã set, iauth rule không ghi đè; vì vậy **tắt**
   `ios-auth-compat=0` trên iPadOS (hoặc bỏ rule cũ) khi chuyển sang iAuth.
3. macOS: thêm nhánh/i loop basename cho iauth (hiện `kCompatRules` macOS chỉ có
   Music/identityservicesd/rapportd path chính xác); xác minh tên process/CSID thật
   trên 26C5035r (System Settings/App Store khác iOS). Có thể giữ các rule cũ không
   xung đột.
4. AMFI: khi `__mac_syscall('AMFI', 90)` thấy `csblob_get_platform_binary(blob)` và
   CSID trong `kIauthCsids`, OR `flags |= 0xbf` vào `out_ptr` giống patch hiện tại.
   Nếu CSID sai, kernel vẫn thêm env nhưng AMFI có thể không cho nạp; test bằng log
   hook/`ps eww`.
5. Cập nhật `AuthCompat.plist` (đề xuất `uke/AuthCompat.plist` thêm `Setup`); nếu
   fallback dlopen bị library validation, chuyển sang inject 2 dylib
   (`libiauth_tweak.dylib` + `AuthCompat.dylib` colon-separated) hoặc dylib gộp, và bỏ
   plist khỏi thư mục loader để tránh dlopen lần hai.

Chi tiết code khung, bảng CSID dự kiến + lệnh `codesign -d --identifier` xác minh nằm
trong `uke/patches/owner-compat-inject-iauth.md`.

### 3.5 Launchd cache, chữ ký và owner trust

- 4 job label phải bắt đầu `org.unixnu.` (yêu cầu `merge_launchd_cache()`); key cache
  là `/System/Library/LaunchDaemons/<label>.plist`. Plist đề xuất nằm ở
  `uke/launchd/`; `iauth/daemons/` trong addon chỉ để tham chiếu/merge (launchd thật
  đọc cache `/System/Library/xpc/launchd.plist`; nếu nhận cache không được mới xét
  bindfs/`/Library/LaunchDaemons` cho macOS).
- Quy trình trong UKE builder (tái dùng pattern `build-icon-service-cache.py` /
  `build-bluetooth-runtime.py`, không tự serialize ẩu):
  1. lấy launchd cache hiện có (gồm job Wi-Fi/icon/Bluetooth đã ký);
  2. dùng `uke/scripts/add-iauth-launchd-jobs.py` (hoặc hàm tương đương) insert 4 job,
     giữ nguyên mọi job khác;
  3. convert binary1 bằng `plutil`/serializer đã kiểm chứng; kiểm tra Apple `libxpc`
     parse được;
  4. ký detached `codesign --force --sign - --pagesize <4096|16384>
     --digest-algorithm sha256 --identifier org.unixnu.iauth.launchd-cache --detached ...`;
  5. verify strict; thêm CDHash của cache vào owner trust (cùng trust với addon/launchd
     cache hiện tại) và giữ chữ ký cache đi kèm addon (`xpc/launchd.plist`,
     `xpc/launchd.plist.sig` hoặc cơ chế hiện hành của UKE).
- Pagesize phải khớp OS target: iPadOS 27.0.1 hiện 4 KiB (4096), macOS 27.3 16 KiB
  (16384). Nếu M3 chuyển iPadOS sang 16 KiB, phải ký lại cả XNU/launchd cache/trust.
- Owner trust: mọi Mach-O addon (4 binary, 2 dylib, `libiauth_tweak.dylib`, importer
  executable nếu launch trực tiếp) phải có CDHash trong owner trust; `addon_hashes`
  của core có thể làm tự động nếu đưa đúng entry, nhưng UKE builder thủ công phải tự
  append và verify `codesign`/CDHash trong report.

### 3.6 Codesign, entitlement, kiến trúc

- Giữ split arch: arm64e cho `anisetted`, `TweakInject.dylib`, `AuthCompat.dylib`,
  `selftest`, importer; pure arm64 non-PAC cho `nacd`, `fairplayd`.
- Re-sign bằng `codesign --force --sign - --pagesize <target>`; daemon root gắn
  `entitlements/iauth-no-container.entitlements` (`com.apple.private.security.no-container = true`)
  để chạy ngoài app container; selftest giữ `selftest.entitlements` gốc (authkit
  client/private/internal).
- `TweakInject.dylib` và `AuthCompat.dylib` giữ `install_name` gốc
  (`/var/jb/usr/lib/TweakInject.dylib` và `/var/jb/usr/lib/TweakInject/AuthCompat.dylib`)
  để khớp symlink; file inject thực tế `/usr/lib/libiauth_tweak.dylib` là bản copy
  cùng bytes (cùng CDHash). Nếu build lại hoặc đổi install_name, cập nhật path/kernel
  patch tương ứng.
- Binary **phải build theo platform**:
  - iPadOS: dùng `./build.sh` hiện tại (iphoneos SDK 27+).
  - macOS: cần build riêng với `xcrun --sdk macosx` cho toàn bộ dependency + binary
    (MbedTLS/apple-auth arm64e, Unicorn/iOSStore NAC/FairPlay arm64, `-target
    arm64-apple-macos...`/`-arch arm64e`), đổi framework link (AppKit thay UIKit nếu
    cần app) và ký pagesize 16384. Không chắc binary iphoneos chạy ổn trên macOS 27.3;
    xem M5 bước 4.1.

### 3.7 State, log, PII

- Giữ nguyên đường dẫn `/var/jb/var/db/idroid-auth` và `/var/jb/tmp/*.log` để không
  sửa source; bootstrap tạo dir/symlink. State root `0755`, fairplay private `0700`,
  tmp `1777`.
- Log daemon tự rotate 512 KiB; `AuthCompat` mở `auth-compat.log` append `0666` và
  `fchmod(0666)` nên mọi UID ghi được; `/var/jb/tmp` `1777` bắt buộc.
- Audit PII trước khi release: grep log các mẫu email/`@`, `password`, `cookie`,
  `token`, `X-Apple-I-MD`, `X-Apple-AMD`, `kbsync`, `fpauth`/khóa; lưu ý log hiện có
  `serial_number` trong `nacd` health (không phải PII cá nhân nhưng là hardware id
  phần mềm; chấp nhận theo iAuth, ghi rõ trong release note). Không commit
  `identity.json`, `gsa_profile.bin`, `store_profile.bin`, `configurator_session.json`,
  `.fpauth`, `credentials/*.bin`, `AppleAccount_26A434`.

### 3.8 Importer app

- iPadOS: đóng gói `AppleAuthImporter.app` thành IPA (payload) và cài bằng AppSync
  UniXNU `/usr/libexec/unixnu-appinst /path/AppleAuthImporter.ipa`; sau cài, app là
  user app bình thường (không cần `/var/jb/Applications` cho LaunchServices). Giữ
  symlink `/var/jb/Applications/AppleAuthImporter.app` chỉ để tương thích path/tài liệu.
  Hoặc test nhanh không cần app: dùng CLI `idroid-fairplayd import/status/erase` qua
  shell/helper (app không bắt buộc cho M5 daemon).
- macOS: `idroid_importer.m` dùng UIKit, không có UIKit native trên macOS; ban đầu
  dùng CLI fairplayd hoặc AppKit/SwiftUI wrapper tùy chọn; đừng chặn M5 iPadOS vì app
  macOS.

### 3.9 Lưu ý bảo mật/triển khai

- Addon ở `/private/var/ngpu` được ghi bởi kernel từ payload mỗi boot; người dùng có
  quyền root trên thiết bị có thể sửa state, đó là mô hình tin cậy của UniXNU. Không
  đặt secret cố định trong addon (package chỉ chứa public binary/script).
- `/private/var/jb` nằm trên Data owner; backup/reset Data sẽ xóa identity/state;
  cung cấp lệnh reset (`rm -rf /private/var/jb/var/db/idroid-auth` rồi restart daemon)
  trong tài liệu test/recovery.
- Thời gian: trên macOS UKE chưa có RTC wall-clock; trước khi đăng nhập/2FA cần
  network time sync. Ghi lỗi rõ nếu `date` còn ở ngày trước kernel build.

---

## 4. Kế hoạch triển khai M5, test matrix và fallback

### 4.1 Build & stage (thực hiện trên macOS có Xcode)

Yêu cầu máy build: macOS + Xcode iOS SDK 27.0+ (`xcrun --sdk iphoneos --show-sdk-path`),
`cmake`, `git`, `curl`, `python3`, `ninja` (tùy chọn), `libtool`, `codesign`, `plutil`,
`lipo`; `adb` chỉ cho iDroid. Kiểm tra pin và deps trước khi build.

**iPadOS (M5 chính):**

```sh
cd /path/to/iauth
./fetch_deps.sh                         # tải + verify pin apple-auth/iOSStore/Unicorn/MbedTLS
./build_deps.sh                         # MbedTLS/apple-auth arm64e, Unicorn/iOSStore arm64
./build.sh                              # ra out/stage + .deb (build.sh hiện dùng SDK iphoneos)
./uke/scripts/stage-iauth-uke.sh \
  --stage "$PWD/out/stage" --output "$PWD/out/uke-stage" \
  --pagesize 4096 --platform ipados
python3 uke/scripts/check-iauth-runtime.py --repo-only
python3 uke/scripts/check-iauth-runtime.py --stage "$PWD/out/uke-stage"
```

Với bản macOS không có app importer, thêm `--allow-missing-importer` khi chạy
`check-iauth-runtime.py` (stage script đã nhận `--no-importer`).

`stage-iauth-uke.sh` sẽ re-sign `--pagesize 4096`, gắn entitlement `no-container` cho
3 daemon, giữ entitlement selftest, copy script/plist/plist allowlist và in report
CDHash. (Nếu `build.sh` chưa có entitlement no-container, script này bù.)

Sau đó trong `repos/UniXNU-uke` (các file mới ở §5):

1. Thêm entry addon `iauth-bin/`, `lib/libiauth_tweak.dylib`, `iauth/` bằng
   `UniXNU/scripts/addon-add-dir.py` hoặc builder `scripts/build-iauth-runtime.py`.
2. Append CDHash các Mach-O mới vào `owner-trust.bundle`; giữ CDHash cũ (Wi-Fi/GPU/
   Bluetooth/AppSync).
3. Merge 4 job vào launchd cache hiện có (hoặc dùng `add-iauth-launchd-jobs.py`),
   serialize + ký detached pagesize 4096 + add CDHash cache vào owner trust.
4. Cập nhật board/kernel patch (§5), set `apple_auth_compat=false` / tắt old suite
   nếu cần; build kernel/payload theo `tools/uke.sh board ipados` rồi build/flash.
5. `tools/uke.sh check` (và check-iauth-runtime) phải pass trước khi flash; giữ backup
   boot/Data seed cũ để rollback.

**macOS 27.3 (`macos-27.3-uke`, build 26C5035r; sau iPadOS):**

- Cần build lại deps + binary với macOS SDK: thêm nhánh `macosx` cho MbedTLS,
  apple-auth (`-arch arm64e`), Unicorn/iOSStore NAC/FairPlay (`arm64` non-PAC,
  `-target arm64-apple-macos...`), link framework macOS (Foundation/Security/CoreFoundation;
  importer cần AppKit hoặc bỏ qua); ký `--pagesize 16384`; stage
  `stage-iauth-uke.sh --platform macos --pagesize 16384 --no-importer`.
- `build-iauth-uke.sh --platform macos --stage <macos-build-stage> --output ...` chỉ là
  wrapper; chưa có script build macosx deps hoàn chỉnh (cần thêm khi làm macOS).
- Thêm rule macOS cho owner-compat-inject; xác minh tên process/CSID/selector macOS;
  launchd cache macOS ký pagesize 16384 (hoặc fallback `/Library/LaunchDaemons`).
- Nếu quá nhiều khác biệt, chốt M5 iPadOS trước và để macOS dùng fallback/CLI, ghi rõ
  trạng thái trong docs.

**Artifact/release nội bộ:** lưu `out/uke-stage` + manifest SHA-256/CDHash + license
notices (GPL/MIT/BSD/Apache của iAuth/apple-auth/iOSStore/Unicorn/MbedTLS); đóng gói
thành artifact/attachment hoặc addon runtime, **không commit binary Apple/state** vào
repo nguồn.

### 4.2 Test matrix

Ghi kết quả riêng cho iPadOS 27.0.1 và macOS 27.3 (chưa pass mục nào cho đến khi chạy
trên máy thật):

| # | Test | Cách kiểm / lệnh | Pass khi |
| --- | --- | --- | --- |
| 1 | Boot + addon/mount | log boot `UKE IAUTH BIN: stage=5 status=0`; `ls /usr/libexec/idroid-*`; `ls /private/var/jb/...`; `launchctl print system/org.unixnu.iauth.*` | 4 job loaded, 3 daemon keepalive, không crashloop; bootstrap tạo dir đúng mode |
| 2 | Ports/health | `curl -s http://127.0.0.1:6969/health`, `...:19836/health`, `...:6968/v1/fairplay/status` (và `/health` nếu có); `lsof -nP -iTCP -sTCP:LISTEN` | 6969/19836/6968 chỉ loopback, daemon identity/UID root đúng; không trùng 6969 với suite cũ |
| 3 | Daemon self-test | `idroid-anisetted --test-once` (có mạng; log `TEST ... OK`); `idroid-nacd --test-once`/`--fetch-only`; `idroid-fairplayd status` | GSA/Store AMD/KBSYNC/SAP-200 OK; `AppleAccount_26A434` verify SHA-256; status fairplay đúng |
| 4 | Auth selftest | tạo `/var/jb/tmp/.run-auth-selftest`, restart anisetted (hoặc boot) → chờ 12 s+ → đọc `/var/jb/tmp/auth-selftest.log` | selftest endpoint + `AKAnisetteProvisioningController` pass, không crash |
| 5 | Hook/ABI | `grep -E 'installed [0-9]+ ObjC hooks|loaded in pid' /var/jb/tmp/auth-compat.log`; so sánh process/hook count; kiểm selector trên OS target bằng runtime probe | Các process allowlist load đúng AuthCompat; hook count không tụt bất thường; không inject ngoài allowlist |
| 6 | Apple Account + 2FA | Settings/System Settings đăng nhập Apple ID, nhận 2FA trên thiết bị khác; log daemon/auth; sign-in xong | Đăng nhập thành công, không lỗi AuthKit -43004/Anisette; không lộ PII trong log |
| 7 | iCloud | bật iCloud cơ bản (danh bạ/CalDAV/CloudKit tùy app), kiểm tra `accountsd/appleaccountd/cloudd/apsd`; fetch lần đầu khi mạng chậm | iCloud nhận tài khoản; lần đầu tải `AppleAccount_26A434` (~55 MB) cache đúng; reboot vẫn còn state |
| 8 | App Store browse/search | mở App Store, tìm app, xem chi tiết/đăng nhập store; log AuthCompat | Hiện storefront/app list; không bị treo/crash; hook store/AMS hoạt động |
| 9 | App Store free/purchased + universal IPA | cài app free, app đã mua/universal (`cryptid=0`), cài lại IPA universal bằng AppSync `unixnu-appinst` | Tải/cài/chạy được không cần Mac; `dp=0` không bị nhầm encrypted |
| 10 | FairPlay (tùy chọn) | import `.fpauth` (qua importer hoặc `fairplayd import`), `fairplayd status`, cài lại app `cryptid=1`, decrypt `fairplayd decrypt`; thử `erase` | Import/status/erase OK; app encrypted chạy sau import+cài lại; erase sạch credential |
| 11 | Sign-out/reset | sign-out Apple ID/iCloud sạch; reset state (`rm -rf /private/var/jb/var/db/idroid-auth` rồi kickstart daemon), reboot, đăng nhập lại | Không còn account/session cũ, không crash, trạng thái mới tạo lại; sign-out không lỗi UI |
| 12 | Persistence/power | reboot thường, sleep/wake, tắt/mở; kiểm tra daemon sống lại, ports, state/identity giữ nguyên | Tự phục hồi, `KeepAlive`/`ThrottleInterval` không loop; bootstrap idempotent |
| 13 | PII/log hygiene | `grep -Ei 'email|@|password|cookie|token|X-Apple-I-MD|kbsync|fpauth' /var/jb/tmp/*.log`; audit state/log rotation | Không email/mật khẩu/cookie/token/khóa; log rotate 512 KB; file mode đúng |
| 14 | macOS-specific | kiểm System Settings/App Store binary/CSID, hook count, CLI importer/fairplayd; nếu có app wrapper kiểm import; test NTP/time trước 2FA | Các mục 1–13 chạy được trên macOS hoặc ghi rõ item chưa hỗ trợ; không regression iPadOS |

Ghi chú debug nhanh:

- Xem env inject: `ps eww -p <pid>` (macOS/iOS `ps`) hoặc thêm log tạm; kiểm
  `/usr/lib/libiauth_tweak.dylib` tồn tại; `launchctl print system/org.unixnu.iauth.*`
  cho exit status/last exit code.
- `idroid-anisetted --test-once` có log stderr và `/var/jb/tmp/anisetted.log`;
  `idroid-nacd --test-once`/`--fetch-only` tải cache; `idroid-fairplayd status` không
  động vào `work/` (read-only).
- Kiểm tra state không bị commit: `git status` chỉ có `UKE-PORT.md`, `uke/`.

### 4.3 Fallback & rollback

1. **Xung đột suite cũ:** tắt `apple_auth_compat`/`ios-auth-compat=0` và dùng iauth;
   nếu iauth lỗi, bật lại suite cũ (đã biết chạy Anisette/iCloud/APNs trên iPadOS) và
   tạm bỏ iauth jobs/addon entries; không chạy hai `anisetted` cùng lúc. Nếu chỉ muốn
   dùng suite cũ cho Anisette, cần adapter endpoint cho AuthCompat (không khuyến nghị
   M5).
2. **Inject không nạp:** kiểm `vnode_lookup` path, CSID/AMFI flags, `DYLD_INSERT_LIBRARIES`
   trùng lặp (`has_insert`); thử tắt rule cũ; thử inject thẳng 2 dylib hoặc dylib gộp;
   cuối cùng mới xét launchd `EnvironmentVariables` + kiểm AMFI, hoặc patch dyld cache
   (xâm lấn, tránh nếu được).
3. **Selector/process lệch trên 24A446/26C5035r:** đọc log hook count; dùng
   `objc_getClass`/`class_getInstanceMethod` probe trên target để tìm selector thay
   thế; sửa nhỏ `AuthCompat` (ghi rõ commit fix) hoặc dùng fallback Configurator/MZBuy
   (nếu path này còn hỗ trợ) cho App Store; giữ app universal/không mã hóa làm đường
   cơ bản.
4. **AppleAccount CDN lỗi/pin đổi:** pre-seed cache `AppleAccount_26A434` đã verify;
   kiểm DNS/mạng/time; nếu cần bump thì sửa đồng bộ URL + SHA + `PinnedRestore` +
   shims/symbols như §2.4, test cả iPadOS/macOS.
5. **Launchd cache/signature khó:** kiểm pagesize/owner trust/detached sig; macOS có
   thể dùng `/Library/LaunchDaemons`; iPadOS ưu tiên cache chuẩn, fallback bindfs/
   launchd daemons nếu cần nhưng phải test kỹ.
6. **macOS quá khác:** ship M5 iPadOS trước; macOS dùng CLI fairplayd/AppKit wrapper
   sau, ghi rõ trong FEATURE-MATRIX/BACKLOG; không chặn M5 gate iPadOS.

### 4.4 Tiêu chí nghiệm thu M5

- [ ] Boot sạch trên iPadOS 27.0.1: 3 daemon root ổn định, 4 owner job loaded, không
  crashloop, bootstrap idempotent qua reboot/sleep.
- [ ] `idroid-anisetted --test-once`, `nacd --test-once`/`--fetch-only`,
  `fairplayd status` và `auth-selftest` pass; hook count đúng; không PII.
- [ ] Đăng nhập Apple Account + 2FA, iCloud nhận tài khoản, App Store tìm/mua/cài
  app universal, cài IPA universal qua AppSync, sign-out sạch.
- [ ] Không regression Wi-Fi/Bluetooth/GPU/AppSync/owner trust; `tools/uke.sh check`
  và check-iauth-runtime pass.
- [ ] FairPlay import/erase test tùy chọn; macOS test ghi kết quả riêng (có thể để
  M5 follow-up nếu chưa đủ thời gian, nhưng phải ghi rõ trạng thái).
- [ ] Không commit Apple binary/state/identity/IPSW/`.fpauth`; giữ license notices.

---

## 5. File cần thêm/sửa (đề xuất bàn giao)

### 5.1 Repo `repos/UniXNU-uke` (device repo — thay đổi chính của M5)

| File | Loại | Nội dung |
| --- | --- | --- |
| `boards/ipados/board.toml`, `boards/macos/board.toml` | sửa | Trong `[payload.runtime]`: tắt `apple_auth_compat = false` (nếu builder đọc) hoặc bảo đảm builder thủ công không stage suite cũ; thêm field `iauth_runtime = true`, `iauth_stage`/pin nếu cần. iPadOS thêm kernel arg `ios-auth-compat=0` (tắt injection suite cũ) khi đã có rule iauth; giữ launchd env/appsync hiện có. macOS thêm rule/flag riêng khi port. |
| `patches/xnu-12377/uke-iauth-runtime.patch` | mới | Mount `/private/var/ngpu/iauth-bin` → `/usr/libexec` (MNT_UNION, probe `launchd_cache_loader`, own `idroid-anisetted`, log `UKE IAUTH BIN`). |
| `patches/xnu-12377/uke-iauth-inject.patch` (hoặc sửa core `owner-compat-inject.patch`) | mới/sửa | Rule `iauth-compat=1` inject `/usr/lib/libiauth_tweak.dylib`; `kIauthNames` + `kIauthCsids`; AMFI flags `0xbf`; nhánh macOS; có thể thêm boot arg tắt. |
| `patches/xnu-12377/series` | sửa | Thêm `uke-iauth-runtime.patch`, `uke-iauth-inject.patch` đúng thứ tự sau các patch mount/owner-compat-inject hiện có. |
| `scripts/build-iauth-runtime.py` | mới | Stage output của `stage-iauth-uke.sh`; thêm `iauth-bin/`, `lib/libiauth_tweak.dylib`, `iauth/` vào addon hiện có (dùng `addon-add-dir.py`); append CDHash vào `owner-trust.bundle`; merge 4 job vào launchd cache và ký detached pagesize 4096/16384, thêm CDHash cache; xuất `report.json` SHA/CDHash, giữ entry cũ. |
| `scripts/add-iauth-launchd-jobs.py` (hoặc gộp vào builder) | mới | Bản device-repo của `uke/scripts/add-iauth-launchd-jobs.py`; validate label prefix/paths/ports. |
| `scripts/build-icon-service-cache.py`, `scripts/build-bluetooth-runtime.py` | sửa (nếu cần) | Cho phép truyền thêm job iauth/preserve addon entry iauth khi build cache hiện có; không xoá job Wi-Fi/icon/Bluetooth. |
| `scripts/build-appsync-runtime.py`, `scripts/package-uke-native-metal.py`, `scripts/package-uke-upstream-runtime.py` | sửa | Preserve `iauth-bin/`, `lib/libiauth_tweak.dylib`, `iauth/` entries và CDHash trust khi repack; tránh làm mất khi rebuild addon. |
| `scripts/check-iauth-runtime.py` | mới | Mở rộng check host: plist/label/port, addon entry, Mach-O arch, CDHash/trust presence, launchd cache sig/parse, cấm Apple binary/state; chạy trong CI và trước flash. |
| `scripts/use-board.sh`, `tools/uke.sh` | sửa nhỏ (tùy chọn) | Thêm check/help cho iauth; `tools/uke.sh check` gọi `check-iauth-runtime.py` khi có stage/addon. |
| `.github/workflows/build-iauth.yml` | mới (khuyến nghị) | macOS runner: `fetch_deps.sh`, `build_deps.sh`, `build.sh`, `stage-iauth-uke.sh`, upload artifact + report/CDHash + license notices; Linux CI chạy `check-iauth-runtime.py` tĩnh. |
| `docs/allinone/PLAN.md`, `FEATURE-MATRIX.md`, `BACKLOG.md` | sửa | Đánh dấu B14–B17/M5 theo trạng thái thực (chưa pass/chưa test khác với đã xong); ghi rõ iPadOS vs macOS; link UKE-PORT/tài liệu test khi có. |
| `docs/UKE-IAUTH.md` (tùy chọn) | mới | Hướng dẫn vận hành: reset state, import FairPlay, log locations, rollback old suite. |

### 5.2 Repo `repos/UniXNU` (core — tham chiếu, không sửa trong task này)

Các thay đổi dưới đây nên làm ở fork core hoặc để patch thiết bị UKE thay thế; nếu
patch thiết bị dựa vào core patch, lead cần đồng bộ thứ tự `series`:

- `profiles/os/macos-27.3-26C5035r/patches/xnu-12377/owner-compat-inject.patch`:
  thêm nhánh/rule iauth cho macOS (hiện chỉ Music/identityservicesd/rapportd) cùng
  `kIauthNames`/`kIauthCsids`; hoặc cung cấp hook để device patch chèn rule.
- `profiles/os/ipados-27.0.1-24A446/patches/xnu-12377/ios-auth-compat-addon-mount.patch`:
  giữ mount `/private/var/ngpu/lib`→`/usr/lib`; nếu tắt suite cũ, lưu ý probe
  `/usr/libexec/unixnu-anisetted` có thể vắng (chấp nhận log lookup miss) và không
  chiếm path `iauth-bin`.
- `scripts/unixnu/runtime.py`, `scripts/build-boot-runtime.py`: hiện
  `want_apple_auth = spec.get('apple_auth_compat', target != 'macos27')` và chỉ build
  khi `target != 'macos27'`; nếu UKE chuyển sang dùng stock runtime builder, hỗ trợ
  `apple_auth_compat=false`, thêm `iauth_runtime`/hook artifact (và cho phép macOS
  nếu cần). Nếu vẫn dùng pipeline thủ công của UKE thì chỉ cần giữ core patch tương
  thích.
- `scripts/apple-auth-compat/*`: giữ nguyên làm fallback; không cần xóa.

### 5.3 Repo `RuriMeiko/iauth` (commit này)

Commit này chỉ thêm tài liệu/snippet, không sửa `src/`:

- `UKE-PORT.md` (tài liệu này).
- `uke/launchd/org.unixnu.iauth.{bootstrap,anisetted,nacd,fairplayd}.plist`.
- `uke/scripts/iauth-jb-bootstrap.sh`, `iauth-launch-daemon.sh`.
- `uke/scripts/stage-iauth-uke.sh`, `build-iauth-uke.sh`.
- `uke/scripts/add-iauth-launchd-jobs.py`, `check-iauth-runtime.py`.
- `uke/AuthCompat.plist` (allowlist đề xuất), `uke/entitlements/iauth-no-container.entitlements`.
- `uke/patches/owner-compat-inject-iauth.md`.
- `uke/README.md`.

Việc nguồn iAuth có thể làm ở commit sau (chỉ khi test thực tế yêu cầu, ghi rõ diff):
- thêm `--pagesize`/entitlement `no-container` trực tiếp vào `build.sh` (hiện staging
  script bù, nên không bắt buộc M5);
- script build macOS SDK/biên dịch importer AppKit, hoặc adapter tên process macOS
  cho AuthCompat (`Preferences`/`AppStore`/`System Settings`);
- nếu bump AppleAccount 26C5035r: cập nhật pin/SHA/PinnedRestore + shims trong source
  và test lại.

### 5.4 Không đụng trong task này

- Không sửa `repos/UniXNU-uke-macOS`, `repos/iDroid`, `repos/UniXNU` hay `src/` iAuth;
  không commit IPSW/firmware/Data seed/chip id/`local.toml`/state/.fpauth/Apple binary.
- Các file trong `uke/` là snippet tham chiếu; khi đưa vào device repo phải chạy
  build/check thật trên macOS + thiết bị trước khi đánh dấu M5 pass.
