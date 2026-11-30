// libFuzzer harness for FreeSurfer's public file readers (libutils).
//
// Every FreeSurfer reader takes a PATH and picks the format from the file
// name (mri_identify(): extension first, then content), so the input is
// written to a scratch file with the extension FS_EXT and handed to the
// public entry point selected by FS_KIND at compile time:
//   1 MRIread        volumes (.nii, .mgh, .mgz, .nrrd, ...)
//   2 MRISread       surfaces (binary tri/quad when no extension, .gii, ...)
//   3 LabelRead      .label
//   4 TransformRead  .lta (byte 0 = framing mode, see below)
//   5 CTABreadASCII  colour lookup tables
//   6 gdfRead        FSGD group-descriptor files (.fsgd)
//   7 MRISreadCurvatureFile  binary curvature/overlay files, onto a 4-vertex surface
//   8 MRISreadAnnotation     .annot files, onto the same surface
//  10 GCAMread       morph/warp files (.m3z)
//  12 MatlabRead     MATLAB v4 .mat matrices
// Kinds 7 and 8 need a surface to read into: a fixed tetrahedron (kTetra, the
// fuzz_mrisread seed) is written once at start-up and re-read per input with
// MRISread, so no state carries over between inputs.
//
// ErrorExit()/fs::fatal() call exit() by default; the library's own switch
// throwExceptions(true) turns them into a thrown int, which we catch: a
// rejected file is not a finding. Memory errors still abort under ASan/UBSan.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <string>

#include "log.h"
#include "diag.h"
#include "mri.h"
#include "mrisurf.h"
#include "label.h"
#include "transform.h"
#include "colortab.h"
#include "fsgdf.h"
#include "gca.h"
#include "gcamorph.h"
#include "matfile.h"

#ifndef FS_KIND
#error "define FS_KIND"
#endif
#ifndef FS_EXT
#define FS_EXT ""
#endif

static std::string g_path;
#if FS_KIND == 7 || FS_KIND == 8
static std::string g_surf;
// mayhem/fuzz_mrisread/testsuite/lh.tetra: triangle surface, 4 vertices, 4 faces.
static const unsigned char kTetra[] = {
0xff,0xff,0xfe,0x63,0x72,0x65,0x61,0x74,0x65,0x64,0x20,0x62,0x79,0x20,0x66,0x75,
0x7a,0x7a,0x20,0x6f,0x6e,0x20,0x74,0x6f,0x64,0x61,0x79,0x0a,0x0a,0x00,0x00,0x00,
0x04,0x00,0x00,0x00,0x04,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,
0x00,0x41,0x20,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,
0x00,0x41,0x20,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,
0x00,0x41,0x20,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x02,0x00,0x00,0x00,
0x01,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x01,0x00,0x00,0x00,0x03,0x00,0x00,0x00,
0x00,0x00,0x00,0x00,0x03,0x00,0x00,0x00,0x02,0x00,0x00,0x00,0x01,0x00,0x00,0x00,
0x02,0x00,0x00,0x00,0x03,
};
#endif

extern "C" int LLVMFuzzerInitialize(int *argc, char ***argv) {
  (void)argc; (void)argv;
  throwExceptions(true);
  // chklc() (the licence check several readers call) exits without a licence file; this is
  // the library's own bypass switch (utils/chklc.cpp), so parsing is reached license-free.
  setenv("SURFER_SIDEDOOR", "1", 1);
  const char *tmp = getenv("TMPDIR");
  std::string tmpl = std::string(tmp && *tmp ? tmp : "/tmp") + "/fsfuzz.XXXXXX";
  char *dir = mkdtemp(&tmpl[0]);
  if (!dir) abort();
  // "lh." prefix: surface readers look at it; harmless for the others.
  g_path = std::string(dir) + "/lh.input" FS_EXT;
#if FS_KIND == 7 || FS_KIND == 8
  g_surf = std::string(dir) + "/lh.tetra";
  FILE *sf = fopen(g_surf.c_str(), "wb");
  if (!sf || fwrite(kTetra, 1, sizeof kTetra, sf) != sizeof kTetra) abort();
  fclose(sf);
#endif
  return 0;
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
  FILE *f = fopen(g_path.c_str(), "wb");
  if (!f) abort();
#if FS_KIND == 4
  // .lta: byte 0 selects how the rest becomes the file.
  //   0xFF  raw: data[1:] is the whole file (reaches every header path, incl. a missing
  //         "nxforms" line, see mayhem/fuzz_transform_lta/known-findings/).
  //   else  framed: a "type = <b&7>" / "nxforms = <(b>>3)&3>" header, then data[1:] as the body
  //         (mean/sigma/matrix, src/dst volume info, subject/fscale extras).
  // Without the framed mode nearly every 1-byte input is a one-line file that crashes
  // ltaReadFileEx() at once, so Mayhem's startup probe never gets past 5 executions.
  if (size) {
    if (data[0] != 0xFF)
      fprintf(f, "type      = %d\nnxforms   = %d\n", data[0] & 7, (data[0] >> 3) & 3);
    if (size > 1 && fwrite(data + 1, 1, size - 1, f) != size - 1) abort();
  }
#else
  if (size && fwrite(data, 1, size, f) != size) abort();
#endif
  fclose(f);

  try {
#if FS_KIND == 1
    MRI *mri = MRIread(g_path.c_str());
    if (mri) MRIfree(&mri);
#elif FS_KIND == 2
    MRI_SURFACE *mris = MRISread(g_path.c_str());
    if (mris) MRISfree(&mris);
#elif FS_KIND == 3
    LABEL *l = LabelRead(NULL, g_path.c_str());
    if (l) LabelFree(&l);
#elif FS_KIND == 4
    TRANSFORM *t = TransformRead(g_path.c_str());
    if (t) TransformFree(&t);
#elif FS_KIND == 5
    COLOR_TABLE *ct = CTABreadASCII(g_path.c_str());
    if (ct) CTABfree(&ct);
#elif FS_KIND == 6
    FSGD *gd = gdfRead(g_path.c_str(), NULL, 0);
    if (gd) gdfFree(&gd);
#elif FS_KIND == 10
    GCA_MORPH *gcam = GCAMread(g_path.c_str());
    if (gcam) GCAMfree(&gcam);
#elif FS_KIND == 12
    MATRIX *m = MatlabRead(g_path.c_str());
    if (m) MatrixFree(&m);
#elif FS_KIND == 7 || FS_KIND == 8
    MRI_SURFACE *mris = MRISread(g_surf.c_str());
    if (!mris) abort();  // the fixed surface must always load
    try {
#if FS_KIND == 7
      MRISreadCurvatureFile(mris, g_path.c_str());
#else
      MRISreadAnnotation(mris, g_path.c_str());
#endif
    } catch (int) {
    }
    MRISfree(&mris);
#endif
  } catch (int) {
  }
  unlink(g_path.c_str());
  return 0;
}
