# Goodix 27c6:5395 on Linux — Adventure Log

Goal: get the fingerprint sensor in the Dell XPS 15 7590 working on Linux.

## Latest (2026-07-23): matching quality FIXED + hardware-validated
Symptom: enroll/verify could not tell same finger from different finger (false
accepts). Root cause: the SIGFM matcher did CLAHE + 3× upscale → ~1000 SIFT
keypoints landing on sensor NOISE and low-frequency pressure/shading blobs, then
scored an unbounded angle-consistency pair count (0 → millions). Genuine and
impostor score distributions fully overlapped (d-prime 0.23); threshold 12 was
meaningless.

Fix (in the submodule; measured offline against 24 real captures of 3 fingers,
then validated live):
- `libfprint/sigfm/sigfm.cpp` `sigfm_extract`: replaced CLAHE+upscale with ridge
  enhancement — local normalisation (subtract local mean / ÷ local std, σ=8) to
  kill shading blobs, then a Difference-of-Gaussians band-pass (lp σ=1, hp σ=5)
  to isolate crisp ridges. ~150 clean keypoints. (Env overrides GX_SIGFM_*.)
- `sigfm_match_score`: replaced the angle count with a RANSAC partial-affine
  inlier count (`estimateAffinePartial2D`, reproj 3.0) over Lowe-ratio(0.75)
  matches — bounded, geometry-verified.
- `goodix53x5.c`: `bz3_threshold` 12 → 5.
Outcome: impostor comparisons cap at 3 inliers, genuine reach 15–50; d-prime 1.9,
verify-sim FAR 0% / FRR ~12%. HARDWARE (`./validate_match.sh`): enrolled finger A
(12 stages), same-finger verify 14/5 → MATCH, different-finger 0–2/5 → NO MATCH.

Dev tooling added at repo root: `collect_caps.sh` (one GX_DUMP frame per touch
into caps/<label>_NN.pgm) and `validate_match.sh` (enroll→verify same/different).
Offline analysis harnesses (sigfm_matrix / sigfm_tune, OpenCV) live in scratch.

### fprintd/PAM integration — ATTEMPTED, CHECKPOINTED 2026-07-23
Wired this fork into the system fprintd via a systemd drop-in that prepends our
staged lib to LD_LIBRARY_PATH (our 1.94.5 shares the SONAME with stock
1.94.3+tod1). Scripts at repo root: `install_fprintd.sh` (stages the .so in
/usr/local/lib/goodix-fprint — NOT /home, because the unit has ProtectHome=true —
and writes the drop-in) and `uninstall_fprintd.sh` (revert). `setup_pam_test.sh`
creates a throwaway 'fptest' PAM service for zero-risk pamtester testing.

WHAT WORKS through the system daemon: fprintd loads our libfprint 1.94.5, detects
27c6:5395, `fprintd-enroll` completes cleanly, and the daemon computes
`verify-match` CORRECTLY on the enrolled finger every time (journal:
`report_verify_status: result verify-match`). So the matcher + transport + crypto
are all good end-to-end under fprintd.

WHAT BLOCKS hands-off login (3 driver-robustness bugs, NOT matching bugs):
  1. Teardown wedge: on verify cancel/timeout the finger-wait transfer dies with
     "device was disconnected" and `scan_complete` reports a session error after
     the action already finished -> CRITICAL `current_action != NONE` assertion,
     and the device firmware WEDGES (ping times out on next activate). Recover
     with `usbreset 27c6:5395` (works without sudo via the uaccess ACL on the
     /dev/bus/usb node). Likely fix: in scan_complete/finger_off completion,
     swallow cancellation/disconnect errors when already deactivating; make
     dev_deactivate cancel in-flight transfers cleanly.
  2. Flaky FDT finger-detect under fprintd's rapid activate/verify cycling
     (sometimes fires on a residual/early touch, sometimes misses a deliberate
     one). Standalone img-capture/enroll finger-detect is reliable.
  3. Verify completes so fast (~1s) that pam_fprintd misses the result signal and
     waits out its ~30s timeout despite the daemon logging verify-match.

None of these were pursued (checkpoint decision). To revert the daemon to the
distro libfprint: `sudo ./uninstall_fprintd.sh` (+ `sudo rm /etc/pam.d/fptest`).
Fingerprint is NOT in login/sudo PAM, so normal login is unaffected either way.

Next frontier: fix the 3 robustness bugs above (start with #1, the teardown), then
retry pamtester -> wire into /etc/pam.d/sudo (password fallback) -> login/PAM.

## Device facts (confirmed on this machine)
- USB ID: `27c6:5395` — Shenzhen Goodix, "Goodix Fingerprint Device", serial HTK32
- Sysfs path: `/sys/bus/usb/devices/1-7`, USB 2.0 full-speed (12 Mbps)
- Presents as CDC (subclass 0xff = proprietary). **No kernel driver binds** either
  interface, so the bulk endpoints are free for userspace — no unbinding needed.
- Endpoints: `0x03` bulk OUT (commands), `0x81` bulk IN (data), `0x82` interrupt IN (events)
- Chip family: 53x5 / GF5288. It is an **image sensor** (108×88), the easy case for
  libfprint (built-in minutiae matcher; we only supply frames).

## Key finding
The libfprint "unsupported devices" wiki is **stale**. The community project
`goodix-fp-linux-dev/goodix-fp-dump` has already reverse-engineered this exact sensor:
`run_5395.py` drives the full protocol (ping → firmware check → chip enable → OTP
calibration → all-zero PSK white-box → GTLS encrypted channel → calibrate → capture).
They also maintain a libfprint fork with a real driver.

Firmware `GF5288_HTSEC_APP_10011/10020.bin` (matches the driver's VALID_FIRMWARE
regex) is bundled in the `firmware/53x5/` submodule, so a re-flash is possible if needed.

## Environment set up (done, no sudo needed)
- `reference-goodix-fp-dump/` — cloned reference codebase + firmware submodule
- `reference-goodix-fp-dump/.venv/` — Python 3.10 venv with all requirements installed
- `70-goodix-5395.rules` — udev rule granting plugdev/uaccess to the sensor

## Plan
1. [DONE ✔] Ran `run_5395.py`, captured `raw_finger.pgm` + `clear.pgm` (108×88, 12-bit).
   Full protocol verified on THIS unit: firmware GF5288_HTSEC_APP_10020, chip 0x220ca1,
   valid OTP, GTLS channel established, real finger image (mean 2155→2487 vs blank).
2. [BLOCKED SCOPE] Build a libfprint driver. **No 5395 driver exists in the fork** — only
   goodixtls511 (sibling 51x0 sensor) is ported. Must write goodix53x5.c ourselves.
3. Point fprintd at it → `fprintd-enroll` / PAM login (that stack already installed).

## The real scope (discovered by comparing Python ↔ C)
The 5395 uses a DIFFERENT on-wire framing than the 511:
- **511 = "wrapped"**: two-layer (outer GoodixPack{flags,len} + inner GoodixProtocol{cmd,len}).
  This is what the C infra (goodix_proto.c / goodix.c / goodixtls.c) implements.
- **5395 = "wrapless"**: single flat layer. `command_byte = category<<4 | command<<1`,
  `len = payloadlen+1` (LE16), payload, `checksum = (0xAA - sum) & 0xFF`. Continuation
  chunks prefix `command_byte|1`. (See wrapless.py:162 `_send_message_to_device`.)
So the C goodixtls transport is NOT wire-compatible with 5395. Porting requires:
  a) a wrapless transport layer in C (framing + chunking + checksum)
  b) GTLS handshake in C keyed to that transport (PSK white-box, AES/HMAC) — partly
     adaptable from goodixtls.c
  c) goodix53x5.c device driver: OTP calibration, FDT finger-detect, config upload,
     image capture — a direct translation of driver_53x5.py (~400 lines dense logic)
  d) SIGFM image matcher (exists on the fork's `sigfm` branch; needs merging)
Well-defined but multi-session: we have a complete working Python reference for every step.

## Port progress (components, in build order)
1. [DONE ✔ tested] Wrapless framing — `goodix_wrapless.c/.h` + `test_wrapless.c`.
   Byte-identical to wrapless.py against 4 golden vectors; decode round-trips & rejects
   bad checksums. Compile/run: `gcc test_wrapless.c goodix_wrapless.c -o t && ./t`.
2. [DONE ✔ tested] USB chunking transport — `goodix_wl_transport.c/.h` +
   `test_transport.c`. `goodix_wl_split_chunks` (frame → 0x40 packets, continuation
   byte command_byte|1, zero-padded) is byte-identical to the Python send path;
   `GoodixWlReasm` streaming reassembler recovers frames from packets, validates
   continuation bytes, rejects bad ones. Golden vectors from `gen_chunk_vectors.py`
   (1/2/4-chunk frames + boundary cases). NOTE: reassembler waits for the full
   message_size+3 frame (the Python `+1` stop under-reads 65/66-byte frames — a
   latent ref bug we fixed). Still TODO (needs gusb I/O + hardware): the actual
   bulk read/write wiring and ACK handshake (category 0xB, `_check_ack`).
3. [DONE ✔ tested] GTLS handshake crypto — `goodix_gtls.c/.h` + `test_gtls.c`.
   Self-contained SHA-256 + HMAC-SHA-256, the TLS-PRF session-key derivation
   (`_derive_session_key`), the 0x44-byte key split (symmetric_key/iv/hmac_key
   + client/server counters), client_identity HMAC, and PSK SHA-256 hash.
   Verified byte-identical to wrapless.py using fixed randoms (golden vectors
   from `gen_gtls_vectors.py`); primitives also match published NIST/FIPS
   vectors (sha256"abc", HMAC "Hi There"). PSK/white-box constants confirmed:
   PSK = 32 zero bytes; identity check = SHA256(PSK).
3b. [DONE ✔ tested] GTLS sensor-data decrypt — `goodix_gtls_data.c/.h` +
   `test_gtls_data.c`. Self-contained AES-128-CBC, GEA stream cipher,
   CRC-32/MPEG-2, decode_u32, and the full `decrypt_sensor_data` (15-block
   de-interleave: odd blocks AES-CBC w/ IV reset, even pass-through; HMAC over
   LE32(server_ctr)||last 0x400; drop 5 lead bytes; CRC check; GEA decrypt with
   symmetric_key[:4]). Verified by a forward-built valid 0xAA01 message
   (`gen_gtls_data_vectors.py`, testdata/sensor_{msg,plain}.bin): a full
   108×88 image (14256 B) round-trips byte-identical, HMAC tamper is rejected,
   counter advances. AES matches NIST vector, CRC matches standard check value.
   Still TODO (needs transport+hardware): the runtime FF01..FF04 handshake
   exchange and pulling real 0xAA01 frames off the wire.
4. [DONE ✔ tested] Calibration math — `goodix_calib.c/.h` + `test_calib.c`.
   OTP hash/validation, check_sensor param derivation, config patch + checksum,
   full upload-config build. Verified against golden vectors from THIS machine's real
   OTP (48 a6 06 4b ...): all params match the capture run, upload config byte-identical.
   Still TODO (runtime, not pure math): ping, read_firmware_version, device_enable/chip-id
   read_otp over the wire — belong to the transport/init layer (#2/#7).
   Run all unit tests: `make -f Makefile.tests check` in drivers/goodixtls/.
5. [PARTIAL ✔ tested] Capture support (pure parts) — `goodix_capture.c/.h` +
   `test_capture.c`. `decode_image` (6 bytes→4 twelve-bit pixels; 14256 B→9504
   px, matches sensor 108×88), `generate_fdt_base`, `is_fdt_base_valid`,
   `validate_base_img` (interior diff-average). Golden vectors from
   `gen_capture_vectors.py`, all byte/value-exact to Python. Still TODO (needs
   hardware + transport): the runtime FDT finger-detect wait, `get_image`
   request/DAC flow, and the enroll/base-image state machine (driver_53x5.py
   capture loop) — these live in the glue driver (#7).
6. [DONE ✔ HW] SIGFM image matcher — merged from fork's `sigfm` branch, then
   REWRITTEN for discrimination (see "Latest 2026-07-23" at top): ridge
   enhancement + RANSAC inlier score. Same-vs-different finger now separates
   cleanly on hardware.
7. [PARTIAL ✔ builds] libfprint glue — `goodix53x5.c` (standalone FpImageDevice,
   NOT derived from goodix5xx since wrapless≠wrapped). Wires all ported modules
   over gusb (iface 1, EP 0x03 OUT / 0x81 IN). Implemented + COMPILES+LINKS:
   - transport helpers: gx_send_frame (split-chunks in one bulk xfer),
     gx_recv_frame (streaming reassembler), gx_send_message (+ACK check),
     gx_recv_message (decode+verify cat/cmd).
   - wire ops: ping, read_firmware_version, reset_soft, read_data(chip-id),
     device_enable, read_otp, upload_config, production_read/write, ensure_psk
     (SHA256(PSK) check + white-box write), send_mcu/recv_mcu, establish_gtls
     (FF01..FF04 full handshake using goodix_gtls).
   - init SSM: ping→fw check→enable→OTP+calibrate+config→PSK→GTLS→activate_complete.
   - meson wired: `goodixtls53x5` driver + `goodixtls53x5_helpers` module (the 6
     ported .c files, self-contained crypto, NO openssl/nss dep).
   VERIFIED ON HARDWARE (2026-07-06): ran `build/examples/img-capture` against
   the real 27c6:5395 (device readable via uaccess ACL, no sudo). The full init
   SSM completed end-to-end: DRAIN→PING→firmware GF5288_HTSEC_APP_10020→enable
   (chip id 0x220ca1)→OTP calibrate + config upload→all-zero PSK→
   "GTLS channel established". The entire ported transport + crypto stack is
   confirmed working against the actual firmware; it then stalls at the
   (unimplemented) finger-wait as expected. Two HW-only bugs were found & fixed:
   drain stale IN buffer at start (_empty_buffer), and skip zero-length IN
   packets & retry (_recv_next_chunk).
   Build/enable: `meson configure build -Ddrivers=goodixtls511,goodixtls53x5`.
   Run: `LD_LIBRARY_PATH=build/libfprint G_MESSAGES_DEBUG=all build/examples/img-capture out.pgm`
   [DONE ✔ HW] Capture path implemented + validated on the real sensor:
   update_all_base (FDT manual + base-image validation — exercises the GTLS
   get_image DECRYPT path live), set_sleep_mode, ec_control power-on,
   arm/wait finger-down + finger-up FDT events, generate_fdt_up_base,
   get_image(finger)->decrypt(AES/GEA/CRC)->decode_image->FpImage(12->8bit)->
   image_captured; dev_change_state wires AWAIT_FINGER_ON/OFF.
   PROVEN 2026-07-06: full end-to-end capture — finger-down detected, image
   captured + decrypted + decoded, libfprint NBIS extracted minutiae, finger-up
   detected, image saved (108x88, mean 155.7 stdev 30.7 = real ridges). The
   entire hand-written driver works on hardware.
   Still TODO: install the .so system-wide + udev rule, then fprintd-enroll /
   PAM login (needs sudo). Optionally tune image orientation and enroll UX.
8. [DONE ✔ HW] SIGFM matcher — NBIS proved insufficient (score 0 on this small
   noisy sensor), so SIGFM is used and was fixed for discrimination (see #6 and
   the "Latest 2026-07-23" section at the top).

## Build environment  [VERIFIED WORKING 2026-07-06]
- meson installed locally at `~/goodix-5395-driver/.build-tools/bin/meson` (v1.11.1, no sudo).
- ninja/pkg-config/gcc present. ALL dev libs already installed (no sudo needed):
  libglib2.0-dev libgusb-dev libnss3-dev libpixman-1-dev libcairo2-dev
  libgudev-1.0-dev libgirepository1.0-dev libgtk-3-dev libgtk2.0-dev.
  pkg-config resolves: glib-2.0 2.72.4, gusb 0.3.10, nss 3.98, pixman-1 0.40.0.
- The fork BUILDS CLEANLY: `build/` is configured (`-Ddoc=false -Dintrospection=false`)
  and `ninja -C build` produces libfprint-2.so.2.0.0 with the goodixtls511 driver
  (goodix511/5xx/proto/tls/goodix.c) compiled in. Toolchain fully validated.
- Next: write goodix53x5.c + wire into meson.build (see #7), then `ninja -C build`.

## Risks / notes
- First run set an all-zero PSK on the sensor (standard for this driver). Reversible.
- If firmware check fails, flash with `flash_5395.py` using the bundled .bin.
