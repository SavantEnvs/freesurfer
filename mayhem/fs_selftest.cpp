// Known-answer probe for mayhem/test.sh: reads a file through FreeSurfer's public readers and
// prints what it decoded, so test.sh can compare it with golden values.
//   fs_selftest vol <path>     -> "vol W H D F type=T sum=S v0=X vlast=Y"
//   fs_selftest label <path>   -> "label N x0 y0 z0"
//   fs_selftest lta <path>     -> "lta <first row of the matrix>"
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include "mri.h"
#include "label.h"
#include "transform.h"

int main(int argc, char **argv) {
  setenv("SURFER_SIDEDOOR", "1", 1);  // chklc()'s own bypass: no licence file in the image
  if (argc != 3) { fprintf(stderr, "usage: %s vol|label|lta <path>\n", argv[0]); return 2; }
  if (!strcmp(argv[1], "vol")) {
    MRI *mri = MRIread(argv[2]);
    if (!mri) return 1;
    double sum = 0;
    for (int f = 0; f < mri->nframes; f++)
      for (int z = 0; z < mri->depth; z++)
        for (int y = 0; y < mri->height; y++)
          for (int x = 0; x < mri->width; x++) sum += MRIgetVoxVal(mri, x, y, z, f);
    printf("vol %d %d %d %d type=%d sum=%.1f v0=%.1f vlast=%.1f\n", mri->width, mri->height, mri->depth,
           mri->nframes, mri->type, sum, MRIgetVoxVal(mri, 0, 0, 0, 0),
           MRIgetVoxVal(mri, mri->width - 1, mri->height - 1, mri->depth - 1, 0));
    MRIfree(&mri);
  } else if (!strcmp(argv[1], "label")) {
    LABEL *l = LabelRead(NULL, argv[2]);
    if (!l) return 1;
    printf("label %d %.2f %.2f %.2f\n", l->n_points, l->lv[0].x, l->lv[0].y, l->lv[0].z);
    LabelFree(&l);
  } else if (!strcmp(argv[1], "lta")) {
    LTA *lta = LTAreadEx(argv[2]);
    if (!lta) return 1;
    MATRIX *m = lta->xforms[0].m_L;
    printf("lta %.3f %.3f %.3f %.3f\n", *MATRIX_RELT(m, 1, 1), *MATRIX_RELT(m, 1, 2), *MATRIX_RELT(m, 1, 3),
           *MATRIX_RELT(m, 1, 4));
    LTAfree(&lta);
  } else {
    return 2;
  }
  return 0;
}
