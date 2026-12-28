# Đề xuất patch XNU cho UKE: mount `iauth-bin`, inject `TweakInject`, allowlist CSID

Đây là **snippet/đề xuất**, chưa build thử trên XNU (môi trường hiện tại không có macOS/Xcode).
Chỉ sửa các file trong `repos/UniXNU-uke/patches/xnu-12377/` hoặc (nếu chọn sửa core fork)
`repos/UniXNU/profiles/os/{ipados-27.0.1-24A446,macos-27.3-26C5035r}/patches/xnu-12377/`.
Không cần sửa `src/` của iAuth cho hướng này.

## 1. Mount `iauth-bin` lên `/usr/libexec` (patch thiết bị UKE)

Thêm một patch mới `patches/xnu-12377/uke-iauth-runtime.patch` và đưa vào
`patches/xnu-12377/series` **sau** các patch mount `/usr/libexec` hiện có
(`uke-wifi-launchd-cache.patch`, core `ios-auth-compat-addon-mount.patch`).

Nội dung chính (đặt cùng chỗ với mount `wifi-bin`, ví dụ sau khi mount wifi-bin):

```c
/* iAuth daemons: xpcproxy only launches jobs whose program lives under a
 * system path, so expose the addon's iauth-bin over /usr/libexec.  MNT_UNION
 * keeps launchd_cache_loader and the other addon layers visible. */
static const char iauth_bin_source[] = "/private/var/ngpu/iauth-bin";
static const char iauth_bin_point[] = "/usr/libexec";
static volatile int iauth_bin_stage, iauth_bin_status;
native_gpu_addon_mount(p, scratch, 0xd00, iauth_bin_source, sizeof(iauth_bin_source),
    iauth_bin_point, sizeof(iauth_bin_point), "/usr/libexec/launchd_cache_loader",
    "/usr/libexec/idroid-anisetted", &iauth_bin_stage, &iauth_bin_status);
printf("UKE IAUTH BIN: stage=%d status=%d\n", iauth_bin_stage, iauth_bin_status);
```

- `visible` phải là file chắc chắn có trong lower layer (`launchd_cache_loader`).
- `own` là file của layer mới (`idroid-anisetted`).
- Kiểm tra log boot có `UKE IAUTH BIN: stage=5 status=0`.
- `/private/var/ngpu/lib` → `/usr/lib` đã có sẵn trong core
  (`ios-auth-compat-addon-mount.patch` cho iPadOS, `macos-addon-sbin.patch` cho macOS);
  vì vậy addon chỉ cần có `lib/libiauth_tweak.dylib` là kernel nhìn thấy
  `/usr/lib/libiauth_tweak.dylib`.
- Không dùng chung `/private/var/ngpu/bin` với suite UniXNU cũ trừ khi đã tắt hẳn
  `apple_auth_compat`; dùng prefix riêng `iauth-bin/` để tránh ghi đè và dễ chẩn đoán.

## 2. Inject `TweakInject` bằng `owner-compat-inject`

### Vì sao dùng kernel owner-compat-inject

`owner-compat-inject.patch` đã được chứng minh trên UniXNU: nó thêm
`DYLD_INSERT_LIBRARIES=/usr/lib/<dylib>` vào `ip_strings`, kiểm tra file tồn tại
bằng `vnode_lookup`, và cấp AMFI flags `0xbf` cho platform binary có CSID nằm trong
allowlist. Cách này ít xâm lấn hơn patching dyld shared cache và không cần thêm
EnvironmentVariables vào launchd plist của từng binary Apple.

Thêm một boot arg/o nhánh `iauth-compat` (mặc định bật, `iauth-compat=0` để tắt) và
inject `/usr/lib/libiauth_tweak.dylib`. `TweakInject.dylib` sẽ tự đọc
`/var/jb/usr/lib/TweakInject/AuthCompat.plist` và `dlopen`
`/var/jb/usr/lib/TweakInject/AuthCompat.dylib` cho các process khớp filter
(giống thiết kế iDroid gốc). Bootstrap UKE tạo các symlink này trên Data.

### 2.1 Allowlist tên process (basename)

Hợp nhất các tên mà `TweakInject.dylib` và `AuthCompat.dylib` cần:

```c
static const char *const kIauthNames[] = {
    /* AuthKit / Apple Account / iCloud / activation / keychain / CDP */
    "akd", "accountsd", "appleaccountd", "cdpd", "mobileactivationd",
    "cloudd", "apsd", "ind", "identityservicesd", "familycircled",
    /* Apple ID UI / Setup */
    "Preferences", "Setup", "PurpleBuddy",
    /* App Store / AMS / Storefront / FairPlay guard */
    "AppStore", "appstored", "amsaccountsd", "itunesstored",
    "amsengagementd", "storekitd", "jetpackassetd", "MobileStore",
    /* apps that need FairPlay guard / storefront */
    "Weather", "weatherd", "WeatherWidget", "Stocks", "Music",
    /* installation verification */
    "installd",
    /* giữ các daemon iCloud/APNs cũ của suite UniXNU nếu vẫn muốn inject */
    "bird", "cloudphotod", "photolibraryd", "dataaccessd", "calaccessd",
    "com.apple.sbd", "ProtectedCloudKeySyncing",
};
```

Trên iPadOS, `owner-compat-inject.patch` hiện có `kIosAuthNames` (16 tên) và inject
`libunixnu_ios_auth_compat.dylib`. Có 2 cách:

1. **Khuyến nghị cho M5:** thêm một rule iauth riêng (vòng lặp sau rule cũ, dùng
   `want_insert == NULL`) và đặt `ios-auth-compat=0` trong kernel args của UKE
   iPadOS (hoặc xóa rule cũ khỏi patch) để không inject hai dylib chồng nhau.
2. Giữ suite cũ làm fallback (`apple_auth_compat=true`) và chỉ thêm iauth rule cho
   daemon/process mà suite cũ không inject; nhưng `unixnu-anisetted` cũ và iauth
   `idroid-anisetted` sẽ tranh cổng `6969` nên phải tắt một bên.

Trên macOS (`#if XNU_TARGET_OS_OSX`), patch hiện chỉ có rule path chính xác cho
Music/identityservicesd/rapportd. Thêm vòng lặp basename tương tự cho `kIauthNames`
sau `kCompatRules`; tên executable macOS cần xác minh trên 26C5035r
(xem bảng dưới), không giả định giống iOS.

Code khung cho nhánh `extract_strings` (dùng chung sau khi đã tính `want_insert` của
rule cũ, trên cả hai nhánh OS):

```c
static const char kIauthArg[] __attribute__((section("__DATA_CONST,__const"))) =
    "iauth-compat";
static const char kIauthInsert[] __attribute__((section("__DATA_CONST,__const"))) =
    "DYLD_INSERT_LIBRARIES=/usr/lib/libiauth_tweak.dylib";
static int iauth_enabled = -1;

if (want_insert == NULL) {
    const char *base = strrchr(exec_path, '/');
    base = base != NULL ? base + 1 : exec_path;
    for (size_t i = 0; i < sizeof(kIauthNames) / sizeof(kIauthNames[0]); i++) {
        if (strcmp(base, kIauthNames[i]) != 0)
            continue;
        int enabled = __atomic_load_n(&iauth_enabled, __ATOMIC_RELAXED);
        if (enabled < 0) {
            int v = 1;
            PE_parse_boot_argn(kIauthArg, &v, sizeof(v));
            enabled = (v != 0) ? 1 : 0;
            __atomic_store_n(&iauth_enabled, enabled, __ATOMIC_RELAXED);
        }
        if (enabled != 0)
            want_insert = kIauthInsert;
        break;
    }
}
```

Sau đó dùng nguyên đoạn `vnode_lookup` + `exec_add_user_string` + cập nhật
`ip_argspace/ip_envc` đã có trong patch. Không ghi đè nếu process đã có
`DYLD_INSERT_LIBRARIES` (logic `has_insert` hiện tại đã làm việc này).

### 2.2 CSID cho AMFI `__mac_syscall('AMFI', 90)` flags `0xbf`

Trong `security/mac_base.c`, thêm `kIauthCsids` và rule `iauth-compat` tương tự
`kIosAuthCsids`, trên cả nhánh macOS/iOS. **Bắt buộc xác minh CSID thật trên binary
của đúng OS build** trước khi coi là pass; bảng dưới là giá trị dự kiến/đã biết từ
iOS, các ô `verify` phải lấy bằng lệnh ở §2.3:

| Executable | CSID dự kiến | Ghi chú |
|---|---|---|
| `akd` | `com.apple.akd` | có trong core patch |
| `accountsd` | `com.apple.accountsd` | có trong core patch |
| `appleaccountd` | `com.apple.appleaccountd` | có trong core patch |
| `cdpd` | `com.apple.cdpd` | có trong core patch |
| `Preferences` | `com.apple.Preferences` | iPadOS; macOS kiểm tra `System Settings` |
| `ind` | `com.apple.ind` | có trong core patch |
| `familycircled` | `com.apple.familycircled` | có trong core patch |
| `cloudd` | `com.apple.cloudd` | có trong core patch |
| `apsd` | `com.apple.apsd` | có trong core patch |
| `identityservicesd` | `com.apple.identityservicesd` | core macOS dùng CSID này |
| `mobileactivationd` | `com.apple.mobileactivationd` | **verify** |
| `installd` | `com.apple.mobile.installd` | **verify** |
| `AppStore` | `com.apple.AppStore` | **verify** |
| `appstored` | `com.apple.appstored` | **verify** |
| `amsaccountsd` | `com.apple.amsaccountsd` | **verify** |
| `itunesstored` | `com.apple.itunesstored` | **verify** |
| `amsengagementd` | `com.apple.amsengagementd` | **verify** |
| `storekitd` | `com.apple.storekitd` | **verify** |
| `jetpackassetd` | `com.apple.jetpackassetd` | **verify** |
| `MobileStore` | `com.apple.MobileStore` | **verify** |
| `Weather` | `com.apple.weather` | **verify** |
| `weatherd` | `com.apple.weatherd` | **verify** |
| `WeatherWidget` | `com.apple.weather.widget` | **verify** extension bundle |
| `Stocks` | `com.apple.stocks` | **verify** |
| `Music` | `com.apple.Music` | core macOS dùng CSID này |
| `Setup` / `PurpleBuddy` | `com.apple.purplebuddy` / **verify** | **verify** |
| `bird`, `cloudphotod`, `photolibraryd`, `dataaccessd`, `calaccessd`, `ProtectedCloudKeySyncing` | `com.apple.<tên>` | **verify**, chỉ cần nếu inject |
| macOS `System Settings` | `com.apple.systempreferences` | **verify**, tên process khác `Preferences` |
| macOS `App Store` | `com.apple.AppStore` | **verify**, tên process có thể là `App Store` |

Nếu một process không khớp CSID, kernel vẫn thêm `DYLD_INSERT_LIBRARIES` nhưng AMFI
có thể không cấp flags `0xbf`; hãy kiểm tra bằng `ps eww`/log hook trước khi kết luận
inject thất bại.

### 2.3 Lệnh lấy CSID/executable thật (chạy trên macOS hoặc thiết bị)

```sh
# trên máy đã mount root iPadOS/macOS (hoặc qua shell trên thiết bị)
for p in \
  /usr/libexec/akd /usr/libexec/accountsd /usr/libexec/appleaccountd \
  /usr/libexec/cdpd /usr/libexec/mobileactivationd /usr/libexec/installd \
  /usr/libexec/appstored /usr/libexec/amsaccountsd /usr/libexec/itunesstored \
  /usr/libexec/amsengagementd /usr/libexec/storekitd /usr/libexec/jetpackassetd \
  /usr/libexec/weatherd /usr/libexec/apsd /usr/libexec/cloudd /usr/libexec/bird \
  /usr/libexec/dataaccessd /usr/libexec/calaccessd /usr/libexec/identityservicesd \
  /System/Library/CoreServices/SpringBoard.app/Preferences.app/Preferences; do
  [ -e "$p" ] || continue
  printf '%-26s ' "${p##*/}"
  codesign -d --identifier "$p" 2>/dev/null | sed -n 's/^Identifier=//p'
done
# macOS: tìm đúng binary của System Settings / App Store
for a in "/System/Applications/System Settings.app" "/System/Applications/App Store.app"; do
  [ -d "$a" ] && /usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$a/Contents/Info.plist"
done
```

Các process cần inject được xác định bởi `kIauthNames`; nếu CSID khác bảng trên,
cập nhật cả `kIauthNames` (basename) và `kIauthCsids` (CSID) rồi rebuild XNU.

## 3. Fallback nếu `dlopen(AuthCompat.dylib)` bị library validation chặn

Thiết kế iDroid inject `TweakInject.dylib` rồi để loader `dlopen`
`AuthCompat.dylib`. Trên UniXNU, AMFI flags `0xbf` được cấp cho process khi exec;
nếu `dlopen` sau đó bị library validation từ chối, có hai fallback:

1. **Inject thẳng 2 dylib** trong một `DYLD_INSERT_LIBRARIES` (colon-separated):
   thêm `AuthCompat.dylib` vào addon `lib/libiauth_compat.dylib`, sửa
   `kIauthInsert` thành
   `DYLD_INSERT_LIBRARIES=/usr/lib/libiauth_tweak.dylib:/usr/lib/libiauth_compat.dylib`
   và **không** đặt `AuthCompat.plist` vào `/var/jb/usr/lib/TweakInject` để
   `TweakInject` không dlopen lần hai (hoặc thêm kiểm tra `dlopen(..., RTLD_NOLOAD)`
   vào loader).
2. **Build một dylib gộp** từ `src/tweak_inject.mm` + `src/auth_compat.mm` (cần
   kiểm tra trùng symbol), rồi chỉ inject một file `/usr/lib/libiauth_tweak.dylib`.

Cả hai cách đều phải đưa CDHash các dylib vào owner trust và kiểm tra `installed N
ObjC hooks` trong log từng process.

## 4. Lưu ý launchd cache / owner trust

- Job labels **phải** bắt đầu `org.unixnu.` vì `merge_launchd_cache()` của UniXNU
  dùng prefix này; các plist đề xuất trong `../launchd/` đã theo quy ước
  `org.unixnu.iauth.*`.
- Cache `/System/Library/xpc/launchd.plist` phải được serialize binary và ký
  detached đúng `--pagesize` của target (iPadOS 27.0.1: 4096; macOS 27.3: 16384),
  rồi thêm CDHash vào owner trust. Không tự viết parser/serializer riêng nếu có thể
  tái dùng `scripts/build-icon-service-cache.py` / `build-bluetooth-runtime.py` của UKE.
- Sau khi thêm job, `vnode_lookup` cho từng `ProgramArguments[0]` phải thấy
  `/usr/libexec/idroid-anisetted` (qua mount `iauth-bin`) và `/bin/sh` (system).
- Nếu iPadOS cache không nhận, giữ fallback mount `/private/var/ngpu/iauth/daemons`
  vào `/System/Library/LaunchDaemons` (chưa khuyến nghị cho M5 vì UniXNU đã có cơ chế
  cache chuẩn).
