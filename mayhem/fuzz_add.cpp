#include <fuzzer/FuzzedDataProvider.h>
#include <stdint.h>
#include <stdio.h>

#include <climits>

#include "fnvhash.h"

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
  FuzzedDataProvider provider(data, size);
  FnvHash fh;
  std::vector< unsigned char > buf = provider.ConsumeBytes< unsigned char >(4000);
  // buf.data(): &buf[0] on an empty vector binds a reference to NULL (UB in the harness itself).
  fh.add(buf.data(), buf.size());

  return 0;
}