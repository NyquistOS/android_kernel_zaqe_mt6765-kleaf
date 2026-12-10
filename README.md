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
  `<project>_customer_modules_install.<variant>`, the signed modules
  `<project>_signed_modules.<variant>` and the dist target
  `<project>_customer_dist.<variant>`.
- `mgk_ko.bzl`: `define_mgk_ko`, called from the `BUILD.bazel` files of the
  out-of-tree modules.
- `kleaf/bazel.WORKSPACE`: the Kleaf workspace, linked to `WORKSPACE` by the
  manifest.
- `kleaf/device.bazelrc`: build defaults (`DEFCONFIG_OVERLAYS`), linked to
  `device.bazelrc` by the manifest.
- `kleaf/mgk_info.bzl`: the `@mgk_info` repository, which hands
  `DEFCONFIG_OVERLAYS` to `kernel/kleaf/mgk_64.bzl`.
- `kleaf/module_signing_key.bzl`: the `@kernel_module_signing_key`
  repository, which hands the module signing key to the build.
- `module_signing.bzl`: the defconfig fragment naming the key, and
  `signed_modules`, which signs the modules Kbuild does not sign.

The configuration of a build is the merge, in this order, of
`gki_defconfig`, `mgk_64_k66_defconfig`, the `DEFCONFIG_OVERLAYS`
fragments (`mt6765_overlay.config`), `sign.config` (device kernel build
only) and `<variant>.config` (`eng` and `userdebug`). The `user` kernel
image build is a plain `gki_defconfig` GKI build. On top of that, every
build gets `kernel/configs/module_sig.config` and the path of the module
signing key, as Kleaf `defconfig_fragments`, which Kleaf checks against
the final `.config`.

## Module signing

The kernel only loads modules signed with the module signing key of the
build: `CONFIG_MODULE_SIG_FORCE`, SHA-256 signatures, and no GKI module
protection (`CONFIG_MODULE_SIG_PROTECT`), which would let unsigned modules
load. The key is not in any repository. Whoever builds the kernel uses a
key of their own, and the kernel they build only loads modules signed
with that key.

The key is a PEM file with an RSA private key and its X.509 certificate,
as `CONFIG_MODULE_SIG_KEY` expects. Generate one with the configuration
the kernel uses for its own keys (RSA-4096), out of the checkout:

```
mkdir -p ~/keys/kernel && cd ~/keys/kernel && umask 077
cp <checkout>/kernel-6.6/certs/default_x509.genkey x509.genkey
# Set O and CN in x509.genkey, e.g. CN = <you> kernel module signing key
openssl req -new -nodes -utf8 -sha256 -days 36500 -batch -x509 \
    -config x509.genkey -outform PEM \
    -out module_signing_key.pem -keyout module_signing_key.pem
```

and give its absolute path to every build, on the command line:

```
tools/bazel run --repo_env=KERNEL_MODULE_SIGNING_KEY=$HOME/keys/kernel/module_signing_key.pem \
    //kernel_device_modules-6.6/zaqe_p30:dist -- --dest_dir=out/p30
```

or once in `user.bazelrc` at the top of the checkout, which is in no
repository:

```
common --repo_env=KERNEL_MODULE_SIGNING_KEY=/path/to/module_signing_key.pem
```

Without it, or with a file that is not an unencrypted key and certificate,
the build stops with a message that says how to make one. No other key is
ever used in its place.

How the key is used:

- `@kernel_module_signing_key//:signing_key.pem` is a symbolic link to the
  key; the key is not copied into the Bazel output tree.
  `CONFIG_MODULE_SIG_KEY` names it relative to the kernel source tree, so
  neither the `.config` nor the kernel image records where the key is.
- The kernel image build embeds the certificate of the key and, as Kbuild
  does, signs the GKI modules in `make modules_install`. It also outputs
  `scripts/sign-file` and `certs/signing_key.x509`.
- The modules of the device kernel build and the out-of-tree modules are
  built against a mixed tree that has no `certs/signing_key.x509`, so
  Kbuild cannot sign them (`sign.config`). The device kernel build strips
  them, and `<project>_signed_modules.<variant>` signs them with the
  `sign-file` and certificate of the kernel image build and the private
  key, with the hash of `CONFIG_MODULE_SIG_HASH`.
- Kleaf links `sign-file` against BoringSSL, which signs with SHA-256
  only; `kernel-6.6` has `sign-file` accept `sha256`, and only that, when
  built against BoringSSL.

Stripping a module drops its signature. The modules come out stripped of
debug info; anything that installs them must not strip them again (on
Android: `BOARD_DO_NOT_STRIP_VENDOR_MODULES` and
`BOARD_DO_NOT_STRIP_VENDOR_RAMDISK_MODULES`).

Kleaf's `kernel_build(module_signing_key = ...)` is not used: it sets
`CONFIG_MODULE_SIG_KEY` to the absolute path of the key, which the kernel
image then embeds in its configuration.

`kleaf/module_signing_key.bzl` and `module_signing.bzl` do not depend on
the MediaTek layout, so other kernel builds of this checkout can use them
the same way: the key fragment in `defconfig_fragments` and the key in
`srcs` of the kernel image build, and `signed_modules` for the modules
built outside it.

## Build

See the README of the manifest. In short, with a module signing key of
your own (see above):

```
tools/bazel run --repo_env=KERNEL_MODULE_SIGNING_KEY=<key.pem> \
    //kernel_device_modules-6.6/zaqe_p30:dist -- --dest_dir=out/p30
tools/bazel shutdown
```

## License

Apache License 2.0, see `LICENSE`.
