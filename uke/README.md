# `uke/` — snippet tích hợp iAuth vào UniXNU-uke (M5)

Thư mục này là **vật liệu đề xuất** đi kèm [`../UKE-PORT.md`](../UKE-PORT.md), không
phải package hoàn chỉnh và chưa được build trên thiết bị (repo iauth không chứa
Xcode/macOS SDK). Không sửa `src/` của iAuth cho M5; các binary vẫn build bằng
`./build.sh` (hoặc bản macOS SDK riêng).

| File | Mục đích |
| --- | --- |
| `launchd/org.unixnu.iauth.*.plist` | 4 owner job: bootstrap tạo `/private/var/jb`, 3 daemon (6969/19836/6968) chờ bootstrap rồi exec `/usr/libexec/idroid-*` |
| `scripts/iauth-jb-bootstrap.sh` | Tạo cây `/private/var/jb` trên Data, mode `1777` cho `tmp`, `0700` cho FairPlay, symlink binary/dylib/plist/app; idempotent |
| `scripts/iauth-launch-daemon.sh` | Wrapper chờ `/private/var/jb/tmp/.iauth-ready` rồi `exec` daemon để giữ `getprogname()` |
| `scripts/stage-iauth-uke.sh` | Chạy trên macOS: re-sign `--pagesize`, gắn entitlement `no-container` cho daemon, stage addon-ready (`lib/`, `iauth-bin/`, `iauth/`) |
| `scripts/build-iauth-uke.sh` | Gọi `./build.sh` cho iPadOS hoặc stage bản macOS SDK đã build riêng |
| `scripts/add-iauth-launchd-jobs.py` | Merge 4 plist vào launchd cache plist hiện có (chưa ký; bước ký/trộn owner trust thuộc UKE builder) |
| `scripts/check-iauth-runtime.py` | Check host: lint plist, label/port/path, Mach-O arch (arm64e/arm64), cấm bundle AppleAccount/`.fpauth`; hỗ trợ `--stage` và `--addon` |
| `patches/owner-compat-inject-iauth.md` | Đề xuất mount `iauth-bin`, allowlist/CSID inject `TweakInject`, fallback library validation, lưu ý launchd cache |
| `AuthCompat.plist` | Allowlist đề xuất (thêm `Setup` so với bản gốc) cho iPadOS |
| `entitlements/iauth-no-container.entitlements` | `com.apple.private.security.no-container` cho 3 daemon root |

## Quy ước layout trên Data

Addon `gpuaddon.bin` thêm các prefix:

```text
iauth-bin/  -> /private/var/ngpu/iauth-bin  (mount lên /usr/libexec)
lib/        -> /private/var/ngpu/lib        (mount lên /usr/lib; file libiauth_tweak.dylib)
iauth/      -> /private/var/ngpu/iauth      (lib/, app/, scripts/, daemons/)
```

Bootstrap tạo:

```text
/private/var/jb/
├── Applications/AppleAuthImporter.app -> /private/var/ngpu/iauth/app/...
├── usr/lib/TweakInject.dylib          -> /private/var/ngpu/iauth/lib/TweakInject.dylib
├── usr/lib/TweakInject/
│   ├── AuthCompat.dylib               -> /private/var/ngpu/iauth/lib/AuthCompat.dylib
│   └── AuthCompat.plist               -> /private/var/ngpu/iauth/lib/AuthCompat.plist
├── usr/libexec/idroid-{anisetted,nacd,fairplayd,auth-selftest} -> /usr/libexec/...
├── var/db/idroid-auth/                (0755; FairPlay/credentials/work 0700)
└── tmp/                               (1777; log file daemon tự tạo)
```

## Chạy nhanh (trên macOS có Xcode; chưa chạy thật)

```sh
# từ repo iauth
./uke/scripts/build-iauth-uke.sh --platform ipados --output "$PWD/out/uke-stage"
python3 uke/scripts/check-iauth-runtime.py --repo-only
python3 uke/scripts/check-iauth-runtime.py --stage "$PWD/out/uke-stage"

# ví dụ merge job vào launchd cache rồi để UKE builder ký/trộn trust
python3 uke/scripts/add-iauth-launchd-jobs.py \
  --cache /tmp/launchd.plist --daemons uke/launchd --output /tmp/launchd-iauth.plist
```

Sau đó trong `repos/UniXNU-uke`: thêm các entry `iauth-bin/`, `lib/libiauth_tweak.dylib`,
`iauth/...` vào `gpuaddon.bin` (dùng `UniXNU/scripts/addon-add-dir.py`), append CDHash
các Mach-O vào `owner-trust.bundle`, merge + ký lại `/System/Library/xpc/launchd.plist`
đúng pagesize và thêm CDHash cache vào owner trust. Xem chi tiết và test matrix trong
`../UKE-PORT.md`.

Cảnh báo: `stage-iauth-uke.sh` gọi `codesign`/`lipo`/`plutil`; trên Linux chỉ chạy
được `check-iauth-runtime.py --repo-only` và unit test merge plist.
