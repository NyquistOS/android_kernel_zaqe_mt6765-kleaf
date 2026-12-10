# Copyright (C) 2026 The NyquistOS Project
# SPDX-License-Identifier: Apache-2.0

"""Module signing with a key of the builder's own.

The key comes from the `@kernel_module_signing_key` repository
(`kleaf/module_signing_key.bzl`). Nothing here is specific to the MediaTek
kernel trees:

- `module_signing_key_defconfig` writes the defconfig fragment that points
  `CONFIG_MODULE_SIG_KEY` at the key. Pass it to `kernel_build` in
  `defconfig_fragments`, and the key itself in `srcs` of the `kernel_build`
  that builds the kernel image: the image then embeds the certificate of
  the key, and `make modules_install` signs the modules of that build.
- `signed_modules` signs modules built outside the kernel image build:
  those of a mixed (`base_kernel`) build and `kernel_module`s. Kbuild
  cannot sign them, as their kernel output trees have no
  `certs/signing_key.x509`; the GKI convention leaves them unsigned, which
  only works with `CONFIG_MODULE_SIG_PROTECT`.

Kleaf's own `kernel_build(module_signing_key = ...)` is not used: it sets
`CONFIG_MODULE_SIG_KEY` to the absolute path of the key, which then ends
up in the `.config` and, with `CONFIG_IKCONFIG`, in the kernel image.
"""

load("//build/kernel/kleaf:hermetic_tools.bzl", "hermetic_toolchain")

def _module_signing_key_defconfig_impl(ctx):
    # Kbuild looks the key up relative to the kernel source tree.
    to_root = "/".join([".."] * len(ctx.attr.kernel_dir.split("/")))
    out = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(
        output = out,
        content = "CONFIG_MODULE_SIG_KEY=\"{}/{}\"\n".format(to_root, ctx.file.key.path),
    )
    return DefaultInfo(files = depset([out]))

module_signing_key_defconfig = rule(
    implementation = _module_signing_key_defconfig_impl,
    doc = """Writes a defconfig fragment setting `CONFIG_MODULE_SIG_KEY` to `key`.

The path is relative to the kernel source tree, so it resolves in any
sandbox and does not leak the location of the key into the kernel.""",
    attrs = {
        "key": attr.label(
            mandatory = True,
            allow_single_file = True,
            doc = "The module signing key, e.g. `@kernel_module_signing_key//:signing_key.pem`.",
        ),
        "kernel_dir": attr.string(
            mandatory = True,
            doc = "The kernel source tree, relative to the top of the checkout, e.g. `kernel-6.6`.",
        ),
    },
)

def _signed_modules_impl(ctx):
    modules = {}
    for target in ctx.attr.srcs:
        for module in target.files.to_list():
            if module.extension != "ko":
                continue
            if module.basename in modules:
                fail("{}: {} is built twice: {} and {}".format(
                    ctx.label,
                    module.basename,
                    modules[module.basename].path,
                    module.path,
                ))
            modules[module.basename] = module
    if not modules:
        fail("{}: no modules in srcs".format(ctx.label))

    outs = []
    pairs = []
    for name in sorted(modules.keys()):
        out = ctx.actions.declare_file("{}/{}".format(ctx.label.name, name))
        outs.append(out)
        pairs.append("{} {}".format(modules[name].path, out.path))
    module_list = ctx.actions.declare_file("{}_modules.txt".format(ctx.label.name))
    ctx.actions.write(output = module_list, content = "\n".join(pairs) + "\n")

    hermetic_tools = hermetic_toolchain.get(ctx)
    command = hermetic_tools.setup + """
        set -e -o pipefail
        # sign-file is a host program of the kernel build, linked against the
        # prebuilt host libraries, as in Kleaf's kernel build environment.
        export LD_LIBRARY_PATH=$(realpath {libs_dir})
        hash=$(sed -n -e 's/^CONFIG_MODULE_SIG_HASH="\\(.*\\)"$/\\1/p' {config})
        if [[ -z "${{hash}}" ]]; then
            echo "ERROR: {label}: no CONFIG_MODULE_SIG_HASH in {config}" >&2
            exit 1
        fi
        while read -r src dst; do
            cp "${{src}}" "${{dst}}"
            chmod u+w "${{dst}}"
            {sign_file} "${{hash}}" {key} {certificate} "${{dst}}"
        done < {module_list}
    """.format(
        certificate = ctx.file.certificate.path,
        config = ctx.file.config.path,
        key = ctx.file.key.path,
        label = ctx.label,
        libs_dir = ctx.files._libs[0].dirname,
        module_list = module_list.path,
        sign_file = ctx.file.sign_file.path,
    )

    ctx.actions.run_shell(
        mnemonic = "SignModules",
        inputs = depset(
            [ctx.file.certificate, ctx.file.config, ctx.file.key, module_list] + modules.values(),
            transitive = [depset(ctx.files._libs)],
        ),
        tools = depset([ctx.file.sign_file], transitive = [hermetic_tools.deps]),
        outputs = outs,
        command = command,
        progress_message = "Signing {} modules %{{label}}".format(len(outs)),
    )
    return DefaultInfo(files = depset(outs))

signed_modules = rule(
    implementation = _signed_modules_impl,
    doc = """Signs the modules of `srcs` with the module signing key.

Each module is signed as `make modules_install` signs modules, with the
`scripts/sign-file` and the `certs/signing_key.x509` of the kernel image
build and the hash algorithm of `CONFIG_MODULE_SIG_HASH`. The outputs are
`<name>/<module>.ko`; two modules of the same file name are an error.
Modules are signed as they are: strip them before, in the `kernel_build`
(`strip_modules = True`), as stripping drops the signature.""",
    attrs = {
        "srcs": attr.label_list(
            mandatory = True,
            allow_files = True,
            doc = "Targets whose `.ko` files are signed: `kernel_build`s, `kernel_module`s, `kernel_modules_install`s.",
        ),
        "key": attr.label(
            mandatory = True,
            allow_single_file = True,
            doc = "The module signing key.",
        ),
        "certificate": attr.label(
            mandatory = True,
            allow_single_file = True,
            doc = "`certs/signing_key.x509` of the kernel image build: the certificate the kernel trusts.",
        ),
        "sign_file": attr.label(
            mandatory = True,
            allow_single_file = True,
            doc = "`scripts/sign-file` of the kernel image build.",
        ),
        "config": attr.label(
            mandatory = True,
            allow_single_file = True,
            doc = "`.config` of the build of the modules, for `CONFIG_MODULE_SIG_HASH`.",
        ),
        "_libs": attr.label(
            default = "//prebuilts/kernel-build-tools:linux-x86-libs",
        ),
    },
    toolchains = [hermetic_toolchain.type],
)
