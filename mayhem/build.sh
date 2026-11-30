#!/usr/bin/env bash
#
# mayhem/build.sh — build FreeSurfer's libutils (all file-format readers) with the fuzz flags, the
# libFuzzer harnesses on top of it, an instrumented mri_convert, and a normal-flags build for test.sh.
# Runs inside the commit image as `mayhem` in /mayhem; re-runnable and offline (every dependency is an
# apt package installed by mayhem/Dockerfile).
set -euo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${COVERAGE_FLAGS=}"
export SANITIZER_FLAGS DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"
M="$SRC/mayhem"

# Upstream's CMake, trimmed to the core (no GUIs, python, fortran tools, samseg, model downloads),
# against the system ITK 5.4 (needs C++17). Bundled C packages (nifti, minc, ...) trip clang-19's
# default-error C diagnostics; demote those to warnings.
CMAKE_OPTS=(
  -DMINIMAL=ON -DBUILD_GUIS=OFF -DBUILD_FORTRAN=OFF -DINSTALL_PYTHON_DEPENDENCIES=OFF
  -DDISTRIBUTE_FSPYTHON=OFF -DFSDEEPNET=OFF -DBUILD_FSBINDINGS=OFF -DINFANT_MODULE=OFF
  -DQATOOLS_MODULE=OFF -DINTEGRATE_SAMSEG=OFF -DMARTINOS_BUILD=OFF -DWARNING_AS_ERROR=OFF
  -DITK_SYSLIBS=ON -DITK_DIR=/usr/lib/x86_64-linux-gnu/cmake/ITK-5.4 -DCMAKE_CXX_STANDARD=17
)
CWARN="-Wno-error=int-conversion -Wno-error=incompatible-pointer-types -Wno-error=implicit-function-declaration -Wno-error=implicit-int"
# upstream links ITK's vnl only; libutils also needs ITKCommon (itk::Image) from the system ITK.
ITKLIBS="-lITKCommon-5.4 -litksys-5.4 -litkvnl_algo-5.4 -litkvnl-5.4 -litkv3p_netlib-5.4 -litkvcl-5.4 -litkdouble-conversion-5.4"
SYSLIBS="$ITKLIBS -lz -lm -lcrypt -lrt -ltiff -lpthread"

configure_and_build() {  # <build dir> <C/C++ flags>
  local b="$1" flags="$2"
  cmake -S "$SRC" -B "$b" "${CMAKE_OPTS[@]}" \
    -DCMAKE_C_FLAGS="$flags $CWARN" -DCMAKE_CXX_FLAGS="$flags" \
    -DCMAKE_CXX_STANDARD_LIBRARIES="$ITKLIBS" >"$b.cmake.log" 2>&1 || { cat "$b.cmake.log"; exit 1; }
  cmake --build "$b" -j"$MAYHEM_JOBS" --target utils mri_convert
}

fs_libs() {  # <build dir> — the static libs mri_convert links, in upstream's order
  local b="$1"
  echo "$b/utils/libutils.a $b/packages/jpeg/libjpeg.a $b/packages/xml2/libxml2.a $b/packages/minc/libminc.a" \
       "${NETCDF_LIB:-$b/packages/netcdf/libnetcdf.a} $b/packages/nrrdio/libnrrdio.a $b/packages/dicom/libdicom.a" \
       "$b/packages/cephes/libcephes.a $b/packages/nifti/libnifti.a $b/packages/dcm2niix/libdcm2niixfs.a" \
       "$b/packages/gifti/libgifti.a ${EXPAT_LIB:-$b/packages/expat/libexpat.a}"
}

# 1) the project with the fuzz flags (sanitizers + coverage edges for libFuzzer + DWARF 3)
FB="$M/build-fuzz"
mkdir -p "$FB"
# -fno-sanitize=null: MatrixAlloc() (utils/matrix.cpp:491) forms `&buf->matrix` from a NULL `buf` on
# every matrix allocation, so UBSan's null-member-access check halts on every input. It is an address
# computation, not a load; a real NULL dereference still faults and ASan reports it as SEGV.
# Only when sanitizers are on (an empty SANITIZER_FLAGS builds plain).
# -fno-sanitize=pointer-overflow: the bundled 2000s-era expat (packages/expat, used by the GIFTI
# reader) does `NULL + 0` arithmetic on every document (xmlparse.c:5958), a pattern later expat fixed.
NOSAN_NULL=""; [ -z "$SANITIZER_FLAGS" ] || NOSAN_NULL="-fno-sanitize=null,pointer-overflow"
configure_and_build "$FB" "$SANITIZER_FLAGS $NOSAN_NULL -fsanitize=fuzzer-no-link $DEBUG_FLAGS"
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS -c "$M/lsan_off.cc" -o "$FB/lsan_off.o"
# The mri_convert_ds file-input target: the instrumented mri_convert, relinked with CMake's own link
# line plus the LSan-off hook (-o last wins) -> /mayhem/mri_convert_fuzz.
( cd "$FB/mri_convert" && eval "$(cat CMakeFiles/mri_convert.dir/link.txt) $FB/lsan_off.o -o $SRC/mri_convert_fuzz" )

# The bundled expat (packages/expat, GIFTI's XML parser) also does `1 << 31` on a signed int in its
# hash/name tables on nearly every document (UBSan shift-base), fixed in later expat releases. Relax
# shift-base for those three expat files ONLY: rebuild them here with the same flags plus
# -fno-sanitize=shift-base and link that libexpat instead (libutils and every other package keep the
# check). BYTEORDER=1234 is upstream's x86_64 value (CMakeLists.txt).
EXPAT_LIB=""
if [ -n "$SANITIZER_FLAGS" ]; then
  EB="$FB/expat-relaxed"; mkdir -p "$EB"
  for f in xmlparse xmltok xmlrole; do
    $CC $SANITIZER_FLAGS $NOSAN_NULL -fno-sanitize=shift-base -fsanitize=fuzzer-no-link $DEBUG_FLAGS $CWARN \
        -DHAVE_EXPAT_CONFIG_H -DBYTEORDER=1234 -I"$SRC/packages/expat" \
        -c "$SRC/packages/expat/$f.c" -o "$EB/$f.o"
  done
  rm -f "$EB/libexpat.a"; ar rcs "$EB/libexpat.a" "$EB/xmlparse.o" "$EB/xmltok.o" "$EB/xmlrole.o"
  EXPAT_LIB="$EB/libexpat.a"
fi

# The bundled netCDF (packages/netcdf, the MINC reader's file layer) assembles big-endian words with
# `b[0] << 24` on a signed int (ncx.c get_ix_int:438, ncx_get_size_t:1732), so UBSan shift-base halts
# on any header byte >= 0x80 (every MINC header), and v1hpg.c's header reader memcpy()s zero bytes into
# a NULL buffer for every empty attribute (nonnull-attribute; a 0-length copy touches nothing). Relax
# those two checks for libnetcdf ONLY, the same way as expat:
# recompile its objects with CMake's own flags/defines/includes (flags.make) plus
# -fno-sanitize=shift-base,nonnull-attribute, and link that copy into the fuzz binaries.
NETCDF_LIB=""
if [ -n "$SANITIZER_FLAGS" ]; then
  NB="$FB/netcdf-relaxed"; ND="$FB/packages/netcdf/CMakeFiles/netcdf.dir"; mkdir -p "$NB"
  nflags=$(sed -n 's/^C_FLAGS = //p' "$ND/flags.make")
  ndefs=$(sed -n 's/^C_DEFINES = //p' "$ND/flags.make")
  nincs=$(sed -n 's/^C_INCLUDES = //p' "$ND/flags.make")
  nobjs=()
  for o in "$ND"/*.c.o; do
    f=$(basename "$o" .c.o)
    # shellcheck disable=SC2086
    eval "$CC $nflags $ndefs $nincs -fno-sanitize=shift-base,nonnull-attribute -c \"$SRC/packages/netcdf/$f.c\" -o \"$NB/$f.o\""
    nobjs+=("$NB/$f.o")
  done
  rm -f "$NB/libnetcdf.a"; ar rcs "$NB/libnetcdf.a" "${nobjs[@]}"
  NETCDF_LIB="$NB/libnetcdf.a"
fi

INC=(-I"$SRC/include" -I"$FB/utils" -I"$FB/include" -isystem /usr/include/ITK-5.4
     -I"$SRC/packages/nifti" -I"$SRC/packages/gifti" -I"$SRC/packages/minc" -I"$SRC/packages/netcdf")
$CC  $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$FB/standalone_main.o"

# 2) the reader harnesses: name kind extension
while read -r name kind ext; do
  [ -n "$name" ] || continue
  $CXX -std=c++17 $SANITIZER_FLAGS $DEBUG_FLAGS -DFS_KIND="$kind" -DFS_EXT="\"$ext\"" "${INC[@]}" \
       -c "$M/fuzz_reader.cpp" -o "$FB/$name.o"
  # shellcheck disable=SC2046
  $CXX $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE "$FB/$name.o" "$FB/lsan_off.o" \
       $(fs_libs "$FB") $SYSLIBS -o "$SRC/$name"
  # shellcheck disable=SC2046
  $CXX $SANITIZER_FLAGS $DEBUG_FLAGS "$FB/$name.o" "$FB/standalone_main.o" "$FB/lsan_off.o" \
       $(fs_libs "$FB") $SYSLIBS -o "$SRC/$name-standalone"
done <<'LIST'
fuzz_mriread_nii 1 .nii
fuzz_mriread_mgh 1 .mgh
fuzz_mriread_mgz 1 .mgz
fuzz_mrisread 2
fuzz_mrisread_gii 2 .gii
fuzz_label 3 .label
fuzz_transform_lta 4 .lta
fuzz_ctab 5 .txt
fuzz_mriread_mnc 1 .mnc
fuzz_mriread_dcm 1 .dcm
fuzz_fsgd 6 .fsgd
fuzz_curv 7
fuzz_annot 8 .annot
fuzz_m3z 10 .m3z
fuzz_matlab 12 .mat
LIST

# 3) legacy targets: FnvHash::add (header-only) and the xmlToHtml help-text converter
$CXX -std=c++17 $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE -I"$SRC/include" \
     "$M/fuzz_add.cpp" "$FB/lsan_off.o" -o "$SRC/fuzz_add"
$CXX -std=c++17 $SANITIZER_FLAGS $DEBUG_FLAGS -I"$SRC/include" \
     "$M/fuzz_add.cpp" "$FB/standalone_main.o" "$FB/lsan_off.o" -o "$SRC/fuzz_add-standalone"
# xmlToHtml.cpp is plain C (upstream builds it with g++ -fpermissive, which clang lacks): compile as C.
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -w -x c -I/usr/include/libxml2 -c "$SRC/utils/xmlToHtml.cpp" -o "$FB/xmlToHtml.o"
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS "$FB/xmlToHtml.o" "$FB/lsan_off.o" -lxml2 -o "$SRC/xmlToHtml"

# 4) the test/oracle build: normal flags, its own tree (stock expat/netcdf: the relaxed copies are
# for build-fuzz only)
EXPAT_LIB=""; NETCDF_LIB=""
TB="$M/build-test"
mkdir -p "$TB"
configure_and_build "$TB" "-O1 $COVERAGE_FLAGS"
INC_T=(-I"$SRC/include" -I"$TB/utils" -I"$TB/include" -isystem /usr/include/ITK-5.4
       -I"$SRC/packages/nifti" -I"$SRC/packages/gifti" -I"$SRC/packages/minc" -I"$SRC/packages/netcdf")
# shellcheck disable=SC2046
$CXX -std=c++17 -O1 $COVERAGE_FLAGS "${INC_T[@]}" "$M/fs_selftest.cpp" $(fs_libs "$TB") $SYSLIBS \
     -o "$TB/fs_selftest"
