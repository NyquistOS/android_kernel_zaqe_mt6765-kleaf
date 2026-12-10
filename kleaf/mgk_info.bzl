# Copyright (C) 2026 The NyquistOS Project
# SPDX-License-Identifier: Apache-2.0

"""Repository exposing build settings to the kernel_device_modules tree.

kernel_device_modules-6.6/kernel/kleaf/mgk_64.bzl loads
`@mgk_info//:dict.bzl` to pick the module lists of the configured platform.
The values come from the environment of the repository rule, normally set
with `--repo_env` in device.bazelrc.
"""

_KEYS = [
    "DEFCONFIG_OVERLAYS",
]

def _mgk_info_impl(repository_ctx):
    content = ""
    for key in _KEYS:
        value = repository_ctx.os.environ.get(key, "").strip()
        content += "{} = {}\n".format(key, repr(value))
    repository_ctx.file("dict.bzl", content, executable = False)
    repository_ctx.file(
        "BUILD.bazel",
        'exports_files(["dict.bzl"], visibility = ["//visibility:public"])\n',
        executable = False,
    )

mgk_info = repository_rule(
    implementation = _mgk_info_impl,
    local = True,
    environ = _KEYS,
    doc = "Writes `dict.bzl` with the values of " + ", ".join(_KEYS) + ".",
)
