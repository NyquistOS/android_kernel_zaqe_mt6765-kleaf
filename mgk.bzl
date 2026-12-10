# Copyright (C) 2026 The NyquistOS Project
# SPDX-License-Identifier: Apache-2.0

"""Kleaf rules for a MediaTek kernel_device_modules tree.

The MediaTek kernel is split in three source trees:

- `kernel-6.6`: the Android common kernel with MediaTek changes. It builds
  the kernel image and the GKI modules.
- `kernel_device_modules-6.6`: the MediaTek drivers, device trees and
  configs. They are built against `kernel-6.6` as a mixed build, wired in
  through `Kconfig.ext` and `Makefile.ext`.
- `vendor/mediatek/kernel_modules`: out-of-tree modules (connectivity, GPU,
  MET), declared with `define_mgk_ko` from `mgk_ko.bzl`.

`define_mgk` is called from `kernel_device_modules-6.6/BUILD.bazel`. For each
build variant (`eng`, `userdebug`, `user`) it defines:

- `<name>_kernel_aarch64.<variant>`: the kernel image and GKI modules,
  built from `kernel-6.6`.
- `<name>.<variant>`: the device kernel build on top of it, which builds
  the in-tree MediaTek modules and, if `dtbs` is set, the device trees.
- `<name>_modules.<variant>`: the MediaTek modules of
  `kernel_device_modules-6.6`.
- `<name>_customer_modules_install.<variant>`: all modules, installed with
  depmod.
- `<name>_signed_modules.<variant>`: the modules of the device kernel build
  and of the module install, signed (see below).
- `<name>_customer_dist.<variant>`: copies the kernel image, the GKI
  modules, the config and device trees of the device kernel build and the
  signed modules to a dist directory.

Every module must be signed with the module signing key of the builder,
given with `--repo_env=KERNEL_MODULE_SIGNING_KEY` (see
`kleaf/module_signing_key.bzl`); the kernel rejects any other module
(`CONFIG_MODULE_SIG_FORCE`, from `kernel/configs/module_sig.config` of
the kernel_device_modules tree). The kernel image build embeds the
certificate of the key and signs its own modules. The modules of the
device kernel build and the out-of-tree modules are signed afterwards with
the same key by `signed_modules`, as Kbuild cannot sign the modules of a
mixed build.

The module lists are MediaTek's, shared by its internal and customer
builds. Only the customer set is built: MediaTek internal modules have no
sources outside MediaTek.
"""

load("@bazel_skylib//lib:paths.bzl", "paths")
load("//build/bazel_common_rules/dist:dist.bzl", "copy_to_dist_dir")
load("//build/kernel/kleaf:constants.bzl", "DEFAULT_GKI_OUTS")
load(
    "//build/kernel/kleaf:kernel.bzl",
    "kernel_build",
    "kernel_module",
    "kernel_modules_install",
)
load("@mgk_info//:dict.bzl", "DEFCONFIG_OVERLAYS")
load(":module_signing.bzl", "module_signing_key_defconfig", "signed_modules")

KERNEL_VERSION = "6.6"
KERNEL_DIR = "kernel-" + KERNEL_VERSION
DEVICE_MODULES_DIR = "kernel_device_modules-" + KERNEL_VERSION

# Kernel projects defined with define_mgk, for define_mgk_ko.
MGK_PROJECTS = ["mgk_64_k66"]

BUILD_VARIANTS = ["eng", "userdebug", "user"]

# The module signing key of the builder, see kleaf/module_signing_key.bzl.
MODULE_SIGNING_KEY = "@kernel_module_signing_key//:signing_key.pem"

# Module signing policy, in the kernel_device_modules tree.
MODULE_SIG_DEFCONFIG = "kernel/configs/module_sig.config"

def kleaf_module_target(label, project, variant):
    """Returns the target of an out-of-tree module for a project and variant.

    Args:
        label: the module, as named in the module lists, e.g.
            `//vendor/mediatek/kernel_modules/gpu:gpu_mt6765`
        project: the define_mgk name, e.g. `mgk_64_k66`
        variant: `eng`, `userdebug` or `user`

    Returns:
        The label of the matching define_mgk_ko target.
    """
    return "{}.{}.{}.{}".format(label, project, KERNEL_VERSION, variant)

def _customer_modules(labels):
    """Filters MediaTek internal modules out of a kleaf module list.

    MediaTek names the two flavours of a module `<x>_cus` (customer) and
    `<x>_int` or `<x>` (internal). A module without a `_cus` twin is built in
    both, except for the ones MediaTek keeps internal: cpufreq_*, MET
    secure, mtk_input, tests and msync2.
    """
    with_customer_twin = {}
    for label in labels:
        target = label.partition(":")[2]
        if target.endswith("_cus"):
            with_customer_twin[target[:-len("_cus")]] = True

    customer = []
    for label in labels:
        target = label.partition(":")[2]
        if label.startswith("//vendor/mediatek/kernel_modules/msync2_frd_cus"):
            continue
        if target in with_customer_twin:
            continue
        if label.startswith("//vendor/mediatek/kernel_modules/cpufreq_"):
            continue
        if target.endswith("_cus"):
            customer.append(label)
            continue
        if target.endswith("_int") and target[:-len("_int")] in with_customer_twin:
            continue
        if target.startswith("met_drv_secure"):
            continue
        if label.startswith("//vendor/mediatek/kernel_modules/mtk_input/"):
            continue
        if label.startswith("//vendor/mediatek/tests/"):
            continue
        customer.append(label)
    return customer

def _existing_modules(modules, platform_modules):
    """Returns the device modules whose source directory exists.

    Args:
        modules: modules built on every platform
        platform_modules: dict of module to space-separated platforms; a
            module is built if one of its platforms has an `mgk.enabled` file
            (e.g. `mt6765/mgk.enabled`).
    """
    enabled_platforms = [paths.dirname(f) for f in native.glob(["*/mgk.enabled"])]

    existing = []
    for module in modules:
        if native.glob([paths.dirname(module) + "/*"]):
            existing.append(module)
    for module, platforms in platform_modules.items():
        if module in existing:
            continue
        for platform in platforms.split(" "):
            if platform in enabled_platforms and native.glob([paths.dirname(module) + "/*"]):
                existing.append(module)
                break
    return existing

def _mgk_build_config_impl(ctx):
    lines = [
        "KERNEL_DIR={}".format(KERNEL_DIR),
        "DEVICE_MODULES_DIR={}".format(DEVICE_MODULES_DIR),
        "DEVICE_MODULES_REL_DIR=$(realpath ${DEVICE_MODULES_DIR} --relative-to ${KERNEL_DIR})",
        ". ${ROOT_DIR}/${KERNEL_DIR}/build.config.common",
        ". ${ROOT_DIR}/${KERNEL_DIR}/build.config.aarch64",
        ". ${ROOT_DIR}/${KERNEL_DIR}/build.config.gki",
        # Used by Makefile.ext and the device tree Makefiles. The misspelt
        # name is the one Makefile.ext uses.
        "DEVICE_MODULES_PATH=\"\\$(srctree)/\\$(DEVICE_MODULES_REL_DIR)\"",
        "DEVCIE_MODULES_INCLUDE=\"-I\\$(DEVICE_MODULES_PATH)/include\"",
    ]

    # A user base kernel is built from gki_defconfig alone, like a GKI
    # kernel. Every other build merges the MediaTek defconfig and overlays.
    if ctx.attr.device_tree or ctx.attr.variant != "user":
        fragments = ["${ROOT_DIR}/${KERNEL_DIR}/arch/arm64/configs/gki_defconfig"]
        fragments.append("${ROOT_DIR}/${DEVICE_MODULES_DIR}/arch/arm64/configs/${DEFCONFIG}")
        kasan = []
        for overlay in ctx.attr.defconfig_overlays:
            fragment = "${ROOT_DIR}/${DEVICE_MODULES_DIR}/kernel/configs/" + overlay
            if overlay.startswith("kasan"):
                kasan.append(fragment)
            else:
                fragments.append(fragment)
        if ctx.attr.device_tree:
            fragments.append("${ROOT_DIR}/${DEVICE_MODULES_DIR}/kernel/configs/sign.config")
        if ctx.attr.variant in ("eng", "userdebug"):
            fragments.append("${ROOT_DIR}/${DEVICE_MODULES_DIR}/kernel/configs/" + ctx.attr.variant + ".config")
        fragments += kasan

        lines += [
            "DEFCONFIG={}".format(ctx.attr.defconfig),
            "PRE_DEFCONFIG_CMDS=\"mkdir -p \\${OUT_DIR}/arch/arm64/configs/ && " +
            "KCONFIG_CONFIG=\\${OUT_DIR}/arch/arm64/configs/${DEFCONFIG} " +
            "${ROOT_DIR}/${KERNEL_DIR}/scripts/kconfig/merge_config.sh -m -r " +
            " ".join(fragments) + "\"",
            "POST_DEFCONFIG_CMDS=\"\"",
        ]

    if ctx.attr.device_tree:
        lines.append("FILES=\"\"")
    else:
        lines.append("FILES=\"${FILES} arch/arm64/boot/Image.lz4 arch/arm64/boot/Image.gz\"")

    out = ctx.actions.declare_file("{}/build.config".format(ctx.attr.name))
    ctx.actions.write(output = out, content = "\n".join(lines) + "\n")
    return DefaultInfo(files = depset([out]))

_mgk_build_config = rule(
    implementation = _mgk_build_config_impl,
    doc = "Writes the build.config of a MediaTek base or device kernel build.",
    attrs = {
        "defconfig": attr.string(mandatory = True),
        "defconfig_overlays": attr.string_list(),
        "variant": attr.string(mandatory = True, values = BUILD_VARIANTS),
        "device_tree": attr.bool(
            doc = "True for the device kernel build, False for the base kernel build.",
        ),
    },
)

def define_mgk(
        name,
        defconfig,
        kleaf_modules,
        kleaf_eng_modules,
        kleaf_userdebug_modules,
        kleaf_user_modules,
        common_modules,
        common_eng_modules,
        common_userdebug_modules,
        common_user_modules,
        device_modules,
        platform_device_modules,
        device_eng_modules,
        platform_device_eng_modules,
        device_userdebug_modules,
        platform_device_userdebug_modules,
        device_user_modules,
        platform_device_user_modules,
        symbol_list,
        dtstree = None,
        dtbs = None):
    """Defines the kernel builds of a kernel_device_modules tree.

    Args:
        name: project name, e.g. `mgk_64_k66`
        defconfig: defconfig in `arch/arm64/configs`
        kleaf_modules: out-of-tree modules built in every variant
        kleaf_eng_modules: out-of-tree modules built in eng only
        kleaf_userdebug_modules: out-of-tree modules built in userdebug only
        kleaf_user_modules: out-of-tree modules built in user only
        common_modules: GKI modules of a user build
        common_eng_modules: kernel-6.6 modules of an eng build
        common_userdebug_modules: kernel-6.6 modules of a userdebug build
        common_user_modules: kernel-6.6 modules of a user build
        device_modules: kernel_device_modules modules built in every variant
        platform_device_modules: same, per platform
        device_eng_modules: kernel_device_modules modules built in eng only
        platform_device_eng_modules: same, per platform
        device_userdebug_modules: kernel_device_modules modules built in
            userdebug only
        platform_device_userdebug_modules: same, per platform
        device_user_modules: kernel_device_modules modules built in user only
        platform_device_user_modules: same, per platform
        symbol_list: KMI symbol list
        dtstree: optional `kernel_dtstree` holding the device trees
        dtbs: device trees to build from `dtstree`, e.g. `["mt6765.dtb"]`
    """
    overlays = [o for o in DEFCONFIG_OVERLAYS.split(" ") if o]
    dtbs = dtbs or []

    native.filegroup(
        name = "{}_sources".format(name),
        srcs = native.glob(
            ["**"],
            exclude = [
                ".*",
                ".*/**",
                "BUILD.bazel",
                "**/*.bzl",
                "build.config.*",
            ],
        ),
    )

    kleaf = {
        "eng": _customer_modules(kleaf_modules + kleaf_eng_modules),
        "userdebug": _customer_modules(kleaf_modules + kleaf_userdebug_modules),
        "user": _customer_modules(kleaf_modules + kleaf_user_modules),
    }
    device = {
        "eng": _existing_modules(device_modules, platform_device_modules) +
               _existing_modules(device_eng_modules, platform_device_eng_modules),
        "userdebug": _existing_modules(device_modules, platform_device_modules) +
                     _existing_modules(device_userdebug_modules, platform_device_userdebug_modules),
        "user": _existing_modules(device_modules, platform_device_modules) +
                _existing_modules(device_user_modules, platform_device_user_modules),
    }
    common = {
        "eng": common_eng_modules,
        "userdebug": common_userdebug_modules,
        "user": common_user_modules,
    }

    # Applied last to every build, and checked by Kleaf against the final
    # .config: the module signing policy and the key.
    module_signing_key_defconfig(
        name = "{}_module_signing_key_defconfig".format(name),
        key = MODULE_SIGNING_KEY,
        kernel_dir = KERNEL_DIR,
    )
    module_sig_defconfig_fragments = [
        MODULE_SIG_DEFCONFIG,
        ":{}_module_signing_key_defconfig".format(name),
    ]

    for variant in BUILD_VARIANTS:
        base = "{}_kernel_aarch64.{}".format(name, variant)
        device_build = "{}.{}".format(name, variant)

        _mgk_build_config(
            name = "{}_build_config.{}".format(name, variant),
            defconfig = defconfig,
            defconfig_overlays = overlays,
            variant = variant,
            device_tree = True,
        )
        _mgk_build_config(
            name = "kernel_aarch64_{}_build_config.{}".format(name, variant),
            defconfig = defconfig,
            defconfig_overlays = overlays,
            variant = variant,
            device_tree = False,
        )

        # Kernel image and GKI modules. A user kernel is a plain GKI kernel
        # (no Kconfig.ext), and its modules are the GKI ones. The image
        # embeds the certificate of the module signing key, and the GKI
        # modules are signed by make modules_install. sign-file and the
        # certificate sign the other modules, in signed_modules below.
        kernel_build(
            name = base,
            srcs = [
                "//{}:kernel_aarch64_sources".format(KERNEL_DIR),
                ":mgk_configs",
                MODULE_SIGNING_KEY,
            ],
            build_config = ":kernel_aarch64_{}_build_config.{}".format(name, variant),
            defconfig_fragments = module_sig_defconfig_fragments,
            kconfig_ext = None if variant == "user" else ":Kconfig.ext",
            make_goals = [
                "PAHOLE_FLAGS=--btf_gen_floats",
                "Image",
                "Image.lz4",
                "Image.gz",
                "modules",
            ],
            strip_modules = True,
            outs = DEFAULT_GKI_OUTS,
            implicit_outs = [
                "certs/signing_key.x509",
                "scripts/sign-file",
            ],
            module_outs = [] if variant == "user" else common[variant],
            module_implicit_outs = common_modules if variant == "user" else [],
            trim_nonlisted_kmi = False,
        )

        # MediaTek drivers and device trees, on top of the kernel above. Its
        # modules, and the out-of-tree modules built against it, are
        # stripped here and signed in signed_modules below.
        kernel_build(
            name = device_build,
            srcs = ["//{}:kernel_aarch64_sources".format(KERNEL_DIR), ":{}_sources".format(name)],
            outs = [".config"] + dtbs,
            module_outs = [] if variant == "user" else common[variant],
            module_implicit_outs = common[variant] if variant == "user" else [],
            build_config = ":{}_build_config.{}".format(name, variant),
            defconfig_fragments = module_sig_defconfig_fragments,
            kconfig_ext = ":Kconfig.ext",
            dtstree = dtstree if dtbs else None,
            make_goals = ["modules"] + dtbs,
            strip_modules = True,
            base_kernel = ":" + base,
            modules_prepare_force_generate_headers = True,
            kmi_symbol_list = symbol_list,
            trim_nonlisted_kmi = False,
            kmi_symbol_list_strict_mode = False,
            collect_unstripped_modules = True,
        )

        kernel_module(
            name = "{}_modules.{}".format(name, variant),
            srcs = [":{}_sources".format(name)],
            outs = device[variant],
            kernel_build = ":" + device_build,
        )

        kernel_modules_install(
            name = "{}_customer_modules_install.{}".format(name, variant),
            kernel_modules = [":{}_modules.{}".format(name, variant)] + [
                kleaf_module_target(m, name, variant)
                for m in kleaf[variant]
            ],
            kernel_build = ":" + device_build,
        )

        # Implicit outputs are not default outputs: list them explicitly.
        base_user_modules = []
        device_user_modules = []
        if variant == "user":
            base_user_modules = [":{}/{}".format(base, m) for m in common_modules]
            device_user_modules = [":{}/{}".format(device_build, m) for m in common_user_modules]

        signed_modules(
            name = "{}_signed_modules.{}".format(name, variant),
            srcs = [
                ":" + device_build,
                ":{}_customer_modules_install.{}".format(name, variant),
            ] + device_user_modules,
            key = MODULE_SIGNING_KEY,
            certificate = ":{}/certs/signing_key.x509".format(base),
            sign_file = ":{}/scripts/sign-file".format(base),
            config = ":{}/.config".format(device_build),
        )

        # Only signed modules: those of the kernel image build and the
        # signed ones, not the unsigned outputs of the device kernel build
        # and of the module install.
        copy_to_dist_dir(
            name = "{}_customer_dist.{}".format(name, variant),
            data = [
                ":" + base,
                ":{}/.config".format(device_build),
                ":{}_signed_modules.{}".format(name, variant),
            ] + [":{}/{}".format(device_build, dtb) for dtb in dtbs] + base_user_modules,
            flat = False,
        )
