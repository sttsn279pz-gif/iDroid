#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later

# Hardware rendering for the installed app with this tree's GPU host, without a new package:
# for a device whose GPU the package's own host refuses (Mali-G68 and other Malis below
# metal2vulkan's floor) and whose app data should survive (a reinstall under another signing key
# would end it, and with it the prepared firmware).
#
#   scripts/app-gpu.sh          push build/gpu's host, library and helper into the app's
#                               files/dev, stop the app, start the host as the app's user on the
#                               app's own GPU socket, and open the app, which boots iOS with it
#   scripts/app-gpu.sh start    the same without pushing (after a phone restart, or the app
#                               force-stopped: the host is a process of the app's user and ends
#                               with it)
#   scripts/app-gpu.sh stop     stop the host and the app, and give the app back its own boot
#                               (its own host, or the CPU where that refuses the GPU)
#
# How: the app is told to draw on the CPU (files/no-gpu), so its own host is not started; the
# options of a boot with the GPU go to ikernel through files/ikernel.args (Gpu.options), with
# --gpu on the socket the app's host would have taken; this host listens there with the app's
# display relay, so the frames reach the app's window as they do from the app's host. The host's
# log is files/gpu-host-dev.log. Needs a debuggable package (run-as), as the release one is.
#   ANDROID_SERIAL  the phone            REFRESH  the screen's fastest refresh rate (asked)
#   HOST_FLAGS      the host's options (-v)
#   HOST_ENV        the host's environment, NAME=value ... (M2V_PASS_TIMES=1: the GPU time of each pass)
#   IKERNEL_FLAGS   more of ikernel's options (--log frames)
#   IKERNEL=1       boot iOS with build/android/ikernel (scripts/build.sh) in place of the
#                   package's: it is pushed to files/dev/bin and started as the app does, before
#                   the app opens; the app then finds the panel link answering and shows it
set -eu
. "$(dirname "$0")/../gpu/env.sh"
# Without ANDROID_SERIAL, the one phone adb has.
if [ -z "${ANDROID_SERIAL:-}" ]; then
  ANDROID_SERIAL=$(adb get-serialno 2>/dev/null) || { echo "app-gpu: no phone on adb (or more than one: set ANDROID_SERIAL)" >&2; exit 1; }
fi
export ANDROID_SERIAL
PKG=dev.idroid.panel
STAGE=/data/local/tmp/idroid-app-gpu
SOCKET=@$PKG.gpu
TMP=$GPU_OUT/tmp
mkdir -p "$TMP"
as() { adb shell "run-as $PKG sh -c '$1'"; }

stop_host() {
    adb shell "am force-stop $PKG"
    as 'cd files; [ -f gpu-host-dev.pid ] && kill $(cat gpu-host-dev.pid) 2>/dev/null; rm -f gpu-host-dev.pid; for p in $(ps -o pid= -u $(id -u)); do case $(readlink /proc/$p/exe 2>/dev/null) in */files/dev/bin/ikernel) kill -9 $p;; esac; done; true'
}

case "${1:-push}" in
stop)
    stop_host
    as 'cd files; rm -f no-gpu ikernel.args'
    echo "the app boots with its own host again"
    exit 0
    ;;
push)
    STRIP=$NDK_BIN/llvm-strip
    rm -rf "$TMP/dev" && mkdir -p "$TMP/dev/bin" "$TMP/dev/lib"
    "$STRIP" -o "$TMP/dev/bin/gpu-host" "$GPU_OUT/host/bin/gpu-host"
    "$STRIP" -o "$TMP/dev/bin/reims-vgpu-compile" "$GPU_OUT/host/bin/reims-vgpu-compile"
    "$STRIP" -o "$TMP/dev/lib/libreims_vgpu.so" "$GPU_OUT/host/lib/libreims_vgpu.so"
    adb shell "rm -rf $STAGE && mkdir -p $STAGE"
    adb push -q "$TMP/dev/bin" "$TMP/dev/lib" $STAGE/
    adb shell "chmod -R a+rX $STAGE"
    stop_host
    as "mkdir -p files/dev && rm -rf files/dev/bin files/dev/lib && cp -r $STAGE/bin $STAGE/lib files/dev/ && chmod 700 files/dev/bin/*"
    adb shell "rm -rf $STAGE"
    if [ "${IKERNEL:-0}" = 1 ]; then
        "$STRIP" -o "$TMP/ikernel" build/android/ikernel
        adb shell "mkdir -p $STAGE" && adb push -q "$TMP/ikernel" $STAGE/ && adb shell "chmod a+r $STAGE/ikernel"
        as "cp $STAGE/ikernel files/dev/bin/ikernel && chmod 700 files/dev/bin/ikernel"
        adb shell "rm -rf $STAGE"
    fi
    ;;
start) stop_host ;;
*) echo "usage: $0 [push|start|stop]" >&2; exit 2 ;;
esac

LIBS=$(adb shell pm path $PKG | sed -n 's/^package://p' | head -1)
[ -n "$LIBS" ] || { echo "$PKG is not installed" >&2; exit 1; }
LIBS=${LIBS%/base.apk}/lib/arm64
R=${REFRESH:-$(adb shell dumpsys display 2>/dev/null | grep -a -o 'supportedRefreshRates \[[^]]*' | head -1 |
    tr -c '0-9.\n' ' ' | tr ' ' '\n' | sort -n | tail -1 | cut -d. -f1)}
# The host is no process of the app's (it is adbd's child, in no cgroup of the app's), so the
# scheduler does not boost it as it boosts the app in front: it runs on the fastest cores
# (cpuinfo_max_freq), where the CPUs differ.
BIG=$(adb shell 'm=0; for f in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/cpuinfo_max_freq; do v=$(cat $f); [ $v -gt $m ] && m=$v; done; mask=0; for f in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/cpuinfo_max_freq; do c=${f#/sys/devices/system/cpu/cpu}; c=${c%%/*}; [ $(cat $f) -eq $m ] && mask=$((mask | (1 << c))); done; printf %x $mask' | tr -d '\r')
[ -n "$BIG" ] && [ "$BIG" != 0 ] || BIG=ff
# Gpu.options: what the app's own boot with the GPU gives ikernel.
{
    printf '%s\n' --gpu "$SOCKET" --gpu-not cameracaptured \
        --guest-env CA_DISABLE_PRECOMPILED_PIPELINES=1 --guest-env CA_DISABLE_COMPRESSED_CG_IMAGES=1 \
        --guest-env RB_DISABLE_GPU=1 --guest-env CA_DISABLE_COMPUTE_BLUR=1 \
        --guest-env CA_DISABLE_BACKDROP_COMPUTE=1
    [ -n "$R" ] && [ "$R" -gt 60 ] && printf '%s\n' --refresh "$R"
} > "$TMP/ikernel.args"
# IKERNEL_FLAGS go only on the dev ikernel's command line: the app reads ikernel.args at its own
# boot too, and its libikernel.so refuses an option it does not know (--display-scale, say).
cat > "$TMP/host-start.sh" <<EOF
cd /data/user/0/$PKG/files || exit 1
[ -x dev/bin/gpu-host ] || { echo "no host in files/dev: run $0 push"; exit 1; }
cp $STAGE/ikernel.args ikernel.args
: > no-gpu
mkdir -p gpu/tmp && cd gpu
HOME=\$PWD TMPDIR=\$PWD/tmp ${HOST_ENV:-} setsid taskset $BIG ../dev/bin/gpu-host ${HOST_FLAGS:--v} --display '$LIBS/libidroidrelay.so' $SOCKET \
    > ../gpu-host-dev.log 2>&1 < /dev/null &
echo \$! > ../gpu-host-dev.pid
i=0; until grep -q 'listening on' ../gpu-host-dev.log 2>/dev/null || [ \$i -ge 150 ]; do sleep 0.1; i=\$((i+1)); done
if ! grep -q 'listening on' ../gpu-host-dev.log; then
    echo 'the host did not take the GPU:'; grep -a 'refused\|gpu-host:' ../gpu-host-dev.log | head -5
    rm -f ../no-gpu ../ikernel.args; exit 1
fi
cd ..
if [ "${IKERNEL:-0}" = 1 ]; then
    # Kernel.boot's command line (v0.3): the root, ikernel.args (the GPU's options), launchd.
    [ -x dev/bin/ikernel ] || { echo "no ikernel in files/dev: run IKERNEL=1 $0 push"; exit 1; }
    setsid dev/bin/ikernel --root \$PWD/root \$(cat ikernel.args) ${IKERNEL_FLAGS:-} /sbin/launchd > ikernel.log 2>&1 < /dev/null &
    i=0; until nc -z 127.0.0.1 27042 2>/dev/null || [ \$i -ge 300 ]; do sleep 0.1; i=\$((i+1)); done
    nc -z 127.0.0.1 27042 || { echo 'the dev ikernel does not serve the panel link:'; tail -5 ikernel.log; exit 1; }
fi
EOF
adb shell "mkdir -p $STAGE"
adb push -q "$TMP/ikernel.args" "$TMP/host-start.sh" $STAGE/
adb shell "chmod a+r $STAGE/*"
as "sh $STAGE/host-start.sh"
adb shell "rm -rf $STAGE"
# The launcher's intent: one task, no second starting window over the panel.
adb shell "monkey -p $PKG -c android.intent.category.LAUNCHER 1" > /dev/null 2>&1
echo "the host is up (files/gpu-host-dev.log); iOS boots in the app with the GPU${IKERNEL:+ (ikernel from this tree)}"
