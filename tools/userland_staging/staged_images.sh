# Sourced (not run) by weak_def_audit.sh (bind_target_audit.sh has its own
# find-based sweep, from the DAR-447 follow-up), from
# tools/userland_staging/.
#
# staged_images [DYLIB|EXECUTE|BUNDLE]: print every (or only that kind of)
# Mach-O executable, dylib and bundle in the explicitly staged Darwin
# install trees that an image assembly step may copy onto the SD image,
# one path per line. Audit complete staged roots as well as top-level
# system dylibs; a clean system-dylib sweep alone is not sufficient.
#
# Symlinks are skipped (find -type f) so a versioned dylib is audited once.
# Object files, host tools (non-arm64, or arm64 with LC_BUILD_VERSION
# platform 1 = macOS) and anything that is not 64-bit Mach-O are skipped.
staged_images() {
    local f kind="${1:-EXECUTE|DYLIB|BUNDLE}"
    find libc_build/*/root libc_build/*/*/root libc_build/*/bin -type f 2>/dev/null |
        sort |
        while IFS= read -r f; do
            [ "$(od -An -N4 -tx1 "$f" 2>/dev/null | tr -d ' \n')" = "cffaedfe" ] || continue
            otool -hv "$f" 2>/dev/null | grep -qE "ARM64 .* ($kind) " || continue
            otool -l "$f" 2>/dev/null | grep -q '^ *platform 1$' && continue
            printf '%s\n' "$f"
        done
}
