# iAuth for UniXNU iPadOS

`./uke/build-uke.sh` (macOS with Xcode) writes `out/uke`, which `scripts/build-iauth-runtime.py` in
`RuriMeiko/UniXNU-uke` adds to the tablet's addon. Design, limits and test list: that repository's
`docs/allinone/IAUTH-PORT.md`.

`UKE_STOREFRONT` sets the store shown while signed out (default Viet Nam). `UKE_PAGESIZE` sets the
signing page size (default 4096).
