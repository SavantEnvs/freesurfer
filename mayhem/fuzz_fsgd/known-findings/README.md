# fuzz_fsgd — known findings

Reproducers for `/mayhem/fuzz_fsgd-standalone <file>` (`gdfRead()`).

## count-items-overread/crash.fsgd — stack-buffer-overflow (read)
- **Input:** an ordinary two-class FSGD file (the target's original seed); any `Variables` or `Input`
  line that does not end in a blank triggers it.
- **Cause:** `gdfCountItemsInString()` (`utils/fsgdf.cpp:879`) skips the last item with
  `while (!isblank(str[n])) n++;`, which does not stop at `'\n'` or `'\0'`, so it reads past the end of
  `gdfCountItemsOnLine()`'s `tmpstr[10000]` stack buffer.
- **Impact:** every well-formed FSGD file read by `mri_glmfit` and friends reads out of bounds.
- **Fix:** `while (str[n] && !isblank(str[n]) && str[n] != '\n' && str[n] != '\r') n++;`.

The shipped seed (`mayhem/fuzz_fsgd/testsuite/two-class.fsgd`) is the same file with a trailing blank
on every line, so it parses through the class, variable and input sections.
