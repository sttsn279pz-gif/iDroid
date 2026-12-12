# Mali-G68 (Galaxy A35)

Arm's driver for the Mali-G68 (Exynos 1380, driver r38p1, Vulkan 1.3.219, tested on a
Galaxy A35 SM-A356E with Android 17) is below metal2vulkan's floor as upstream states it.
`gpu/patches/metal2vulkan`'s last patch lowers the floor so that this driver is taken, and iOS draws on its GPU.

## What the driver lacks, and what the runtime does instead

| Missing | Instead |
| --- | --- |
| `VK_EXT_robustness2` (`nullDescriptor`, `robustImageAccess2`, `robustBufferAccess2`) | Optional, as in #115: unbound slots get stand-in descriptors (`dummies.rs`), and `robustImageAccess` (Vulkan 1.3) bounds image reads |
| `shaderInt64` | Every translated shader holds pointers as 64-bit device addresses. The driver reports no `shaderInt64`, yet its compiler takes and runs Int64 SPIR-V. Device creation compiles and runs a probe kernel of 64-bit address, multiply, shift and divide arithmetic (`int64_probe.rs`, 256 threads, each word checked) and takes the device only where every word is right; the translator is then told the device has the feature (`Capabilities::int64_assumed`). Elsewhere the device stays below the floor, naming `shaderInt64` |
| `logicOp`, `dualSrcBlend`, `shaderOutputLayer` | Per pipeline: enabled where reported, and the translator refuses only a pipeline that uses one (`floor::PER_PIPELINE`) |
| `shaderClipDistance`, `shaderTessellationAndGeometryPointSize`, `multiViewport`, `vertexPipelineStoresAndAtomics` | Optional, as in #115 |
| `maxComputeWorkGroupInvocations` and `maxComputeWorkGroupSize` of 1024 (it has 512) | The floor is 256; a kernel's `maxTotalThreadsPerThreadgroup` is already the least of Metal's 1024 and the device's limit |
| `VK_EXT_rasterization_order_attachment_access` | The driver lists the same extension under its ARM name, which the runtime takes |

Also in `gpu/patches/reims-vgpu` (its last patch): a texture over a surface in one of Apple's lossless formats
(`'&RhA'`, which SpringBoard's `SBRendererService` uses for the wallpaper) takes rows a
sixteenth as far apart as the surface's `bytes_per_row`, which counts a row of 16-pixel-tall
tiles; before, the texture overran the surface and was refused.

## Running it without reinstalling the app

`scripts/app-gpu.sh` runs a host built from this tree for the installed app (v0.3 or later,
debuggable), through `run-as`, so the app and the prepared iOS firmware stay as they are:

```bash
RVG_COMMITTED_METALLIBS=1 scripts/build-gpu.sh lib host   # without Xcode: the committed metallibs
scripts/app-gpu.sh         # push the host, its library and helper; start the host; open the app
scripts/app-gpu.sh start   # the same without pushing (after a phone restart or a force-stop)
scripts/app-gpu.sh stop    # back to the app's own boot
```

With `IKERNEL=1` (after `scripts/build.sh`), the script also boots iOS with the ikernel built
from this tree in place of the package's: the app finds the panel link answering and shows that
system. The installed v0.3 lacks fixes made since, such as Settings waiting on configd at launch
until the launch watchdog ends it (#131):

```bash
scripts/build.sh && IKERNEL=1 scripts/app-gpu.sh
```

The host is a child of `adb`, not of the app: it dies when the app is force-stopped or the
phone restarts, and `start` is needed again then. It is pinned to the fastest cores, since
the scheduler does not boost it as it boosts the app in front.

## Measured

On the A35, with the Home Screen and Settings:

- iOS boots to the Home Screen; Settings and its lists draw correctly; no pipeline is refused.
- Paging the Home Screen: about 25 frames a second, steady (one run with the host just
  pinned showed 30 to 49, which later runs did not repeat). Each frame takes about 4 ms of
  the GPU's time, so the GPU is not what limits it: most of the host's time goes to waiting
  in the kext call that takes answers (selector 0x107). The phone is short of memory with
  iOS running (about 100 MB free, 2.3 GB in swap).

## Not yet

- Widgets draw as white boxes and the wallpaper as black, as RenderBox's content does not
  reach the GPU path yet.
- The app's own boot does not offer the GPU on this phone yet: its Gpu check runs the
  packaged host, which refuses the driver. A package built from this tree would take it.

## Faster settings and measuring

- `IKERNEL_FLAGS="--display-scale 2"` gives iOS a 780 x 1688 panel in place of 1170 x 2532:
  the same layout, 4/9 of the pixels to draw. The App Library goes from 9 to 13 frames a
  second, and text stays sharp on the A35's screen.
- The Cortex-A78 and A55 have no pointer authentication. ikernel now rewrites it in dyld, the
  programs and every Mach-O dyld maps (the shared cache already was), and computes PACGA as
  EOR: idle iOS went from about 3 cores to 0.5-1. corecrypto keeps its own (its self-test
  hashes its code). `fwprep cache -patch-only -nopacga` also rewrites the cache's PACGA, but
  that cache booted to a black screen here, so it is off by default.
- `IKERNEL_FLAGS="--log traps"`: each process's emulated instructions a second, and where.
- `HOST_ENV="M2V_PASS_TIMES=1"`: the GPU time of each kind of render pass and dispatch, every
  2 s, in `files/gpu-host-dev.log`. On the App Library about nine full-screen passes a frame
  take ~4.6 ms each, and Core Animation's blur downsample (`variable_blur_downsample`, a 20 x 20
  kernel written for Apple's GPUs) 12-25 ms a dispatch: the GPU, at 949 MHz and 95 % busy, is
  the limit there.
