# Kleaf rules for the NyquistOS MT6765 kernel

Checked out at `build/bazel_mgk_rules` by the NyquistOS kernel manifest
(`NyquistOS/kernel_manifest`). They build the MediaTek kernel trees with
Kleaf (`build/kernel`):

| Path | Repository | Contents |
| --- | --- | --- |
| `kernel-6.6` | `android_kernel_zaqe_mt6765` | GKI kernel, MediaTek changes |
| `kernel_device_modules-6.6` | `android_kernel_zaqe_mt6765-modules` | MediaTek drivers, device trees, configs |
| `vendor/mediatek/kernel_modules` | `android_kernel_zaqe_mt6765-ext-modules` | connectivity, GPU and MET modules |

The build files of those trees load the macros of this repository under
the names MediaTek uses, so they need no change:

- `mgk.bzl`: `define_mgk`, called from `kernel_device_modules-6.6/BUILD.bazel`.
  Per build variant (`eng`, `userdebug`, `user`) it defines the kernel image
  build `<project>_kernel_aarch64.<variant>`, the device kernel build
  `<project>.<variant>` (MediaTek modules, device trees, `.config`), the
  module build `<project>_modules.<variant>`, the module install
  `<project>_customer_modules_install.<variant>` and the dist target
  `<project>_customer_dist.<variant>`.
- `mgk_ko.bzl`: `define_mgk_ko`, called from the `BUILD.bazel` files of the
  out-of-tree modules.
- `kleaf/bazel.WORKSPACE`: the Kleaf workspace, linked to `WORKSPACE` by the
  manifest.
- `kleaf/device.bazelrc`: build defaults (`DEFCONFIG_OVERLAYS`), linked to
  `device.bazelrc` by the manifest.
- `kleaf/mgk_info.bzl`: the `@mgk_info` repository, which hands
  `DEFCONFIG_OVERLAYS` to `kernel/kleaf/mgk_64.bzl`.

The configuration of a build is the merge, in this order, of
`gki_defconfig`, `mgk_64_k66_defconfig`, the `DEFCONFIG_OVERLAYS`
fragments (`mt6765_overlay.config`), `sign.config` (device kernel build
only) and `<variant>.config` (`eng` and `userdebug`). The `user` kernel
image build is a plain `gki_defconfig` GKI build.

## Build

See the README of the manifest. In short:

```
tools/bazel run //kernel_device_modules-6.6/zaqe_p30:dist -- --dest_dir=out/p30
tools/bazel shutdown
```

## License

Apache License 2.0, see `LICENSE`.
