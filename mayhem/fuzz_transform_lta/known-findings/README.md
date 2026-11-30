# fuzz_transform_lta — known findings

Reproducers for `/mayhem/fuzz_transform_lta-standalone <file>` (byte 0 `0xFF` = raw file mode, see
`mayhem/fuzz_reader.cpp`). Both are upstream bugs in the LTA reader reached through `TransformRead()`.

## nxforms-line-missing/crash.bin — NULL pointer read (SEGV)
- **Cause:** `ltaReadFileEx()` (`utils/transform.cpp:3132-3133`) calls `fgetl()` for the `nxforms`
  line and passes the result to `sscanf()` without checking it; a file with a single non-comment line
  makes `fgetl()` return NULL. (`nxforms`/`type` are also left uninitialised when `sscanf` fails.)
- **Impact:** any one-line `.lta` crashes every FreeSurfer tool that reads a transform.
- **Fix:** `if (cp == NULL) { fclose(fp); ErrorReturn(NULL, (ERROR_BADFILE, "...")); }` after the second
  `fgetl()`, and initialise `type`/`nxforms`.

## volgeom-eq-overflow/crash.bin — stack-buffer-overflow
- **Cause:** `VOL_GEOM::read()` (`utils/vol_geom.cpp:230` and the following `sscanf`s) scans the
  second token of every "src/dst volume info" line with an unbounded `%s` into `char eq[2]`; a token of
  two or more characters (`valid ======== 1`) overflows the stack buffer.
- **Impact:** stack memory corruption from a crafted `.lta` (also `.m3z`/surface tags that embed volume
  geometry through the same reader).
- **Fix:** bound the conversions (`%63s %1s`) or enlarge `eq` and use widths.
