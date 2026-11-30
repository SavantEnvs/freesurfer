# mri_convert_ds — known findings

Reproducers for `/mayhem/mri_convert_fuzz --downsample 2 2 2 <file> out.mgz` (run in a writable
directory, `SURFER_SIDEDOOR=1`).

## odd-dim-downsample/crash.mgh — heap-buffer-overflow (read)
- **Input:** a valid 4x3x2 uchar MGH volume (the target's original seed).
- **Cause:** `MRIdownsampleN()` sizes the output with `ceil(src->dim / F)` (`utils/mri.cpp:7814-7816`;
  its divisibility checks are disabled) and then averages every `Fc x Fr x Fs` block of the input
  (`:7864`) without clipping the last block to the volume, so on a dimension that is not a multiple of the
  factor (height 3 with factor 2) `MRIgetVoxVal()` (`utils/mri.cpp:1650`) reads one slice row past the
  end of the row buffer.
- **Impact:** `mri_convert --downsample` reads out of bounds on any volume whose size is not divisible by
  the factor (upstream fix `fb7d6e85ca` covered factors < 1 only).
- **Fix:** bound the inner loops by the source width/height/depth, or restore the divisibility check.
