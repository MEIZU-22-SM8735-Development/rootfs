#!/usr/bin/env python3
"""Generate the Mesa 26.2.6 patch that adds the Adreno 825 device entry and the
linear-only shared-buffer policy.

This script runs on the host and produces mesa/mesa-a825-26.2.6.patch. It does no
cross compilation, it only edits text; the real check is running Mesa's own
`python3 freedreno_devices.py`, which regenerates a6xx_devices.h and needs no
aarch64 toolchain.

Usage:
    python3 gen-mesa-patch.py <mesa source root> <output.patch>
"""

import difflib
import pathlib
import sys

ENTRY = '''
# gen8_6_0 -- Adreno 825 (Meizu 22 / M2582).
#
# Upstream 26.2.6 has no entry for this part: the device table lists 810, 829,
# 830, 840, X2-85 and X2-90, so fd_dev_info() rejects the 825 and the loader
# silently falls back to llvmpipe.  The properties below are the ones the
# mesa-unified fork publishes for gen8_6_0 (branch turnip/gen8): a two-slice
# part with four CCUs, 64x32 tiles and 64 KiB of compute shared memory.
#
# Two ids, because the same part is reported two ways: Android/KGSL reports the
# bare 0x44030000, while mainline msm adds the slice count in bits 7:4 and the
# fuse field in bits 47:32 -- 0xffff on this board, whose speedbin cell is
# unprogrammed -- and so reports 0xffff44030020.  The second entry uses Mesa's
# own fuse and patch wildcards (freedreno_dev_info.c: dev_id_compare) so any
# slice/fuse combination of this part matches.
add_gpus([
        GPUId(chip_id=0x44030000, name="Adreno (TM) 825"), # KGSL
        GPUId(chip_id=0xffff440300ff, name="Adreno (TM) 825"), # msm
    ], A6xxGPUInfo(
        CHIP.A8XX,
        [a7xx_base, a7xx_gen3, a8xx_base, a8xx_gen1],
        num_ccu = 4,
        num_slices = 2,
        tile_align_w = 64,
        tile_align_h = 32,
        tile_max_w = 16416,
        tile_max_h = 16384,
        num_vsc_pipes = 32,
        cs_shared_mem_size = 64 * 1024,
        wave_granularity = 2,
        fibers_per_sp = 128 * 2 * 16,
        magic_regs = dict(),
        raw_magic_regs = a8xx_base_raw_magic_regs,
    ))

'''


def patch_devices(text):
    anchor = 'if __name__ == "__main__":'
    assert anchor in text, "main entry point at the end of the file not found"
    assert "Adreno (TM) 825" not in text, "already patched"
    head, tail = text.split(anchor, 1)
    return head + ENTRY.lstrip('\n') + anchor + tail


def patch_screen(text):
    """Advertise LINEAR only. UBWC/tiled3 render garbled on this board's display
    path, and kwin allocates dma-bufs with whatever modifier is advertised here.
    """
    old = """   const uint64_t all_modifiers[] = {
      DRM_FORMAT_MOD_LINEAR,
      DRM_FORMAT_MOD_QCOM_COMPRESSED,
      DRM_FORMAT_MOD_QCOM_TILED3,
   };"""
    new = """   const uint64_t all_modifiers[] = {
      DRM_FORMAT_MOD_LINEAR,
      /* M2582: UBWC/TILED3 presented, then rendered garbled on this board's
       * display path.  kwin allocates whatever modifier this reports, so only
       * LINEAR is advertised until the UBWC path is trusted end to end. */
   };"""
    assert old in text, "all_modifiers changed shape; review by hand"
    return text.replace(old, new, 1)


def patch_resource(text):
    """Keep exported allocations consistent with the LINEAR-only modifier list."""
    old = """   const bool can_explicit = has_explicit_modifier(modifiers, count);

   /* First, find all the conditions which would force us to linear */"""
    new = """   const bool can_explicit = has_explicit_modifier(modifiers, count);

   /* Match the LINEAR-only dma-buf modifier advertisement.  An implicit
    * modifier alongside LINEAR must not allow exported buffers to become
    * UBWC/TILED3: EGL consumers cannot attach those unadvertised layouts to
    * a framebuffer.  Private GPU resources can still use tiled layouts.
    */
   if (tmpl->bind & PIPE_BIND_SHARED) {
      if (!can_implicit &&
          !drm_find_modifier(DRM_FORMAT_MOD_LINEAR, modifiers, count))
         return FD_LAYOUT_ERROR;
      return FD_LAYOUT_LINEAR;
   }

   /* First, find all the conditions which would force us to linear */"""
    assert old in text, "get_best_layout changed; review the exported layout policy"
    return text.replace(old, new, 1)


def main():
    root = pathlib.Path(sys.argv[1])
    out = pathlib.Path(sys.argv[2])
    files = {
        'src/freedreno/common/freedreno_devices.py': patch_devices,
        'src/gallium/drivers/freedreno/freedreno_screen.c': patch_screen,
        'src/gallium/drivers/freedreno/freedreno_resource.c': patch_resource,
    }
    chunks = []
    for rel, fn in files.items():
        p = root / rel
        orig = p.read_text()
        new = fn(orig)
        diff = difflib.unified_diff(
            orig.splitlines(keepends=True), new.splitlines(keepends=True),
            fromfile=f'a/{rel}', tofile=f'b/{rel}')
        chunks.append(''.join(diff))
    out.write_text(''.join(chunks))
    print(f'wrote {out} ({out.stat().st_size} bytes)')


if __name__ == "__main__":
    main()
