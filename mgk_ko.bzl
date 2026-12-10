# Copyright (C) 2026 The NyquistOS Project
# SPDX-License-Identifier: Apache-2.0

"""Out-of-tree modules of a MediaTek kernel.

`define_mgk_ko` is called from the BUILD.bazel files under
`vendor/mediatek/kernel_modules`. It defines one `kernel_module` per
project and build variant, named `<name>.<project>.<version>.<variant>`
(see `kleaf_module_target` in `mgk.bzl`), built against the device kernel
build `//kernel_device_modules-<version>:<project>.<variant>`.
"""

load("//build/kernel/kleaf:kernel.bzl", "kernel_module")
load(
    ":mgk.bzl",
    "BUILD_VARIANTS",
    "DEVICE_MODULES_DIR",
    "MGK_PROJECTS",
    "kleaf_module_target",
)

def define_mgk_ko(
        name,
        srcs = None,
        outs = None,
        deps = []):
    """Defines an out-of-tree module for every project and build variant.

    Args:
        name: module name
        srcs: sources; default is every C file, header, Kbuild and Makefile
            of the package
        outs: modules built; default is `<name>.ko`
        deps: other define_mgk_ko modules this one uses symbols from, as
            labels without the project and variant suffix
    """
    if srcs == None:
        srcs = native.glob(
            [
                "**/*.c",
                "**/*.h",
                "**/Kbuild",
                "**/Makefile",
            ],
            exclude = [
                ".*",
                ".*/**",
            ],
        )
    if outs == None:
        outs = [name + ".ko"]

    for project in MGK_PROJECTS:
        for variant in BUILD_VARIANTS:
            kernel_module(
                name = kleaf_module_target(name, project, variant),
                srcs = srcs,
                outs = outs,
                kernel_build = "//{}:{}.{}".format(DEVICE_MODULES_DIR, project, variant),
                deps = ["//{}:{}_modules.{}".format(DEVICE_MODULES_DIR, project, variant)] + [
                    kleaf_module_target(dep, project, variant)
                    for dep in deps
                ],
            )
