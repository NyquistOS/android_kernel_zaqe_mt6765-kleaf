# Copyright (C) 2026 The NyquistOS Project
# SPDX-License-Identifier: Apache-2.0

# Kleaf workspace of the NyquistOS MT6765 kernel. The manifest links this
# file to WORKSPACE at the top of the checkout.

load("//build/kernel/kleaf:workspace.bzl", "define_kleaf_workspace")

define_kleaf_workspace(common_kernel_package = "@//kernel-6.6")

load("//build/bazel_mgk_rules:kleaf/mgk_info.bzl", "mgk_info")

mgk_info(name = "mgk_info")

# The module signing key, from --repo_env=KERNEL_MODULE_SIGNING_KEY.
load("//build/bazel_mgk_rules:kleaf/module_signing_key.bzl", "module_signing_key")

module_signing_key(name = "kernel_module_signing_key")

# Optional epilog for analysis testing.
load("//build/kernel/kleaf:workspace_epilog.bzl", "define_kleaf_workspace_epilog")

define_kleaf_workspace_epilog()
