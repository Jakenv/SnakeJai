#!/bin/bash
# Cross-build the x64 Windows game on macOS with Jai and Zig's MinGW toolchain.
set -euo pipefail
cd "$(dirname "$0")"
jai_root="${JAI_ROOT:-../../jai}"
out=dist/Windows
mkdir -p tmp "$out/font" "$out/textures"
# CrossOver on macOS requires forward-compatible OpenGL core contexts.
# Only override the GL module for this workspace. Keep the installed Jai files intact.
gl=.build/windows-modules/GL
mkdir -p "$gl"
cp "$jai_root"/modules/GL/*.jai "$gl/"
sed '/if debug .*WGL_CONTEXT_FLAGS_ARB/i\
            if !debug array_add(*attribs, cast(s32) WGL_CONTEXT_FLAGS_ARB, cast(s32) WGL_CONTEXT_FORWARD_COMPATIBLE_BIT_ARB);
' "$jai_root/modules/GL/GL.jai" > "$gl/GL.jai"
grep -q 'if !debug .*WGL_CONTEXT_FORWARD_COMPATIBLE_BIT_ARB' "$gl/GL.jai" || {
    echo 'Jai GL module changed. Check the context flags in build-windows.sh.' >&2
    exit 1
}
"$jai_root/bin/jai-macos" first.jai -optimized - -windows -forward-gl
archive=tmp/freetype.tar.gz
if [[ ! -f "$archive" ]]; then
    curl -fsSL https://codeload.github.com/freetype/freetype/tar.gz/refs/tags/VER-2-15-0 -o "$archive.part"
    mv "$archive.part" "$archive"
fi
echo "87c7f1f8699b91e89f773f7dcfa505b044e1dae67f62a55d4e29c3afdcac4fb8  $archive" | shasum -a 256 -c -
ft=tmp/freetype-VER-2-15-0
tar xzf "$archive" -C tmp
sources=()
while read -r name; do
    sources+=("$ft/$name")
done < <(awk '/^  src\/.*\.c$/ {print $1}' "$ft/CMakeLists.txt")
# LLVM emits the MSVC floating-point marker. MinGW needs a definition.
echo 'int _fltused = 0;' >tmp/flt.c
export ZIG_GLOBAL_CACHE_DIR="$PWD/tmp/zig"
zig cc -target x86_64-windows-gnu -O2 -Wl,--subsystem,windows -o "$out/snake.exe" \
    .build/snake.obj tmp/flt.c -DFT2_BUILD_LIBRARY -I"$ft/include" "${sources[@]}" \
    "$ft"/src/base/{ftdebug,ftsystem}.c "$jai_root/modules/stb_image/source/stb_image.c" \
    "$jai_root/modules/stb_image_resize/source/stb_image_resize.c" \
    -luser32 -ldbghelp -lopengl32 -lgdi32 -lshell32 -lwinmm -lws2_32
cp "$ft/docs/FTL.TXT" "$out/"
cp font/font.ttf "$out/font/"
cp textures/*.png "$out/textures/"
cat > "$out/PLAY.txt" <<'END'
Extract the whole folder and open snake.exe. Select Start with Enter.
Use the arrow keys to steer and Esc or F1 to pause or resume.
Every 10 points, dodge Viper's red beams and eat three gold diamonds.

Portions of this software are copyright The FreeType Project (www.freetype.org).
All rights reserved. FreeType 2.15.0 is included under the FreeType License.
END
(cd "$out" && zip -q -X -FS ../Snake-Windows-x64.zip snake.exe PLAY.txt FTL.TXT font/font.ttf textures/*.png)
