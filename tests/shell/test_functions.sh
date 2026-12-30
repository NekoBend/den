#!/usr/bin/env bash
# test_functions.sh — Tests for functions.sh (bash/zsh) and functions.ps1 (pwsh).
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/helpers.sh"

HELPERS_SH="$DOTFILES/shell/posix/_helpers.sh"
FUNCTIONS_SH_GUARDED="$DOTFILES/shell/posix/functions.sh"
FUNCTIONS_SH="$TESTTMP/functions_test.sh"
HELPERS_PS1="$DOTFILES/shell/pwsh/_helpers.ps1"
FUNCTIONS_PS1="$DOTFILES/shell/pwsh/functions.ps1"

make_noninteractive_source_copy "$FUNCTIONS_SH_GUARDED" "$FUNCTIONS_SH"
# snippet.sh, for the cd cases a snippet runs.
SNIPPET_SH="$TESTTMP/snippet_test.sh"
make_noninteractive_source_copy "$DOTFILES/shell/posix/snippet.sh" "$SNIPPET_SH"

# PowerShell functions.ps1 now depends on _helpers.ps1 (Initialize-Cache).
# Create a combined PS1 that loads helpers first. It loads as an interactive
# session does: den's cd exists only there.
FUNCTIONS_PS1_COMBINED="$TESTTMP/functions_combined.ps1"
{
    echo "\$env:_DEN_FORCE_INTERACTIVE = '1'"
    echo ". '$HELPERS_PS1'"
    cat "$FUNCTIONS_PS1"
} > "$FUNCTIONS_PS1_COMBINED" || abort_suite "cannot write $FUNCTIONS_PS1_COMBINED"
# Written by the Windows PowerShell 5.1 archive case.
FUNCTIONS_PS1_DESKTOP="$TESTTMP/functions_desktop.ps1"

# functions.ps1's Initialize-Cache 'zoxide' writes the zoxide init cache to
# pwsh's LocalApplicationData, which is XDG_DATA_HOME off Windows, and zoxide
# keeps its database there too: so a run never writes the real
# ~/.local/share/shell-cache or ~/.local/share/zoxide. In TESTTMP, not WORK:
# setup_fixtures empties WORK, and .NET answers an empty LocalApplicationData
# for a directory that is gone (see assert_pwsh_data_private).
export XDG_DATA_HOME="$TESTTMP/xdg"
mkdir -p "$XDG_DATA_HOME"

# =============================================================================
# Helper: create a known test file for hash tests
# =============================================================================
setup_hash_file() {
    echo -n "test content" > "$WORK/hashfile.txt"
}

# Expected hashes of "test content" (no trailing newline)
EXPECTED_MD5="9473fdd0d880a43c21b7778d34872157"
EXPECTED_SHA256="6ae8a75555209fd6c44157c0aed8016e763ff435a19cf186f76863140143ff72"
EXPECTED_SHA512="0cbf4caef38047bba9a24e621a961484e5d2a92176a859e7eb27df343dd34eb98d538a6c5f4da1ce302ec250b821cc001e46cc97a704988297185a4df7e99602"

# A source file whose NAME is a GNU tar option: --checkpoint-action=exec=CMD
# makes tar run CMD, so while archive() passed sources on without an
# end-of-options marker, `archive out.tgz *` in a directory holding such a
# file handed the archiver arbitrary command execution.
CRAFTED_SRC='--checkpoint-action=exec=touch pwned'
CRAFTED_TRIGGER='--checkpoint=1'

setup_crafted() {
    rm -rf "${WORK:?}"/*
    mkdir -p "$WORK/crafted"
    # Both names are needed for the exec to fire: --checkpoint=1 turns
    # checkpointing on, --checkpoint-action says what to run at each one. They
    # sort before bait.txt, so nothing benign precedes them in the glob and
    # bait.txt is the operand that makes tar write (and checkpoint) at all.
    : > "$WORK/crafted/$CRAFTED_TRIGGER"
    : > "$WORK/crafted/$CRAFTED_SRC"
    echo bait > "$WORK/crafted/bait.txt"
}

# A file whose name contains PowerShell wildcard characters, next to the file
# that name would match if it were read as a wildcard instead of literally.
setup_wildcard() {
    rm -rf "${WORK:?}"/*
    mkdir -p "$WORK/wild"
    printf 'real'  > "$WORK/wild/f[1].txt"
    printf 'decoy' > "$WORK/wild/f1.txt"
}

# What an archiver is actually handed cannot be read off the extracted result,
# so these cases run against stub archivers on PATH that record their argv.
# 7z is not in tests/shell/Dockerfile (the CI test image), which is the other
# reason its branches need a stub at all.
#
# The names being defended against: every one of these tools reads a leading
# '-' as a switch, and 7z additionally reads a leading '@' as a LISTFILE — it
# would act on the paths named INSIDE that file rather than on the file
# itself. The 7z branches have no '--' marker to fall back on, so both forms
# must reach them already neutralised with './'.
STUB_ARGV="$WORK/stub-argv.txt"

setup_archiver_stubs() {
    rm -rf "${WORK:?}"/*
    mkdir -p "$WORK/stubbin" "$WORK/stubsrc"
    # sources for archive(), and archives for extract(), one per branch shape
    # a stub can observe (the .zip branch is a cmdlet on pwsh, so it is not
    # one of them)
    : > "$WORK/stubsrc/-x"
    : > "$WORK/stubsrc/@list"
    : > "$WORK/stubsrc/-x.7z"
    : > "$WORK/stubsrc/@a.7z"
    : > "$WORK/stubsrc/-x.tar.gz"
    : > "$WORK/stubsrc/-x.gz"
    : > "$WORK/stubsrc/-x.rar"
    # `7z a <out>` also creates <out>, as the real one does, so archive's
    # publish step after it has a file to work with.
    for _stub in 7z tar gzip unrar; do
        cat > "$WORK/stubbin/$_stub" <<STUB
#!/bin/sh
printf '%s\n' "\$@" > '$STUB_ARGV'
if [ "\$1" = a ]; then : > "\$2"; fi
STUB
        chmod +x "$WORK/stubbin/$_stub"
    done
    unset _stub
    rm -f "$STUB_ARGV"
}

# A single-file compression fixture: one payload in its own directory, plus an
# empty dir to use as a PATH with none of the compressors on it. The payload is
# random BYTES, not text, because the pwsh branch sends the compressor's stdout
# through a redirection: a text fixture would not catch it if those bytes were
# ever re-encoded on the way to the file. $PAYLOAD_SHA is recomputed here so a
# round trip is checked against the exact source that went in.
PAYLOAD_SHA=""
setup_single_file() {
    rm -rf "${WORK:?}"/*
    mkdir -p "$WORK/one" "$WORK/nobin"
    head -c 65536 /dev/urandom > "$WORK/one/payload.bin"
    PAYLOAD_SHA=$(sha256sum "$WORK/one/payload.bin" | cut -d' ' -f1)
}

# The single-file formats, and the tool each direction shells out to, so the
# missing-tool cases can assert the binary that branch actually names.
SINGLE_FMTS="gz bz2 xz zst"
single_tools() {
    case "$1" in
        gz)  CTOOL=gzip;  DTOOL=gunzip  ;;
        bz2) CTOOL=bzip2; DTOOL=bunzip2 ;;
        xz)  CTOOL=xz;    DTOOL=unxz    ;;
        *)   CTOOL=zstd;  DTOOL=unzstd  ;;
    esac
}
SINGLE_USAGE="usage: archive <output.gz|.bz2|.xz|.zst> <one-file>"

# sha256 of the multi-file fixture's content ("one"), uppercase as
# Get-FileHash prints it: a refusal case still has to show the good file's
# hash.
SHA256_ONE="7692C3AD3540BB803C020B3AEE66CD8887123234EA0C6E7143C0ADD73FF431ED"

# sha256 of the literal file's content ("real") and of the decoy's ("decoy")
SHA256_REAL="aa33996d60e89311b4d1a920dae03c6d7fa3ae1956c52662e273aad4683e577f"
SHA256_DECOY="bdeb9ba22af8fa73e59fe7c4d3c48ae1165617dd76c720773cdf6cbc33a91dd7"

# dg (digest's new name). ZERO64 is a well-formed sha256 that matches nothing;
# MD5_ONE and SHA256_ONE_LC are the hashes of "one" (the -e fixture).
ZERO64="0000000000000000000000000000000000000000000000000000000000000000"
MD5_ONE="f97c5d29941bfb1b2fdab0874906ab82"
SHA256_ONE_LC="7692c3ad3540bb803c020b3aee66cd8887123234ea0c6e7143c0add73ff431ed"

# Files for every dg form under $WORK/dg, and checksum files written by the
# real GNU tools (so their escaping and binary markers are the genuine ones):
#   SHA256SUMS  GNU lines: a name with a space, an escaped backslash name, a
#               "*" binary marker, a comment and a blank line
#   MIXED       BSD MD5 and SHA512 lines plus a GNU md5 line: the algorithm
#               comes from each line's tag or length
#   CRLF        SHA256SUMS with Windows line endings
#   NEWLINE     an escaped name that holds a newline
#   BAD         a malformed line, a missing file, a wrong hash, one good entry
#               and a BSD tag that disagrees with its hash's length
#   EMPTY       comments only
setup_dg() {
    rm -rf "${WORK:?}/dg"
    mkdir -p "$WORK/dg"
    (
        cd "$WORK/dg" || exit 1
        printf 'test content' > h.txt
        printf 'one' > a.txt
        printf 'one' > b.txt
        printf 'two' > c.txt
        printf 'x' > 'sp ace.txt'
        printf 'y' > 'back\slash.txt'
        printf 'z' > 256
        printf 'n' > "$(printf 'new\nline.txt')"
        sha256sum h.txt 'sp ace.txt' 'back\slash.txt' > SHA256SUMS
        sha256sum -b a.txt >> SHA256SUMS
        printf '# comment\n\n' >> SHA256SUMS
        md5sum --tag c.txt > MIXED
        sha512sum --tag 'sp ace.txt' >> MIXED
        md5sum a.txt >> MIXED
        sed 's/$/\r/' SHA256SUMS > CRLF
        sha256sum "$(printf 'new\nline.txt')" > NEWLINE
        {
            echo 'garbage line'
            echo "$SHA256_ONE_LC  gone.txt"
            echo "$ZERO64  c.txt"
            echo "$MD5_ONE  a.txt"
            echo "SHA256 (a.txt) = $MD5_ONE"
        } > BAD
        printf '# only a comment\n\n' > EMPTY
    )
}

# The dg cases, the same for bash and zsh: $1 is the shell (its run_<shell>
# and run_<shell>_stderr runners are used).
dg_posix_cases() {
    local sh="$1" run="run_$1" run_err="run_$1_stderr" d="$WORK/dg" actual err rc
    setup_dg

    echo "[$sh] dg default and numeric algorithms"
    actual=$($run "$FUNCTIONS_SH" "dg '$d/h.txt'")
    assert_eq "$sh/dg defaults to sha256" "$EXPECTED_SHA256" "$actual"
    actual=$($run "$FUNCTIONS_SH" "dg 5 '$d/h.txt'")
    assert_eq "$sh/dg 5 is md5" "$EXPECTED_MD5" "$actual"
    actual=$($run "$FUNCTIONS_SH" "dg 256 '$d/h.txt'")
    assert_eq "$sh/dg 256 is sha256" "$EXPECTED_SHA256" "$actual"
    actual=$($run "$FUNCTIONS_SH" "dg 512 '$d/h.txt'")
    assert_eq "$sh/dg 512 is sha512" "$EXPECTED_SHA512" "$actual"
    actual=$($run "$FUNCTIONS_SH" "digest 5 '$d/h.txt'")
    assert_eq "$sh/digest takes the numeric algo too" "$EXPECTED_MD5" "$actual"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && dg h.txt a.txt")
    assert_eq "$sh/dg default algo with several files" "$EXPECTED_SHA256  h.txt
$SHA256_ONE_LC  a.txt" "$actual"

    echo "[$sh] dg -- ends option and algo parsing"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && dg -- 256")
    assert_eq "$sh/dg -- 256 hashes the file named 256" "$(sha256sum "$d/256" | cut -d' ' -f1)" "$actual"
    $run "$FUNCTIONS_SH" "cd '$d' && dg 256" >/dev/null 2>&1
    assert_eq "$sh/dg 256 alone is an algo with no file" "1" "$?"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && cp h.txt ./-h.txt && dg 5 -- -h.txt")
    assert_eq "$sh/dg algo -- takes a dash name" "$EXPECTED_MD5" "$actual"

    # GNU's *sum tools start the line with a backslash when they escape the
    # name, and that backslash used to be printed as part of the hash.
    echo "[$sh] dg drops GNU's escape backslash"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && digest sha256 'back\\slash.txt'")
    assert_eq "$sh/dg backslash name prints the bare hash" "$(printf 'y' | sha256sum | cut -d' ' -f1)" "$actual"

    echo "[$sh] dg help, usage and unknown options"
    actual=$($run "$FUNCTIONS_SH" "dg -h")
    assert_success "$sh/dg -h exit code" "$?"
    assert_contains "$sh/dg -h lists the compare form" "dg [algo] <file> <hash>" "$actual"
    assert_contains "$sh/dg -h lists -e" "dg -e [algo] <a> <b>" "$actual"
    assert_contains "$sh/dg -h lists -c" "dg -c <sumsfile...>" "$actual"
    err=$($run_err "$FUNCTIONS_SH" "dg")
    assert_contains "$sh/dg without operands prints usage" "usage: dg" "$err"
    err=$($run_err "$FUNCTIONS_SH" "dg -x '$d/h.txt'")
    assert_contains "$sh/dg refuses an unknown option" "unknown option '-x'" "$err"
    $run "$FUNCTIONS_SH" "dg -x '$d/h.txt'" >/dev/null 2>&1
    assert_eq "$sh/dg unknown option exits 1" "1" "$?"

    echo "[$sh] dg <file> <hash> compares"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && dg h.txt $EXPECTED_SHA256")
    assert_success "$sh/dg compare OK exit code" "$?"
    assert_eq "$sh/dg compare OK line" "OK  h.txt" "$actual"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && dg h.txt '  SHA256:${EXPECTED_SHA256^^} '")
    assert_eq "$sh/dg compare trims, lowercases and drops the prefix" "OK  h.txt" "$actual"
    # "SHA256: <hex>" is how download pages tend to print it; pwsh and cmd
    # take the blanks after the prefix too.
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && dg h.txt 'SHA256:  $EXPECTED_SHA256'")
    assert_eq "$sh/dg compare drops blanks after the prefix" "OK  h.txt" "$actual"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && dg h.txt $EXPECTED_MD5")
    assert_eq "$sh/dg compare infers md5 from the length" "OK  h.txt" "$actual"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && dg sha512 h.txt $EXPECTED_SHA512")
    assert_eq "$sh/dg compare with a matching explicit algo" "OK  h.txt" "$actual"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && dg h.txt $ZERO64")
    rc=$?
    assert_eq "$sh/dg compare MISMATCH exits 1" "1" "$rc"
    assert_eq "$sh/dg compare MISMATCH lines" "MISMATCH  h.txt
  expected $ZERO64
  actual   $EXPECTED_SHA256" "$actual"
    err=$($run_err "$FUNCTIONS_SH" "cd '$d' && dg 5 h.txt $EXPECTED_SHA256")
    assert_contains "$sh/dg compare refuses an algo the length contradicts" "64 hex digits (sha256), not md5" "$err"
    $run "$FUNCTIONS_SH" "cd '$d' && dg 5 h.txt $EXPECTED_SHA256" >/dev/null 2>&1
    assert_eq "$sh/dg compare algo mismatch exits 2" "2" "$?"
    $run "$FUNCTIONS_SH" "cd '$d' && dg h.txt md5:$EXPECTED_SHA256" >/dev/null 2>&1
    assert_eq "$sh/dg compare prefix mismatch exits 2" "2" "$?"
    $run "$FUNCTIONS_SH" "cd '$d' && dg missing.txt $EXPECTED_SHA256" >/dev/null 2>&1
    assert_eq "$sh/dg compare missing file exits 2" "2" "$?"
    # A second operand that exists is a file, even when it looks like a hash.
    printf 'q' > "$d/$ZERO64"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && dg h.txt $ZERO64")
    assert_eq "$sh/dg an existing hash-shaped name is a file" "2" "$(printf '%s\n' "$actual" | wc -l | tr -d ' ')"
    rm -f "${d:?}/${ZERO64:?}"

    echo "[$sh] dg -e compares two files"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && dg -e a.txt b.txt")
    assert_success "$sh/dg -e SAME exit code" "$?"
    assert_eq "$sh/dg -e SAME line" "SAME  a.txt  b.txt" "$actual"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && dg -e a.txt c.txt")
    rc=$?
    assert_eq "$sh/dg -e DIFFERENT exits 1" "1" "$rc"
    assert_eq "$sh/dg -e DIFFERENT lines" "DIFFERENT  a.txt  c.txt
  $SHA256_ONE_LC  a.txt
  $(sha256sum "$d/c.txt" | cut -d' ' -f1)  c.txt" "$actual"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && digest -e 5 a.txt c.txt")
    assert_contains "$sh/dg -e takes an algo" "  $MD5_ONE  a.txt" "$actual"
    $run "$FUNCTIONS_SH" "cd '$d' && dg -e a.txt" >/dev/null 2>&1
    assert_eq "$sh/dg -e with one file exits 2" "2" "$?"
    $run "$FUNCTIONS_SH" "cd '$d' && dg -e a.txt missing.txt" >/dev/null 2>&1
    assert_eq "$sh/dg -e with a missing file exits 2" "2" "$?"
    err=$($run_err "$FUNCTIONS_SH" "cd '$d' && dg -e -c a.txt b.txt")
    assert_contains "$sh/dg -e and -c together are refused" "cannot be combined" "$err"
    # Options come first here (pwsh's switches bind anywhere; COMMANDS.md says
    # so): after the algo, -e is one more file.
    err=$($run_err "$FUNCTIONS_SH" "cd '$d' && dg 5 a.txt -e b.txt")
    assert_contains "$sh/dg -e after the algo is a file name" "'-e' is not a file" "$err"

    echo "[$sh] dg -c verifies checksum files"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && dg -c SHA256SUMS")
    assert_success "$sh/dg -c GNU file exit code" "$?"
    assert_eq "$sh/dg -c GNU lines" "h.txt: OK
sp ace.txt: OK
back\\slash.txt: OK
a.txt: OK" "$actual"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && digest -c MIXED CRLF")
    assert_success "$sh/dg -c BSD, mixed and CRLF files exit code" "$?"
    assert_eq "$sh/dg -c BSD, mixed and CRLF files all OK" "7" "$(printf '%s\n' "$actual" | grep -c ': OK$')"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && dg -c NEWLINE")
    assert_eq "$sh/dg -c undoes GNU's newline escape" "new
line.txt: OK" "$actual"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && dg -c BAD 2>/dev/null")
    rc=$?
    assert_eq "$sh/dg -c failures exit 1" "1" "$rc"
    assert_eq "$sh/dg -c MISSING, FAILED and OK lines" "gone.txt: MISSING
c.txt: FAILED
a.txt: OK" "$actual"
    err=$($run_err "$FUNCTIONS_SH" "cd '$d' && dg -c BAD")
    assert_contains "$sh/dg -c warns about malformed lines" "'BAD': 2 malformed line(s) ignored" "$err"
    assert_contains "$sh/dg -c summary" "1 FAILED, 1 MISSING of 3 checked" "$err"
    err=$($run_err "$FUNCTIONS_SH" "cd '$d' && dg -c EMPTY")
    assert_contains "$sh/dg -c with no entries says so" "no checksum lines found" "$err"
    $run "$FUNCTIONS_SH" "cd '$d' && dg -c EMPTY" >/dev/null 2>&1
    assert_eq "$sh/dg -c with no entries exits 1" "1" "$?"
    err=$($run_err "$FUNCTIONS_SH" "cd '$d' && dg -c missing SHA256SUMS")
    assert_contains "$sh/dg -c counts an unreadable sums file" "1 sums file(s) unreadable" "$err"
    $run "$FUNCTIONS_SH" "cd '$d' && dg -c 256 SHA256SUMS" >/dev/null 2>&1
    assert_eq "$sh/dg -c with an algo exits 1" "1" "$?"

    # Several files are hashed in runs, so the lines must still come in the
    # order of the operands when a name GNU escapes (hashed alone) or a
    # non-file sits between plain ones; and dg -c must give each *sum line to
    # the right entry when an entry before it yields none (a directory, which
    # stays unreadable when the tests run as root).
    echo "[$sh] dg keeps the operands' order, and dg -c each entry's own verdict"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && dg h.txt 'back\\slash.txt' nosuch a.txt 2>&1")
    assert_eq "$sh/dg several files in order around an escaped name and a non-file" "$EXPECTED_SHA256  h.txt
$(printf 'y' | sha256sum | cut -d' ' -f1)  back\\slash.txt
dg: 'nosuch' is not a file
$(printf 'one' | sha256sum | cut -d' ' -f1)  a.txt" "$actual"
    mkdir -p "$d/adir"
    printf '%s  a.txt\n%s  adir\n%s  c.txt\n%s  h.txt\n' "$SHA256_ONE_LC" "$ZERO64" "$ZERO64" "${EXPECTED_SHA256^^}" > "$d/DIRS"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && dg -c DIRS 2>/dev/null")
    assert_eq "$sh/dg -c a directory entry FAILED, the next ones still matched" "a.txt: OK
adir: FAILED
c.txt: FAILED
h.txt: OK" "$actual"

    # dg ran its *sum tool once per file, inside two command substitutions,
    # and dg -c added a tr and a subshell per line: a few thousand small
    # files took 10 to 20 seconds where sha256sum takes milliseconds. Stubs
    # log each call of the *sum tools and tr: a run of plain names is one
    # call, dg -c makes one per algorithm (plus one per name GNU escapes),
    # and parsing makes none, an uppercase hash included.
    echo "[$sh] dg makes one *sum call per run of files, dg -c one per algorithm"
    mkdir -p "$d/logbin"
    for t in md5sum sha256sum sha512sum tr; do
        printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$t" "$d/calls" "$(command -v "$t")" > "$d/logbin/$t"
        chmod +x "$d/logbin/$t"
    done
    $run "$FUNCTIONS_SH" "cd '$d' && PATH='$d/logbin':\$PATH && dg h.txt a.txt b.txt c.txt >/dev/null && dg -c SHA256SUMS MIXED DIRS >/dev/null 2>&1; dg 5 a.txt c.txt >/dev/null"
    actual=$(sort "$d/calls" | uniq -c | sed 's/^ *//')
    assert_eq "$sh/dg *sum and tr calls" "2 md5sum
4 sha256sum
1 sha512sum" "$actual"
    rm -rf "$d/logbin" "$d/calls" "$d/adir" "$d/DIRS"

    # One call for every file must still fit on a command line: a glob of
    # thousands of long names reaches a shell function whole, but exec
    # refuses it ("Argument list too long"). A 512 KiB stack limit makes
    # Linux cap the arguments at 128 KiB, under the 2500 names here.
    echo "[$sh] dg and dg -c split a file list too long for one command line"
    mkdir -p "$d/many"
    (cd "$d/many" && for i in $(seq 1 2500); do : > "$(printf 'a-long-file-name-that-makes-the-argument-list-big-%05d.txt' "$i")"; done && sha256sum -- *.txt > ../MANY)
    actual=$($run "$FUNCTIONS_SH" "cd '$d/many' && ulimit -s 512 && dg -- *.txt | grep -c '  a-long-' && dg -c ../MANY | grep -c ': OK\$'" 2>&1)
    assert_eq "$sh/dg and dg -c hash all 2500 files" "2500
2500" "$actual"
    rm -rf "$d/many" "$d/MANY"

    # dg keeps its state in globals (POSIX sh has no local); none may outlive it.
    echo "[$sh] dg leaves no _dg_ variables behind"
    actual=$($run "$FUNCTIONS_SH" "cd '$d' && dg -c BAD >/dev/null 2>&1; dg h.txt $ZERO64 >/dev/null; dg -e a.txt c.txt >/dev/null; dg h.txt a.txt >/dev/null; set | grep '^_dg_[a-z]*='")
    assert_eq "$sh/dg variables are cleared" "" "$actual"
    rm -rf "${d:?}"
}

# xt / pk are the short names for extract / archive. The same call through
# either name has to give the same stdout, stderr and exit status, so each
# case below runs once per name and the two outcomes are compared whole; the
# failure is also checked, so two equally broken runs cannot pass as a match.
# Usage: assert_same_as_long <bash|zsh> <label> <short command> <long command>
assert_same_as_long() {
    local sh="$1" label="$2" short long
    short=$("run_$sh" "$FUNCTIONS_SH" "cd '$WORK' && $3" 2>&1; echo "status=$?")
    long=$("run_$sh" "$FUNCTIONS_SH" "cd '$WORK' && $4" 2>&1; echo "status=$?")
    assert_not_contains "$sh/$label fails" "status=0" "$long"
    assert_eq "$sh/$label matches the long name" "$long" "$short"
}

# The bash and zsh cases for xt / pk. `type` says "function" in both shells;
# an alias would not even expand in these non-interactive runs. The round trip
# holds a source with a space in its name, so the arguments have to reach
# archive one word each, exactly as given.
short_name_tests() {
    local sh="$1" actual
    echo "[$sh] xt / pk are functions"
    actual=$("run_$sh" "$FUNCTIONS_SH" "for f in xt pk; do case \$(type \$f) in *function*) echo \"\$f function\" ;; *) echo \"\$f missing\" ;; esac; done" 2>/dev/null)
    assert_eq "$sh/xt pk are functions" "xt function
pk function" "$actual"

    echo "[$sh] pk / xt round trip"
    setup_fixtures
    mkdir -p "$WORK/sp ace" && echo spaced > "$WORK/sp ace/file4.txt"
    "run_$sh" "$FUNCTIONS_SH" "cd '$WORK' && pk '$WORK/short.tar.gz' src 'sp ace'" 2>/dev/null
    assert_success "$sh/pk exit code" "$?"
    mkdir -p "$WORK/short"
    "run_$sh" "$FUNCTIONS_SH" "cd '$WORK/short' && xt '$WORK/short.tar.gz'" 2>/dev/null
    assert_success "$sh/xt exit code" "$?"
    assert_exists "$sh/xt extracted the first source" "$WORK/short/src/file1.txt"
    assert_exists "$sh/xt extracted the source with a space" "$WORK/short/sp ace/file4.txt"

    echo "[$sh] xt / pk fail exactly as extract / archive do"
    assert_same_as_long "$sh" "xt with a missing archive" \
        "xt '$WORK/short.tar.gz' '$WORK/missing.tar.gz'" "extract '$WORK/short.tar.gz' '$WORK/missing.tar.gz'"
    assert_same_as_long "$sh" "xt without arguments" "xt" "extract"
    assert_same_as_long "$sh" "pk without sources" "pk '$WORK/x.tar.gz'" "archive '$WORK/x.tar.gz'"
    assert_same_as_long "$sh" "pk with an unsupported format" "pk '$WORK/x.rar' src" "archive '$WORK/x.rar' src"
    assert_same_as_long "$sh" "pk with an option-shaped source" \
        "pk '$WORK/opt.tar.gz' -C src" "archive '$WORK/opt.tar.gz' -C src"
    rm -rf "$WORK/short" "$WORK/short.tar.gz" "$WORK/sp ace" "$WORK/opt.tar.gz"
}

# The bash and zsh cases for the extension, fresh-archive and 7z source-list
# fixes in extract/archive.
archive_posix_tests() {
    local sh="$1" run="run_$1" actual ext
    # The format dispatch was case-sensitive: PHOTOS.ZIP and DATA.TAR.GZ from
    # a camera or a Windows tool were "unsupported", while the pwsh twin
    # (switch -Regex) took them.
    echo "[$sh] extract / archive match the extension without regard to case"
    setup_fixtures
    (cd "$WORK" && zip -qr PHOTOS.ZIP src && tar czf DATA.TAR.GZ src)
    mkdir -p "$WORK/uc"
    $run "$FUNCTIONS_SH" "cd '$WORK/uc' && extract ../PHOTOS.ZIP" >/dev/null 2>&1
    assert_success "$sh/extract PHOTOS.ZIP exit code" "$?"
    assert_exists "$sh/extract PHOTOS.ZIP" "$WORK/uc/src/file1.txt"
    rm -rf "$WORK/uc/src"
    $run "$FUNCTIONS_SH" "cd '$WORK/uc' && xt ../DATA.TAR.GZ" >/dev/null 2>&1
    assert_success "$sh/xt DATA.TAR.GZ exit code" "$?"
    assert_exists "$sh/xt DATA.TAR.GZ" "$WORK/uc/src/file1.txt"
    $run "$FUNCTIONS_SH" "cd '$WORK' && archive BACKUP.ZIP src && archive BACKUP.Tar.Xz src && pk ONE.GZ src/file1.txt" >/dev/null 2>&1
    assert_success "$sh/archive upper-case outputs exit code" "$?"
    assert_contains "$sh/archive BACKUP.ZIP is a zip" "src/file1.txt" "$(unzip -Z1 "$WORK/BACKUP.ZIP" 2>/dev/null)"
    assert_contains "$sh/archive BACKUP.Tar.Xz is a tar.xz" "src/file1.txt" "$(tar tJf "$WORK/BACKUP.Tar.Xz" 2>/dev/null)"
    assert_eq "$sh/archive ONE.GZ is one gzipped file" "hello" "$(gzip -dc "$WORK/ONE.GZ" 2>/dev/null)"
    rm -rf "$WORK/uc" "$WORK"/*.ZIP "$WORK"/*.GZ "$WORK/BACKUP.Tar.Xz"

    # zip -r and 7z a UPDATE an existing archive: a file deleted from the
    # source stayed in the next run's "new" archive.
    echo "[$sh] archive .zip builds a fresh archive over an existing one"
    setup_fixtures
    echo secret > "$WORK/src/old-secret.txt"
    $run "$FUNCTIONS_SH" "cd '$WORK' && archive rel.zip src" >/dev/null 2>&1
    rm -f "$WORK/src/old-secret.txt"
    $run "$FUNCTIONS_SH" "cd '$WORK' && archive rel.zip src" >/dev/null 2>&1
    assert_success "$sh/archive .zip over an existing one exit code" "$?"
    actual=$(unzip -Z1 "$WORK/rel.zip" 2>/dev/null)
    assert_contains "$sh/archive .zip rerun keeps current files" "src/file1.txt" "$actual"
    assert_not_contains "$sh/archive .zip rerun drops deleted files" "old-secret.txt" "$actual"
    assert_eq "$sh/archive .zip leaves no staging directory" "" "$(ls -A "$WORK" | grep '^\.archive\.' | tr -d '\n')"
    # A failed run (nothing to archive) keeps the previous archive as it was.
    cp "$WORK/rel.zip" "$WORK/rel.zip.before"
    $run "$FUNCTIONS_SH" "cd '$WORK' && archive rel.zip missing-src" >/dev/null 2>&1
    assert_failure "$sh/archive .zip with nothing to archive fails" "$?"
    assert_eq "$sh/archive .zip failed run keeps the previous archive" "$(sha256sum < "$WORK/rel.zip.before")" "$(sha256sum < "$WORK/rel.zip")"
    assert_eq "$sh/archive .zip failed run leaves no staging directory" "" "$(ls -A "$WORK" | grep '^\.archive\.' | tr -d '\n')"
    # An output inside the source: neither the archive being written, nor the
    # previous one, nor the staging directory may land in it.
    $run "$FUNCTIONS_SH" "cd '$WORK/src' && archive self.zip . && archive self.zip ." >/dev/null 2>&1
    assert_success "$sh/archive .zip inside its source exit code" "$?"
    actual=$(unzip -Z1 "$WORK/src/self.zip" 2>/dev/null)
    assert_contains "$sh/archive .zip inside its source stored the files" "subdir/file3.txt" "$actual"
    assert_not_contains "$sh/archive .zip inside its source left itself out" "self.zip" "$actual"
    assert_not_contains "$sh/archive .zip inside its source left staging out" ".archive." "$actual"
    rm -f "$WORK/rel.zip" "$WORK/rel.zip.before" "$WORK/src/self.zip"

    # 7z is not in the test image, so a stub stands in with 7z's update
    # semantics: the names already in <out> stay and the sources are added.
    echo "[$sh] archive .7z builds a fresh archive, and a failed run keeps the old one"
    setup_fixtures
    mkdir -p "$WORK/upd"
    cat > "$WORK/upd/7z" <<'STUB'
#!/bin/sh
[ "$1" = a ] || exit 0
out=$2; shift 2
rc=0
# A source that is not there fails the run, as it does in 7z (exit 1). Like
# 7z, every source is looked up before <out> is written.
for a; do case $a in -xr!*) ;; *) [ -e "$a" ] || rc=1 ;; esac; done
for a; do case $a in -xr!*) ;; *) printf '%s\n' "$a" >> "$out" ;; esac; done
[ -z "${STUB_FAIL-}" ] || rc=1
exit "$rc"
STUB
    chmod +x "$WORK/upd/7z"
    $run "$FUNCTIONS_SH" "export PATH='$WORK/upd:$PATH'; cd '$WORK/src' && archive ../rel.7z file1.txt file2.txt && archive ../rel.7z file1.txt" >/dev/null 2>&1
    assert_success "$sh/archive .7z over an existing one exit code" "$?"
    assert_eq "$sh/archive .7z rerun holds only this run's sources" "file1.txt" "$(cat "$WORK/rel.7z")"
    $run "$FUNCTIONS_SH" "export PATH='$WORK/upd:$PATH' STUB_FAIL=1; cd '$WORK/src' && archive ../rel.7z file2.txt" >/dev/null 2>&1
    assert_failure "$sh/archive .7z failing archiver fails" "$?"
    assert_eq "$sh/archive .7z failed run restores the previous archive" "file1.txt" "$(cat "$WORK/rel.7z")"
    $run "$FUNCTIONS_SH" "export PATH='$WORK/upd:$PATH' STUB_FAIL=1; cd '$WORK/src' && archive ../new.7z file2.txt" >/dev/null 2>&1
    assert_not_exists "$sh/archive .7z failed first run leaves no archive" "$WORK/new.7z"
    assert_eq "$sh/archive .7z leaves no staging directory" "" "$(ls -A "$WORK" | grep '^\.archive\.' | tr -d '\n')"

    # A source that IS the output: `pk all.7z *` run again in the folder it
    # archives. Moved aside, the old archive was a name that no longer
    # existed, so 7z failed on it and the archive was never refreshed; zip
    # warned about it.
    echo "[$sh] archive .zip/.7z leave out a source that is the output itself"
    mkdir -p "$WORK/self"
    echo a > "$WORK/self/a"; echo b > "$WORK/self/b"
    $run "$FUNCTIONS_SH" "export PATH='$WORK/upd:$PATH'; cd '$WORK/self' && archive all.7z * && echo c > c && rm b && archive all.7z *" >/dev/null 2>&1
    assert_success "$sh/archive .7z rerun over a glob holding the output exit code" "$?"
    assert_eq "$sh/archive .7z rerun over a glob holding the output" "a c " "$(tr '\n' ' ' < "$WORK/self/all.7z")"
    # zip prints that warning on stdout, so the second run's stdout is kept.
    actual=$($run "$FUNCTIONS_SH" "cd '$WORK/self' && archive all.zip * >/dev/null && archive all.zip ./all.zip '$WORK/self/all.zip' *" 2>&1)
    assert_success "$sh/archive .zip rerun over a glob holding the output exit code" "$?"
    assert_not_contains "$sh/archive .zip rerun gives zip no missing name" "not matched" "$actual"
    assert_eq "$sh/archive .zip rerun over a glob holding the output" "a all.7z c " "$(unzip -Z1 "$WORK/self/all.zip" 2>/dev/null | sort | tr '\n' ' ')"
    cp "$WORK/self/all.7z" "$WORK/self.before"
    actual=$($run "$FUNCTIONS_SH" "export PATH='$WORK/upd:$PATH'; cd '$WORK/self' && archive all.7z ./all.7z" 2>&1)
    assert_failure "$sh/archive .7z with only the output as a source fails" "$?"
    assert_contains "$sh/archive .7z with only the output as a source says so" "no source besides the output" "$actual"
    assert_eq "$sh/archive .7z with only the output keeps it" "$(cat "$WORK/self.before")" "$(cat "$WORK/self/all.7z")"
    if command -v 7z >/dev/null 2>&1; then
        # The real 7z, where one is installed (the test image has none).
        rm -f "$WORK/self/all.7z"
        $run "$FUNCTIONS_SH" "cd '$WORK/self' && archive all.7z * && echo d > d && rm a && archive all.7z *" >/dev/null 2>&1
        assert_success "$sh/archive .7z rerun with the real 7z exit code" "$?"
        assert_eq "$sh/archive .7z rerun with the real 7z" "all.zip c d " "$(7z l -ba -slt "$WORK/self/all.7z" 2>/dev/null | sed -n 's/^Path = //p' | sort | tr '\n' ' ')"
    else
        echo "  SKIP: 7z is not installed"
    fi
    rm -rf "$WORK/self" "$WORK/self.before"

    echo "[$sh] archive .zip/.7z leave out a hard link to the output too"
    # Under another name: only a source with the output's name was checked,
    # so latest.zip, a hard link to backup.zip, stayed a source, and with
    # backup.zip moved aside it still held the previous archive.
    mkdir -p "$WORK/hl"
    echo a > "$WORK/hl/a.txt"; echo b > "$WORK/hl/b.txt"
    $run "$FUNCTIONS_SH" "cd '$WORK/hl' && archive backup.zip a.txt" >/dev/null 2>&1
    ln "$WORK/hl/backup.zip" "$WORK/hl/latest.zip"
    cp "$WORK/hl/backup.zip" "$WORK/hl.before"
    actual=$($run "$FUNCTIONS_SH" "cd '$WORK/hl' && archive backup.zip latest.zip" 2>&1)
    assert_failure "$sh/archive .zip with only a hard link to the output as a source fails" "$?"
    assert_contains "$sh/archive .zip with only a hard link to the output as a source says so" "no source besides the output" "$actual"
    assert_eq "$sh/archive .zip with only a hard link to the output as a source keeps it" "$(sha256sum < "$WORK/hl.before")" "$(sha256sum < "$WORK/hl/backup.zip")"
    $run "$FUNCTIONS_SH" "cd '$WORK/hl' && archive backup.zip *" >/dev/null 2>&1
    assert_success "$sh/archive .zip over a glob holding a hard link to the output exit code" "$?"
    assert_eq "$sh/archive .zip over a glob holding a hard link to the output" "a.txt b.txt " "$(unzip -Z1 "$WORK/hl/backup.zip" 2>/dev/null | sort | tr '\n' ' ')"
    rm -f "$WORK/hl"/*.zip
    $run "$FUNCTIONS_SH" "export PATH='$WORK/upd:$PATH'; cd '$WORK/hl' && archive backup.7z a.txt" >/dev/null 2>&1
    ln "$WORK/hl/backup.7z" "$WORK/hl/latest.7z"
    cp "$WORK/hl/backup.7z" "$WORK/hl.before"
    actual=$($run "$FUNCTIONS_SH" "export PATH='$WORK/upd:$PATH'; cd '$WORK/hl' && archive backup.7z latest.7z" 2>&1)
    assert_failure "$sh/archive .7z with only a hard link to the output as a source fails" "$?"
    assert_contains "$sh/archive .7z with only a hard link to the output as a source says so" "no source besides the output" "$actual"
    assert_eq "$sh/archive .7z with only a hard link to the output as a source keeps it" "$(cat "$WORK/hl.before")" "$(cat "$WORK/hl/backup.7z")"
    $run "$FUNCTIONS_SH" "export PATH='$WORK/upd:$PATH'; cd '$WORK/hl' && archive backup.7z *" >/dev/null 2>&1
    assert_success "$sh/archive .7z over a glob holding a hard link to the output exit code" "$?"
    assert_eq "$sh/archive .7z over a glob holding a hard link to the output" "a.txt b.txt " "$(tr '\n' ' ' < "$WORK/hl/backup.7z")"
    rm -rf "$WORK/hl" "$WORK/hl.before"

    # tar cannot tell that it is reading its own archive when it compresses
    # (it writes to the compressor through a pipe), so `archive all.tgz *` or
    # `archive all.tgz .` run again in the folder it archives stored the old
    # all.tgz, and the one being written, inside the new one; and a failed tar
    # left a cut archive where the old one had been. Each tar format runs over
    # a glob twice, then over '.', then with a missing source. The plain .tar
    # (GNU tar leaves itself out) takes the same staged path.
    echo "[$sh] archive tar formats leave their own output out, and a failed run keeps the old one"
    for ext in tgz tar.bz2 txz tar.zst tar; do
        rm -rf "$WORK/own" "$WORK/own.before"
        mkdir -p "$WORK/own"
        echo a > "$WORK/own/a.txt"; echo b > "$WORK/own/b.txt"
        $run "$FUNCTIONS_SH" "cd '$WORK/own' && archive all.$ext * && archive all.$ext *" >/dev/null 2>&1
        assert_success "$sh/archive .$ext rerun over a glob holding the output exit code" "$?"
        assert_eq "$sh/archive .$ext rerun over a glob holding the output" "a.txt b.txt " "$(tar tf "$WORK/own/all.$ext" 2>/dev/null | sort | tr '\n' ' ')"
        $run "$FUNCTIONS_SH" "cd '$WORK/own' && archive all.$ext ." >/dev/null 2>&1
        assert_success "$sh/archive .$ext over its own folder exit code" "$?"
        assert_eq "$sh/archive .$ext over its own folder leaves itself and the staging directory out" "./ ./a.txt ./b.txt " "$(tar tf "$WORK/own/all.$ext" 2>/dev/null | sort | tr '\n' ' ')"
        # Built in a 0700 directory, the archive still lands with the umask.
        : > "$WORK/own/ref"
        assert_eq "$sh/archive .$ext lands with the umask's mode" "$(stat -c %a "$WORK/own/ref")" "$(stat -c %a "$WORK/own/all.$ext")"
        cp "$WORK/own/all.$ext" "$WORK/own.before"
        $run "$FUNCTIONS_SH" "cd '$WORK/own' && archive all.$ext a.txt missing" >/dev/null 2>&1
        assert_failure "$sh/archive .$ext with a missing source fails" "$?"
        assert_eq "$sh/archive .$ext failed run keeps the previous archive" "$(sha256sum < "$WORK/own.before")" "$(sha256sum < "$WORK/own/all.$ext")"
        assert_eq "$sh/archive .$ext leaves no staging directory" "" "$(ls -A "$WORK/own" | grep '^\.archive\.' | tr -d '\n')"
    done
    # The staged tar publishes through _ar_rename too: a directory made at
    # the output while tar runs takes in neither archive (a gzip stub, which
    # tar runs for -z, makes it).
    rm -rf "$WORK/own" "$WORK/own.before"
    mkdir -p "$WORK/own/bin" "$WORK/own/src"
    echo x > "$WORK/own/src/x"
    echo PRECIOUS > "$WORK/own/keep.tgz"
    printf '#!/bin/sh\n%s "$@"\nmkdir keep.tgz\n' "$(command -v gzip)" > "$WORK/own/bin/gzip"
    chmod +x "$WORK/own/bin/gzip"
    actual=$($run "$FUNCTIONS_SH" "PATH='$WORK/own/bin:$PATH' && cd '$WORK/own' && archive keep.tgz src" 2>&1)
    assert_failure "$sh/archive .tgz with a directory made at the output fails" "$?"
    assert_contains "$sh/archive .tgz with a directory made at the output says where the previous archive is" "archive: previous 'keep.tgz' kept at ./.archive." "$actual"
    assert_eq "$sh/archive .tgz with a directory made at the output keeps the previous archive" "PRECIOUS" "$(cat "$WORK/own"/.archive.*/previous 2>/dev/null)"
    assert_eq "$sh/archive .tgz put nothing in the directory made at the output" "" "$(ls -A "$WORK/own/keep.tgz")"
    rm -rf "$WORK/own"

    # Between the move-aside and the restore there is no <out>, so a Ctrl-C
    # (or a TERM or HUP) while the archiver runs must not end the function
    # there; and an archiver that finishes all the same must not have its
    # archive published, with the old one deleted, before the signal is
    # raised again. Stubs stand in for the archivers: zip and 7z write the
    # output they are given, and tar (for .tgz) runs the real one; then each
    # sends the signal to its whole process group, as Ctrl-C at a terminal
    # does, ignores it itself, and exits 0. The run gets a process group of
    # its own (set -m), with SIGINT at its default (env --default-signal,
    # coreutils 8.31+): a shell started with SIGINT ignored, as a background
    # job of a non-interactive shell is, cannot trap it. Its output is read
    # through a pipe, which ends only when every process of the run has, the
    # subshell that puts things back included, so no timing decides what the
    # checks see.
    if ! env --default-signal=INT true 2>/dev/null; then
        echo "[$sh] archive that gets a signal while the archiver runs"
        echo "  SKIP: env has no --default-signal"
    else
        rm -rf "$WORK/sig"
        mkdir -p "$WORK/sig/bin"
        printf '#!/bin/sh\ntrap "" INT TERM HUP\necho NEW > "$2"\nkill -s "$SIG" 0\nexit 0\n' > "$WORK/sig/bin/zip"
        cp "$WORK/sig/bin/zip" "$WORK/sig/bin/7z"
        printf '#!/bin/sh\ntrap "" INT TERM HUP\n%s "$@" || exit\nkill -s "$SIG" 0\nexit 0\n' "$(command -v tar)" > "$WORK/sig/bin/tar"
        chmod +x "$WORK/sig/bin/zip" "$WORK/sig/bin/7z" "$WORK/sig/bin/tar"
        for _fmt in zip 7z tgz; do
            for _sig in INT TERM HUP; do
                echo "[$sh] archive .$_fmt that gets SIG$_sig while the archiver runs puts the previous archive back"
                rm -rf "$WORK/sig/run"
                mkdir -p "$WORK/sig/run/src"
                echo x > "$WORK/sig/run/src/x"
                echo PRECIOUS > "$WORK/sig/run/keep.$_fmt"
                actual=$(
                    set -m
                    env --default-signal=INT SIG="$_sig" "$sh" -c "source '$FUNCTIONS_SH' && PATH='$WORK/sig/bin:$PATH' && cd '$WORK/sig/run' && archive keep.$_fmt src; echo after" 2>&1 &
                    wait "$!"
                    echo "status=$?"
                )
                assert_eq "$sh/archive .$_fmt after SIG$_sig keeps the previous archive" "PRECIOUS" "$(cat "$WORK/sig/run/keep.$_fmt" 2>/dev/null)"
                assert_eq "$sh/archive .$_fmt after SIG$_sig leaves no staging directory" "" "$(ls -A "$WORK/sig/run" | grep '^\.archive\.' | tr -d '\n')"
                # The signal is raised again, so the caller stops as it would have.
                assert_not_contains "$sh/archive .$_fmt after SIG$_sig stops its caller" "after" "$actual"
                assert_not_contains "$sh/archive .$_fmt after SIG$_sig does not report success" "status=0" "$actual"
            done
        done
        rm -rf "$WORK/sig"
    fi

    # When zip failed and the old archive could not be moved back either (the
    # directory turned read-only while zip ran), the staging directory, the
    # one place the old archive was left, was removed with it. A zip stub
    # that fails after putting a directory (holding a 'previous' directory)
    # where the archive goes makes that move back fail even as root.
    echo "[$sh] archive .zip keeps the previous archive when it cannot be put back"
    rm -rf "$WORK/back"
    mkdir -p "$WORK/back/bin" "$WORK/back/src"
    echo x > "$WORK/back/src/x"
    echo PRECIOUS > "$WORK/back/keep.zip"
    printf '#!/bin/sh\nmkdir -p keep.zip/previous\nexit 3\n' > "$WORK/back/bin/zip"
    chmod +x "$WORK/back/bin/zip"
    actual=$($run "$FUNCTIONS_SH" "PATH='$WORK/back/bin:$PATH' && cd '$WORK/back' && archive keep.zip src" 2>&1)
    assert_eq "$sh/archive .zip that cannot put the previous archive back exits with zip's code" "3" "$?"
    assert_contains "$sh/archive .zip says where the previous archive was kept" "archive: previous 'keep.zip' kept at ./.archive." "$actual"
    assert_eq "$sh/archive .zip kept the previous archive it could not put back" "PRECIOUS" "$(cat "$WORK/back"/.archive.*/previous 2>/dev/null)"
    rm -rf "$WORK/back"

    # archive refuses a directory at <out> before it starts, but another
    # program can make one there while the archiver runs. mv then moved a file
    # INTO it: a failed zip's restore put the previous archive there and said
    # nothing, and a single-file publish put the new archive there and
    # reported success. Stubs make an empty directory at <out>. The same runs
    # again with a BSD-like mv (no --version, no -T), and once with the
    # directory made by mv's own call, after the check.
    echo "[$sh] archive: a directory made at the output while the archiver runs takes in neither archive"
    rm -rf "$WORK/race"
    mkdir -p "$WORK/race/bin" "$WORK/race/bsd" "$WORK/race/src"
    echo x > "$WORK/race/src/x"
    printf '#!/bin/sh\nmkdir keep.zip\nexit 3\n' > "$WORK/race/bin/zip"
    printf '#!/bin/sh\n%s "$@"\nmkdir keep.gz\n' "$(command -v gzip)" > "$WORK/race/bin/gzip"
    printf '#!/bin/sh\ncase "$1" in --version|-*T*) echo "mv: illegal option" >&2; exit 64 ;; esac\nif [ -n "${MKDIR_AT-}" ] && [ "$4" = "$MKDIR_AT" ] && [ ! -e "$4" ]; then mkdir "$4"; fi\nexec %s "$@"\n' "$(command -v mv)" > "$WORK/race/bsd/mv"
    chmod +x "$WORK/race/bin/zip" "$WORK/race/bin/gzip" "$WORK/race/bsd/mv"
    for _mv in gnu bsd; do
        _path="$WORK/race/bin:$PATH"
        [ "$_mv" = bsd ] && _path="$WORK/race/bin:$WORK/race/bsd:$PATH"
        rm -rf "$WORK/race/keep.zip" "$WORK/race/keep.gz" "$WORK/race"/.archive.*
        echo PRECIOUS > "$WORK/race/keep.zip"
        actual=$($run "$FUNCTIONS_SH" "PATH='$_path' && cd '$WORK/race' && archive keep.zip src" 2>&1)
        assert_eq "$sh/archive .zip ($_mv mv) with a directory made at the output exits with zip's code" "3" "$?"
        assert_contains "$sh/archive .zip ($_mv mv) with a directory made at the output says where the previous archive is" "archive: previous 'keep.zip' kept at ./.archive." "$actual"
        assert_eq "$sh/archive .zip ($_mv mv) with a directory made at the output keeps the previous archive" "PRECIOUS" "$(cat "$WORK/race"/.archive.*/previous 2>/dev/null)"
        assert_eq "$sh/archive .zip ($_mv mv) put nothing in the directory made at the output" "" "$(ls -A "$WORK/race/keep.zip")"
        rm -rf "$WORK/race"/.archive.*
        $run "$FUNCTIONS_SH" "PATH='$_path' && cd '$WORK/race' && archive keep.gz src/x" >/dev/null 2>&1
        assert_failure "$sh/archive .gz ($_mv mv) with a directory made at the output fails" "$?"
        assert_eq "$sh/archive .gz ($_mv mv) put nothing in the directory made at the output" "" "$(ls -A "$WORK/race/keep.gz")"
        assert_eq "$sh/archive .gz ($_mv mv) with a directory made at the output leaves no staging directory" "" "$(ls -A "$WORK/race" | grep '^\.archive\.' | tr -d '\n')"
    done
    # mv's own call makes the directory, after the check: the step fails and
    # says where the file went (zip fails here on a source that is missing).
    rm -rf "$WORK/race/keep.zip" "$WORK/race/keep.gz" "$WORK/race"/.archive.*
    echo PRECIOUS > "$WORK/race/keep.zip"
    actual=$($run "$FUNCTIONS_SH" "PATH='$WORK/race/bsd:$PATH' && export MKDIR_AT=keep.zip && cd '$WORK/race' && archive keep.zip missing" 2>&1)
    assert_failure "$sh/archive .zip (BSD mv, late directory) fails" "$?"
    assert_contains "$sh/archive .zip (BSD mv, late directory) says where the previous archive went" "archive: output 'keep.zip' is a directory; 'previous' went into it" "$actual"
    assert_eq "$sh/archive .zip (BSD mv, late directory) still has the previous archive" "PRECIOUS" "$(cat "$WORK/race/keep.zip/previous" 2>/dev/null)"
    rm -rf "$WORK/race"

    # The steps run in a subshell, which inherits a caller's `set -e`. A
    # failing archiver, rm or mv in plain sight ended it before the restore:
    # the previous archive stayed in the staging directory, and nothing said
    # so.
    echo "[$sh] archive .zip/.7z under set -euo pipefail put the previous archive back, or say where it is"
    rm -rf "$WORK/strict"
    mkdir -p "$WORK/strict/bin" "$WORK/strict/src"
    echo x > "$WORK/strict/src/x"
    _strict="set -euo pipefail; source '$FUNCTIONS_SH'; PATH='$WORK/strict/bin:$PATH'; cd '$WORK/strict'"
    echo PRECIOUS > "$WORK/strict/keep.zip"
    actual=$("$sh" -c "$_strict; archive keep.zip missing; echo after" 2>&1)
    assert_failure "$sh/archive .zip under set -e with zip failing fails" "$?"
    assert_not_contains "$sh/archive .zip under set -e with zip failing stops its caller" "after" "$actual"
    assert_eq "$sh/archive .zip under set -e with zip failing puts the previous archive back" "PRECIOUS" "$(cat "$WORK/strict/keep.zip" 2>/dev/null)"
    assert_eq "$sh/archive .zip under set -e with zip failing leaves no staging directory" "" "$(ls -A "$WORK/strict" | grep '^\.archive\.' | tr -d '\n')"
    # zip fails, and then the move back (the stub of the case above).
    printf '#!/bin/sh\nmkdir -p keep.zip/previous\nexit 3\n' > "$WORK/strict/bin/zip"
    chmod +x "$WORK/strict/bin/zip"
    actual=$("$sh" -c "$_strict; archive keep.zip src; echo after" 2>&1)
    assert_contains "$sh/archive .zip under set -e with the move back failing says where the previous archive is" "archive: previous 'keep.zip' kept at ./.archive." "$actual"
    assert_eq "$sh/archive .zip under set -e with the move back failing keeps the previous archive" "PRECIOUS" "$(cat "$WORK/strict"/.archive.*/previous 2>/dev/null)"
    rm -rf "$WORK/strict/keep.zip" "$WORK/strict"/.archive.*
    printf '#!/bin/sh\nexit 2\n' > "$WORK/strict/bin/7z"
    chmod +x "$WORK/strict/bin/7z"
    echo PRECIOUS > "$WORK/strict/keep.7z"
    actual=$("$sh" -c "$_strict; archive keep.7z src; echo after" 2>&1)
    assert_failure "$sh/archive .7z under set -e with 7z failing fails" "$?"
    assert_eq "$sh/archive .7z under set -e with 7z failing puts the previous archive back" "PRECIOUS" "$(cat "$WORK/strict/keep.7z" 2>/dev/null)"
    assert_eq "$sh/archive .7z under set -e with 7z failing leaves no staging directory" "" "$(ls -A "$WORK/strict" | grep '^\.archive\.' | tr -d '\n')"
    # A cleanup that fails (an rm that refuses the staging directory) is not
    # a failed archive: the new archive is already in place, so archive
    # still succeeds and its caller goes on.
    rm -f "$WORK/strict/bin/zip" "$WORK/strict/bin/7z" "$WORK/strict/keep.7z"
    printf '#!/bin/sh\nfor a; do case $a in *.archive.*) exit 1 ;; esac; done\nexec %s "$@"\n' "$(command -v rm)" > "$WORK/strict/bin/rm"
    chmod +x "$WORK/strict/bin/rm"
    echo PRECIOUS > "$WORK/strict/keep.zip"
    actual=$("$sh" -c "$_strict; archive keep.zip src; echo after" 2>&1)
    assert_success "$sh/archive .zip under set -e with the cleanup failing succeeds" "$?"
    assert_contains "$sh/archive .zip under set -e with the cleanup failing lets its caller go on" "after" "$actual"
    assert_eq "$sh/archive .zip under set -e with the cleanup failing published the archive" "src/ src/x " "$(unzip -Z1 "$WORK/strict/keep.zip" 2>/dev/null | sort | tr '\n' ' ')"
    rm -rf "$WORK/strict"

    # `set -- "$@" x` per source made the 7z branch quadratic: 20000 sources
    # took minutes in bash before 7z even started. Linear, it is well under a
    # second; the timeout only catches the quadratic form.
    echo "[$sh] archive .7z hands a long source list over in linear time"
    printf '#!/bin/sh\necho "$# $4 $5 $6" > "%s/argc"\n' "$WORK" > "$WORK/upd/7z"
    timeout 20 "$sh" -c "source '$FUNCTIONS_SH' && PATH='$WORK/upd:$PATH' && cd '$WORK' && archive long.7z -x @l \$(seq -f 'f%g' 20000)" >/dev/null 2>&1
    assert_success "$sh/archive .7z 20000 sources within the timeout" "$?"
    assert_eq "$sh/archive .7z 20000 sources all passed, switch-shaped ones as paths" "20005 ./-x ./@l f1" "$(cat "$WORK/argc" 2>/dev/null)"
    # With the output already there, every source is also checked against it.
    rm -f "$WORK/argc"
    : > "$WORK/long.7z"
    timeout 20 "$sh" -c "source '$FUNCTIONS_SH' && PATH='$WORK/upd:$PATH' && cd '$WORK' && archive long.7z -x @l ./long.7z \$(seq -f 'f%g' 20000)" >/dev/null 2>&1
    assert_success "$sh/archive .7z 20000 sources over an existing output within the timeout" "$?"
    assert_eq "$sh/archive .7z 20000 sources over an existing output, itself left out" "20005 ./-x ./@l f1" "$(cat "$WORK/argc" 2>/dev/null)"
    rm -rf "$WORK/upd" "$WORK/argc" "$WORK/rel.7z" "$WORK/long.7z"
}

# pwsh: stdout, stderr (color codes stripped) and the process exit status of
# one -Command run in $WORK, with an 'after' line to show whether the run went
# on past the command. Usage: pwsh_outcome <command>
pwsh_outcome() {
    pwsh -NoProfile -NonInteractive -Command ". '$FUNCTIONS_PS1_COMBINED'; Set-Location '$WORK'; $1; 'after'" \
        > "$WORK/pwsh.out" 2> "$WORK/pwsh.err"
    local status=$?
    printf 'out=%s\nerr=%s\nstatus=%s\n' \
        "$(tr -d '\r' < "$WORK/pwsh.out")" \
        "$(sed 's/\x1b\[[0-9;]*m//g' "$WORK/pwsh.err" | tr -d '\r')" "$status"
    rm -f "$WORK/pwsh.out" "$WORK/pwsh.err"
}

# Usage: assert_pwsh_same_as_long <label> <short command> <long command>
assert_pwsh_same_as_long() {
    local label="$1" short long
    short=$(pwsh_outcome "$2")
    long=$(pwsh_outcome "$3")
    assert_match "pwsh/$label reports an error" "^err=.+" "$long"
    assert_eq "pwsh/$label matches the long name" "$long" "$short"
}

# =============================================================================
# Bash tests
# =============================================================================
echo "================================================"
echo "  Testing functions.sh with BASH"
echo "================================================"

echo "[bash] guard: non-interactive source skips functions"
actual=$(bash -c "
    source '$FUNCTIONS_SH_GUARDED'
    type digest >/dev/null 2>&1 && echo 'DEFINED' || echo 'UNDEFINED'
" | tr -d '\r')
assert_eq "bash/guard non-interactive" "UNDEFINED" "$actual"

# --- digest ---
echo "[bash] digest md5"
setup_hash_file
actual=$(run_bash "$FUNCTIONS_SH" "digest md5 '$WORK/hashfile.txt'")
assert_eq "bash/digest md5" "$EXPECTED_MD5" "$actual"

echo "[bash] digest sha256"
setup_hash_file
actual=$(run_bash "$FUNCTIONS_SH" "digest sha256 '$WORK/hashfile.txt'")
assert_eq "bash/digest sha256" "$EXPECTED_SHA256" "$actual"

# A first operand that is no algo token is a file (the algo defaults to
# sha256), so "bad" is reported as a missing file and the real one is hashed.
echo "[bash] digest with a non-algo first operand"
actual=$(run_bash "$FUNCTIONS_SH" "digest bad '$WORK/hashfile.txt' 2>&1; echo \$?")
assert_contains "bash/digest non-algo operand is a file" "'bad' is not a file" "$actual"
assert_contains "bash/digest non-algo operand still hashes the rest" "$EXPECTED_SHA256" "$actual"
assert_eq "bash/digest non-algo operand exits 1" "1" "$(printf '%s\n' "$actual" | tail -1)"

echo "[bash] digest sha512"
setup_hash_file
actual=$(run_bash "$FUNCTIONS_SH" "digest sha512 '$WORK/hashfile.txt'")
assert_eq "bash/digest sha512" "$EXPECTED_SHA512" "$actual"

# --- mkfile ---
echo "[bash] mkfile"
run_bash "$FUNCTIONS_SH" "mkfile 1K '$WORK/dummy.bin'" >/dev/null
assert_success "bash/mkfile exit code" "$?"
assert_exists "bash/mkfile created" "$WORK/dummy.bin"
actual=$(stat -c%s "$WORK/dummy.bin")
assert_eq "bash/mkfile size" "1024" "$actual"
rm -f "$WORK/dummy.bin"

echo "[bash] mkfile neutralizes a leading-dash path"
# Pre-fix `mkfile 1K -x` ran `truncate -s 1K -x` and truncate parsed -x as an
# option, so no file was made. The ./ guard makes it create a file named -x.
run_bash "$FUNCTIONS_SH" "cd '$WORK' && mkfile 1K -dashfile" >/dev/null 2>&1
assert_exists "bash/mkfile leading-dash created" "$WORK/-dashfile"
rm -f "$WORK/-dashfile"

# mkfile's refusals and failures, the same for bash and zsh: $1 is the shell.
# The size is digits with an optional K, M, G or T, as pwsh takes it, checked
# before truncate runs: truncate read -1 as "one byte shorter" and went on.
# A failure is mkfile's status: a trailing unset used to turn every one into
# 0, so `mkfile 10X f && ...` and `mkfile 1K nodir/f && ...` went on.
mkfile_posix_cases() {
    local sh="$1" run="run_$1" d="$WORK/mkfile" size out
    rm -rf "$d"
    mkdir -p "$d/nobin"
    printf 'IMPORTANT DATA\n' > "$d/orig.bin"

    echo "[$sh] mkfile refuses a size that is not digits with an optional K, M, G or T"
    for size in -1 10X 1KB 99999999999T; do
        cp "$d/orig.bin" "$d/keep.bin"
        out=$($run "$FUNCTIONS_SH" "mkfile '$size' '$d/keep.bin' && echo chain-ran" 2>/dev/null)
        assert_failure "$sh/mkfile $size exits nonzero" "$?"
        assert_eq "$sh/mkfile $size stops a && chain" "" "$out"
        cmp -s "$d/orig.bin" "$d/keep.bin"
        assert_success "$sh/mkfile $size keeps the file as it was" "$?"
    done

    echo "[$sh] mkfile fails when truncate does: no such folder, a read-only file, no truncate"
    out=$($run "$FUNCTIONS_SH" "mkfile 1K '$d/nodir/x.bin' && echo chain-ran" 2>/dev/null)
    assert_failure "$sh/mkfile into a missing folder exits nonzero" "$?"
    assert_eq "$sh/mkfile into a missing folder stops a && chain" "" "$out"
    # root ignores the mode bits, so there it is skipped.
    : > "$d/ro.bin"
    if [ "$(id -u)" -ne 0 ] && chmod 444 "$d/ro.bin" 2>/dev/null && [ ! -w "$d/ro.bin" ]; then
        out=$($run "$FUNCTIONS_SH" "mkfile 1K '$d/ro.bin' && echo chain-ran" 2>/dev/null)
        assert_failure "$sh/mkfile on a read-only file exits nonzero" "$?"
        assert_eq "$sh/mkfile on a read-only file stops a && chain" "" "$out"
        chmod 644 "$d/ro.bin"
    else
        echo "  SKIP: $sh/mkfile on a read-only file (running as root)"
    fi
    out=$($run "$FUNCTIONS_SH" "PATH='$d/nobin'; mkfile 1K '$d/x.bin' && echo chain-ran" 2>/dev/null)
    assert_failure "$sh/mkfile without truncate exits nonzero" "$?"
    assert_eq "$sh/mkfile without truncate stops a && chain" "" "$out"

    echo "[$sh] mkfile reads 010 as ten bytes and 1k as 1024, as pwsh does"
    # uutils' truncate reads a leading 0 as octal: 010 was 8 bytes there.
    $run "$FUNCTIONS_SH" "mkfile 010 '$d/ten.bin' && mkfile 1k '$d/kib.bin'" >/dev/null 2>&1
    assert_success "$sh/mkfile 010 and 1k exit 0" "$?"
    assert_eq "$sh/mkfile 010 is ten bytes" "10" "$(stat -c%s "$d/ten.bin" 2>/dev/null)"
    assert_eq "$sh/mkfile 1k is 1024 bytes" "1024" "$(stat -c%s "$d/kib.bin" 2>/dev/null)"

    echo "[$sh] mkfile resizes an existing file and keeps its leading bytes"
    # truncate -s changes only the length: growing pads with zeros, shrinking
    # cuts the tail, and the bytes before the new end stay. pwsh does the same.
    cp "$d/orig.bin" "$d/grow.bin"
    cp "$d/orig.bin" "$d/shrink.bin"
    $run "$FUNCTIONS_SH" "mkfile 1K '$d/grow.bin' && mkfile 9 '$d/shrink.bin'" >/dev/null 2>&1
    assert_success "$sh/mkfile on existing files exits 0" "$?"
    mkfile_assert_resized "$sh" "$d"
    rm -rf "$d"
}

# mkfile_assert_resized <label> <dir>: grow.bin and shrink.bin started as
# orig.bin (15 bytes); grow.bin is now 1K and shrink.bin 9 bytes.
mkfile_assert_resized() {
    local sh="$1" d="$2"
    assert_eq "$sh/mkfile grows an existing file to 1K" "1024" "$(stat -c%s "$d/grow.bin" 2>/dev/null)"
    cmp -s -n 15 "$d/orig.bin" "$d/grow.bin"
    assert_success "$sh/mkfile keeps a grown file's content" "$?"
    assert_eq "$sh/mkfile pads a grown file with zeros" "0" \
        "$(tail -c +16 "$d/grow.bin" | tr -d '\000' | wc -c | tr -d ' ')"
    assert_eq "$sh/mkfile shrinks an existing file to 9 bytes" "9" "$(stat -c%s "$d/shrink.bin" 2>/dev/null)"
    assert_eq "$sh/mkfile keeps a shrunk file's leading bytes" "IMPORTANT" "$(cat "$d/shrink.bin" 2>/dev/null)"
}
mkfile_posix_cases bash

# --- archive + extract (tar.gz) ---
echo "[bash] archive + extract tar.gz"
setup_fixtures
run_bash "$FUNCTIONS_SH" "cd '$WORK' && archive '$WORK/test.tar.gz' src" 2>/dev/null
assert_success "bash/archive tar.gz exit code" "$?"
assert_exists "bash/archive tar.gz" "$WORK/test.tar.gz"
mkdir -p "$WORK/extracted"
cp "$WORK/test.tar.gz" "$WORK/extracted/"
run_bash "$FUNCTIONS_SH" "cd '$WORK/extracted' && extract '$WORK/extracted/test.tar.gz'"
assert_success "bash/extract tar.gz exit code" "$?"
assert_exists "bash/extract tar.gz" "$WORK/extracted/src/file1.txt"
rm -rf "$WORK/test.tar.gz" "$WORK/extracted"

# --- archive + extract (zip) ---
echo "[bash] archive + extract zip"
setup_fixtures
run_bash "$FUNCTIONS_SH" "cd '$WORK' && archive '$WORK/test.zip' src" 2>/dev/null
assert_success "bash/archive zip exit code" "$?"
assert_exists "bash/archive zip" "$WORK/test.zip"
mkdir -p "$WORK/extracted"
run_bash "$FUNCTIONS_SH" "cd '$WORK/extracted' && extract '$WORK/test.zip'"
assert_success "bash/extract zip exit code" "$?"
assert_exists "bash/extract zip" "$WORK/extracted/src/file1.txt"
rm -rf "$WORK/test.zip" "$WORK/extracted"

# --- archive: a source named like an option must never be parsed as one ---
echo "[bash] archive neutralizes an option-shaped source name (tar.gz)"
setup_crafted
run_bash "$FUNCTIONS_SH" "cd '$WORK/crafted' && archive '$WORK/out.tar.gz' *" 2>/dev/null
assert_success "bash/archive crafted glob tar.gz exit code" "$?"
assert_not_exists "bash/archive crafted glob tar.gz ran no command" "$WORK/crafted/pwned"
actual=$(tar tzf "$WORK/out.tar.gz" 2>/dev/null)
assert_contains "bash/archive crafted glob tar.gz stored the file" "$CRAFTED_SRC" "$actual"

echo "[bash] archive treats every argument after the output as a source"
setup_crafted
err=$(run_bash_stderr "$FUNCTIONS_SH" "cd '$WORK/crafted' && archive '$WORK/out2.tar.gz' -C bait.txt")
run_bash "$FUNCTIONS_SH" "cd '$WORK/crafted' && archive '$WORK/out2.tar.gz' -C bait.txt" 2>/dev/null
assert_failure "bash/archive does not honour -C as a tar option" "$?"
# tar looked for a file called -C, and the failed run left no archive.
assert_contains "bash/archive looked for a file called -C" "-C: Cannot stat" "$err"
assert_not_exists "bash/archive failed run with -C left no archive" "$WORK/out2.tar.gz"
# With a file of that name there, both are stored, and tar did not chdir.
: > "$WORK/crafted/-C"
run_bash "$FUNCTIONS_SH" "cd '$WORK/crafted' && archive '$WORK/out2.tar.gz' -C bait.txt" 2>/dev/null
assert_success "bash/archive with a file called -C exit code" "$?"
actual=$(tar tzf "$WORK/out2.tar.gz" 2>/dev/null)
assert_contains "bash/archive stored the source that followed it" "bait.txt" "$actual"
assert_contains "bash/archive stored the file called -C" "-C" "$actual"
assert_not_contains "bash/archive did not chdir for -C" "crafted" "$actual"

echo "[bash] archive neutralizes an option-shaped source name (zip)"
setup_crafted
run_bash "$FUNCTIONS_SH" "cd '$WORK/crafted' && archive '$WORK/out.zip' *" >/dev/null 2>&1
assert_success "bash/archive crafted glob zip exit code" "$?"
assert_not_exists "bash/archive crafted glob zip ran no command" "$WORK/crafted/pwned"
assert_exists "bash/archive crafted glob zip created the archive" "$WORK/out.zip"
actual=$(unzip -l "$WORK/out.zip" 2>/dev/null)
assert_contains "bash/archive crafted glob zip stored the file" "$CRAFTED_SRC" "$actual"

echo "[bash] archive 7z gets neither a switch nor a listfile"
setup_archiver_stubs
run_bash "$FUNCTIONS_SH" "export PATH='$WORK/stubbin:$PATH'; cd '$WORK/stubsrc' && archive '$WORK/out.7z' -x '@list'" >/dev/null 2>&1
assert_exists "bash/archive 7z reached the stub" "$STUB_ARGV"
actual=$(tr '\n' ' ' < "$STUB_ARGV" 2>/dev/null)
# The third word excludes archive's staging directory (see the .zip/.7z
# branch); what matters here is that the sources arrive as paths.
assert_match "bash/archive 7z argv" "^a $WORK/out\\.7z -xr!\\.archive\\.[A-Za-z0-9]{6} \\./-x \\./@list $" "$actual"
assert_not_contains "bash/archive 7z got no -- marker" "--" "$actual"
assert_exists "bash/archive 7z published the archive" "$WORK/out.7z"

echo "[bash] extract 7z gets neither a switch nor a listfile"
setup_archiver_stubs
run_bash "$FUNCTIONS_SH" "export PATH='$WORK/stubbin:$PATH'; cd '$WORK/stubsrc' && extract '-x.7z'" >/dev/null 2>&1
actual=$(tr '\n' ' ' < "$STUB_ARGV" 2>/dev/null)
assert_eq "bash/extract 7z switch-shaped name" "x ./-x.7z " "$actual"
assert_not_contains "bash/extract 7z switch-shaped got no -- marker" "--" "$actual"
rm -f "$STUB_ARGV"
run_bash "$FUNCTIONS_SH" "export PATH='$WORK/stubbin:$PATH'; cd '$WORK/stubsrc' && extract '@a.7z'" >/dev/null 2>&1
actual=$(tr '\n' ' ' < "$STUB_ARGV" 2>/dev/null)
assert_eq "bash/extract 7z listfile-shaped name" "x ./@a.7z " "$actual"
assert_not_contains "bash/extract 7z listfile-shaped got no -- marker" "--" "$actual"

# --- extract: several archives in one call; one failure does not hide the rest ---
echo "[bash] extract multiple archives"
setup_fixtures
mkdir -p "$WORK/second" && echo second > "$WORK/second/file2.txt"
run_bash "$FUNCTIONS_SH" "cd '$WORK' && archive '$WORK/one.tar.gz' src && archive '$WORK/two.tar.gz' second" 2>/dev/null
mkdir -p "$WORK/multi"
run_bash "$FUNCTIONS_SH" "cd '$WORK/multi' && extract '$WORK/one.tar.gz' '$WORK/two.tar.gz'"
assert_success "bash/extract multi exit code" "$?"
assert_exists "bash/extract multi first archive" "$WORK/multi/src/file1.txt"
assert_exists "bash/extract multi second archive" "$WORK/multi/second/file2.txt"
rm -rf "$WORK/multi" && mkdir -p "$WORK/multi"
run_bash "$FUNCTIONS_SH" "cd '$WORK/multi' && extract '$WORK/one.tar.gz' '$WORK/missing.tar.gz'" 2>/dev/null
assert_eq "bash/extract multi with a missing archive exits 1" "1" "$?"
assert_exists "bash/extract multi still extracted the good archive" "$WORK/multi/src/file1.txt"
rm -rf "$WORK/one.tar.gz" "$WORK/two.tar.gz" "$WORK/second" "$WORK/multi"

# --- xt / pk: short names for extract / archive ---
short_name_tests bash
archive_posix_tests bash

echo "[bash] digest several files"
setup_fixtures
printf 'one' > "$WORK/d1.txt"; printf 'two' > "$WORK/d2.txt"
actual=$(run_bash "$FUNCTIONS_SH" "digest sha256 '$WORK/d1.txt' '$WORK/d2.txt'")
assert_success "bash/digest multi exit code" "$?"
assert_eq "bash/digest multi prints one line per file" "2" "$(printf '%s\n' "$actual" | wc -l | tr -d ' ')"
assert_contains "bash/digest multi names the file" "$WORK/d2.txt" "$actual"
run_bash "$FUNCTIONS_SH" "digest sha256 '$WORK/d1.txt' '$WORK/missing.txt'" 2>/dev/null
assert_eq "bash/digest multi with a missing file exits 1" "1" "$?"
rm -rf "$WORK/d1.txt" "$WORK/d2.txt"

# `[ -f ]` is true for a file that cannot be READ, and the hash used to be
# piped into awk, whose status is the one the pipeline reports: the *sum
# tool's "Permission denied" reached stderr while digest printed an empty
# line and returned 0. root ignores the mode bits, so there it is skipped.
echo "[bash] digest reports an unreadable file"
: > "$WORK/noread.txt"
if [ "$(id -u)" -ne 0 ] && chmod 000 "$WORK/noread.txt" 2>/dev/null && [ ! -r "$WORK/noread.txt" ]; then
    run_bash "$FUNCTIONS_SH" "digest sha256 '$WORK/noread.txt'" >/dev/null 2>&1
    assert_eq "bash/digest unreadable file exits 1" "1" "$?"
    chmod 600 "$WORK/noread.txt"
else
    echo "  SKIP: bash/digest unreadable file (running as root)"
fi
rm -f "$WORK/noread.txt"

dg_posix_cases bash

echo "[bash] archive + extract tar.bz2"
setup_fixtures
run_bash "$FUNCTIONS_SH" "cd '$WORK' && archive '$WORK/test.tar.bz2' src" 2>/dev/null
assert_success "bash/archive tar.bz2 exit code" "$?"
assert_exists "bash/archive tar.bz2" "$WORK/test.tar.bz2"
mkdir -p "$WORK/extracted"
cp "$WORK/test.tar.bz2" "$WORK/extracted/"
run_bash "$FUNCTIONS_SH" "cd '$WORK/extracted' && extract 'test.tar.bz2'" 2>/dev/null
assert_success "bash/extract tar.bz2 exit code" "$?"
assert_exists "bash/extract tar.bz2" "$WORK/extracted/src/file1.txt"
rm -rf "$WORK/test.tar.bz2" "$WORK/extracted"

echo "[bash] archive + extract tar.xz"
setup_fixtures
run_bash "$FUNCTIONS_SH" "cd '$WORK' && archive '$WORK/test.tar.xz' src" 2>/dev/null
assert_success "bash/archive tar.xz exit code" "$?"
assert_exists "bash/archive tar.xz" "$WORK/test.tar.xz"
mkdir -p "$WORK/extracted"
cp "$WORK/test.tar.xz" "$WORK/extracted/"
run_bash "$FUNCTIONS_SH" "cd '$WORK/extracted' && extract 'test.tar.xz'" 2>/dev/null
assert_success "bash/extract tar.xz exit code" "$?"
assert_exists "bash/extract tar.xz" "$WORK/extracted/src/file1.txt"
rm -rf "$WORK/test.tar.xz" "$WORK/extracted"

# --- .tar.zst and its .tzst alias (the alias is what tgz/tbz2/txz are to
# --- their long forms: same branch, same tar --zstd call) ---
echo "[bash] archive + extract tar.zst / tzst"
for _ext in tar.zst tzst; do
    setup_fixtures
    run_bash "$FUNCTIONS_SH" "cd '$WORK' && archive '$WORK/test.$_ext' src" 2>/dev/null
    assert_success "bash/archive .$_ext exit code" "$?"
    assert_exists "bash/archive .$_ext" "$WORK/test.$_ext"
    mkdir -p "$WORK/extracted"
    cp "$WORK/test.$_ext" "$WORK/extracted/"
    run_bash "$FUNCTIONS_SH" "cd '$WORK/extracted' && extract 'test.$_ext'" 2>/dev/null
    assert_success "bash/extract .$_ext exit code" "$?"
    assert_exists "bash/extract .$_ext" "$WORK/extracted/src/file1.txt"
done

# --- single-file compression: one source in, the named output out, source kept
echo "[bash] archive + extract single-file formats"
for _ext in $SINGLE_FMTS; do
    setup_single_file
    run_bash "$FUNCTIONS_SH" "cd '$WORK/one' && archive 'payload.bin.$_ext' payload.bin" 2>/dev/null
    assert_success "bash/archive single-file .$_ext exit code" "$?"
    assert_exists "bash/archive single-file .$_ext wrote the output" "$WORK/one/payload.bin.$_ext"
    assert_exists "bash/archive single-file .$_ext kept the source" "$WORK/one/payload.bin"
    mkdir -p "$WORK/back"
    cp "$WORK/one/payload.bin.$_ext" "$WORK/back/"
    run_bash "$FUNCTIONS_SH" "cd '$WORK/back' && extract 'payload.bin.$_ext'" 2>/dev/null
    assert_success "bash/extract single-file .$_ext exit code" "$?"
    actual=$(sha256sum "$WORK/back/payload.bin" 2>/dev/null | cut -d' ' -f1)
    assert_eq "bash/extract single-file .$_ext round-trips the bytes" "$PAYLOAD_SHA" "$actual"
done

# These four tools compress exactly one file: a second source or a directory
# has to be refused, not quietly turned into a tarball or applied to arg one.
echo "[bash] archive single-file refuses several sources and directories"
for _ext in $SINGLE_FMTS; do
    setup_single_file
    cp "$WORK/one/payload.bin" "$WORK/one/second.bin"
    err=$(run_bash_stderr "$FUNCTIONS_SH" "cd '$WORK/one' && archive 'multi.$_ext' payload.bin second.bin")
    assert_contains "bash/archive .$_ext several sources usage" "$SINGLE_USAGE" "$err"
    run_bash "$FUNCTIONS_SH" "cd '$WORK/one' && archive 'multi.$_ext' payload.bin second.bin" 2>/dev/null
    assert_eq "bash/archive .$_ext several sources exits 1" "1" "$?"
    assert_not_exists "bash/archive .$_ext several sources wrote nothing" "$WORK/one/multi.$_ext"
    run_bash "$FUNCTIONS_SH" "cd '$WORK' && archive '$WORK/dir.$_ext' one" 2>/dev/null
    assert_eq "bash/archive .$_ext directory exits 1" "1" "$?"
    assert_not_exists "bash/archive .$_ext directory wrote nothing" "$WORK/dir.$_ext"
done

# A compressor missing from PATH is a named per-item failure, not a "command
# not found" and not a truncated output file: archive's guard runs BEFORE the
# redirection that would create it.
echo "[bash] archive and extract report a missing compressor"
for _ext in $SINGLE_FMTS; do
    setup_single_file
    single_tools "$_ext"
    err=$(run_bash_stderr "$FUNCTIONS_SH" "export PATH='$WORK/nobin'; cd '$WORK/one' && archive 'gone.$_ext' payload.bin")
    assert_contains "bash/archive missing $CTOOL message" "archive: $CTOOL is not installed" "$err"
    run_bash "$FUNCTIONS_SH" "export PATH='$WORK/nobin'; cd '$WORK/one' && archive 'gone.$_ext' payload.bin" 2>/dev/null
    assert_eq "bash/archive missing $CTOOL exits 1" "1" "$?"
    assert_not_exists "bash/archive missing $CTOOL wrote nothing" "$WORK/one/gone.$_ext"
    mkdir -p "$WORK/noload"
    run_bash "$FUNCTIONS_SH" "cd '$WORK/one' && archive '$WORK/noload/payload.bin.$_ext' payload.bin" 2>/dev/null
    err=$(run_bash_stderr "$FUNCTIONS_SH" "export PATH='$WORK/nobin'; cd '$WORK/noload' && extract 'payload.bin.$_ext'")
    assert_contains "bash/extract missing $DTOOL message" "extract: $DTOOL is not installed" "$err"
    run_bash "$FUNCTIONS_SH" "export PATH='$WORK/nobin'; cd '$WORK/noload' && extract 'payload.bin.$_ext'" 2>/dev/null
    assert_eq "bash/extract missing $DTOOL exits 1" "1" "$?"
    assert_not_exists "bash/extract missing $DTOOL wrote nothing" "$WORK/noload/payload.bin"
done

# A source that does not exist used to reach the compressor, which meant the
# output had already been created or truncated by the time it failed: naming
# an existing archive as the output destroyed it. Nothing may be written.
echo "[bash] archive single-file refuses a missing source"
for _ext in $SINGLE_FMTS; do
    setup_single_file
    printf 'PRECIOUS' > "$WORK/one/keep.$_ext"
    err=$(run_bash_stderr "$FUNCTIONS_SH" "cd '$WORK/one' && archive 'keep.$_ext' missing.bin")
    assert_contains "bash/archive .$_ext missing source usage" "$SINGLE_USAGE" "$err"
    run_bash "$FUNCTIONS_SH" "cd '$WORK/one' && archive 'keep.$_ext' missing.bin" 2>/dev/null
    assert_eq "bash/archive .$_ext missing source exits 1" "1" "$?"
    assert_eq "bash/archive .$_ext missing source left the output untouched" "PRECIOUS" "$(cat "$WORK/one/keep.$_ext" 2>/dev/null)"
    assert_not_exists "bash/archive .$_ext missing source made no new output" "$WORK/one/missing.bin.$_ext"
done

# `archive f.gz f.gz` opened f.gz for the compressor's output before reading
# it, so the source came back as a compressed EMPTY stream — and gzip/bzip2/xz
# exited 0 doing it. Spellings that resolve to the same path are refused
# outright, with the file left exactly as it was; names that reach the source
# through a link are the next block's business.
echo "[bash] archive single-file refuses an output that is the source"
for _ext in $SINGLE_FMTS; do
    setup_single_file
    printf 'ORIGINAL' > "$WORK/one/self.$_ext"
    for _spell in "self.$_ext" "./self.$_ext"; do
        err=$(run_bash_stderr "$FUNCTIONS_SH" "cd '$WORK/one' && archive '$_spell' 'self.$_ext'")
        assert_contains "bash/archive .$_ext output '$_spell' is the source" "is the source file" "$err"
        assert_eq "bash/archive .$_ext output '$_spell' left the source intact" "ORIGINAL" "$(cat "$WORK/one/self.$_ext" 2>/dev/null)"
    done
    run_bash "$FUNCTIONS_SH" "cd '$WORK/one' && archive 'self.$_ext' 'self.$_ext'" 2>/dev/null
    assert_eq "bash/archive .$_ext output is the source exits 1" "1" "$?"
done

# Comparing resolved paths does not establish identity: a hard link and a chain
# of symlinks name the same file by a different path, and a check that only
# compares strings lets them through. What actually keeps the source safe is
# that the compressor writes a temporary sibling of the output which is renamed
# into place afterwards — the source is never the file being written, whatever
# it is called — so what is asserted here is the source surviving, in the lane
# that refuses these and in the lane that goes ahead and compresses them.
echo "[bash] archive single-file cannot truncate the source through another name"
for _ext in $SINGLE_FMTS; do
    setup_single_file
    ln -s payload.bin "$WORK/one/hop1.$_ext"
    ln -s "hop1.$_ext" "$WORK/one/hop2.$_ext"
    for _hop in "hop1.$_ext" "hop2.$_ext"; do
        run_bash "$FUNCTIONS_SH" "cd '$WORK/one' && archive '$_hop' payload.bin" >/dev/null 2>&1
        actual=$(sha256sum "$WORK/one/payload.bin" 2>/dev/null | cut -d' ' -f1)
        assert_eq "bash/archive .$_ext symlink '$_hop' left the source intact" "$PAYLOAD_SHA" "$actual"
    done
    if ln "$WORK/one/payload.bin" "$WORK/one/hard.$_ext" 2>/dev/null; then
        run_bash "$FUNCTIONS_SH" "cd '$WORK/one' && archive 'hard.$_ext' payload.bin" >/dev/null 2>&1
        actual=$(sha256sum "$WORK/one/payload.bin" 2>/dev/null | cut -d' ' -f1)
        assert_eq "bash/archive .$_ext hard link left the source intact" "$PAYLOAD_SHA" "$actual"
    else
        echo "  SKIP: bash/archive .$_ext hard link (filesystem refused)"
    fi
done

# A directory sitting where the output should go is not an output. The
# single-file branch renamed its temporary INTO that directory and reported
# success with no archive written; the tar and zip branches only failed late,
# and pwsh's Compress-Archive -Force deleted the directory on the way.
echo "[bash] archive refuses a directory at the output path"
for _fmt in gz tar.gz zip; do
    setup_single_file
    mkdir -p "$WORK/one/out.$_fmt"
    err=$(run_bash_stderr "$FUNCTIONS_SH" "cd '$WORK/one' && archive 'out.$_fmt' payload.bin")
    assert_contains "bash/archive .$_fmt directory output message" "is a directory" "$err"
    run_bash "$FUNCTIONS_SH" "cd '$WORK/one' && archive 'out.$_fmt' payload.bin" >/dev/null 2>&1
    assert_eq "bash/archive .$_fmt directory output exits 1" "1" "$?"
    assert_exists "bash/archive .$_fmt directory output still there" "$WORK/one/out.$_fmt"
    assert_eq "bash/archive .$_fmt directory output stayed empty" "" "$(ls "$WORK/one/out.$_fmt")"
done

# A compressor that starts and then fails must not look like success: the
# partial temporary goes, an existing output keeps its contents, and the
# failure is reported. The stub exits 3 after writing to stdout, so there IS a
# partial temporary to clean up.
echo "[bash] archive reports a compressor that fails"
    setup_single_file
    mkdir -p "$WORK/stub3"
    printf '#!/bin/sh\nprintf PARTIAL\nexit 3\n' > "$WORK/stub3/gzip"
    chmod +x "$WORK/stub3/gzip"
    printf 'PRECIOUS' > "$WORK/one/keep.gz"
    run_bash "$FUNCTIONS_SH" "export PATH='$WORK/stub3:$PATH'; cd '$WORK/one' && archive 'keep.gz' payload.bin" >/dev/null 2>&1
    assert_eq "bash/archive compressor failure exits with the tool's code" "3" "$?"
    assert_eq "bash/archive compressor failure left the output untouched" "PRECIOUS" "$(cat "$WORK/one/keep.gz" 2>/dev/null)"
    assert_eq "bash/archive compressor failure left no temporary behind" "" "$(ls -A "$WORK/one" | grep -E '^\.archive\.|\.tmp\.' | tr -d '\n')"

# Staging happens inside a private 0700 directory nobody else can traverse,
# which is what keeps the name the compressor reopens from being swapped for a
# symlink. There is no fallback for a missing mktemp, deliberately: any
# predictable name would hand that window straight back. These two cases check
# the branch fails CLOSED instead -- with mktemp gone entirely, and with mktemp
# present but unable to produce a directory -- writing nothing either way.
echo "[bash] archive requires mktemp for the staging directory"
setup_single_file
# a PATH carrying the real compressor but no mktemp, so the branch gets past
# its own tool check and fails on this one
mkdir -p "$WORK/nomk"
ln -s "$(command -v gzip)" "$WORK/nomk/gzip"
err=$(run_bash_stderr "$FUNCTIONS_SH" "export PATH='$WORK/nomk'; cd '$WORK/one' && archive 'out.gz' payload.bin")
assert_contains "bash/archive missing mktemp message" "archive: mktemp is not installed" "$err"
run_bash "$FUNCTIONS_SH" "export PATH='$WORK/nomk'; cd '$WORK/one' && archive 'out.gz' payload.bin" >/dev/null 2>&1
assert_eq "bash/archive missing mktemp exits 1" "1" "$?"
assert_not_exists "bash/archive missing mktemp wrote nothing" "$WORK/one/out.gz"

# mktemp present but unable to produce a directory: refuse, rather than fall
# back to any name an attacker could have guessed. The old predictable name is
# planted as a symlink to prove nothing reaches for it any more.
echo "[bash] archive falls back to no predictable name when mktemp fails"
setup_single_file
mkdir -p "$WORK/failmk"
printf '#!/bin/sh\nexit 1\n' > "$WORK/failmk/mktemp"
chmod +x "$WORK/failmk/mktemp"
printf 'VICTIM' > "$WORK/one/victim"
run_bash "$FUNCTIONS_SH" "export PATH='$WORK/failmk:$PATH'; cd '$WORK/one' && ln -s victim \"out.gz.tmp.\$\$\" && archive 'out.gz' payload.bin" >/dev/null 2>&1
assert_eq "bash/archive unusable mktemp exits nonzero" "1" "$?"
assert_eq "bash/archive unusable mktemp touched no predictable name" "VICTIM" "$(cat "$WORK/one/victim" 2>/dev/null)"
assert_not_exists "bash/archive unusable mktemp produced no output" "$WORK/one/out.gz"
# '.archive.' only here: the fixture deliberately plants a file whose own name
# ends in .tmp.<pid>, and that plant is the point of the case, not a leftover.
assert_eq "bash/archive unusable mktemp left no staging directory" "" "$(ls -A "$WORK/one" | grep '^\.archive\.' | tr -d '\n')"

# Publishing the staged archive can fail on its own (a read-only directory, a
# full disk). The staged file must not be left lying around as a stray .tmp,
# and the failure must be reported. A stub mv makes it fail as any user.
echo "[bash] archive cleans up when the publish fails"
setup_single_file
mkdir -p "$WORK/stubmv"
printf '#!/bin/sh\nexit 7\n' > "$WORK/stubmv/mv"
chmod +x "$WORK/stubmv/mv"
run_bash "$FUNCTIONS_SH" "export PATH='$WORK/stubmv:$PATH'; cd '$WORK/one' && archive 'out.gz' payload.bin" >/dev/null 2>&1
assert_eq "bash/archive publish failure exits with mv's code" "7" "$?"
assert_not_exists "bash/archive publish failure wrote no output" "$WORK/one/out.gz"
assert_eq "bash/archive publish failure left no temporary behind" "" "$(ls -A "$WORK/one" | grep -E '^\.archive\.|\.tmp\.' | tr -d '\n')"

# What actually closes the symlink race is WHERE the archive is staged: mktemp
# creates a file exclusively, but the compressor reopens it by name, and in a
# directory others can write to that name can be unlinked and replaced in
# between. A 0700 directory nobody else can traverse removes the window. The
# stub records the path it was handed and that directory's mode, so both are
# checked directly rather than inferred.
echo "[bash] archive stages inside a private directory"
setup_single_file
mkdir -p "$WORK/stagebin"
cat > "$WORK/stagebin/zstd" <<'STUB'
#!/bin/sh
out=""
while [ $# -gt 0 ]; do
    case "$1" in
        -o) out="$2"; shift 2 ;;
        *)  shift ;;
    esac
done
printf '%s %s\n' "$out" "$(ls -ld "${out%/*}" | cut -c1-10)" > "$STAGE_LOG"
printf 'STUB' > "$out"
STUB
chmod +x "$WORK/stagebin/zstd"
run_bash "$FUNCTIONS_SH" "export PATH='$WORK/stagebin:$PATH' STAGE_LOG='$WORK/stage.log'; cd '$WORK/one' && archive 'out.zst' payload.bin" >/dev/null 2>&1
assert_success "bash/archive staged run exit code" "$?"
assert_contains "bash/archive staged in a .archive directory" "/.archive." "$(cat "$WORK/stage.log" 2>/dev/null)"
assert_contains "bash/archive staging directory is private" "drwx------" "$(cat "$WORK/stage.log" 2>/dev/null)"
assert_exists "bash/archive published the staged file" "$WORK/one/out.zst"
assert_eq "bash/archive removed the staging directory" "" "$(ls -A "$WORK/one" | grep '^\.archive\.' | tr -d '\n')"

# 'command -v' answers with the bare name for a shell function, so a local
# `gzip` passed the availability check and then took the call itself. Two
# halves: with the real gzip on PATH the function must never run and the round
# trip must still work; with only the function and no binary the branch must
# say the tool is missing rather than run it.
echo "[bash] archive and extract run the program, not a shell function"
setup_single_file
SHADOW="gzip() { echo ran > '$WORK/one/shadow-marker'; }; zstd() { echo ran > '$WORK/one/shadow-marker'; }"
run_bash "$FUNCTIONS_SH" "true; $SHADOW; cd '$WORK/one' && archive 'payload.bin.gz' payload.bin && archive 'payload.bin.zst' payload.bin" >/dev/null 2>&1
assert_success "bash/archive shadowed run exit code" "$?"
assert_not_exists "bash/archive ran no shadowing function" "$WORK/one/shadow-marker"
assert_exists "bash/archive still wrote the real .gz" "$WORK/one/payload.bin.gz"
assert_exists "bash/archive still wrote the real .zst" "$WORK/one/payload.bin.zst"
mkdir -p "$WORK/back"
cp "$WORK/one/payload.bin.gz" "$WORK/back/"
run_bash "$FUNCTIONS_SH" "true; gunzip() { echo ran > '$WORK/back/shadow-marker'; }; cd '$WORK/back' && extract 'payload.bin.gz'" >/dev/null 2>&1
assert_not_exists "bash/extract ran no shadowing function" "$WORK/back/shadow-marker"
assert_eq "bash/extract round-trips past the shadowing function" "$PAYLOAD_SHA" "$(sha256sum "$WORK/back/payload.bin" 2>/dev/null | cut -d' ' -f1)"

# A function is not an installed program: with no gzip binary reachable, the
# branch must report it missing instead of calling the function.
echo "[bash] archive does not accept a shell function as the compressor"
setup_single_file
mkdir -p "$WORK/nogzip"
for _t in mktemp mv rm chmod ls; do
    _p=$(command -v "$_t") && ln -sf "$_p" "$WORK/nogzip/$_t"
done
err=$(run_bash_stderr "$FUNCTIONS_SH" "export PATH='$WORK/nogzip'; gzip() { echo ran > '$WORK/one/shadow-marker'; }; cd '$WORK/one' && archive 'out.gz' payload.bin")
assert_contains "bash/archive function-only gzip reported missing" "archive: gzip is not installed" "$err"
assert_not_exists "bash/archive function-only gzip never ran" "$WORK/one/shadow-marker"
assert_not_exists "bash/archive function-only gzip wrote nothing" "$WORK/one/out.gz"

echo "[bash] extract unsupported format"
touch "$WORK/test.foo"
actual=$(run_bash "$FUNCTIONS_SH" "extract '$WORK/test.foo' 2>&1")
assert_contains "bash/extract unsupported" "unsupported" "$actual"
rm -f "$WORK/test.foo"

# --- path ---
echo "[bash] path"
actual=$(run_bash "$FUNCTIONS_SH" "path")
assert_contains "bash/path contains /usr" "/usr" "$actual"

# --- up ---
echo "[bash] up"
actual=$(run_bash "$FUNCTIONS_SH" "mkdir -p '$WORK/a/b/c' && cd '$WORK/a/b/c' && up 2 && pwd")
assert_eq "bash/up 2" "$WORK/a" "$actual"

# --- mkcd ---
echo "[bash] mkcd"
actual=$(run_bash "$FUNCTIONS_SH" "mkcd '$WORK/newdir' && pwd")
assert_eq "bash/mkcd" "$WORK/newdir" "$actual"
assert_exists "bash/mkcd dir" "$WORK/newdir"
rm -rf "$WORK/newdir"

# --- again / sagain / back ---
echo "[bash] again 0"
err=$(run_bash_stderr "$FUNCTIONS_SH" "again 0")
assert_contains "bash/again 0 usage" "usage" "$err"

echo "[bash] again abc"
err=$(run_bash_stderr "$FUNCTIONS_SH" "again abc")
assert_contains "bash/again abc usage" "usage" "$err"

echo "[bash] again no history"
err=$(run_bash_stderr "$FUNCTIONS_SH" "again")
assert_contains "bash/again no history" "no command at position" "$err"

echo "[bash] sagain 0"
err=$(run_bash_stderr "$FUNCTIONS_SH" "sagain 0")
assert_contains "bash/sagain 0 usage" "usage" "$err"

# ag_run <shell> <line...> - an interactive bash (--norc) or zsh (-f) that
# reads its commands from a file, one per line, as it would from a terminal:
# it loads functions.sh and stubs sudo, then runs the lines, which go into its
# history. An again among them reads its answer from the line after it, as it
# would read the terminal. Prints the shell's stdout. HISTFILE is empty, so no
# history file is read or written.
ag_run() {
    local sh="$1" in="$WORK/again-input"
    shift
    printf '%s\n' "source '$FUNCTIONS_SH'" 'sudo() { echo "(sudo)"; "$@"; }' "$@" > "$in"
    case "$sh" in
        bash) HISTFILE='' bash --norc --noprofile -i < "$in" 2>/dev/null ;;
        zsh) HISTFILE='' zsh -f -i < "$in" 2>/dev/null ;;
    esac
}

# again and sagain asking, the same for bash and zsh: $1 is the shell. Enter
# or y runs the line; any other answer, and the end of input, cancel with
# status 1. Only n used to cancel, so a Ctrl-D (or stdin at its end) ran the
# line unasked. On zsh nothing ran at all: `set +o history`, bash's option,
# is an error there that ended again after the answer.
again_posix_cases() {
    local sh="$1" ans out
    local prev='echo REPLAYED-$((40+2))' rc='echo "rc=$?"'
    local ran="REPLAYED-42
+ echo REPLAYED-\$((40+2))
Re-run? [Y/n] REPLAYED-42
rc=0"
    local cancelled="REPLAYED-42
+ echo REPLAYED-\$((40+2))
Re-run? [Y/n] rc=1"

    echo "[$sh] again runs the line on Enter, y and Y"
    for ans in '' y Y; do
        assert_eq "$sh/again answered '$ans' runs the line" "$ran" "$(ag_run "$sh" "$prev" again "$ans" "$rc")"
    done

    echo "[$sh] again cancels on any other answer"
    for ans in n N x yes; do
        assert_eq "$sh/again answered '$ans' cancels" "$cancelled" "$(ag_run "$sh" "$prev" again "$ans" "$rc")"
    done

    echo "[$sh] again cancels at the end of input"
    # again ends the prompt's line itself there. printf builds the expected
    # text, so the blank after the prompt stays in it.
    assert_eq "$sh/again with stdin at its end cancels" \
        "$(printf '%s\n' REPLAYED-42 '+ echo REPLAYED-$((40+2))' 'Re-run? [Y/n] ' rc=1)" \
        "$(ag_run "$sh" "$prev" 'again </dev/null' "$rc")"

    echo "[$sh] sagain asks the same way"
    assert_eq "$sh/sagain answered y runs the line with sudo" "REPLAYED-42
+ sudo echo REPLAYED-\$((40+2))
Re-run with sudo? [Y/n] (sudo)
REPLAYED-42
rc=0" "$(ag_run "$sh" "$prev" sagain y "$rc")"
    assert_eq "$sh/sagain with stdin at its end cancels" \
        "$(printf '%s\n' REPLAYED-42 '+ sudo echo REPLAYED-$((40+2))' 'Re-run with sudo? [Y/n] ' rc=1)" \
        "$(ag_run "$sh" "$prev" 'sagain </dev/null' "$rc")"
}
again_posix_cases bash

# bash keeps the replayed line out of its history and then puts the history
# option back as it was: again used to turn it on even when it had been off.
echo "[bash] again puts the history option back as it was"
out=$(ag_run bash 'echo REPLAYED-$((40+2))' again y 'case :$SHELLOPTS: in *:history:*) echo history-on ;; *) echo history-off ;; esac')
assert_contains "bash/again keeps the history on" "history-on" "$out"
out=$(ag_run bash 'echo REPLAYED-$((40+2)); set +o history' again y 'case :$SHELLOPTS: in *:history:*) echo history-on ;; *) echo history-off ;; esac')
assert_contains "bash/again replayed the line with the history off" "Re-run? [Y/n] REPLAYED-42" "$out"
assert_contains "bash/again leaves the history off" "history-off" "$out"

echo "[bash] back 0"
err=$(run_bash_stderr "$FUNCTIONS_SH" "back 0")
assert_contains "bash/back 0 usage" "usage" "$err"

# back N>1 is supported now (browser-style history); with nothing recorded
# yet it reports the empty history instead of "only N=1".
echo "[bash] back 2 with no history"
err=$(run_bash_stderr "$FUNCTIONS_SH" "back 2")
assert_contains "bash/back 2 with no history" "history has 0 back entries" "$err"

echo "[bash] back with OLDPWD"
actual=$(run_bash "$FUNCTIONS_SH" "cd /tmp && cd / && back" 2>/dev/null)
assert_eq "bash/back OLDPWD" "/tmp" "$actual"

# --- directory history: back / fwd (browser-style) ---
# Every case starts a fresh shell in $DH/start (where the history begins) with
# HOME=$DH, so `back -l` shows ~ forms. The fzf stub prints the input line
# whose label is $FZF_PICK, the way a user's pick would come back from fzf.
DH="$WORK/dh"
# path_without <command>... - $PATH with none of <command> on it, for the
# cases that load init.bash or init.ps1 with no starship or no zoxide. A
# directory that holds one is replaced by a directory of links to its other
# entries, not dropped: a distro's starship sits in /usr/bin beside sh and cat.
# Call it where the PATH is used: the setup_* helpers empty $WORK, links too.
path_without() {
    local d c hit out='' n=0 base="$WORK/without"
    for c in "$@"; do base="$base-$c"; done
    rm -rf "$base"
    while IFS= read -r d; do
        hit=
        for c in "$@"; do [ -n "$d" ] && [ -x "$d/$c" ] && hit=1; done
        if [ -n "$hit" ]; then
            n=$((n + 1))
            mkdir -p "$base/$n"
            ln -s "$d"/* "$base/$n/"
            for c in "$@"; do rm -f "$base/$n/$c"; done
            d="$base/$n"
        fi
        out="$out${out:+:}$d"
    done <<EOF
$(printf '%s\n' "$PATH" | tr ':' '\n')
EOF
    printf '%s\n' "$out"
}

setup_dirhist() {
    rm -rf "$DH"
    mkdir -p "$DH/start" "$DH/a" "$DH/b" "$DH/c" "$DH/fzfbin" "$DH/nobin"
    cat > "$DH/fzfbin/fzf" <<'STUB'
#!/bin/sh
while IFS= read -r line; do
    l=${line#"${line%%[! ]*}"}
    [ "${l%% *}" = "$FZF_PICK" ] && printf '%s\n' "$line"
done
exit 0
STUB
    chmod +x "$DH/fzfbin/fzf"
}

# dh_run <shell> <commands> - stdout and stderr, in order
dh_run() {
    (cd "$DH/start" && HOME="$DH" "$1" -c "source '$FUNCTIONS_SH' && $2" 2>&1)
}

dirhist_posix_cases() {
    local sh="$1" out bad
    setup_dirhist

    echo "[$sh] back N / fwd N"
    out=$(dh_run "$sh" "cd '$DH/a' && cd '$DH/b' && cd '$DH/c' && back 2 && fwd && fwd")
    assert_eq "$sh/back 2, fwd, fwd" "$DH/a
$DH/b
$DH/c" "$out"
    out=$(dh_run "$sh" "cd '$DH/a' && cd '$DH/b' && back 2 >/dev/null && fwd 2")
    assert_eq "$sh/back 2 then fwd 2 returns" "$DH/b" "$out"

    echo "[$sh] back -l"
    out=$(dh_run "$sh" "cd '$DH' && cd / && cd '$DH/b' && cd '$DH/c' && back 2 >/dev/null && back -l")
    assert_eq "$sh/back -l lists back, current and forward" "  2  ~/start
  1  ~
  *  /
 +1  ~/b
 +2  ~/c" "$out"

    echo "[$sh] a consecutive duplicate is recorded once"
    out=$(dh_run "$sh" "cd '$DH/a' && cd '$DH/a' && cd . && back -l")
    assert_eq "$sh/no consecutive duplicates" "  1  ~/start
  *  ~/a" "$out"

    echo "[$sh] a new move clears the forward list"
    out=$(dh_run "$sh" "cd '$DH/a' && cd '$DH/b' && back >/dev/null && cd '$DH/c' && fwd; echo rc=\$?; pwd")
    assert_eq "$sh/new move clears forward" "fwd: history has 0 forward entries, cannot go forward 1
rc=1
$DH/c" "$out"

    echo "[$sh] N larger than the history"
    out=$(dh_run "$sh" "cd '$DH/a' && cd '$DH/b' && back 5; echo rc=\$?; pwd")
    assert_eq "$sh/back 5 says how many and stays" "back: history has 2 back entries, cannot go back 5
rc=1
$DH/b" "$out"
    out=$(dh_run "$sh" "cd '$DH/a' && back 99999999999999999999; echo rc=\$?")
    assert_eq "$sh/back huge N" "back: history has 1 back entry, cannot go back 99999999999999999999
rc=1" "$out"

    echo "[$sh] N not a positive integer"
    for bad in abc 01 -x; do
        out=$(dh_run "$sh" "back $bad; echo rc=\$?")
        assert_eq "$sh/back $bad usage" "usage: back [N | -l | -i]  (N=positive integer, default 1)
rc=1" "$out"
    done
    out=$(dh_run "$sh" "fwd 0; echo rc=\$?")
    assert_eq "$sh/fwd 0 usage" "usage: fwd [N]  (N=positive integer, default 1)
rc=1" "$out"

    echo "[$sh] a target that no longer exists is dropped"
    out=$(dh_run "$sh" "cd '$DH/a' && cd '$DH/b' && rmdir '$DH/a' && back; echo rc=\$?; pwd; back -l")
    assert_eq "$sh/removed target dropped, stays put" "back: $DH/a no longer exists, dropped from history
rc=1
$DH/b
  1  ~/start
  *  ~/b" "$out"
    mkdir -p "$DH/a"
    out=$(dh_run "$sh" "cd '$DH/a' && cd '$DH/b' && cd '$DH/c' && back 2 >/dev/null && rmdir '$DH/b' && fwd; echo rc=\$?; pwd; back -l")
    assert_eq "$sh/removed forward target dropped, stays put" "fwd: $DH/b no longer exists, dropped from history
rc=1
$DH/a
  1  ~/start
  *  ~/a
 +1  ~/c" "$out"
    mkdir -p "$DH/b"

    echo "[$sh] cd - still toggles, as a normal move"
    out=$(dh_run "$sh" "cd '$DH/a' && cd '$DH/b' && cd - >/dev/null && pwd && cd - >/dev/null && pwd && back")
    assert_eq "$sh/cd - toggles and is recorded" "$DH/a
$DH/b
$DH/a" "$out"

    echo "[$sh] the back list keeps 50 entries"
    out=$(dh_run "$sh" "i=0; while [ \$i -lt 30 ]; do cd '$DH/a'; cd '$DH/b'; i=\$((i + 1)); done; back -l | wc -l")
    assert_eq "$sh/back list capped at 50" "51" "$(printf '%s' "$out" | tr -d ' ')"

    # The recorder keeps a count of the back entries rather than walking the
    # list, so back, fwd and a dropped entry must each keep it right: off by
    # one, the list stops at 49 or grows to 51. 55 moves fill the list to
    # d54..d5; back 2 and fwd leave it at d53..d5; d52 is dropped; then five
    # new moves add d54 and e1..e4 and push d5, d6 and d7 out.
    echo "[$sh] the back list stays at 50 through back, fwd and a dropped entry"
    out=$(dh_run "$sh" "i=1; while [ \$i -le 55 ]; do mkdir -p '$DH/d'\$i; cd '$DH/d'\$i; i=\$((i + 1)); done; back 2 >/dev/null; fwd >/dev/null; rmdir '$DH/d52'; back 2 2>/dev/null; for e in e1 e2 e3 e4 e5; do mkdir -p '$DH/'\$e; cd '$DH/'\$e; done; back -l | wc -l | tr -d ' '; back -l | head -n 2")
    assert_eq "$sh/back list at 50 after back, fwd and a drop" "51
 50  ~/d8
 49  ~/d9" "$out"
    rm -rf "$DH"/d[0-9]* "$DH"/e[0-9]

    # A move at the cap used to rebuild the whole list, one line at a time:
    # 50 to 300 times the cost of a plain cd, paid on every cd (in zsh by
    # every builtin cd too, through chpwd). Traced, a move at the cap must
    # take about the same steps as a move with three entries. The traced
    # builtin cd records through chpwd in zsh, the call after it in bash.
    echo "[$sh] a move at the cap takes the steps of a move with a short list"
    out=$(dh_run "$sh" "cd '$DH/a' && cd '$DH/b' && cd '$DH/c' && { set -x; builtin cd '$DH'; _den_dh_record; set +x; } 2>'$DH/short.trace'; i=0; while [ \$i -lt 30 ]; do cd '$DH/a'; cd '$DH/b'; i=\$((i + 1)); done; { set -x; builtin cd '$DH/c'; _den_dh_record; set +x; } 2>'$DH/cap.trace'; back -l | wc -l | tr -d ' '")
    # Count traced commands (lines that start with PS4's +), not lines: some
    # bash versions print an assignment's embedded newlines literally, so the
    # 50-entry list alone added 100 lines to the cap trace in CI.
    short=$(grep -c '^+' "$DH/short.trace")
    cap=$(grep -c '^+' "$DH/cap.trace")
    assert_eq "$sh/the list is at the cap" "51" "$out"
    assert_eq "$sh/a move at the cap traces at most 10 more commands (short=$short, cap=$cap)" "1" "$((cap - short <= 10))"

    echo "[$sh] back -i picks an entry with fzf"
    out=$(dh_run "$sh" "PATH='$DH/fzfbin':\$PATH; export FZF_PICK=2; cd '$DH/a' && cd '$DH/b' && cd '$DH/c' && back -i && FZF_PICK=+2 && back -i && FZF_PICK='*' && back -i; echo rc=\$?; pwd")
    assert_eq "$sh/back -i back, forward, current" "$DH/a
$DH/c
rc=0
$DH/c" "$out"
    out=$(dh_run "$sh" "PATH='$DH/nobin'; back -i; echo rc=\$?")
    assert_eq "$sh/back -i without fzf" "back: fzf is not installed.
rc=1" "$out"
}

dirhist_posix_cases bash

# y sets a trap for its temp file, and afterwards used `trap -` on EXIT, INT,
# TERM and HUP: that left the defaults, not the traps the user had (an EXIT
# trap that kills ssh-agent, say), so they were gone for the rest of the
# session. The yazi stub writes $YAZI_CWD to its --cwd-file.
setup_ystub() {
    mkdir -p "$DH/ybin" "$DH/a"
    cat > "$DH/ybin/yazi" <<'STUB'
#!/bin/sh
for a; do
    case $a in --cwd-file=*) printf '%s\n' "$YAZI_CWD" > "${a#--cwd-file=}" ;; esac
done
STUB
    chmod +x "$DH/ybin/yazi"
}

# The trap listing after y must equal the one before it. The listings are
# compared, not spelled out, because a shell that starts with a signal ignored
# (SIGINT and SIGQUIT in a background job of a script, SIGHUP under nohup)
# cannot trap it and lists it as ignored.
TRAPS_SAME="if cmp -s '$DH/traps.before' '$DH/traps.after'; then echo traps kept; else diff '$DH/traps.before' '$DH/traps.after' || :; fi"
echo "[bash] y keeps the caller's EXIT, INT, TERM and HUP traps"
setup_ystub
out=$(dh_run bash "PATH='$DH/ybin':\$PATH; export YAZI_CWD='$DH/a'; trap 'echo user-exit' EXIT; trap 'echo user-int' INT; trap 'echo user-hup' HUP; trap -p > '$DH/traps.before'; y; pwd; trap -p > '$DH/traps.after'; $TRAPS_SAME")
assert_eq "bash/y moves, keeps the traps, and the EXIT trap still runs" "$DH/a
traps kept
user-exit" "$out"

# den's cd hands its arguments to zoxide only when cd is typed at the prompt
# with no option. zoxide reads anything that is not a directory as keywords to
# search for: `cd -P link` failed with "no match found" or jumped to a
# directory whose path held "p" and "link", and in a function or a sourced
# script a cd to a directory that did not exist jumped elsewhere instead of
# failing. The stub __zoxide_z prints what it gets and, like zoxide's, moves
# only to a lone existing directory. `bash -c` / `zsh -c` count as typed, and
# `again` (stubbed here) replays a typed line, so it counts as typed too, as
# does `snippet run` (the real one) at the prompt.
cd_zoxide_cases() {
    local sh="$1" out
    rm -rf "$WORK/cdz"
    mkdir -p "$WORK/cdz/real/sub" "$WORK/cdz/a"
    ln -s "$WORK/cdz/real" "$WORK/cdz/link"
    printf '%s\n' "cd '$WORK/cdz/a'" 'echo "sourced: $PWD"' 'HERE=$(cd -P "$OLDPWD/link" && pwd)' 'echo "HERE=$HERE"' > "$WORK/cdz/src.sh"
    # cdz_run <commands>: in $WORK/cdz, with _helpers.sh and functions.sh
    # loaded and the stub in place; stdout and stderr
    cdz_run() {
        (cd "$WORK/cdz" && "$sh" -c "source '$HELPERS_SH' && source '$FUNCTIONS_SH' && __zoxide_z() { echo \"zoxide \$*\"; if [ \$# -eq 1 ] && [ -d \"\$1\" ]; then builtin cd \"\$1\"; else return 1; fi; }; $1" 2>&1)
    }

    echo "[$sh] cd typed at the prompt goes to zoxide, also through eval, \$(...) and again"
    out=$(cdz_run "cd proj; echo rc=\$?; cd -- proj; cd -; eval 'cd e'; x=\$(cd s); echo \"\$x\"; again() { eval \"\$1\"; }; again 'cd ag'")
    assert_eq "$sh/typed cd, cd --, cd -, eval, \$(...), again" "zoxide proj
rc=1
zoxide -- proj
zoxide -
zoxide e
zoxide s
zoxide ag" "$out"

    echo "[$sh] cd with an option goes to builtin cd"
    out=$(cdz_run "x=\$(cd -P link && pwd); echo \"P=\$x\"; cd -L link && echo \"L=\$PWD\"")
    assert_eq "$sh/cd -P and -L are builtin cd" "P=$WORK/cdz/real
L=$WORK/cdz/link" "$out"

    echo "[$sh] cd in a function or a sourced file is builtin cd"
    out=$(cdz_run "f() { cd nosuch 2>/dev/null; echo \"f rc=\$?\"; cd a && echo \"f: \$PWD\"; }; f; builtin cd '$WORK/cdz'; . ./src.sh; g() { again 'cd ag'; }; again() { eval \"\$1\"; }; g 2>/dev/null; echo \"g rc=\$?\"")
    assert_eq "$sh/cd in a function, a sourced file, again in a function" "f rc=1
f: $WORK/cdz/a
sourced: $WORK/cdz/a
HERE=$WORK/cdz/real
g rc=1" "$out"

    echo "[$sh] cd in a snippet run at the prompt goes to zoxide; in a function it is builtin cd"
    mkdir -p "$WORK/cdz/cfg/den"
    printf 'j\tcd proj\n' > "$WORK/cdz/cfg/den/snippets"
    out=$(XDG_CONFIG_HOME="$WORK/cdz/cfg" cdz_run "source '$SNIPPET_SH'; snippet run j 2>/dev/null; f() { snippet run j; }; f 2>/dev/null; echo \"f rc=\$?\"")
    assert_eq "$sh/snippet run: typed; in a function: builtin cd" "zoxide proj
f rc=1" "$out"

    echo "[$sh] functions.sh sourced without _helpers.sh: cd is builtin cd, with no error"
    out=$(cd "$WORK/cdz" && "$sh" -c "source '$FUNCTIONS_SH' && __zoxide_z() { echo zoxide; }; cd a && pwd" 2>&1)
    assert_eq "$sh/cd without _den_typed" "$WORK/cdz/a" "$out"

    echo "[$sh] cd with the wrappers off is builtin cd"
    out=$(cdz_run "_DEN_WRAPPERS=0; cd proj 2>/dev/null; echo rc=\$?; cd a && pwd")
    assert_eq "$sh/wrappers off" "rc=1
$WORK/cdz/a" "$out"

    # The real zoxide, where installed, with a database of its own: one entry
    # whose path holds "p" and "link" is what `cd -P link` used to jump to.
    if command -v zoxide >/dev/null 2>&1; then
        mkdir -p "$WORK/cdz/my-proj/linkage" "$WORK/cdz/zo"
        out=$(cd "$WORK/cdz" && _ZO_DATA_DIR="$WORK/cdz/zo" "$sh" -c "zoxide add '$WORK/cdz/my-proj/linkage' && source '$HELPERS_SH' && source '$FUNCTIONS_SH' && eval \"\$(zoxide init $sh --no-cmd)\" && x=\$(cd -P link && pwd); echo \"P=\$x\"; f() { cd linkage 2>/dev/null; echo \"f rc=\$?\"; }; f" 2>&1)
        assert_eq "$sh/real zoxide: cd -P link, and cd in a function, stay builtin" "P=$WORK/cdz/real
f rc=1" "$out"
    else
        echo "  SKIP: $sh/real zoxide (not installed)"
    fi
    rm -rf "$WORK/cdz"
}

cd_zoxide_cases bash

# bash has no chpwd: the recorder runs from PROMPT_COMMAND, which is a string
# or (bash 5.1+) an array, and must be joined once without breaking either.
echo "[bash] PROMPT_COMMAND hook"
out=$(bash -c "source '$FUNCTIONS_SH' && printf '%s' \"\$PROMPT_COMMAND\"")
assert_eq "bash/PROMPT_COMMAND set when empty" "_den_dh_record" "$out"
out=$(bash -c "PROMPT_COMMAND='history -a; '; source '$FUNCTIONS_SH' && source '$FUNCTIONS_SH' && printf '%s' \"\$PROMPT_COMMAND\"")
assert_eq "bash/PROMPT_COMMAND string appended once" "history -a; _den_dh_record" "$out"
out=$(bash -c "PROMPT_COMMAND=(one two); source '$FUNCTIONS_SH' && source '$FUNCTIONS_SH' && declare -p PROMPT_COMMAND")
assert_eq "bash/PROMPT_COMMAND array appended once" 'declare -a PROMPT_COMMAND=([0]="one" [1]="two" [2]="_den_dh_record")' "$out"
out=$(bash -c "source '$FUNCTIONS_SH' && false; _den_dh_record; echo \$?")
assert_eq "bash/recorder keeps the exit status" "1" "$out"

echo "[bash] moves den's cd does not see are recorded at the prompt"
out=$(dh_run bash "builtin cd '$DH/a'; eval \"\$PROMPT_COMMAND\"; pushd '$DH/b' >/dev/null; eval \"\$PROMPT_COMMAND\"; mkcd '$DH/c'; eval \"\$PROMPT_COMMAND\"; back -l")
assert_eq "bash/builtin cd, pushd, mkcd recorded" "  3  ~/start
  2  ~/a
  1  ~/b
  *  ~/c" "$out"
out=$(dh_run bash "cd '$DH/a' && cd '$DH/b' && back >/dev/null && eval \"\$PROMPT_COMMAND\" && fwd")
assert_eq "bash/prompt does not record back as a new move" "$DH/b" "$out"

# init.bash loads zoxide, then starship, whose init moves a PROMPT_COMMAND
# string (den's recorder and zoxide's hook) into STARSHIP_PROMPT_COMMAND and
# runs it from starship_precmd. zoxide's doctor looks only in PROMPT_COMMAND, so
# init.bash turns it off then, and only then. `bash -i -c` passes init.bash's
# interactive guard without a terminal. The stubs print the parts of zoxide
# 0.10's `init bash --no-cmd` (the hook, its PROMPT_COMMAND entry, the doctor
# with its message cut to the first line) and starship 1.26's
# `init bash --print-full-init` (the PROMPT_COMMAND move) that decide this;
# `zoxide add` is logged.
echo "[bash] init.bash: zoxide's doctor behind starship's PROMPT_COMMAND"
ZI="$WORK/zinit"
rm -rf "$ZI"
mkdir -p "$ZI/home/.config/shell" "$ZI/zobin" "$ZI/stbin" "$ZI/d"
cp "$DOTFILES"/shell/posix/*.sh "$DOTFILES/shell/bash/init.bash" "$ZI/home/.config/shell/"
cat > "$ZI/zobin/zoxide" <<'STUB'
#!/bin/sh
if [ "$1" = add ]; then printf '%s\n' "$*" >> "$ZO_ADDS"; exit 0; fi
[ "$1" = init ] || exit 0
cat <<'INIT'
function __zoxide_pwd() {
    \builtin pwd -L
}
function __zoxide_cd() {
    \builtin cd -- "$@"
}
__zoxide_oldpwd="$(__zoxide_pwd)"
function __zoxide_hook() {
    \builtin local -r retval="$?"
    \builtin local pwd_tmp
    pwd_tmp="$(__zoxide_pwd)"
    if [[ ${__zoxide_oldpwd} != "${pwd_tmp}" ]]; then
        __zoxide_oldpwd="${pwd_tmp}"
        if [[ -o history ]]; then
            \command zoxide add -- "${__zoxide_oldpwd}"
        fi
    fi
    return "${retval}"
}
if [[ ${PROMPT_COMMAND:=} != *'__zoxide_hook'* ]]; then
    if [[ "$(declare -p PROMPT_COMMAND 2>&1)" == "declare -a"* ]]; then
        PROMPT_COMMAND=("${PROMPT_COMMAND[@]}" __zoxide_hook)
    else
        PROMPT_COMMAND="${PROMPT_COMMAND%"${PROMPT_COMMAND##*[![:space:];]}"}"
        PROMPT_COMMAND="${PROMPT_COMMAND:+${PROMPT_COMMAND};}__zoxide_hook"
    fi
fi
function __zoxide_doctor() {
    [[ ${_ZO_DOCTOR:-1} -eq 0 ]] && return 0
    [[ ${PROMPT_COMMAND[@]:-} == *'__zoxide_hook'* ]] && return 0
    [[ ${__vsc_original_prompt_command[@]:-} == *'__zoxide_hook'* ]] && return 0
    _ZO_DOCTOR=0
    \builtin printf '%s\n' 'zoxide: detected a possible configuration issue.' >&2
}
function __zoxide_z() {
    __zoxide_doctor
    __zoxide_cd "$@"
}
INIT
STUB
cat > "$ZI/stbin/starship" <<'STUB'
#!/bin/sh
cat <<'INIT'
starship_precmd() {
    if [[ -n "${STARSHIP_PROMPT_COMMAND-}" ]]; then
        eval "$STARSHIP_PROMPT_COMMAND"
    fi
}
if [[ -z "${PROMPT_COMMAND-}" ]]; then
    PROMPT_COMMAND="starship_precmd"
elif [[ "$PROMPT_COMMAND" != *"starship_precmd"* ]]; then
    STARSHIP_PROMPT_COMMAND="$PROMPT_COMMAND"
    PROMPT_COMMAND="starship_precmd"
fi
INIT
STUB
chmod +x "$ZI/zobin/zoxide" "$ZI/stbin/starship"
# zi_run <PATH> <commands> - init.bash in an interactive bash with HOME and a
# fresh init cache in the fixture (never the user's XDG_CACHE_HOME, where the
# stub inits would outlive the test); stdout, then stderr's zoxide lines, then
# each `zoxide add`
zi_run() {
    local bash_bin
    bash_bin=$(command -v bash)
    rm -rf "$ZI/home/.cache" "$ZI/adds" "$ZI/err"
    (cd "$ZI/home" && HOME="$ZI/home" XDG_CACHE_HOME="$ZI/home/.cache" ZO_ADDS="$ZI/adds" PATH="$1" \
        "$bash_bin" --norc -i -c ". ~/.config/shell/init.bash; $2" 2>"$ZI/err" </dev/null)
    grep '^zoxide:' "$ZI/err"
    if [ -f "$ZI/adds" ]; then sed "s|$ZI|@|" "$ZI/adds"; fi
}
out=$(zi_run "$ZI/zobin:$ZI/stbin:$PATH" "echo \"PC=\$PROMPT_COMMAND\"; cd '$ZI/d'; eval \"\$PROMPT_COMMAND\"")
assert_eq "bash/init.bash: no doctor warning behind starship, and zoxide still adds" "PC=starship_precmd
add -- @/d" "$out"
out=$(zi_run "$ZI/zobin:$(path_without starship)" "echo \"PC=\$PROMPT_COMMAND doctor=\${_ZO_DOCTOR-unset}\"; cd '$ZI/d'; eval \"\$PROMPT_COMMAND\"")
assert_eq "bash/init.bash: without starship the doctor stays on, zoxide adds" "PC=_den_dh_record;__zoxide_hook doctor=unset
add -- @/d" "$out"
# The real zoxide and starship, where installed
if command -v zoxide >/dev/null 2>&1 && command -v starship >/dev/null 2>&1; then
    out=$(ZO_REAL="$ZI/zoreal"; rm -rf "$ZO_REAL"; mkdir -p "$ZO_REAL"
        _ZO_DATA_DIR="$ZO_REAL" zi_run "$PATH" "cd '$ZI/d'; eval \"\$PROMPT_COMMAND\"; zoxide query -l")
    assert_eq "bash/init.bash: real zoxide behind real starship, no doctor warning" "$ZI/d" "$out"
else
    echo "  SKIP: bash/init.bash real zoxide and starship (not both installed)"
fi

# init.bash keeps a HISTCONTROL and a HISTIGNORE set before it runs (above
# den's line in ~/.bashrc, or in the environment); it used to assign both, and
# the user's values were lost. HISTCONTROL gets den's ignoreboth only when it is
# unset, and ':ignorespace' when it holds neither ignorespace nor ignoreboth (an
# empty one becomes ignorespace): Fedora's and RHEL's /etc/profile export
# ignoredups, and a line typed with a leading space must still stay out of the
# history. HISTIGNORE gets each of den's again/sagain patterns it lacks, after
# the user's own. Neither gets anything twice, however often init.bash loads.
# hb_run runs <setup> (the lines above den's line), then init.bash, in an
# interactive bash that gets only the environment it is given (env -i: an
# exported HISTCONTROL of the caller's would pass for the user's), and prints
# "HISTCONTROL|HISTIGNORE".
echo "[bash] init.bash: a HISTCONTROL and a HISTIGNORE set before it are kept"
HB="$WORK/hbinit"
rm -rf "$HB"
mkdir -p "$HB/home/.config/shell"
cp "$DOTFILES"/shell/posix/*.sh "$DOTFILES/shell/bash/init.bash" "$HB/home/.config/shell/"
hb_path=$(path_without zoxide starship)
hb_bash=$(command -v bash)
# hb_run <setup> [NAME=value...] - the NAME=value pairs go into the environment
hb_run() {
    local setup=$1
    shift
    (cd "$HB/home" && env -i HOME="$HB/home" PATH="$hb_path" TERM=dumb XDG_CACHE_HOME="$HB/home/.cache" \
        XDG_CONFIG_HOME="$HB/home/.config" "$@" "$hb_bash" --norc -i -c \
        "$setup; . ~/.config/shell/init.bash; printf '%s|%s\n' \"\${HISTCONTROL-unset}\" \"\${HISTIGNORE-unset}\"" \
        2>/dev/null </dev/null)
}
assert_eq "bash/init.bash: with nothing set, den's ignoreboth and again patterns" \
    "ignoreboth|again:again *:sagain:sagain *" "$(hb_run :)"
assert_eq "bash/init.bash: the user's HISTCONTROL and HISTIGNORE kept, ignorespace and den's patterns after them" \
    "ignoredups:ignorespace|ls:bg:again:again *:sagain:sagain *" \
    "$(hb_run "HISTCONTROL=ignoredups; HISTIGNORE='ls:bg'")"
assert_eq "bash/init.bash: an ignoreboth is kept as it is" \
    "ignoreboth|again:again *:sagain:sagain *" "$(hb_run 'HISTCONTROL=ignoreboth')"
assert_eq "bash/init.bash: an ignorespace is kept as it is" \
    "ignorespace|again:again *:sagain:sagain *" "$(hb_run 'HISTCONTROL=ignorespace')"
assert_eq "bash/init.bash: an ignoreboth after another word is kept as it is" \
    "erasedups:ignoreboth|again:again *:sagain:sagain *" "$(hb_run 'HISTCONTROL=erasedups:ignoreboth')"
# Fedora's and RHEL's /etc/profile export HISTCONTROL=ignoredups, so a login
# shell and every shell it starts get it from the environment.
assert_eq "bash/init.bash: an exported ignoredups (Fedora, RHEL) gets ignorespace" \
    "ignoredups:ignorespace|again:again *:sagain:sagain *" "$(hb_run : HISTCONTROL=ignoredups)"
assert_eq "bash/init.bash: an exported ignoredups loaded twice gets ignorespace once" \
    "ignoredups:ignorespace|again:again *:sagain:sagain *" \
    "$(hb_run '. ~/.config/shell/init.bash' HISTCONTROL=ignoredups)"
# An empty HISTCONTROL saves a line typed with a leading space, as ignoredups
# does, so it gets ignorespace too.
assert_eq "bash/init.bash: an empty HISTCONTROL becomes ignorespace" \
    "ignorespace|again:again *:sagain:sagain *" "$(hb_run 'HISTCONTROL=')"
assert_eq "bash/init.bash: an empty HISTCONTROL loaded twice is ignorespace once" \
    "ignorespace|again:again *:sagain:sagain *" "$(hb_run 'HISTCONTROL=; . ~/.config/shell/init.bash')"
# A readonly HISTCONTROL is assigned only when something changes: one that
# already holds ignoreboth gets no 'readonly variable' error, and one that
# lacks ignorespace gets one, not two.
hb_err() {
    (cd "$HB/home" && env -i HOME="$HB/home" PATH="$hb_path" TERM=dumb XDG_CACHE_HOME="$HB/home/.cache" \
        XDG_CONFIG_HOME="$HB/home/.config" "$hb_bash" --norc -i -c \
        "$1; . ~/.config/shell/init.bash" 2>&1 >/dev/null </dev/null)
}
assert_not_contains "bash/init.bash: a readonly HISTCONTROL holding ignoreboth is not assigned again" \
    "readonly variable" "$(hb_err 'declare -r HISTCONTROL=ignoreboth')"
assert_eq "bash/init.bash: a readonly HISTCONTROL lacking ignorespace gets one error" \
    1 "$(hb_err 'declare -r HISTCONTROL=ignoredups' | grep -c 'readonly variable')"
# bash takes HISTCONTROL as whole words between ':'s: xignorespace is not
# ignorespace, and bash saves a line with a leading space under it.
assert_eq "bash/init.bash: ignorespace inside a longer word does not count" \
    "xignorespace:ignorespace|again:again *:sagain:sagain *" "$(hb_run 'HISTCONTROL=xignorespace')"
assert_eq "bash/init.bash: only the again patterns HISTIGNORE lacks are added" \
    "ignoreboth|sagain *:ls:again:again *:sagain" "$(hb_run "HISTIGNORE='sagain *:ls:again'")"
assert_eq "bash/init.bash: loaded twice, it adds the patterns once" \
    "ignoreboth|ls:again:again *:sagain:sagain *" "$(hb_run 'HISTIGNORE=ls; . ~/.config/shell/init.bash')"
assert_eq "bash/init.bash: values from the environment are kept, an erasedups gets ignorespace" \
    "erasedups:ignorespace|ls:again:again *:sagain:sagain *" "$(hb_run : HISTCONTROL=erasedups HISTIGNORE=ls)"
# bash does not split HISTIGNORE at an escaped ':' (\:): 'foo\:again' is one
# pattern, and den's again is not in it. Without an escaped ':', a pattern
# first, after a ':' or after a trailing ':' gives what it gave before.
assert_eq "bash/init.bash: an again after an escaped ':' is not held, den's is added" \
    'ignoreboth|foo\:again:again:again *:sagain:sagain *' "$(hb_run "HISTIGNORE='foo\\:again'")"
assert_eq "bash/init.bash: after an escaped ':' and loaded twice, it adds the patterns once" \
    'ignoreboth|foo\:again:again:again *:sagain:sagain *' \
    "$(hb_run "HISTIGNORE='foo\\:again'; . ~/.config/shell/init.bash")"
assert_eq "bash/init.bash: den's patterns go after a HISTIGNORE of ls" \
    "ignoreboth|ls:again:again *:sagain:sagain *" "$(hb_run 'HISTIGNORE=ls')"
assert_eq "bash/init.bash: an again first in HISTIGNORE is held" \
    "ignoreboth|again:again *:sagain:sagain *" "$(hb_run 'HISTIGNORE=again')"
assert_eq "bash/init.bash: an again after a ':' is held" \
    "ignoreboth|ls:again:again *:sagain:sagain *" "$(hb_run 'HISTIGNORE=ls:again')"
assert_eq "bash/init.bash: a trailing ':' is kept, den's patterns after it" \
    "ignoreboth|ls::again:again *:sagain:sagain *" "$(hb_run 'HISTIGNORE=ls:')"
# reload execs $BASH, which reads ~/.bashrc and so loads init.bash again; an
# exported HISTCONTROL or HISTIGNORE comes back holding what den added to it
# already. $BASH is a script that starts an interactive bash on the fixture's
# ~/.bashrc and prints "HISTCONTROL|HISTIGNORE" there. (--rcfile does not skip
# the system bashrc: Debian's and Ubuntu's bash still runs /etc/bash.bashrc
# first, and only --norc skips it. The stock one sets neither variable.)
printf '%s\n' '. ~/.config/shell/init.bash' > "$HB/home/.bashrc"
cat > "$HB/rebash" <<EOF
#!/bin/sh
exec '$hb_bash' --rcfile "\$HOME/.bashrc" -i -c 'printf "after reload: %s|%s\n" "\$HISTCONTROL" "\$HISTIGNORE"'
EOF
chmod +x "$HB/rebash"
out=$(cd "$HB/home" && env -i HOME="$HB/home" PATH="$hb_path" TERM=dumb XDG_CACHE_HOME="$HB/home/.cache" \
    XDG_CONFIG_HOME="$HB/home/.config" HISTCONTROL=ignoredups HISTIGNORE=ls \
    "$hb_bash" --rcfile "$HB/home/.bashrc" -i -c \
    "printf 'loaded: %s|%s\n' \"\$HISTCONTROL\" \"\$HISTIGNORE\"; BASH='$HB/rebash'; reload" 2>/dev/null </dev/null)
assert_eq "bash/init.bash: reload keeps an exported HISTCONTROL and HISTIGNORE and adds den's parts once" \
    "loaded: ignoredups:ignorespace|ls:again:again *:sagain:sagain *
after reload: ignoredups:ignorespace|ls:again:again *:sagain:sagain *" "$out"
# End to end, as on Fedora or RHEL: HISTCONTROL=ignoredups comes from the
# environment. Lines typed into the interactive bash that loaded init.bash
# reach its history file, except the one typed with a leading space; the
# user's ignoredups still drops the repeated line.
printf '%s\n' "HISTFILE='$HB/history'" '. ~/.config/shell/init.bash' > "$HB/e2e_bashrc"
printf '%s\n' 'echo one' ' echo spaced' 'echo two' 'echo two' |
    (cd "$HB/home" && env -i HOME="$HB/home" PATH="$hb_path" TERM=dumb XDG_CACHE_HOME="$HB/home/.cache" \
        XDG_CONFIG_HOME="$HB/home/.config" HISTCONTROL=ignoredups \
        "$hb_bash" --rcfile "$HB/e2e_bashrc" -i >/dev/null 2>&1)
assert_eq "bash/init.bash: under an exported ignoredups, a line typed with a leading space stays out of the history file" \
    "echo one
echo two" "$(cat "$HB/history" 2>&1)"
rm -rf "$HB"

# =============================================================================
# Zsh tests
# =============================================================================
echo ""
echo "================================================"
echo "  Testing functions.sh with ZSH"
echo "================================================"

echo "[zsh] digest md5"
setup_hash_file
actual=$(run_zsh "$FUNCTIONS_SH" "digest md5 '$WORK/hashfile.txt'")
assert_eq "zsh/digest md5" "$EXPECTED_MD5" "$actual"

echo "[zsh] digest sha256"
setup_hash_file
actual=$(run_zsh "$FUNCTIONS_SH" "digest sha256 '$WORK/hashfile.txt'")
assert_eq "zsh/digest sha256" "$EXPECTED_SHA256" "$actual"

echo "[zsh] digest sha512"
setup_hash_file
actual=$(run_zsh "$FUNCTIONS_SH" "digest sha512 '$WORK/hashfile.txt'")
assert_eq "zsh/digest sha512" "$EXPECTED_SHA512" "$actual"

echo "[zsh] mkfile"
run_zsh "$FUNCTIONS_SH" "mkfile 1K '$WORK/dummy.bin'" >/dev/null
assert_success "zsh/mkfile exit code" "$?"
assert_exists "zsh/mkfile created" "$WORK/dummy.bin"
actual=$(stat -c%s "$WORK/dummy.bin")
assert_eq "zsh/mkfile size" "1024" "$actual"
rm -f "$WORK/dummy.bin"
mkfile_posix_cases zsh

echo "[zsh] archive + extract tar.gz"
setup_fixtures
run_zsh "$FUNCTIONS_SH" "cd '$WORK' && archive '$WORK/test.tar.gz' src" 2>/dev/null
assert_success "zsh/archive tar.gz exit code" "$?"
assert_exists "zsh/archive tar.gz" "$WORK/test.tar.gz"
mkdir -p "$WORK/extracted"
cp "$WORK/test.tar.gz" "$WORK/extracted/"
run_zsh "$FUNCTIONS_SH" "cd '$WORK/extracted' && extract '$WORK/extracted/test.tar.gz'"
assert_success "zsh/extract tar.gz exit code" "$?"
assert_exists "zsh/extract tar.gz" "$WORK/extracted/src/file1.txt"
rm -rf "$WORK/test.tar.gz" "$WORK/extracted"

# --- extract: several archives in one call; one failure does not hide the rest ---
echo "[zsh] extract multiple archives"
setup_fixtures
mkdir -p "$WORK/second" && echo second > "$WORK/second/file2.txt"
run_zsh "$FUNCTIONS_SH" "cd '$WORK' && archive '$WORK/one.tar.gz' src && archive '$WORK/two.tar.gz' second" 2>/dev/null
mkdir -p "$WORK/multi"
run_zsh "$FUNCTIONS_SH" "cd '$WORK/multi' && extract '$WORK/one.tar.gz' '$WORK/two.tar.gz'"
assert_success "zsh/extract multi exit code" "$?"
assert_exists "zsh/extract multi first archive" "$WORK/multi/src/file1.txt"
assert_exists "zsh/extract multi second archive" "$WORK/multi/second/file2.txt"
rm -rf "$WORK/multi" && mkdir -p "$WORK/multi"
run_zsh "$FUNCTIONS_SH" "cd '$WORK/multi' && extract '$WORK/one.tar.gz' '$WORK/missing.tar.gz'" 2>/dev/null
assert_eq "zsh/extract multi with a missing archive exits 1" "1" "$?"
assert_exists "zsh/extract multi still extracted the good archive" "$WORK/multi/src/file1.txt"
rm -rf "$WORK/one.tar.gz" "$WORK/two.tar.gz" "$WORK/second" "$WORK/multi"

# --- xt / pk: short names for extract / archive ---
short_name_tests zsh
archive_posix_tests zsh

echo "[zsh] digest several files"
setup_fixtures
printf 'one' > "$WORK/d1.txt"; printf 'two' > "$WORK/d2.txt"
actual=$(run_zsh "$FUNCTIONS_SH" "digest sha256 '$WORK/d1.txt' '$WORK/d2.txt'")
assert_success "zsh/digest multi exit code" "$?"
assert_eq "zsh/digest multi prints one line per file" "2" "$(printf '%s\n' "$actual" | wc -l | tr -d ' ')"
assert_contains "zsh/digest multi names the file" "$WORK/d2.txt" "$actual"
run_zsh "$FUNCTIONS_SH" "digest sha256 '$WORK/d1.txt' '$WORK/missing.txt'" 2>/dev/null
assert_eq "zsh/digest multi with a missing file exits 1" "1" "$?"
rm -rf "$WORK/d1.txt" "$WORK/d2.txt"

# `[ -f ]` is true for a file that cannot be READ, and the hash used to be
# piped into awk, whose status is the one the pipeline reports: the *sum
# tool's "Permission denied" reached stderr while digest printed an empty
# line and returned 0. root ignores the mode bits, so there it is skipped.
echo "[zsh] digest reports an unreadable file"
: > "$WORK/noread.txt"
if [ "$(id -u)" -ne 0 ] && chmod 000 "$WORK/noread.txt" 2>/dev/null && [ ! -r "$WORK/noread.txt" ]; then
    run_zsh "$FUNCTIONS_SH" "digest sha256 '$WORK/noread.txt'" >/dev/null 2>&1
    assert_eq "zsh/digest unreadable file exits 1" "1" "$?"
    chmod 600 "$WORK/noread.txt"
else
    echo "  SKIP: zsh/digest unreadable file (running as root)"
fi
rm -f "$WORK/noread.txt"

dg_posix_cases zsh

echo "[zsh] archive + extract zip"
setup_fixtures
run_zsh "$FUNCTIONS_SH" "cd '$WORK' && archive '$WORK/test.zip' src" 2>/dev/null
assert_success "zsh/archive zip exit code" "$?"
assert_exists "zsh/archive zip" "$WORK/test.zip"
mkdir -p "$WORK/extracted"
run_zsh "$FUNCTIONS_SH" "cd '$WORK/extracted' && extract '$WORK/test.zip'"
assert_success "zsh/extract zip exit code" "$?"
assert_exists "zsh/extract zip" "$WORK/extracted/src/file1.txt"
rm -rf "$WORK/test.zip" "$WORK/extracted"

# --- archive: a source named like an option must never be parsed as one ---
echo "[zsh] archive neutralizes an option-shaped source name (tar.gz)"
setup_crafted
run_zsh "$FUNCTIONS_SH" "cd '$WORK/crafted' && archive '$WORK/out.tar.gz' *" 2>/dev/null
assert_success "zsh/archive crafted glob tar.gz exit code" "$?"
assert_not_exists "zsh/archive crafted glob tar.gz ran no command" "$WORK/crafted/pwned"
actual=$(tar tzf "$WORK/out.tar.gz" 2>/dev/null)
assert_contains "zsh/archive crafted glob tar.gz stored the file" "$CRAFTED_SRC" "$actual"

echo "[zsh] archive treats every argument after the output as a source"
setup_crafted
err=$(run_zsh_stderr "$FUNCTIONS_SH" "cd '$WORK/crafted' && archive '$WORK/out2.tar.gz' -C bait.txt")
run_zsh "$FUNCTIONS_SH" "cd '$WORK/crafted' && archive '$WORK/out2.tar.gz' -C bait.txt" 2>/dev/null
assert_failure "zsh/archive does not honour -C as a tar option" "$?"
# tar looked for a file called -C, and the failed run left no archive.
assert_contains "zsh/archive looked for a file called -C" "-C: Cannot stat" "$err"
assert_not_exists "zsh/archive failed run with -C left no archive" "$WORK/out2.tar.gz"
# With a file of that name there, both are stored, and tar did not chdir.
: > "$WORK/crafted/-C"
run_zsh "$FUNCTIONS_SH" "cd '$WORK/crafted' && archive '$WORK/out2.tar.gz' -C bait.txt" 2>/dev/null
assert_success "zsh/archive with a file called -C exit code" "$?"
actual=$(tar tzf "$WORK/out2.tar.gz" 2>/dev/null)
assert_contains "zsh/archive stored the source that followed it" "bait.txt" "$actual"
assert_contains "zsh/archive stored the file called -C" "-C" "$actual"
assert_not_contains "zsh/archive did not chdir for -C" "crafted" "$actual"

echo "[zsh] archive neutralizes an option-shaped source name (zip)"
setup_crafted
run_zsh "$FUNCTIONS_SH" "cd '$WORK/crafted' && archive '$WORK/out.zip' *" >/dev/null 2>&1
assert_success "zsh/archive crafted glob zip exit code" "$?"
assert_not_exists "zsh/archive crafted glob zip ran no command" "$WORK/crafted/pwned"
assert_exists "zsh/archive crafted glob zip created the archive" "$WORK/out.zip"
actual=$(unzip -l "$WORK/out.zip" 2>/dev/null)
assert_contains "zsh/archive crafted glob zip stored the file" "$CRAFTED_SRC" "$actual"

echo "[zsh] archive 7z gets neither a switch nor a listfile"
setup_archiver_stubs
run_zsh "$FUNCTIONS_SH" "export PATH='$WORK/stubbin:$PATH'; cd '$WORK/stubsrc' && archive '$WORK/out.7z' -x '@list'" >/dev/null 2>&1
assert_exists "zsh/archive 7z reached the stub" "$STUB_ARGV"
actual=$(tr '\n' ' ' < "$STUB_ARGV" 2>/dev/null)
# The third word excludes archive's staging directory (see the .zip/.7z
# branch); what matters here is that the sources arrive as paths.
assert_match "zsh/archive 7z argv" "^a $WORK/out\\.7z -xr!\\.archive\\.[A-Za-z0-9]{6} \\./-x \\./@list $" "$actual"
assert_not_contains "zsh/archive 7z got no -- marker" "--" "$actual"
assert_exists "zsh/archive 7z published the archive" "$WORK/out.7z"

echo "[zsh] extract 7z gets neither a switch nor a listfile"
setup_archiver_stubs
run_zsh "$FUNCTIONS_SH" "export PATH='$WORK/stubbin:$PATH'; cd '$WORK/stubsrc' && extract '-x.7z'" >/dev/null 2>&1
actual=$(tr '\n' ' ' < "$STUB_ARGV" 2>/dev/null)
assert_eq "zsh/extract 7z switch-shaped name" "x ./-x.7z " "$actual"
assert_not_contains "zsh/extract 7z switch-shaped got no -- marker" "--" "$actual"
rm -f "$STUB_ARGV"
run_zsh "$FUNCTIONS_SH" "export PATH='$WORK/stubbin:$PATH'; cd '$WORK/stubsrc' && extract '@a.7z'" >/dev/null 2>&1
actual=$(tr '\n' ' ' < "$STUB_ARGV" 2>/dev/null)
assert_eq "zsh/extract 7z listfile-shaped name" "x ./@a.7z " "$actual"
assert_not_contains "zsh/extract 7z listfile-shaped got no -- marker" "--" "$actual"

echo "[zsh] archive + extract tar.bz2"
setup_fixtures
run_zsh "$FUNCTIONS_SH" "cd '$WORK' && archive '$WORK/test.tar.bz2' src" 2>/dev/null
assert_success "zsh/archive tar.bz2 exit code" "$?"
assert_exists "zsh/archive tar.bz2" "$WORK/test.tar.bz2"
mkdir -p "$WORK/extracted"
cp "$WORK/test.tar.bz2" "$WORK/extracted/"
run_zsh "$FUNCTIONS_SH" "cd '$WORK/extracted' && extract 'test.tar.bz2'" 2>/dev/null
assert_success "zsh/extract tar.bz2 exit code" "$?"
assert_exists "zsh/extract tar.bz2" "$WORK/extracted/src/file1.txt"
rm -rf "$WORK/test.tar.bz2" "$WORK/extracted"

echo "[zsh] archive + extract tar.xz"
setup_fixtures
run_zsh "$FUNCTIONS_SH" "cd '$WORK' && archive '$WORK/test.tar.xz' src" 2>/dev/null
assert_success "zsh/archive tar.xz exit code" "$?"
assert_exists "zsh/archive tar.xz" "$WORK/test.tar.xz"
mkdir -p "$WORK/extracted"
cp "$WORK/test.tar.xz" "$WORK/extracted/"
run_zsh "$FUNCTIONS_SH" "cd '$WORK/extracted' && extract 'test.tar.xz'" 2>/dev/null
assert_success "zsh/extract tar.xz exit code" "$?"
assert_exists "zsh/extract tar.xz" "$WORK/extracted/src/file1.txt"
rm -rf "$WORK/test.tar.xz" "$WORK/extracted"

echo "[zsh] archive + extract tar.zst / tzst"
for _ext in tar.zst tzst; do
    setup_fixtures
    run_zsh "$FUNCTIONS_SH" "cd '$WORK' && archive '$WORK/test.$_ext' src" 2>/dev/null
    assert_success "zsh/archive .$_ext exit code" "$?"
    assert_exists "zsh/archive .$_ext" "$WORK/test.$_ext"
    mkdir -p "$WORK/extracted"
    cp "$WORK/test.$_ext" "$WORK/extracted/"
    run_zsh "$FUNCTIONS_SH" "cd '$WORK/extracted' && extract 'test.$_ext'" 2>/dev/null
    assert_success "zsh/extract .$_ext exit code" "$?"
    assert_exists "zsh/extract .$_ext" "$WORK/extracted/src/file1.txt"
done

echo "[zsh] archive + extract single-file formats"
for _ext in $SINGLE_FMTS; do
    setup_single_file
    run_zsh "$FUNCTIONS_SH" "cd '$WORK/one' && archive 'payload.bin.$_ext' payload.bin" 2>/dev/null
    assert_success "zsh/archive single-file .$_ext exit code" "$?"
    assert_exists "zsh/archive single-file .$_ext wrote the output" "$WORK/one/payload.bin.$_ext"
    assert_exists "zsh/archive single-file .$_ext kept the source" "$WORK/one/payload.bin"
    mkdir -p "$WORK/back"
    cp "$WORK/one/payload.bin.$_ext" "$WORK/back/"
    run_zsh "$FUNCTIONS_SH" "cd '$WORK/back' && extract 'payload.bin.$_ext'" 2>/dev/null
    assert_success "zsh/extract single-file .$_ext exit code" "$?"
    actual=$(sha256sum "$WORK/back/payload.bin" 2>/dev/null | cut -d' ' -f1)
    assert_eq "zsh/extract single-file .$_ext round-trips the bytes" "$PAYLOAD_SHA" "$actual"
done

echo "[zsh] archive single-file refuses several sources and directories"
for _ext in $SINGLE_FMTS; do
    setup_single_file
    cp "$WORK/one/payload.bin" "$WORK/one/second.bin"
    err=$(run_zsh_stderr "$FUNCTIONS_SH" "cd '$WORK/one' && archive 'multi.$_ext' payload.bin second.bin")
    assert_contains "zsh/archive .$_ext several sources usage" "$SINGLE_USAGE" "$err"
    run_zsh "$FUNCTIONS_SH" "cd '$WORK/one' && archive 'multi.$_ext' payload.bin second.bin" 2>/dev/null
    assert_eq "zsh/archive .$_ext several sources exits 1" "1" "$?"
    assert_not_exists "zsh/archive .$_ext several sources wrote nothing" "$WORK/one/multi.$_ext"
    run_zsh "$FUNCTIONS_SH" "cd '$WORK' && archive '$WORK/dir.$_ext' one" 2>/dev/null
    assert_eq "zsh/archive .$_ext directory exits 1" "1" "$?"
    assert_not_exists "zsh/archive .$_ext directory wrote nothing" "$WORK/dir.$_ext"
done

echo "[zsh] archive and extract report a missing compressor"
for _ext in $SINGLE_FMTS; do
    setup_single_file
    single_tools "$_ext"
    err=$(run_zsh_stderr "$FUNCTIONS_SH" "export PATH='$WORK/nobin'; cd '$WORK/one' && archive 'gone.$_ext' payload.bin")
    assert_contains "zsh/archive missing $CTOOL message" "archive: $CTOOL is not installed" "$err"
    run_zsh "$FUNCTIONS_SH" "export PATH='$WORK/nobin'; cd '$WORK/one' && archive 'gone.$_ext' payload.bin" 2>/dev/null
    assert_eq "zsh/archive missing $CTOOL exits 1" "1" "$?"
    assert_not_exists "zsh/archive missing $CTOOL wrote nothing" "$WORK/one/gone.$_ext"
    mkdir -p "$WORK/noload"
    run_zsh "$FUNCTIONS_SH" "cd '$WORK/one' && archive '$WORK/noload/payload.bin.$_ext' payload.bin" 2>/dev/null
    err=$(run_zsh_stderr "$FUNCTIONS_SH" "export PATH='$WORK/nobin'; cd '$WORK/noload' && extract 'payload.bin.$_ext'")
    assert_contains "zsh/extract missing $DTOOL message" "extract: $DTOOL is not installed" "$err"
    run_zsh "$FUNCTIONS_SH" "export PATH='$WORK/nobin'; cd '$WORK/noload' && extract 'payload.bin.$_ext'" 2>/dev/null
    assert_eq "zsh/extract missing $DTOOL exits 1" "1" "$?"
    assert_not_exists "zsh/extract missing $DTOOL wrote nothing" "$WORK/noload/payload.bin"
done

# A source that does not exist used to reach the compressor, which meant the
# output had already been created or truncated by the time it failed: naming
# an existing archive as the output destroyed it. Nothing may be written.
echo "[zsh] archive single-file refuses a missing source"
for _ext in $SINGLE_FMTS; do
    setup_single_file
    printf 'PRECIOUS' > "$WORK/one/keep.$_ext"
    err=$(run_zsh_stderr "$FUNCTIONS_SH" "cd '$WORK/one' && archive 'keep.$_ext' missing.bin")
    assert_contains "zsh/archive .$_ext missing source usage" "$SINGLE_USAGE" "$err"
    run_zsh "$FUNCTIONS_SH" "cd '$WORK/one' && archive 'keep.$_ext' missing.bin" 2>/dev/null
    assert_eq "zsh/archive .$_ext missing source exits 1" "1" "$?"
    assert_eq "zsh/archive .$_ext missing source left the output untouched" "PRECIOUS" "$(cat "$WORK/one/keep.$_ext" 2>/dev/null)"
    assert_not_exists "zsh/archive .$_ext missing source made no new output" "$WORK/one/missing.bin.$_ext"
done

# `archive f.gz f.gz` opened f.gz for the compressor's output before reading
# it, so the source came back as a compressed EMPTY stream — and gzip/bzip2/xz
# exited 0 doing it. Spellings that resolve to the same path are refused
# outright, with the file left exactly as it was; names that reach the source
# through a link are the next block's business.
echo "[zsh] archive single-file refuses an output that is the source"
for _ext in $SINGLE_FMTS; do
    setup_single_file
    printf 'ORIGINAL' > "$WORK/one/self.$_ext"
    for _spell in "self.$_ext" "./self.$_ext"; do
        err=$(run_zsh_stderr "$FUNCTIONS_SH" "cd '$WORK/one' && archive '$_spell' 'self.$_ext'")
        assert_contains "zsh/archive .$_ext output '$_spell' is the source" "is the source file" "$err"
        assert_eq "zsh/archive .$_ext output '$_spell' left the source intact" "ORIGINAL" "$(cat "$WORK/one/self.$_ext" 2>/dev/null)"
    done
    run_zsh "$FUNCTIONS_SH" "cd '$WORK/one' && archive 'self.$_ext' 'self.$_ext'" 2>/dev/null
    assert_eq "zsh/archive .$_ext output is the source exits 1" "1" "$?"
done

# Comparing resolved paths does not establish identity: a hard link and a chain
# of symlinks name the same file by a different path, and a check that only
# compares strings lets them through. What actually keeps the source safe is
# that the compressor writes a temporary sibling of the output which is renamed
# into place afterwards — the source is never the file being written, whatever
# it is called — so what is asserted here is the source surviving, in the lane
# that refuses these and in the lane that goes ahead and compresses them.
echo "[zsh] archive single-file cannot truncate the source through another name"
for _ext in $SINGLE_FMTS; do
    setup_single_file
    ln -s payload.bin "$WORK/one/hop1.$_ext"
    ln -s "hop1.$_ext" "$WORK/one/hop2.$_ext"
    for _hop in "hop1.$_ext" "hop2.$_ext"; do
        run_zsh "$FUNCTIONS_SH" "cd '$WORK/one' && archive '$_hop' payload.bin" >/dev/null 2>&1
        actual=$(sha256sum "$WORK/one/payload.bin" 2>/dev/null | cut -d' ' -f1)
        assert_eq "zsh/archive .$_ext symlink '$_hop' left the source intact" "$PAYLOAD_SHA" "$actual"
    done
    if ln "$WORK/one/payload.bin" "$WORK/one/hard.$_ext" 2>/dev/null; then
        run_zsh "$FUNCTIONS_SH" "cd '$WORK/one' && archive 'hard.$_ext' payload.bin" >/dev/null 2>&1
        actual=$(sha256sum "$WORK/one/payload.bin" 2>/dev/null | cut -d' ' -f1)
        assert_eq "zsh/archive .$_ext hard link left the source intact" "$PAYLOAD_SHA" "$actual"
    else
        echo "  SKIP: zsh/archive .$_ext hard link (filesystem refused)"
    fi
done

# A directory sitting where the output should go is not an output. The
# single-file branch renamed its temporary INTO that directory and reported
# success with no archive written; the tar and zip branches only failed late,
# and pwsh's Compress-Archive -Force deleted the directory on the way.
echo "[zsh] archive refuses a directory at the output path"
for _fmt in gz tar.gz zip; do
    setup_single_file
    mkdir -p "$WORK/one/out.$_fmt"
    err=$(run_zsh_stderr "$FUNCTIONS_SH" "cd '$WORK/one' && archive 'out.$_fmt' payload.bin")
    assert_contains "zsh/archive .$_fmt directory output message" "is a directory" "$err"
    run_zsh "$FUNCTIONS_SH" "cd '$WORK/one' && archive 'out.$_fmt' payload.bin" >/dev/null 2>&1
    assert_eq "zsh/archive .$_fmt directory output exits 1" "1" "$?"
    assert_exists "zsh/archive .$_fmt directory output still there" "$WORK/one/out.$_fmt"
    assert_eq "zsh/archive .$_fmt directory output stayed empty" "" "$(ls "$WORK/one/out.$_fmt")"
done

# A compressor that starts and then fails must not look like success: the
# partial temporary goes, an existing output keeps its contents, and the
# failure is reported. The stub exits 3 after writing to stdout, so there IS a
# partial temporary to clean up.
echo "[zsh] archive reports a compressor that fails"
    setup_single_file
    mkdir -p "$WORK/stub3"
    printf '#!/bin/sh\nprintf PARTIAL\nexit 3\n' > "$WORK/stub3/gzip"
    chmod +x "$WORK/stub3/gzip"
    printf 'PRECIOUS' > "$WORK/one/keep.gz"
    run_zsh "$FUNCTIONS_SH" "export PATH='$WORK/stub3:$PATH'; cd '$WORK/one' && archive 'keep.gz' payload.bin" >/dev/null 2>&1
    assert_eq "zsh/archive compressor failure exits with the tool's code" "3" "$?"
    assert_eq "zsh/archive compressor failure left the output untouched" "PRECIOUS" "$(cat "$WORK/one/keep.gz" 2>/dev/null)"
    assert_eq "zsh/archive compressor failure left no temporary behind" "" "$(ls -A "$WORK/one" | grep -E '^\.archive\.|\.tmp\.' | tr -d '\n')"

# Staging happens inside a private 0700 directory nobody else can traverse,
# which is what keeps the name the compressor reopens from being swapped for a
# symlink. There is no fallback for a missing mktemp, deliberately: any
# predictable name would hand that window straight back. These two cases check
# the branch fails CLOSED instead -- with mktemp gone entirely, and with mktemp
# present but unable to produce a directory -- writing nothing either way.
echo "[zsh] archive requires mktemp for the staging directory"
setup_single_file
# a PATH carrying the real compressor but no mktemp, so the branch gets past
# its own tool check and fails on this one
mkdir -p "$WORK/nomk"
ln -s "$(command -v gzip)" "$WORK/nomk/gzip"
err=$(run_zsh_stderr "$FUNCTIONS_SH" "export PATH='$WORK/nomk'; cd '$WORK/one' && archive 'out.gz' payload.bin")
assert_contains "zsh/archive missing mktemp message" "archive: mktemp is not installed" "$err"
run_zsh "$FUNCTIONS_SH" "export PATH='$WORK/nomk'; cd '$WORK/one' && archive 'out.gz' payload.bin" >/dev/null 2>&1
assert_eq "zsh/archive missing mktemp exits 1" "1" "$?"
assert_not_exists "zsh/archive missing mktemp wrote nothing" "$WORK/one/out.gz"

# mktemp present but unable to produce a directory: refuse, rather than fall
# back to any name an attacker could have guessed. The old predictable name is
# planted as a symlink to prove nothing reaches for it any more.
echo "[zsh] archive falls back to no predictable name when mktemp fails"
setup_single_file
mkdir -p "$WORK/failmk"
printf '#!/bin/sh\nexit 1\n' > "$WORK/failmk/mktemp"
chmod +x "$WORK/failmk/mktemp"
printf 'VICTIM' > "$WORK/one/victim"
run_zsh "$FUNCTIONS_SH" "export PATH='$WORK/failmk:$PATH'; cd '$WORK/one' && ln -s victim \"out.gz.tmp.\$\$\" && archive 'out.gz' payload.bin" >/dev/null 2>&1
assert_eq "zsh/archive unusable mktemp exits nonzero" "1" "$?"
assert_eq "zsh/archive unusable mktemp touched no predictable name" "VICTIM" "$(cat "$WORK/one/victim" 2>/dev/null)"
assert_not_exists "zsh/archive unusable mktemp produced no output" "$WORK/one/out.gz"
# '.archive.' only here: the fixture deliberately plants a file whose own name
# ends in .tmp.<pid>, and that plant is the point of the case, not a leftover.
assert_eq "zsh/archive unusable mktemp left no staging directory" "" "$(ls -A "$WORK/one" | grep '^\.archive\.' | tr -d '\n')"

# Publishing the staged archive can fail on its own (a read-only directory, a
# full disk). The staged file must not be left lying around as a stray .tmp,
# and the failure must be reported. A stub mv makes it fail as any user.
echo "[zsh] archive cleans up when the publish fails"
setup_single_file
mkdir -p "$WORK/stubmv"
printf '#!/bin/sh\nexit 7\n' > "$WORK/stubmv/mv"
chmod +x "$WORK/stubmv/mv"
run_zsh "$FUNCTIONS_SH" "export PATH='$WORK/stubmv:$PATH'; cd '$WORK/one' && archive 'out.gz' payload.bin" >/dev/null 2>&1
assert_eq "zsh/archive publish failure exits with mv's code" "7" "$?"
assert_not_exists "zsh/archive publish failure wrote no output" "$WORK/one/out.gz"
assert_eq "zsh/archive publish failure left no temporary behind" "" "$(ls -A "$WORK/one" | grep -E '^\.archive\.|\.tmp\.' | tr -d '\n')"

# What actually closes the symlink race is WHERE the archive is staged: mktemp
# creates a file exclusively, but the compressor reopens it by name, and in a
# directory others can write to that name can be unlinked and replaced in
# between. A 0700 directory nobody else can traverse removes the window. The
# stub records the path it was handed and that directory's mode, so both are
# checked directly rather than inferred.
echo "[zsh] archive stages inside a private directory"
setup_single_file
mkdir -p "$WORK/stagebin"
cat > "$WORK/stagebin/zstd" <<'STUB'
#!/bin/sh
out=""
while [ $# -gt 0 ]; do
    case "$1" in
        -o) out="$2"; shift 2 ;;
        *)  shift ;;
    esac
done
printf '%s %s\n' "$out" "$(ls -ld "${out%/*}" | cut -c1-10)" > "$STAGE_LOG"
printf 'STUB' > "$out"
STUB
chmod +x "$WORK/stagebin/zstd"
run_zsh "$FUNCTIONS_SH" "export PATH='$WORK/stagebin:$PATH' STAGE_LOG='$WORK/stage.log'; cd '$WORK/one' && archive 'out.zst' payload.bin" >/dev/null 2>&1
assert_success "zsh/archive staged run exit code" "$?"
assert_contains "zsh/archive staged in a .archive directory" "/.archive." "$(cat "$WORK/stage.log" 2>/dev/null)"
assert_contains "zsh/archive staging directory is private" "drwx------" "$(cat "$WORK/stage.log" 2>/dev/null)"
assert_exists "zsh/archive published the staged file" "$WORK/one/out.zst"
assert_eq "zsh/archive removed the staging directory" "" "$(ls -A "$WORK/one" | grep '^\.archive\.' | tr -d '\n')"

# 'command -v' answers with the bare name for a shell function, so a local
# `gzip` passed the availability check and then took the call itself. Two
# halves: with the real gzip on PATH the function must never run and the round
# trip must still work; with only the function and no binary the branch must
# say the tool is missing rather than run it.
echo "[zsh] archive and extract run the program, not a shell function"
setup_single_file
SHADOW="gzip() { echo ran > '$WORK/one/shadow-marker'; }; zstd() { echo ran > '$WORK/one/shadow-marker'; }"
run_zsh "$FUNCTIONS_SH" "true; $SHADOW; cd '$WORK/one' && archive 'payload.bin.gz' payload.bin && archive 'payload.bin.zst' payload.bin" >/dev/null 2>&1
assert_success "zsh/archive shadowed run exit code" "$?"
assert_not_exists "zsh/archive ran no shadowing function" "$WORK/one/shadow-marker"
assert_exists "zsh/archive still wrote the real .gz" "$WORK/one/payload.bin.gz"
assert_exists "zsh/archive still wrote the real .zst" "$WORK/one/payload.bin.zst"
mkdir -p "$WORK/back"
cp "$WORK/one/payload.bin.gz" "$WORK/back/"
run_zsh "$FUNCTIONS_SH" "true; gunzip() { echo ran > '$WORK/back/shadow-marker'; }; cd '$WORK/back' && extract 'payload.bin.gz'" >/dev/null 2>&1
assert_not_exists "zsh/extract ran no shadowing function" "$WORK/back/shadow-marker"
assert_eq "zsh/extract round-trips past the shadowing function" "$PAYLOAD_SHA" "$(sha256sum "$WORK/back/payload.bin" 2>/dev/null | cut -d' ' -f1)"

# A function is not an installed program: with no gzip binary reachable, the
# branch must report it missing instead of calling the function.
echo "[zsh] archive does not accept a shell function as the compressor"
setup_single_file
mkdir -p "$WORK/nogzip"
for _t in mktemp mv rm chmod ls; do
    _p=$(command -v "$_t") && ln -sf "$_p" "$WORK/nogzip/$_t"
done
err=$(run_zsh_stderr "$FUNCTIONS_SH" "export PATH='$WORK/nogzip'; gzip() { echo ran > '$WORK/one/shadow-marker'; }; cd '$WORK/one' && archive 'out.gz' payload.bin")
assert_contains "zsh/archive function-only gzip reported missing" "archive: gzip is not installed" "$err"
assert_not_exists "zsh/archive function-only gzip never ran" "$WORK/one/shadow-marker"
assert_not_exists "zsh/archive function-only gzip wrote nothing" "$WORK/one/out.gz"

echo "[zsh] path"
actual=$(run_zsh "$FUNCTIONS_SH" "path")
assert_contains "zsh/path contains /usr" "/usr" "$actual"

echo "[zsh] up"
actual=$(run_zsh "$FUNCTIONS_SH" "mkdir -p '$WORK/a/b/c' && cd '$WORK/a/b/c' && up 2 && pwd")
assert_eq "zsh/up 2" "$WORK/a" "$actual"

echo "[zsh] mkcd"
actual=$(run_zsh "$FUNCTIONS_SH" "mkcd '$WORK/newdir' && pwd")
assert_eq "zsh/mkcd" "$WORK/newdir" "$actual"
assert_exists "zsh/mkcd dir" "$WORK/newdir"
rm -rf "$WORK/newdir"

# --- again / back ---
echo "[zsh] again 0"
err=$(run_zsh_stderr "$FUNCTIONS_SH" "again 0")
assert_contains "zsh/again 0 usage" "usage" "$err"

echo "[zsh] again no history"
err=$(run_zsh_stderr "$FUNCTIONS_SH" "again")
assert_contains "zsh/again no history" "no command" "$err"

again_posix_cases zsh

echo "[zsh] back 0"
err=$(run_zsh_stderr "$FUNCTIONS_SH" "back 0")
assert_contains "zsh/back 0 usage" "usage" "$err"

# back N>1 is supported now (browser-style history); with nothing recorded
# yet it reports the empty history instead of "only N=1".
echo "[zsh] back 2 with no history"
err=$(run_zsh_stderr "$FUNCTIONS_SH" "back 2")
assert_contains "zsh/back 2 with no history" "history has 0 back entries" "$err"

echo "[zsh] back with OLDPWD"
actual=$(run_zsh "$FUNCTIONS_SH" "cd /tmp && cd / && back" 2>/dev/null)
assert_eq "zsh/back OLDPWD" "/tmp" "$actual"

dirhist_posix_cases zsh

# zsh kept the EXIT trap (one set in a function is the function's own), but
# INT, TERM and HUP traps and TRAPINT-style functions were deleted.
echo "[zsh] y keeps the caller's INT, TERM and HUP traps and TRAP functions"
setup_ystub
out=$(dh_run zsh "PATH='$DH/ybin':\$PATH; export YAZI_CWD='$DH/a'; trap 'echo user-exit' EXIT; trap 'echo user-hup' HUP; trap 'echo user-term' TERM; TRAPINT() { echo user-int; }; trap > '$DH/traps.before'; y; pwd; trap > '$DH/traps.after'; $TRAPS_SAME; if functions TRAPINT >/dev/null; then echo TRAPINT kept; else echo TRAPINT gone; fi")
assert_eq "zsh/y moves, keeps the traps and TRAPINT, and the EXIT trap still runs" "$DH/a
traps kept
TRAPINT kept
user-exit" "$out"

cd_zoxide_cases zsh

echo "[zsh] chpwd hook"
out=$(zsh -c "source '$FUNCTIONS_SH' && source '$FUNCTIONS_SH' && print -r -- \${(j:,:)chpwd_functions}")
assert_eq "zsh/chpwd hook added once" "_den_dh_record" "$out"

echo "[zsh] moves den's cd does not make are recorded"
out=$(dh_run zsh "builtin cd '$DH/a'; pushd '$DH/b' >/dev/null; mkcd '$DH/c'; back -l")
assert_eq "zsh/builtin cd, pushd, mkcd recorded" "  3  ~/start
  2  ~/a
  1  ~/b
  *  ~/c" "$out"

# init.zsh turns on HIST_IGNORE_SPACE, so a line typed with a leading space
# stays out of the history, as init.bash's ignorespace keeps it out of bash's;
# it used to set only HISTFILE, HISTSIZE, SAVEHIST and HISTORY_IGNORE, and zsh
# saved such a line. zs_run starts an interactive zsh on the fixture's
# ~/.zshrc (den's line, then <after>) with the global rc files off, as in
# test_proxy.sh, feeds it the lines from stdin, and prints the history file
# zsh writes as it exits. zsh drops a space-led line once the next line runs,
# and does not write one that is still the last line at exit. zoxide and
# starship are left off PATH, so nothing is cached.
echo "[zsh] init.zsh: a line typed with a leading space stays out of the history"
ZS="$WORK/zspace"
zs_path=$(path_without zoxide starship)
# zs_run <after> <line>... - <after> goes after den's line in ~/.zshrc
zs_run() {
    local after=$1
    shift
    rm -rf "$ZS"
    mkdir -p "$ZS/home/.config/shell"
    cp "$DOTFILES"/shell/posix/*.sh "$DOTFILES/shell/zsh/init.zsh" "$ZS/home/.config/shell/"
    printf '%s\n' 'setopt no_global_rcs' > "$ZS/home/.zshenv"
    printf '%s\n' '. ~/.config/shell/init.zsh' "$after" > "$ZS/home/.zshrc"
    printf '%s\n' "$@" | (cd "$ZS/home" && env -i HOME="$ZS/home" ZDOTDIR="$ZS/home" PATH="$zs_path" TERM=dumb \
        XDG_CACHE_HOME="$ZS/home/.cache" XDG_CONFIG_HOME="$ZS/home/.config" zsh -i >/dev/null 2>&1)
    cat "$ZS/home/.zsh_history" 2>&1
}
assert_eq "zsh/init.zsh: HIST_IGNORE_SPACE is on" "on" \
    "$(zs_run : '[[ -o histignorespace ]] && echo on >> ~/opt || echo off >> ~/opt' >/dev/null; cat "$ZS/home/opt")"
assert_eq "zsh/init.zsh: a line typed with a leading space stays out of the history file, in the middle or last" \
    "echo one
echo two" "$(zs_run : 'echo one' ' echo spaced' 'echo two' ' echo spaced-last')"
assert_eq "zsh/init.zsh: an unsetopt HIST_IGNORE_SPACE after den's line has such lines saved" \
    "echo one
 echo spaced
echo two" "$(zs_run 'unsetopt HIST_IGNORE_SPACE' 'echo one' ' echo spaced' 'echo two')"
rm -rf "$ZS"

# reload saves this session's history before it restarts zsh. It used `fc -W`,
# which rewrites $HISTFILE from this session's own list: a line another session
# saved after this one started is not in that list, so it was erased. An
# interactive zsh reads the lines below from stdin and records each in its
# history; `fc -R` loads the file as zsh does after ~/.zshrc, the append stands
# in for another session that exits, and the restarted zsh is a stub that ends
# the run. zoxide and starship are left off PATH, so nothing is cached.
echo "[zsh] init.zsh: reload keeps the lines other sessions saved"
ZR="$WORK/zreload"
rm -rf "$ZR"
mkdir -p "$ZR/home/.config/shell" "$ZR/bin"
cp "$DOTFILES"/shell/posix/*.sh "$DOTFILES/shell/zsh/init.zsh" "$ZR/home/.config/shell/"
printf '#!/bin/sh\nexit 0\n' > "$ZR/bin/zsh"
chmod +x "$ZR/bin/zsh"
printf 'old1\nold2\n' > "$ZR/home/.zsh_history"
zr_path=$(path_without zoxide starship)
(cd "$ZR/home" && HOME="$ZR/home" XDG_CACHE_HOME="$ZR/home/.cache" PATH="$zr_path" \
    zsh -f -i >/dev/null 2>&1 <<EOF
. ~/.config/shell/init.zsh
fc -R
echo from-A
print -r -- from-B >> ~/.zsh_history
hash zsh='$ZR/bin/zsh'
reload
EOF
)
out=$(grep -c -x -e old1 -e old2 -e from-B -e 'echo from-A' "$ZR/home/.zsh_history")
assert_eq "zsh/reload keeps old1, old2 and the other session's from-B, adds echo from-A once" "4" "$out"
assert_eq "zsh/reload keeps the other session's line" "from-B" "$(grep -x from-B "$ZR/home/.zsh_history")"
rm -rf "$ZR"

# =============================================================================
# PowerShell tests
# =============================================================================
echo ""
echo "================================================"
echo "  Testing functions.ps1 with PWSH"
echo "================================================"

echo "[pwsh] digest md5"
setup_hash_file
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "digest md5 '$WORK/hashfile.txt'" 2>/dev/null)
# PowerShell returns UPPERCASE hex
assert_eq "pwsh/digest md5" "${EXPECTED_MD5^^}" "$actual"

echo "[pwsh] digest sha256"
setup_hash_file
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "digest sha256 '$WORK/hashfile.txt'" 2>/dev/null)
assert_eq "pwsh/digest sha256" "${EXPECTED_SHA256^^}" "$actual"

echo "[pwsh] digest sha512"
setup_hash_file
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "digest sha512 '$WORK/hashfile.txt'" 2>/dev/null | tail -1)
assert_eq "pwsh/digest sha512" "${EXPECTED_SHA512^^}" "$actual"

echo "[pwsh] mkfile"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "mkfile 1024 '$WORK/dummy.bin'" >/dev/null
assert_success "pwsh/mkfile exit code" "$?"
assert_exists "pwsh/mkfile created" "$WORK/dummy.bin"
actual=$(stat -c%s "$WORK/dummy.bin")
assert_eq "pwsh/mkfile size" "1024" "$actual"
rm -f "$WORK/dummy.bin"

# The size is checked before the file is opened: [int64] of a bad size, or a
# size that overflowed, failed only at SetLength, after File.Create had emptied
# the file, and mkfile still printed "Created" and returned success. Each
# refusal and failure is a terminating error, so it stops a && chain.
echo "[pwsh] mkfile refuses a size that is not digits with an optional K, M, G or T"
d="$WORK/mkfile"
rm -rf "$d"
mkdir -p "$d"
printf 'IMPORTANT DATA\n' > "$d/orig.bin"
for size in -1 10X 1KB 99999999999T 8388608T; do
    cp "$d/orig.bin" "$d/keep.bin"
    out=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "mkfile '$size' '$d/keep.bin' && 'chain-ran'" 2>/dev/null)
    assert_failure "pwsh/mkfile $size exits nonzero" "$?"
    assert_eq "pwsh/mkfile $size stops a && chain" "" "$(printf '%s' "$out" | tr -d '\r')"
    cmp -s "$d/orig.bin" "$d/keep.bin"
    assert_success "pwsh/mkfile $size keeps the file as it was" "$?"
done
err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_COMBINED" "mkfile 10X '$d/keep.bin'")
assert_contains "pwsh/mkfile names the size it refuses" "invalid size '10X'" "$err"
assert_not_contains "pwsh/mkfile no double prefix" "mkfile: mkfile:" "$err"

echo "[pwsh] mkfile fails when the file cannot be made: no such folder, a read-only file"
out=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "mkfile 1K '$d/nodir/x.bin' && 'chain-ran'" 2>/dev/null)
assert_failure "pwsh/mkfile into a missing folder exits nonzero" "$?"
assert_not_contains "pwsh/mkfile into a missing folder prints no Created" "Created" "$out"
assert_not_contains "pwsh/mkfile into a missing folder stops a && chain" "chain-ran" "$out"
# root ignores the mode bits, so there it is skipped.
: > "$d/ro.bin"
if [ "$(id -u)" -ne 0 ] && chmod 444 "$d/ro.bin" 2>/dev/null && [ ! -w "$d/ro.bin" ]; then
    out=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "mkfile 1K '$d/ro.bin' && 'chain-ran'" 2>/dev/null)
    assert_failure "pwsh/mkfile on a read-only file exits nonzero" "$?"
    assert_not_contains "pwsh/mkfile on a read-only file stops a && chain" "chain-ran" "$out"
    chmod 644 "$d/ro.bin"
else
    echo "  SKIP: pwsh/mkfile on a read-only file (running as root)"
fi

echo "[pwsh] mkfile reads 010 as ten bytes and 1k as 1024, as the posix mkfile does"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "mkfile 010 '$d/ten.bin'; mkfile 1k '$d/kib.bin'" >/dev/null 2>&1
assert_success "pwsh/mkfile 010 and 1k exit 0" "$?"
assert_eq "pwsh/mkfile 010 is ten bytes" "10" "$(stat -c%s "$d/ten.bin" 2>/dev/null)"
assert_eq "pwsh/mkfile 1k is 1024 bytes" "1024" "$(stat -c%s "$d/kib.bin" 2>/dev/null)"

echo "[pwsh] mkfile resizes an existing file and keeps its leading bytes"
# File.Create emptied an existing file before SetLength, so a grown or shrunk
# file came back all zeros, where the posix mkfile (truncate -s) keeps it.
cp "$d/orig.bin" "$d/grow.bin"
cp "$d/orig.bin" "$d/shrink.bin"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "mkfile 1K '$d/grow.bin'; mkfile 9 '$d/shrink.bin'" >/dev/null 2>&1
assert_success "pwsh/mkfile on existing files exits 0" "$?"
mkfile_assert_resized pwsh "$d"

# A length the target cannot take (/dev/null refuses any) made SetLength throw
# after the file was open, and nothing closed the stream: under Stop the caller
# caught the error and the handle stayed open. Counted in /proc (Linux).
echo "[pwsh] mkfile closes the file when SetLength fails"
if [ -d /proc/self/fd ]; then
    actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "
        function fds { @(Get-ChildItem /proc/\$PID/fd | Where-Object { \$_.LinkTarget -eq '/dev/null' }).Count }
        \$before = fds
        \$ErrorActionPreference = 'Stop'
        try { mkfile 1K /dev/null 6>\$null; 'no error' } catch { 'failed' }
        'open: ' + ((fds) - \$before)
    " 2>/dev/null | tr -d '\r')
    assert_eq "pwsh/mkfile fails and leaves no handle open" "failed
open: 0" "$actual"
else
    echo "  SKIP: pwsh/mkfile handle count (no /proc)"
fi
rm -rf "$d"

echo "[pwsh] archive + extract tar.gz"
setup_fixtures
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK'; archive 'test.tar.gz' 'src'"
assert_success "pwsh/archive tar.gz exit code" "$?"
assert_exists "pwsh/archive tar.gz" "$WORK/test.tar.gz"
mkdir -p "$WORK/extracted"
cp "$WORK/test.tar.gz" "$WORK/extracted/"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/extracted'; extract 'test.tar.gz'"
assert_success "pwsh/extract tar.gz exit code" "$?"
assert_exists "pwsh/extract tar.gz" "$WORK/extracted/src/file1.txt"
rm -rf "$WORK/test.tar.gz" "$WORK/extracted"

# --- extract: several archives in one call; one failure does not hide the rest ---
echo "[pwsh] extract multiple archives"
setup_fixtures
mkdir -p "$WORK/second" && echo second > "$WORK/second/file2.txt"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK'; archive 'one.tar.gz' src; archive 'two.tar.gz' second" 2>/dev/null
mkdir -p "$WORK/multi"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/multi'; extract '$WORK/one.tar.gz' '$WORK/two.tar.gz'"
assert_success "pwsh/extract multi exit code" "$?"
assert_exists "pwsh/extract multi first archive" "$WORK/multi/src/file1.txt"
assert_exists "pwsh/extract multi second archive" "$WORK/multi/second/file2.txt"
rm -rf "$WORK/multi" && mkdir -p "$WORK/multi"
err=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/multi'; extract '$WORK/one.tar.gz' '$WORK/missing.tar.gz'" 2>&1 >/dev/null)
assert_contains "pwsh/extract multi reports the failed archive" "1 of 2 archives failed" "$err"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/multi'; extract '$WORK/one.tar.gz' '$WORK/missing.tar.gz'" >/dev/null 2>&1
assert_eq "pwsh/extract multi with a missing archive exits 1" "1" "$?"
assert_exists "pwsh/extract multi still extracted the good archive" "$WORK/multi/src/file1.txt"
# A corrupt zip goes through the cmdlet path (Expand-Archive), which never sets
# $LASTEXITCODE; its failure must still be counted, and a healthy archive after
# a failed native command must not inherit that command's exit code.
printf 'not a zip' > "$WORK/broken.zip"
err=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/multi'; extract '$WORK/broken.zip' '$WORK/two.tar.gz'" 2>&1 >/dev/null)
assert_contains "pwsh/extract counts a corrupt zip as failed" "1 of 2 archives failed" "$err"
assert_exists "pwsh/extract corrupt zip does not stop the next archive" "$WORK/multi/second/file2.txt"

echo "[pwsh] mkfile resolves a relative path against the PowerShell location"
# [IO.File]::Create resolves against the process directory (where pwsh was
# launched), which Set-Location never updates: the file must land in $WORK/multi.
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/multi'; mkfile 512 rel.bin" >/dev/null
assert_exists "pwsh/mkfile relative path follows Set-Location" "$WORK/multi/rel.bin"

echo "[pwsh] archive zip takes several sources"
rm -rf "$WORK/zipped" && mkdir -p "$WORK/zipped"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK'; archive 'both.zip' src second" 2>/dev/null
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/zipped'; extract '$WORK/both.zip'" >/dev/null 2>&1
assert_exists "pwsh/archive zip first source" "$WORK/zipped/src/file1.txt"
assert_exists "pwsh/archive zip second source" "$WORK/zipped/second/file2.txt"
rm -rf "$WORK/broken.zip" "$WORK/one.tar.gz" "$WORK/two.tar.gz" "$WORK/second" "$WORK/multi"

# Compress-Archive lists a directory with Get-ChildItem and no -Force, so
# every hidden file and folder (.env, .gitignore, .git) was left out of the
# zip without a word, where the posix twin's `zip -r` keeps them.
echo "[pwsh] archive zip keeps hidden files and folders"
setup_fixtures
mkdir -p "$WORK/src/.git" "$WORK/src/empty"
echo ref > "$WORK/src/.git/HEAD"
echo env > "$WORK/src/.env"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK'; archive hidden.zip src" >/dev/null 2>&1
assert_success "pwsh/archive zip with hidden entries exit code" "$?"
actual=$(unzip -Z1 "$WORK/hidden.zip" 2>/dev/null)
assert_contains "pwsh/archive zip stored a dotfile" "src/.env" "$actual"
assert_contains "pwsh/archive zip stored a dot-directory" "src/.git/HEAD" "$actual"
assert_contains "pwsh/archive zip stored a nested file" "src/subdir/file3.txt" "$actual"
assert_contains "pwsh/archive zip stored an empty folder" "src/empty/" "$actual"
rm -rf "$WORK/unzipped" && mkdir -p "$WORK/unzipped"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/unzipped'; extract '$WORK/hidden.zip'" >/dev/null 2>&1
assert_eq "pwsh/archive zip round trip keeps .env" "env" "$(cat "$WORK/unzipped/src/.env" 2>/dev/null)"
assert_eq "pwsh/archive zip round trip keeps file bytes" "nested" "$(cat "$WORK/unzipped/src/subdir/file3.txt" 2>/dev/null)"
# Over an existing zip the result is a fresh archive, and an output inside the
# source directory is not archived into itself, then or on the next run.
rm -f "$WORK/src/.env"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK'; archive hidden.zip src" >/dev/null 2>&1
assert_not_contains "pwsh/archive zip rerun drops deleted files" "src/.env" "$(unzip -Z1 "$WORK/hidden.zip" 2>/dev/null)"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/src'; archive self.zip .; archive self.zip ." >/dev/null 2>&1
actual=$(unzip -Z1 "$WORK/src/self.zip" 2>/dev/null)
assert_contains "pwsh/archive zip inside its source stored the files" "src/subdir/file3.txt" "$actual"
assert_not_contains "pwsh/archive zip inside its source left itself out" "self.zip" "$actual"
assert_eq "pwsh/archive zip leaves no temporary" "" "$(ls -A "$WORK" "$WORK/src" | grep '\.tmp\.' | tr -d '\n')"
rm -rf "$WORK/unzipped" "$WORK/hidden.zip" "$WORK/src/self.zip"

# The tar and 7z branches never checked the archiver's exit code, and the zip
# branch's Compress-Archive error was non-terminating: tar exiting 2 over a
# missing source still left archive, and `pwsh -Command`, reporting success.
echo "[pwsh] archive fails when the archiver fails"
setup_fixtures
for _out in bad.tar.gz bad.tar.xz bad.tar; do
    actual=$(pwsh_outcome "archive '$_out' src missing-src")
    assert_contains "pwsh/archive $_out with a missing source exits 1" "status=1" "$actual"
    assert_contains "pwsh/archive $_out names tar's exit code" "tar exited 2" "$actual"
    assert_not_contains "pwsh/archive $_out stops the run" "out=after" "$actual"
done
echo PRECIOUS > "$WORK/keep.zip"
actual=$(pwsh_outcome "archive keep.zip src missing-src")
assert_contains "pwsh/archive zip with a missing source exits 1" "status=1" "$actual"
assert_eq "pwsh/archive zip failed run keeps the existing output" "PRECIOUS" "$(cat "$WORK/keep.zip")"
assert_eq "pwsh/archive zip failed run leaves no temporary" "" "$(ls -A "$WORK" | grep '\.tmp\.' | tr -d '\n')"
rm -f "$WORK"/bad.tar* "$WORK/keep.zip"

# GNU tar cannot tell that it is reading its own archive when it compresses,
# so the tar formats, which ran `tar czf <out>`, stored the old archive (and
# the one being written) in a rerun over their own folder, and a failed tar
# left a cut archive where the old one had been.
echo "[pwsh] archive tar formats leave their own output out, and a failed run keeps the old one"
for ext in tgz tar.bz2 txz tar.zst tar; do
    rm -rf "$WORK/own" "$WORK/own.before"
    mkdir -p "$WORK/own"
    echo a > "$WORK/own/a.txt"; echo b > "$WORK/own/b.txt"
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/own'; archive all.$ext a.txt b.txt; archive all.$ext (Get-ChildItem -Name)" >/dev/null 2>&1
    assert_success "pwsh/archive .$ext rerun over a list holding the output exit code" "$?"
    assert_eq "pwsh/archive .$ext rerun over a list holding the output" "a.txt b.txt " "$(tar tf "$WORK/own/all.$ext" 2>/dev/null | sort | tr '\n' ' ')"
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/own'; archive all.$ext ." >/dev/null 2>&1
    assert_success "pwsh/archive .$ext over its own folder exit code" "$?"
    assert_eq "pwsh/archive .$ext over its own folder leaves itself out" "./ ./a.txt ./b.txt " "$(tar tf "$WORK/own/all.$ext" 2>/dev/null | sort | tr '\n' ' ')"
    cp "$WORK/own/all.$ext" "$WORK/own.before"
    actual=$(pwsh_outcome "Set-Location own; archive all.$ext a.txt missing")
    assert_contains "pwsh/archive .$ext with a missing source exits 1" "status=1" "$actual"
    assert_contains "pwsh/archive .$ext with a missing source names tar's exit code" "tar exited 2" "$actual"
    assert_not_contains "pwsh/archive .$ext put the old archive back and says nothing of a kept copy" "kept at" "$actual"
    assert_eq "pwsh/archive .$ext failed run keeps the previous archive" "$(sha256sum < "$WORK/own.before")" "$(sha256sum < "$WORK/own/all.$ext")"
    assert_eq "pwsh/archive .$ext leaves nothing behind" "" "$(ls -A "$WORK/own" | grep '^\.archive\.' | tr -d '\n')"
done
# A directory made at the output while tar runs (a gzip stub, which tar runs
# for -z, makes it) takes in neither archive.
rm -rf "$WORK/own" "$WORK/own.before"
mkdir -p "$WORK/own/bin" "$WORK/own/src"
echo x > "$WORK/own/src/x"
echo PRECIOUS > "$WORK/own/keep.tgz"
printf '#!/bin/sh\n%s "$@"\nmkdir keep.tgz\n' "$(command -v gzip)" > "$WORK/own/bin/gzip"
chmod +x "$WORK/own/bin/gzip"
actual=$(pwsh_outcome "\$env:PATH='$WORK/own/bin:' + \$env:PATH; Set-Location own; archive keep.tgz src")
assert_contains "pwsh/archive .tgz with a directory made at the output exits 1" "status=1" "$actual"
assert_contains "pwsh/archive .tgz with a directory made at the output says where the previous archive is" "archive: previous 'keep.tgz' kept at .archive." "$actual"
assert_eq "pwsh/archive .tgz with a directory made at the output keeps the previous archive" "PRECIOUS" "$(cat "$WORK/own"/.archive.*/previous 2>/dev/null)"
assert_eq "pwsh/archive .tgz put nothing in the directory made at the output" "" "$(ls -A "$WORK/own/keep.tgz")"
rm -rf "$WORK/own"

# 7z is not in the test image; a stub stands in with 7z's update semantics
# (the names already in <out> stay and the sources are added), exiting 2 when
# STUB_FAIL is set.
echo "[pwsh] archive 7z builds a fresh archive, and a failed run keeps the old one"
setup_fixtures
mkdir -p "$WORK/upd"
cat > "$WORK/upd/7z" <<'STUB'
#!/bin/sh
[ "$1" = a ] || exit 0
out=$2; shift 2; rc=0
# A source that is not there fails the run, as it does in 7z (exit 1). Like
# 7z, every source is looked up before <out> is written.
for a; do case $a in -xr!*) ;; *) [ -e "$a" ] || rc=1 ;; esac; done
for a; do case $a in -xr!*) ;; *) printf '%s\n' "$a" >> "$out" ;; esac; done
[ -z "${STUB_FAIL-}" ] || exit 2
exit "$rc"
STUB
chmod +x "$WORK/upd/7z"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "\$env:PATH='$WORK/upd:' + \$env:PATH; Set-Location '$WORK/src'; archive ../rel.7z file1.txt file2.txt; archive ../rel.7z file1.txt" >/dev/null 2>&1
assert_success "pwsh/archive 7z over an existing one exit code" "$?"
assert_eq "pwsh/archive 7z rerun holds only this run's sources" "file1.txt" "$(cat "$WORK/rel.7z")"
actual=$(pwsh_outcome "\$env:PATH='$WORK/upd:' + \$env:PATH; \$env:STUB_FAIL='1'; archive rel.7z src/file2.txt")
assert_contains "pwsh/archive 7z failing archiver exits 1" "status=1" "$actual"
assert_contains "pwsh/archive 7z names 7z's exit code" "7z exited 2" "$actual"
assert_eq "pwsh/archive 7z failed run keeps the previous archive" "file1.txt" "$(cat "$WORK/rel.7z")"
assert_eq "pwsh/archive 7z leaves nothing set aside" "" "$(ls -A "$WORK" | grep '\.previous\.' | tr -d '\n')"
# The old archive is back in place, so nothing may claim it was kept elsewhere.
assert_not_contains "pwsh/archive 7z that put the old archive back says nothing of a kept copy" "kept at" "$actual"
actual=$(pwsh_outcome "\$env:PATH='$WORK/nobin'; archive none.7z src")
assert_contains "pwsh/archive 7z not installed exits 1" "status=1" "$actual"
assert_contains "pwsh/archive 7z not installed says so" "7z is not installed" "$actual"
# When 7z failed and the old archive could not be moved back either (its
# folder turned read-only while 7z ran), it stayed under its random set-aside
# name, and nothing said where. A Move-Item that refuses that one move stands
# in for the read-only folder, which root would get past.
mv_refuses_restore="function Move-Item { [CmdletBinding()] param([string]\$LiteralPath, [string]\$Destination, [switch]\$Force) if (\$LiteralPath -like '*.previous.*') { Write-Error 'denied'; return }; Microsoft.PowerShell.Management\\Move-Item -LiteralPath \$LiteralPath -Destination \$Destination -Force:\$Force }"
actual=$(pwsh_outcome "\$env:PATH='$WORK/upd:' + \$env:PATH; \$env:STUB_FAIL='1'; $mv_refuses_restore; archive rel.7z src/file2.txt")
assert_contains "pwsh/archive 7z that cannot put the previous archive back exits 1" "status=1" "$actual"
assert_contains "pwsh/archive 7z says where the previous archive was kept" "archive: previous 'rel.7z' kept at rel.7z.previous." "$actual"
assert_contains "pwsh/archive 7z that cannot put the previous archive back names 7z's exit code" "7z exited 2" "$actual"
assert_eq "pwsh/archive 7z kept the previous archive it could not put back" "file1.txt" "$(cat "$WORK"/rel.7z.previous.* 2>/dev/null)"
rm -f "$WORK"/rel.7z.previous.*

# A source that IS the output (a rerun whose list, or glob, holds the old
# archive): the 7z branch moved the old archive aside and 7z then failed on
# the missing name, and the zip writer stored the previous archive inside the
# new one.
echo "[pwsh] archive zip/7z leave out a source that is the output itself"
mkdir -p "$WORK/self"
echo a > "$WORK/self/a"; echo b > "$WORK/self/b"; echo c > "$WORK/self/c"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "\$env:PATH='$WORK/upd:' + \$env:PATH; Set-Location '$WORK/self'; archive all.7z a b; archive all.7z a c all.7z" >/dev/null 2>&1
assert_success "pwsh/archive 7z rerun naming the output exit code" "$?"
assert_eq "pwsh/archive 7z rerun naming the output" "a c " "$(tr '\n' ' ' < "$WORK/self/all.7z")"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/self'; archive all.zip a b; archive all.zip a c all.zip ./all.zip '$WORK/self/all.zip'" >/dev/null 2>&1
assert_success "pwsh/archive zip rerun naming the output exit code" "$?"
assert_eq "pwsh/archive zip rerun naming the output" "a c " "$(unzip -Z1 "$WORK/self/all.zip" 2>/dev/null | sort | tr '\n' ' ')"
cp "$WORK/self/all.zip" "$WORK/self.before"
actual=$(pwsh_outcome "Set-Location '$WORK/self'; archive all.zip ./all.zip")
assert_contains "pwsh/archive zip with only the output as a source exits 1" "status=1" "$actual"
assert_contains "pwsh/archive zip with only the output as a source says so" "no source besides the output" "$actual"
assert_eq "pwsh/archive zip with only the output keeps it" "$(sha256sum < "$WORK/self.before")" "$(sha256sum < "$WORK/self/all.zip")"
rm -rf "$WORK/upd" "$WORK/rel.7z" "$WORK/self" "$WORK/self.before"

# The zip stores each source under its own name (a folder as name/), where
# `zip -r` keeps the path as given. Two sources with one name from different
# folders made two entries of that name, and extracting kept only the last.
echo "[pwsh] archive zip refuses two sources that would be stored under one name"
setup_fixtures
mkdir -p "$WORK/alpha" "$WORK/beta" "$WORK/p1/src" "$WORK/p2/src"
echo alpha > "$WORK/alpha/config.txt"; echo beta > "$WORK/beta/config.txt"
echo one > "$WORK/p1/src/a.txt"; echo two > "$WORK/p2/src/a.txt"
echo PRECIOUS > "$WORK/both.zip"
actual=$(pwsh_outcome "archive both.zip alpha/config.txt beta/config.txt")
assert_contains "pwsh/archive zip same-name files exits 1" "status=1" "$actual"
assert_contains "pwsh/archive zip same-name files names both" "'alpha/config.txt' and 'beta/config.txt' would both be stored as 'config.txt'" "$actual"
assert_not_contains "pwsh/archive zip same-name files stops the run" "out=after" "$actual"
assert_eq "pwsh/archive zip same-name files keeps the existing output" "PRECIOUS" "$(cat "$WORK/both.zip")"
actual=$(pwsh_outcome "archive dirs.zip p1/src p2/src")
assert_contains "pwsh/archive zip same-name folders exits 1" "status=1" "$actual"
assert_contains "pwsh/archive zip same-name folders names both" "'p1/src' and 'p2/src' would both be stored as 'src'" "$actual"
assert_not_exists "pwsh/archive zip same-name folders wrote nothing" "$WORK/dirs.zip"
assert_eq "pwsh/archive zip same-name sources leave no temporary" "" "$(ls -A "$WORK" | grep '\.tmp\.' | tr -d '\n')"
# The same full path, however it is written, is one source and is stored
# once. (zip -r stores a path given twice in one spelling once, but refuses
# p1/src next to ./p1/src: "cannot repeat names in zip file".)
actual=$(pwsh_outcome "archive twice.zip p1/src ./p1/src alpha/config.txt")
assert_contains "pwsh/archive zip one source named twice exits 0" "status=0" "$actual"
assert_eq "pwsh/archive zip one source named twice is stored once" "config.txt src/ src/a.txt " "$(unzip -Z1 "$WORK/twice.zip" 2>/dev/null | sort | tr '\n' ' ')"
# Its absolute path is the same path. A route through a symlinked parent is
# another path, so another source, and its clashing name is refused.
ln -s p1 "$WORK/link"
actual=$(pwsh_outcome "archive abs.zip p1/src '$WORK/p1/src'")
assert_contains "pwsh/archive zip one source as a relative and an absolute path exits 0" "status=0" "$actual"
assert_eq "pwsh/archive zip one source as a relative and an absolute path is stored once" "src/ src/a.txt " "$(unzip -Z1 "$WORK/abs.zip" 2>/dev/null | sort | tr '\n' ' ')"
actual=$(pwsh_outcome "archive route.zip p1/src link/src")
assert_contains "pwsh/archive zip one folder through a symlinked parent exits 1" "status=1" "$actual"
assert_contains "pwsh/archive zip one folder through a symlinked parent is a second source" "'p1/src' and 'link/src' would both be stored as 'src'" "$actual"
rm -rf "$WORK/alpha" "$WORK/beta" "$WORK/p1" "$WORK/p2" "$WORK/link" "$WORK/both.zip" "$WORK/twice.zip" "$WORK/abs.zip"

# Windows compares names without regard to case, and its case-sensitive
# folders (WSL makes them) can still hold config.txt and CONFIG.TXT. The same
# rule also picked the sources that count as one, so those two were one
# source, and one of the files was left out without a word. Only the same
# path is one source now, and every entry name is checked, not only the
# sources' own. Linux's file system stands in for such a folder, and
# $env:OS = 'Windows_NT' selects Windows' rule, as the test of the Windows
# branch further down does.
echo "[pwsh] archive zip compares the names by the platform's rule, and only the same path is one source"
mkdir -p "$WORK/cs"
echo lower > "$WORK/cs/config.txt"; echo upper > "$WORK/cs/CONFIG.TXT"
actual=$(pwsh_outcome "\$env:OS = 'Windows_NT'; archive cs1.zip cs/config.txt cs/CONFIG.TXT")
assert_contains "pwsh/archive zip on Windows refuses two sources whose names differ only in case" "status=1" "$actual"
assert_contains "pwsh/archive zip on Windows names both of those sources" "'cs/config.txt' and 'cs/CONFIG.TXT' would both be stored as 'CONFIG.TXT'" "$actual"
assert_not_exists "pwsh/archive zip on Windows wrote nothing for those sources" "$WORK/cs1.zip"
actual=$(pwsh_outcome "\$env:OS = 'Windows_NT'; archive cs2.zip cs")
assert_contains "pwsh/archive zip on Windows refuses entries whose names differ only in case" "status=1" "$actual"
assert_contains "pwsh/archive zip on Windows names the first of those entries" "'$WORK/cs/config.txt'" "$actual"
assert_contains "pwsh/archive zip on Windows names the second of those entries" "'$WORK/cs/CONFIG.TXT'" "$actual"
assert_contains "pwsh/archive zip on Windows says which name they share" "would both be stored as 'cs/" "$actual"
assert_not_exists "pwsh/archive zip on Windows wrote nothing for those entries" "$WORK/cs2.zip"
actual=$(pwsh_outcome "archive cs3.zip cs/config.txt cs/CONFIG.TXT cs")
assert_contains "pwsh/archive zip on Linux keeps names that differ only in case" "status=0" "$actual"
assert_eq "pwsh/archive zip on Linux stores both of them" "CONFIG.TXT config.txt cs/ cs/CONFIG.TXT cs/config.txt " "$(unzip -Z1 "$WORK/cs3.zip" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "(_ArNameComparer \$true).Equals('config.txt', 'CONFIG.TXT'); (_ArNameComparer \$false).Equals('config.txt', 'CONFIG.TXT'); (_ArNameComparer \$false).Equals('config.txt', 'config.txt')" 2>&1 | tr -d '\r' | tr '\n' ' ')
assert_eq "pwsh/archive's name rule ignores case on Windows only" "True False True " "$actual"
rm -rf "$WORK/cs" "$WORK"/cs?.zip

# Windows takes BACKUP.ZIP for backup.zip in an ordinary folder, but a
# case-sensitive one holds the two as files of their own, and archive took
# such a source for the output: the zip and tar formats left it out without a
# word, as the zip did a file of that name inside a source folder, and a
# single file was refused as its own output. The folder is asked now
# (_DenOneEntry), and one that cannot be listed (root lists any) refuses the
# source, naming both. Linux's file system stands in for a case-sensitive
# folder, with Windows' rule selected as above.
echo "[pwsh] archive on Windows takes a name that differs from the output only in case for the output only when it is"
mkdir -p "$WORK/cs/src"
echo x > "$WORK/cs/src/x"
for _n in BACKUP.ZIP BACKUP.TGZ DATA.GZ; do echo upper > "$WORK/cs/$_n"; done
for _n in backup.zip backup.tgz data.gz; do echo old > "$WORK/cs/$_n"; done
actual=$(pwsh_outcome "\$env:OS = 'Windows_NT'; Set-Location '$WORK/cs'; archive backup.zip BACKUP.ZIP src")
assert_contains "pwsh/archive zip on Windows with a source that differs from the output only in case exits 0" "status=0" "$actual"
assert_eq "pwsh/archive zip on Windows keeps a source that differs from the output only in case" "BACKUP.ZIP src/ src/x " "$(unzip -Z1 "$WORK/cs/backup.zip" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')"
actual=$(pwsh_outcome "\$env:OS = 'Windows_NT'; Set-Location '$WORK/cs'; archive backup.tgz BACKUP.TGZ src")
assert_contains "pwsh/archive tgz on Windows with a source that differs from the output only in case exits 0" "status=0" "$actual"
assert_eq "pwsh/archive tgz on Windows keeps a source that differs from the output only in case" "BACKUP.TGZ src/ src/x " "$(tar tzf "$WORK/cs/backup.tgz" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')"
actual=$(pwsh_outcome "\$env:OS = 'Windows_NT'; Set-Location '$WORK/cs'; archive data.gz DATA.GZ")
assert_contains "pwsh/archive gz on Windows from a file that differs from the output only in case exits 0" "status=0" "$actual"
assert_eq "pwsh/archive gz on Windows compresses that file" "upper" "$(gzip -dc "$WORK/cs/data.gz" 2>/dev/null)"
# In a zip of the folder that holds the output, only the output is left out.
# (The other pairs would be refused as one name in the zip: see above.)
rm -f "$WORK/cs/BACKUP.TGZ" "$WORK/cs/backup.tgz" "$WORK/cs/DATA.GZ" "$WORK/cs/data.gz"
actual=$(pwsh_outcome "\$env:OS = 'Windows_NT'; Set-Location '$WORK/cs'; archive backup.zip .")
assert_contains "pwsh/archive zip on Windows of the folder holding the output exits 0" "status=0" "$actual"
assert_eq "pwsh/archive zip on Windows leaves only the output itself out of that folder" "cs/ cs/BACKUP.ZIP cs/src/ cs/src/x " "$(unzip -Z1 "$WORK/cs/backup.zip" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')"
if [ "$(id -u)" -eq 0 ]; then
    echo "  SKIP: root can list any folder"
else
    echo PRECIOUS > "$WORK/cs/backup.zip"
    chmod 311 "$WORK/cs"
    actual=$(pwsh_outcome "\$env:OS = 'Windows_NT'; Set-Location '$WORK/cs'; archive backup.zip BACKUP.ZIP src")
    chmod 755 "$WORK/cs"
    assert_contains "pwsh/archive zip on Windows that cannot list the folder fails" "status=1" "$actual"
    assert_contains "pwsh/archive zip on Windows that cannot list the folder names both" "cannot tell whether '$WORK/cs/BACKUP.ZIP' and '$WORK/cs/backup.zip' are one file" "$actual"
    assert_eq "pwsh/archive zip on Windows that cannot list the folder keeps the old archive" "PRECIOUS" "$(cat "$WORK/cs/backup.zip" 2>/dev/null)"
fi
rm -rf "$WORK/cs"

# Elsewhere only Windows' folders were asked: on a case-insensitive volume
# (macOS's default), `archive src/backup.zip src` with src/BACKUP.ZIP there
# stored the old archive inside the new one. A case-sensitive folder (Linux's)
# still holds the two as files of their own. The case-insensitive part needs
# such a folder: $WORK when it is one, or DEN_TEST_NOCASE_DIR.
echo "[pwsh] archive on Linux and macOS takes a name that differs from the output only in case for the output only when it is"
mkdir -p "$WORK/cs/src"
echo x > "$WORK/cs/src/x"
echo upper > "$WORK/cs/src/BACKUP.ZIP"
echo old > "$WORK/cs/src/backup.zip"
actual=$(pwsh_outcome "Set-Location '$WORK/cs'; archive src/backup.zip src")
assert_contains "pwsh/archive zip in a case-sensitive folder with a twin of the output exits 0" "status=0" "$actual"
assert_eq "pwsh/archive zip in a case-sensitive folder keeps the output's twin and leaves the output out" "src/ src/BACKUP.ZIP src/x " "$(unzip -Z1 "$WORK/cs/src/backup.zip" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')"
rm -rf "$WORK/cs"
_nc=$(mktemp -d "${DEN_TEST_NOCASE_DIR:-$WORK}/nocase.XXXXXX")
: > "$_nc/CaseProbe"
if [ -e "$_nc/caseprobe" ]; then
    mkdir -p "$_nc/src"
    echo x > "$_nc/src/x"
    echo old > "$_nc/src/BACKUP.ZIP"
    actual=$(pwsh_outcome "Set-Location '$_nc'; archive src/backup.zip src")
    assert_contains "pwsh/archive zip in a case-insensitive folder over the output spelled otherwise exits 0" "status=0" "$actual"
    assert_eq "pwsh/archive zip in a case-insensitive folder leaves the output spelled otherwise out" "src/ src/x " "$(unzip -Z1 "$_nc/src/backup.zip" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')"
else
    echo "  SKIP: no case-insensitive folder (DEN_TEST_NOCASE_DIR names one)"
fi
rm -rf "$_nc"

# The tar formats' staging folder was made with the umask's mode (0777 under
# umask 000), so another user who can write to the output's folder could
# plant a symlink where tar writes the new archive, or delete the previous one
# waiting there. A tar stub notes the mode of the folder it is told to write
# into. A folder that is not a plain one of this user's (a mkdir stub leaves a
# symlink to another folder at the name) is refused before anything goes in.
echo "[pwsh] archive makes its staging folder private, whatever the umask"
rm -rf "$WORK/pv"
mkdir -p "$WORK/pv/bin" "$WORK/pv/src" "$WORK/pv/elsewhere"
echo x > "$WORK/pv/src/x"
printf '#!/bin/sh\nprev=\nfor a; do [ "$prev" = -f ] && stat -c %%a "$(dirname "$a")" > "%s/mode"; prev=$a; done\nexec %s "$@"\n' "$WORK/pv" "$(command -v tar)" > "$WORK/pv/bin/tar"
chmod +x "$WORK/pv/bin/tar"
actual=$(umask 000; pwsh_outcome "\$env:PATH = '$WORK/pv/bin:' + \$env:PATH; Set-Location '$WORK/pv'; archive out.tgz src")
assert_contains "pwsh/archive tgz under umask 000 exits 0" "status=0" "$actual"
assert_eq "pwsh/archive tgz under umask 000 stages in a 0700 folder" "700" "$(cat "$WORK/pv/mode" 2>/dev/null)"
echo PRECIOUS > "$WORK/pv/keep.tgz"
printf '#!/bin/sh\nln -s "%s/elsewhere" "$4"\n' "$WORK/pv" > "$WORK/pv/bin/mkdir"
chmod +x "$WORK/pv/bin/mkdir"
actual=$(pwsh_outcome "\$env:PATH = '$WORK/pv/bin:' + \$env:PATH; Set-Location '$WORK/pv'; archive keep.tgz src")
assert_contains "pwsh/archive tgz with a staging folder that is not its own fails" "status=1" "$actual"
assert_contains "pwsh/archive tgz with a staging folder that is not its own says why" "not a plain directory owned by this user" "$actual"
assert_eq "pwsh/archive tgz with a staging folder that is not its own keeps the old archive" "PRECIOUS" "$(cat "$WORK/pv/keep.tgz" 2>/dev/null)"
assert_eq "pwsh/archive tgz put nothing in the folder that symlink leads to" "" "$(ls -A "$WORK/pv/elsewhere")"
rm -rf "$WORK/pv"

# Below a folder, only the platform's separators become '/'. On Linux a '\'
# is part of a name, and turning it into '/' as well stored a file 'a\b.txt'
# and a file 'b.txt' in a folder 'a' under one entry name, of which
# extracting kept one.
echo "[pwsh] archive zip keeps a backslash in a Linux file name"
mkdir -p "$WORK/bs/a"
echo literal > "$WORK/bs/a\\b.txt"; echo nested > "$WORK/bs/a/b.txt"
actual=$(pwsh_outcome "archive bs.zip bs")
assert_contains "pwsh/archive zip with a backslash in a name exits 0" "status=0" "$actual"
assert_eq "pwsh/archive zip stores a backslash in a name as it is" 'bs/ bs/a/ bs/a/b.txt bs/a\b.txt ' "$(unzip -Z1 "$WORK/bs.zip" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')"
mkdir -p "$WORK/bs.out"
(cd "$WORK/bs.out" && unzip -q ../bs.zip)
assert_eq "pwsh/archive zip with a backslash in a name extracts that file" "literal" "$(cat "$WORK/bs.out/bs/a\\b.txt" 2>/dev/null)"
assert_eq "pwsh/archive zip with a backslash in a name extracts the other file" "nested" "$(cat "$WORK/bs.out/bs/a/b.txt" 2>/dev/null)"
rm -rf "$WORK/bs" "$WORK/bs.zip" "$WORK/bs.out"

# extract ran `& 7z` / `& unrar` by bare name: a missing tool raised only a
# non-terminating CommandNotFound, $LASTEXITCODE stayed 0, and the archive
# did not count as failed.
echo "[pwsh] extract counts a missing 7z or unrar as a failed archive"
: > "$WORK/x.7z"; : > "$WORK/y.rar"
actual=$(pwsh_outcome "\$env:PATH='$WORK/nobin'; extract x.7z y.rar")
assert_contains "pwsh/extract without 7z/unrar exits 1" "status=1" "$actual"
assert_contains "pwsh/extract without 7z/unrar counts both" "2 of 2 archives failed" "$actual"
assert_contains "pwsh/extract names the missing 7z" "7z is not installed" "$actual"
assert_contains "pwsh/extract names the missing unrar" "unrar is not installed" "$actual"
rm -f "$WORK/x.7z" "$WORK/y.rar"

# tar was run by bare name in both: with no tar on PATH the CommandNotFound
# was non-terminating, $LASTEXITCODE stayed 0, and extract and archive
# reported success, so `archive out.tgz src && Remove-Item -Recurse src`
# deleted the sources with no archive written. In a try/catch the
# CommandNotFound also ended extract's loop, so later archives went unseen.
echo "[pwsh] extract and archive count a missing tar as a failure"
setup_fixtures
mkdir -p "$WORK/notar" "$WORK/out"
(cd "$WORK" && tar cf a.tar src && tar czf a.tgz src && tar --zstd -cf a.tzst src)
actual=$(pwsh_outcome "\$env:PATH='$WORK/notar'; Set-Location out; extract ../a.tar ../a.tgz ../a.tzst")
assert_contains "pwsh/extract without tar exits 1" "status=1" "$actual"
assert_contains "pwsh/extract without tar counts every tar archive" "3 of 3 archives failed" "$actual"
assert_contains "pwsh/extract names the missing tar" "tar is not installed" "$actual"
actual=$(pwsh_outcome "\$env:PATH='$WORK/notar'; Set-Location out; extract ../a.tgz 2>\$null && Remove-Item ../a.tgz")
assert_contains "pwsh/extract without tar stops a && chain" "status=1" "$actual"
assert_exists "pwsh/extract without tar keeps the archive a && chain would remove" "$WORK/a.tgz"
actual=$(pwsh_outcome "\$env:PATH='$WORK/notar'; Set-Location out; try { extract ../a.tar ../missing.zip } catch { 'caught: ' + \$_ }")
assert_contains "pwsh/extract without tar still reaches the next archive" "'../missing.zip' is not a file" "$actual"
assert_contains "pwsh/extract without tar counts the next archive" "caught: 2 of 2 archives failed" "$actual"
assert_eq "pwsh/extract without tar wrote nothing" "" "$(ls -A "$WORK/out")"
for _out in out.tar out.tgz out.tar.bz2 out.txz out.tar.zst; do
    actual=$(pwsh_outcome "\$env:PATH='$WORK/notar'; archive $_out src 2>\$null && Remove-Item -Recurse src")
    assert_contains "pwsh/archive $_out without tar exits 1" "status=1" "$actual"
    assert_exists "pwsh/archive $_out without tar keeps the sources a && chain would remove" "$WORK/src/file1.txt"
    assert_not_exists "pwsh/archive $_out without tar wrote nothing" "$WORK/$_out"
done
actual=$(pwsh_outcome "\$env:PATH='$WORK/notar'; archive out.tgz src")
assert_contains "pwsh/archive names the missing tar" "tar is not installed" "$actual"
rm -rf "$WORK/notar" "$WORK/out" "$WORK"/a.t*

# --- xt / pk: short names for extract / archive ---
# Aliases, so the call IS extract / archive: named parameters, $?, the
# terminating summary and the "extract:" / "archive:" prefix all come from the
# long function. Each case still runs through both names and is compared.
echo "[pwsh] xt / pk are aliases of extract / archive"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "(Get-Alias xt).Definition; (Get-Alias pk).Definition" 2>/dev/null | tr -d '\r')
assert_eq "pwsh/xt pk resolve to the long names" "extract
archive" "$actual"

echo "[pwsh] pk / xt round trip"
setup_fixtures
mkdir -p "$WORK/sp ace" && echo spaced > "$WORK/sp ace/file4.txt"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK'; pk 'short.tar.gz' src 'sp ace'" >/dev/null 2>&1
assert_success "pwsh/pk exit code" "$?"
mkdir -p "$WORK/short"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/short'; xt '$WORK/short.tar.gz'; \"ok=\$?\"" 2>/dev/null | tr -d '\r')
assert_eq "pwsh/xt sets \$? like extract" "ok=True" "$actual"
assert_exists "pwsh/xt extracted the first source" "$WORK/short/src/file1.txt"
assert_exists "pwsh/xt extracted the source with a space" "$WORK/short/sp ace/file4.txt"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK'; pk -Output 'named.zip' -Sources src" >/dev/null 2>&1
assert_success "pwsh/pk named parameters exit code" "$?"
assert_exists "pwsh/pk named parameters" "$WORK/named.zip"

echo "[pwsh] xt / pk fail exactly as extract / archive do"
assert_pwsh_same_as_long "xt with a missing archive" "xt 'missing.tar.gz'" "extract 'missing.tar.gz'"
assert_pwsh_same_as_long "xt without arguments" "xt" "extract"
assert_pwsh_same_as_long "pk without arguments" "pk" "archive"
assert_pwsh_same_as_long "pk with an unsupported format" "pk 'x.rar' src" "archive 'x.rar' src"
actual=$(pwsh_outcome "xt 'missing.tar.gz'")
assert_contains "pwsh/xt with a missing archive exits 1" "status=1" "$actual"
assert_contains "pwsh/xt with a missing archive has one prefix" "extract: 1 of 1 archives failed" "$actual"
assert_not_contains "pwsh/xt with a missing archive stops the run" "out=after" "$actual"
short=$(pwsh_outcome "try { xt 'missing.tar.gz' 2>\$null } catch { 'caught: ' + \$_.Exception.Message }")
long=$(pwsh_outcome "try { extract 'missing.tar.gz' 2>\$null } catch { 'caught: ' + \$_.Exception.Message }")
assert_contains "pwsh/xt terminating error can be caught" "caught: 1 of 1 archives failed" "$short"
assert_eq "pwsh/xt caught error matches the long name" "$long" "$short"
rm -rf "$WORK/short" "$WORK/short.tar.gz" "$WORK/sp ace" "$WORK/named.zip"

# --- archive: a source named like an option must never be parsed as one ---
echo "[pwsh] archive neutralizes an option-shaped source name (tar.gz)"
setup_crafted
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/crafted'; archive '$WORK/out.tar.gz' '$CRAFTED_TRIGGER' '$CRAFTED_SRC' bait.txt" >/dev/null 2>&1
assert_success "pwsh/archive crafted tar.gz exit code" "$?"
assert_not_exists "pwsh/archive crafted tar.gz ran no command" "$WORK/crafted/pwned"
actual=$(tar tzf "$WORK/out.tar.gz" 2>/dev/null)
assert_contains "pwsh/archive crafted tar.gz stored the file" "$CRAFTED_SRC" "$actual"

# The output name is a path too. The POSIX twin has always normalised a
# dash-leading $out with './'; pwsh did it only for extract's $Path. Two
# branches actually broke without that: 7z reads '-x.7z' as its own exclude
# switch, and zstd's -o refuses a value starting with '-'. tar (where the name
# is -f's operand) and the redirected forms were already fine, but every shape
# is checked here so a later branch cannot regress quietly.
echo "[pwsh] archive neutralizes a dash-leading output name"
setup_fixtures
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK'; archive '-x.tar.gz' 'src'" 2>/dev/null
assert_success "pwsh/archive dash-leading tar.gz exit code" "$?"
assert_exists "pwsh/archive dash-leading tar.gz" "$WORK/-x.tar.gz"
actual=$(tar tzf "$WORK/-x.tar.gz" 2>/dev/null)
assert_contains "pwsh/archive dash-leading tar.gz stored the source" "src/file1.txt" "$actual"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/src'; archive '-y.zst' 'file1.txt'" 2>/dev/null
assert_success "pwsh/archive dash-leading single-file .zst exit code" "$?"
assert_exists "pwsh/archive dash-leading single-file .zst" "$WORK/src/-y.zst"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/src'; archive '-y.gz' 'file1.txt'" 2>/dev/null
assert_success "pwsh/archive dash-leading single-file .gz exit code" "$?"
assert_exists "pwsh/archive dash-leading single-file .gz" "$WORK/src/-y.gz"
# 7z is the branch that misreads the name outright ('-x' is its exclude
# switch), and it has no '--' to fall back on, so what it was handed is read
# off the stub's argv rather than off a result.
setup_archiver_stubs
: > "$WORK/stubsrc/plain.txt"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "\$env:PATH='$WORK/stubbin:' + \$env:PATH; Set-Location '$WORK/stubsrc'; archive '-x.7z' 'plain.txt'" >/dev/null 2>&1
actual=$(tr '\n' ' ' < "$STUB_ARGV" 2>/dev/null)
# The second switch excludes an existing output set aside (see the .7z
# branch); the output name itself must still not start with '-'.
assert_match "pwsh/archive dash-leading 7z output argv" "^a \\./-x\\.7z -xr!-x\\.7z\\.previous\\.[a-z0-9]{8}\\.[a-z0-9]{3} plain\\.txt $" "$actual"
assert_exists "pwsh/archive dash-leading 7z published the archive" "$WORK/stubsrc/-x.7z"

# Compress-Archive -Path reads [ ] * ? as wildcards, so the zip branch has to
# name the source literally or it archives the file the pattern happens to hit.
echo "[pwsh] archive zip takes the source name literally"
setup_wildcard
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/wild'; archive '$WORK/wild.zip' 'f[1].txt'" >/dev/null 2>&1
assert_success "pwsh/archive zip literal name exit code" "$?"
rm -rf "$WORK/wildout" && mkdir -p "$WORK/wildout"
(cd "$WORK/wildout" && unzip -q "$WORK/wild.zip") >/dev/null 2>&1
assert_exists "pwsh/archive zip stored the literal file" "$WORK/wildout/f[1].txt"
assert_not_exists "pwsh/archive zip did not store the decoy" "$WORK/wildout/f1.txt"

echo "[pwsh] digest hashes the literal file, not a wildcard match"
setup_wildcard
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "digest sha256 '$WORK/wild/f[1].txt'" 2>/dev/null | tr -d '\r')
assert_eq "pwsh/digest literal name" "${SHA256_REAL^^}" "$actual"
assert_not_contains "pwsh/digest did not hash the decoy" "${SHA256_DECOY^^}" "$actual"

echo "[pwsh] archive 7z gets neither a switch nor a listfile"
setup_archiver_stubs
run_pwsh "$FUNCTIONS_PS1_COMBINED" "\$env:PATH='$WORK/stubbin:' + \$env:PATH; Set-Location '$WORK/stubsrc'; archive '$WORK/out.7z' '-x' '@list'" >/dev/null 2>&1
assert_exists "pwsh/archive 7z reached the stub" "$STUB_ARGV"
actual=$(tr '\n' ' ' < "$STUB_ARGV" 2>/dev/null)
assert_match "pwsh/archive 7z argv" "^a $WORK/out\\.7z -xr!out\\.7z\\.previous\\.[a-z0-9]{8}\\.[a-z0-9]{3} \\./-x \\./@list $" "$actual"
assert_exists "pwsh/archive 7z published the archive" "$WORK/out.7z"
assert_not_contains "pwsh/archive 7z got no -- marker" "--" "$actual"

echo "[pwsh] extract 7z gets neither a switch nor a listfile"
setup_archiver_stubs
run_pwsh "$FUNCTIONS_PS1_COMBINED" "\$env:PATH='$WORK/stubbin:' + \$env:PATH; Set-Location '$WORK/stubsrc'; extract '-x.7z'" >/dev/null 2>&1
actual=$(tr '\n' ' ' < "$STUB_ARGV" 2>/dev/null)
assert_eq "pwsh/extract 7z switch-shaped name" "x ./-x.7z " "$actual"
assert_not_contains "pwsh/extract 7z switch-shaped got no -- marker" "--" "$actual"
rm -f "$STUB_ARGV"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "\$env:PATH='$WORK/stubbin:' + \$env:PATH; Set-Location '$WORK/stubsrc'; extract '@a.7z'" >/dev/null 2>&1
actual=$(tr '\n' ' ' < "$STUB_ARGV" 2>/dev/null)
assert_eq "pwsh/extract 7z listfile-shaped name" "x ./@a.7z " "$actual"
assert_not_contains "pwsh/extract 7z listfile-shaped got no -- marker" "--" "$actual"

# The POSIX twin neutralises a leading dash once, before dispatching, so every
# branch's tool gets a path. pwsh only did it inside the 7z branch, leaving
# tar/gzip/unrar to read the archive name as a switch.
echo "[pwsh] extract neutralizes a leading dash for every branch"
setup_archiver_stubs
run_pwsh "$FUNCTIONS_PS1_COMBINED" "\$env:PATH='$WORK/stubbin:' + \$env:PATH; Set-Location '$WORK/stubsrc'; extract '-x.tar.gz'" >/dev/null 2>&1
actual=$(tr '\n' ' ' < "$STUB_ARGV" 2>/dev/null)
assert_eq "pwsh/extract tar branch gets a path" "xzf ./-x.tar.gz " "$actual"
rm -f "$STUB_ARGV"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "\$env:PATH='$WORK/stubbin:' + \$env:PATH; Set-Location '$WORK/stubsrc'; extract '-x.gz'" >/dev/null 2>&1
actual=$(tr '\n' ' ' < "$STUB_ARGV" 2>/dev/null)
assert_eq "pwsh/extract gzip branch gets a path" "-d ./-x.gz " "$actual"
rm -f "$STUB_ARGV"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "\$env:PATH='$WORK/stubbin:' + \$env:PATH; Set-Location '$WORK/stubsrc'; extract '-x.rar'" >/dev/null 2>&1
actual=$(tr '\n' ' ' < "$STUB_ARGV" 2>/dev/null)
assert_eq "pwsh/extract unrar branch gets a path" "x ./-x.rar " "$actual"

echo "[pwsh] digest several files"
setup_fixtures
printf 'one' > "$WORK/d1.txt"; printf 'two' > "$WORK/d2.txt"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "digest sha256 '$WORK/d1.txt' '$WORK/d2.txt'")
assert_success "pwsh/digest multi exit code" "$?"
assert_eq "pwsh/digest multi prints one line per file" "2" "$(printf '%s\n' "$actual" | wc -l | tr -d ' ')"
assert_contains "pwsh/digest multi names the file" "d2.txt" "$actual"
err=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "digest sha256 '$WORK/d1.txt' '$WORK/missing.txt'" 2>&1 >/dev/null)
assert_contains "pwsh/digest multi reports the missing file" "1 of 2 files failed" "$err"
rm -rf "$WORK/d1.txt" "$WORK/d2.txt"

# A refusal has to reach the PROCESS status: `pwsh -Command 'digest sha256
# missing.txt'` exited 0 while the per-file error and the summary were both
# plain (non-terminating) Write-Errors, and automation reads that as success.
# The same messages must carry exactly ONE "digest:" prefix -- PowerShell
# attributes an error to the function that raised it, so a hand-written prefix
# doubles it (the rule this file enforces for mkcd/again/back below).
echo "[pwsh] digest refusals exit 1 with a single prefix"
setup_fixtures
printf 'one' > "$WORK/d1.txt"
mkdir -p "$WORK/adir"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "digest sha256 '$WORK/missing.txt'" >/dev/null 2>&1
assert_eq "pwsh/digest missing file exits 1" "1" "$?"
err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_COMBINED" "digest sha256 '$WORK/missing.txt'")
assert_contains "pwsh/digest missing file is refused" "is not a file" "$err"
assert_not_contains "pwsh/digest missing file no double prefix" "digest: digest:" "$err"

run_pwsh "$FUNCTIONS_PS1_COMBINED" "digest sha256 '$WORK/adir'" >/dev/null 2>&1
assert_eq "pwsh/digest directory exits 1" "1" "$?"
err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_COMBINED" "digest sha256 '$WORK/adir'")
assert_contains "pwsh/digest directory is refused" "is not a file" "$err"
assert_not_contains "pwsh/digest directory no double prefix" "digest: digest:" "$err"

# Mixed list: only the SUMMARY terminates, so the good file is still hashed
# and printed before the run fails.
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "digest sha256 '$WORK/d1.txt' '$WORK/missing.txt'" 2>/dev/null | tr -d '\r')
assert_contains "pwsh/digest mixed list still prints the good hash" "$SHA256_ONE" "$actual"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "digest sha256 '$WORK/d1.txt' '$WORK/missing.txt'" >/dev/null 2>&1
assert_eq "pwsh/digest mixed list exits 1" "1" "$?"
err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_COMBINED" "digest sha256 '$WORK/d1.txt' '$WORK/missing.txt'")
assert_contains "pwsh/digest mixed list summarises the failure" "1 of 2 files failed" "$err"
assert_not_contains "pwsh/digest mixed list no double prefix" "digest: digest:" "$err"
rm -rf "$WORK/d1.txt" "$WORK/adir"

# A file that exists can still be unreadable, and Get-FileHash reports that
# non-terminatingly: digest used to print an empty line for it and exit 0.
# root ignores the mode bits, so there it is skipped.
echo "[pwsh] digest reports an unreadable file"
: > "$WORK/noread.txt"
if [ "$(id -u)" -ne 0 ] && chmod 000 "$WORK/noread.txt" 2>/dev/null && [ ! -r "$WORK/noread.txt" ]; then
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "digest sha256 '$WORK/noread.txt'" >/dev/null 2>&1
    assert_eq "pwsh/digest unreadable file exits 1" "1" "$?"
    err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_COMBINED" "digest sha256 '$WORK/noread.txt'")
    assert_not_contains "pwsh/digest unreadable file no double prefix" "digest: digest:" "$err"
    chmod 600 "$WORK/noread.txt"
else
    echo "  SKIP: pwsh/digest unreadable file (running as root)"
fi
rm -f "$WORK/noread.txt"

# dg on pwsh: the forms dg_posix_cases covers for bash/zsh. Hash mode keeps
# Get-FileHash's uppercase (as digest always printed); the other forms print
# lowercase. Every failure is a terminating error, so each exits 1: pwsh has
# no exit 2. PowerShell on Linux reads a backslash as a path separator, so
# the pwsh sums files leave out the backslash name.
setup_dg
d="$WORK/dg"
grep -v 'slash' "$d/SHA256SUMS" > "$d/PWSUMS"
sed 's/$/\r/' "$d/PWSUMS" > "$d/PWCRLF"
SHA256_Z=$(sha256sum "$d/256" | cut -d' ' -f1)
SHA256_TWO=$(sha256sum "$d/c.txt" | cut -d' ' -f1)

echo "[pwsh] dg default and numeric algorithms"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg h.txt; dg 5 h.txt; dg 256 h.txt; dg 512 h.txt; digest MD5 h.txt" 2>/dev/null | tr -d '\r')
assert_eq "pwsh/dg default and numeric algos" "${EXPECTED_SHA256^^}
${EXPECTED_MD5^^}
${EXPECTED_SHA256^^}
${EXPECTED_SHA512^^}
${EXPECTED_MD5^^}" "$actual"

# The binder removes a bare --, so the function only ever sees a quoted one.
echo "[pwsh] dg '--' ends algo parsing"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg '--' 256; dg 5 '--' h.txt" 2>/dev/null | tr -d '\r')
assert_eq "pwsh/dg '--' 256 hashes the file named 256" "${SHA256_Z^^}
${EXPECTED_MD5^^}" "$actual"
# Any other unquoted dash word is bound as a parameter too; quoted, a dash
# name is an operand (COMMANDS.md tells pwsh users to quote one).
cp "$d/h.txt" "$d/-q.txt"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg 5 '-q.txt'" 2>/dev/null | tr -d '\r')
assert_eq "pwsh/dg takes a quoted dash name as a file" "${EXPECTED_MD5^^}" "$actual"
rm -f "$d/-q.txt"

echo "[pwsh] dg help and usage"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "dg -h" 2>/dev/null | tr -d '\r')
assert_contains "pwsh/dg -h lists the compare form" "dg [algo] <file> <hash>" "$actual"
assert_contains "pwsh/dg -h lists -e" "dg -e [algo] <a> <b>" "$actual"
assert_contains "pwsh/dg -h lists -c" "dg -c <sumsfile...>" "$actual"
err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_COMBINED" "dg")
assert_contains "pwsh/dg without operands prints usage" "usage: dg" "$err"
assert_not_contains "pwsh/dg usage no double prefix" "dg: dg:" "$err"

echo "[pwsh] dg <file> <hash> compares"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg h.txt $EXPECTED_SHA256" 2>/dev/null | tr -d '\r')
assert_success "pwsh/dg compare OK exit code" "$?"
assert_eq "pwsh/dg compare OK line" "OK  h.txt" "$actual"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg h.txt '  SHA256:${EXPECTED_SHA256^^} '; dg h.txt $EXPECTED_MD5; digest sha512 h.txt $EXPECTED_SHA512" 2>/dev/null | tr -d '\r')
assert_eq "pwsh/dg compare normalizes, infers and checks an explicit algo" "OK  h.txt
OK  h.txt
OK  h.txt" "$actual"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg h.txt 'SHA256:  $EXPECTED_SHA256'" 2>/dev/null | tr -d '\r')
assert_eq "pwsh/dg compare drops blanks after the prefix" "OK  h.txt" "$actual"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg h.txt $ZERO64" 2>/dev/null | tr -d '\r')
assert_eq "pwsh/dg compare MISMATCH exits 1" "1" "$?"
assert_eq "pwsh/dg compare MISMATCH lines" "MISMATCH  h.txt
  expected $ZERO64
  actual   $EXPECTED_SHA256" "$actual"
err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg 5 h.txt $EXPECTED_SHA256")
assert_contains "pwsh/dg compare refuses an algo the length contradicts" "64 hex digits (sha256), not md5" "$err"
assert_not_contains "pwsh/dg compare refusal no double prefix" "dg: dg:" "$err"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg h.txt md5:$EXPECTED_SHA256" >/dev/null 2>&1
assert_eq "pwsh/dg compare prefix mismatch exits 1" "1" "$?"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg missing.txt $EXPECTED_SHA256" >/dev/null 2>&1
assert_eq "pwsh/dg compare missing file exits 1" "1" "$?"

echo "[pwsh] dg -e compares two files"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg -e a.txt b.txt" 2>/dev/null | tr -d '\r')
assert_success "pwsh/dg -e SAME exit code" "$?"
assert_eq "pwsh/dg -e SAME line" "SAME  a.txt  b.txt" "$actual"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg -Equal a.txt c.txt" 2>/dev/null | tr -d '\r')
assert_eq "pwsh/dg -e DIFFERENT exits 1" "1" "$?"
assert_eq "pwsh/dg -e DIFFERENT lines" "DIFFERENT  a.txt  c.txt
  $SHA256_ONE_LC  a.txt
  $SHA256_TWO  c.txt" "$actual"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; digest -e 5 a.txt c.txt" 2>/dev/null | tr -d '\r')
assert_contains "pwsh/dg -e takes an algo" "  $MD5_ONE  a.txt" "$actual"
# A switch binds wherever it stands (COMMANDS.md says so); bash/zsh take it
# only up front.
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg 5 a.txt -e b.txt" 2>/dev/null | tr -d '\r')
assert_eq "pwsh/dg -e works after the algo and a file" "SAME  a.txt  b.txt" "$actual"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg -e a.txt" >/dev/null 2>&1
assert_eq "pwsh/dg -e with one file exits 1" "1" "$?"
err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg -e -c a.txt b.txt")
assert_contains "pwsh/dg -e and -c together are refused" "cannot be combined" "$err"

echo "[pwsh] dg -c verifies checksum files"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg -c PWSUMS" 2>/dev/null | tr -d '\r')
assert_success "pwsh/dg -c GNU file exit code" "$?"
assert_eq "pwsh/dg -c GNU lines" "h.txt: OK
sp ace.txt: OK
a.txt: OK" "$actual"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; digest -Check MIXED PWCRLF" 2>/dev/null | tr -d '\r')
assert_success "pwsh/dg -c BSD, mixed and CRLF files exit code" "$?"
assert_eq "pwsh/dg -c BSD, mixed and CRLF files all OK" "6" "$(printf '%s\n' "$actual" | grep -c ': OK$')"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg -c NEWLINE; (_DgSumsLine '\\$ZERO64  a\\\\b').Name" 2>/dev/null | tr -d '\r')
assert_eq "pwsh/dg -c undoes GNU's escapes" "new
line.txt: OK
a\\b" "$actual"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg -c BAD" 2>/dev/null | tr -d '\r')
assert_eq "pwsh/dg -c failures exit 1" "1" "$?"
assert_eq "pwsh/dg -c MISSING, FAILED and OK lines" "gone.txt: MISSING
c.txt: FAILED
a.txt: OK" "$actual"
err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg -c BAD")
assert_contains "pwsh/dg -c warns about malformed lines" "'BAD': 2 malformed line(s) ignored" "$err"
assert_contains "pwsh/dg -c summary" "1 FAILED, 1 MISSING of 3 checked" "$err"
assert_not_contains "pwsh/dg -c summary no double prefix" "dg: dg:" "$err"
err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg -c EMPTY")
assert_contains "pwsh/dg -c with no entries says so" "no checksum lines found" "$err"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg -c EMPTY" >/dev/null 2>&1
assert_eq "pwsh/dg -c with no entries exits 1" "1" "$?"
err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg -c missing PWSUMS")
assert_contains "pwsh/dg -c counts an unreadable sums file" "1 sums file(s) unreadable" "$err"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$d'; dg -c 256 PWSUMS" >/dev/null 2>&1
assert_eq "pwsh/dg -c with an algo exits 1" "1" "$?"
rm -rf "${d:?}"

echo "[pwsh] archive + extract zip"
setup_fixtures
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK'; archive 'test.zip' 'src'"
assert_success "pwsh/archive zip exit code" "$?"
assert_exists "pwsh/archive zip" "$WORK/test.zip"
mkdir -p "$WORK/extracted"
cp "$WORK/test.zip" "$WORK/extracted/"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/extracted'; extract '$WORK/extracted/test.zip'"
assert_success "pwsh/extract zip exit code" "$?"
assert_exists "pwsh/extract zip" "$WORK/extracted/src/file1.txt"
rm -rf "$WORK/test.zip" "$WORK/extracted"

echo "[pwsh] archive + extract tar.bz2"
setup_fixtures
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK'; archive 'test.tar.bz2' 'src'" 2>/dev/null
assert_success "pwsh/archive tar.bz2 exit code" "$?"
assert_exists "pwsh/archive tar.bz2" "$WORK/test.tar.bz2"
mkdir -p "$WORK/extracted"
cp "$WORK/test.tar.bz2" "$WORK/extracted/"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/extracted'; extract 'test.tar.bz2'"
assert_success "pwsh/extract tar.bz2 exit code" "$?"
assert_exists "pwsh/extract tar.bz2" "$WORK/extracted/src/file1.txt"
rm -rf "$WORK/test.tar.bz2" "$WORK/extracted"

echo "[pwsh] archive + extract tar.xz"
setup_fixtures
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK'; archive 'test.tar.xz' 'src'" 2>/dev/null
assert_success "pwsh/archive tar.xz exit code" "$?"
assert_exists "pwsh/archive tar.xz" "$WORK/test.tar.xz"
mkdir -p "$WORK/extracted"
cp "$WORK/test.tar.xz" "$WORK/extracted/"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/extracted'; extract 'test.tar.xz'"
assert_success "pwsh/extract tar.xz exit code" "$?"
assert_exists "pwsh/extract tar.xz" "$WORK/extracted/src/file1.txt"
rm -rf "$WORK/test.tar.xz" "$WORK/extracted"

echo "[pwsh] archive + extract tar.zst / tzst"
for _ext in tar.zst tzst; do
    setup_fixtures
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK'; archive 'test.$_ext' 'src'" 2>/dev/null
    assert_success "pwsh/archive .$_ext exit code" "$?"
    assert_exists "pwsh/archive .$_ext" "$WORK/test.$_ext"
    mkdir -p "$WORK/extracted"
    cp "$WORK/test.$_ext" "$WORK/extracted/"
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/extracted'; extract 'test.$_ext'" 2>/dev/null
    assert_success "pwsh/extract .$_ext exit code" "$?"
    assert_exists "pwsh/extract .$_ext" "$WORK/extracted/src/file1.txt"
done

# The gzip/bzip2/xz branches redirect a native command's stdout into the
# output: the payload is binary, so a round trip that still matches proves
# PowerShell wrote those bytes through unchanged.
echo "[pwsh] archive + extract single-file formats"
for _ext in $SINGLE_FMTS; do
    setup_single_file
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive 'payload.bin.$_ext' 'payload.bin'" 2>/dev/null
    assert_success "pwsh/archive single-file .$_ext exit code" "$?"
    assert_exists "pwsh/archive single-file .$_ext wrote the output" "$WORK/one/payload.bin.$_ext"
    assert_exists "pwsh/archive single-file .$_ext kept the source" "$WORK/one/payload.bin"
    mkdir -p "$WORK/back"
    cp "$WORK/one/payload.bin.$_ext" "$WORK/back/"
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/back'; extract 'payload.bin.$_ext'" 2>/dev/null
    assert_success "pwsh/extract single-file .$_ext exit code" "$?"
    actual=$(sha256sum "$WORK/back/payload.bin" 2>/dev/null | cut -d' ' -f1)
    assert_eq "pwsh/extract single-file .$_ext round-trips the bytes" "$PAYLOAD_SHA" "$actual"
done

# gzip/bzip2/xz go through ProcessStartInfo.ArgumentList, which the .NET
# Framework under Windows PowerShell 5.1 does not have, so there archive
# refuses these outputs before it reads or writes anything. No 5.1 host runs
# here: a copy of functions.ps1 whose edition check reads "Desktop" stands in
# for one. The refusal is asserted with its exit status, no new output, an
# existing output left alone and no temporary; zstd, which writes its own
# output, and the tar formats still run in the same copy, and the unmodified
# file still writes the formats it refuses there.
echo "[pwsh] archive refuses .gz/.bz2/.xz on Windows PowerShell 5.1"
{
    echo ". '$HELPERS_PS1'"
    sed "s/[\$]PSVersionTable[.]PSEdition/'Desktop'/g" "$FUNCTIONS_PS1"
} > "$FUNCTIONS_PS1_DESKTOP" || abort_suite "cannot write $FUNCTIONS_PS1_DESKTOP"
for _ext in gz bz2 xz; do
    setup_single_file
    printf 'PRECIOUS' > "$WORK/one/keep.$_ext"
    err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_DESKTOP" "Set-Location '$WORK/one'; archive 'payload.bin.$_ext' 'payload.bin'")
    assert_contains "pwsh/archive .$_ext on 5.1 says it requires pwsh 7" \
        "archive: a .$_ext output requires PowerShell 7+ (pwsh), not Windows PowerShell 5.1" "$err"
    run_pwsh "$FUNCTIONS_PS1_DESKTOP" "Set-Location '$WORK/one'; archive 'payload.bin.$_ext' 'payload.bin'" >/dev/null 2>&1
    assert_eq "pwsh/archive .$_ext on 5.1 exits 1" "1" "$?"
    assert_not_exists "pwsh/archive .$_ext on 5.1 wrote nothing" "$WORK/one/payload.bin.$_ext"
    run_pwsh "$FUNCTIONS_PS1_DESKTOP" "Set-Location '$WORK/one'; archive 'keep.$_ext' 'payload.bin'" >/dev/null 2>&1
    assert_eq "pwsh/archive .$_ext on 5.1 left an existing output untouched" "PRECIOUS" "$(cat "$WORK/one/keep.$_ext" 2>/dev/null)"
    assert_eq "pwsh/archive .$_ext on 5.1 left no temporary" "" "$(ls -A "$WORK/one" | grep '\.tmp\.' | tr -d '\n')"
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive 'payload.bin.$_ext' 'payload.bin'" >/dev/null 2>&1
    assert_success "pwsh/archive .$_ext on pwsh 7 still exits 0" "$?"
    assert_exists "pwsh/archive .$_ext on pwsh 7 still writes it" "$WORK/one/payload.bin.$_ext"
done
setup_fixtures
mkdir -p "$WORK/one"
run_pwsh "$FUNCTIONS_PS1_DESKTOP" "Set-Location '$WORK'; archive 'one/f.zst' 'src/file1.txt'; archive 'one/t.tar.gz' 'src'" >/dev/null 2>&1
assert_success "pwsh/archive .zst and .tar.gz on 5.1 exit 0" "$?"
assert_exists "pwsh/archive .zst on 5.1 still writes it" "$WORK/one/f.zst"
assert_exists "pwsh/archive .tar.gz on 5.1 still writes it" "$WORK/one/t.tar.gz"

# The same-file check resolves a symlink with APIs the .NET Framework lacks
# (ResolveLinkTarget, GetFullPath(path, basePath)), so on 5.1 a link on either
# side of an existing .zst output is refused instead of being compared as its
# own path. That check is on the Windows branch, which $env:OS='Windows_NT'
# selects here. Asserted: the message, exit 1, output, source and link left as
# they were and no temporary; a symlinked source with no output yet and two
# plain files still run on 5.1; pwsh 7 still resolves both links to the source.
echo "[pwsh] archive refuses a symlink it cannot resolve on Windows PowerShell 5.1"
setup_single_file
printf 'PRECIOUS' > "$WORK/one/target.zst"
ln -s target.zst "$WORK/one/src-link"
ln -s payload.bin "$WORK/one/out-link.zst"
for _pair in "target.zst:src-link" "out-link.zst:payload.bin"; do
    _out=${_pair%%:*} _src=${_pair#*:}
    _cmd="\$env:OS='Windows_NT'; Set-Location '$WORK/one'; archive '$_out' '$_src'"
    err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_DESKTOP" "$_cmd")
    assert_contains "pwsh/archive $_out from $_src on 5.1 says it requires pwsh 7" \
        "archive: a symlinked source or output requires PowerShell 7+ (pwsh), not Windows PowerShell 5.1" "$err"
    run_pwsh "$FUNCTIONS_PS1_DESKTOP" "$_cmd" >/dev/null 2>&1
    assert_eq "pwsh/archive $_out from $_src on 5.1 exits 1" "1" "$?"
    err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_COMBINED" "$_cmd")
    assert_contains "pwsh/archive $_out from $_src on pwsh 7 is refused as the source" "is the source file" "$err"
done
assert_eq "pwsh/archive symlink on 5.1 left the output untouched" "PRECIOUS" "$(cat "$WORK/one/target.zst")"
assert_eq "pwsh/archive symlink on 5.1 left the source intact" "$PAYLOAD_SHA" "$(sha256sum "$WORK/one/payload.bin" | cut -d' ' -f1)"
assert_eq "pwsh/archive symlink on 5.1 left the output link a link" "payload.bin" "$(readlink "$WORK/one/out-link.zst")"
assert_eq "pwsh/archive symlink on 5.1 left no temporary" "" "$(ls -A "$WORK/one" | grep '\.tmp\.' | tr -d '\n')"
run_pwsh "$FUNCTIONS_PS1_DESKTOP" "\$env:OS='Windows_NT'; Set-Location '$WORK/one'; archive 'new.zst' 'src-link'; archive 'target.zst' 'payload.bin'" >/dev/null 2>&1
assert_success "pwsh/archive .zst on 5.1 with no link to resolve exits 0" "$?"
assert_exists "pwsh/archive .zst on 5.1 from a symlinked source, no output yet, writes it" "$WORK/one/new.zst"
assert_eq "pwsh/archive .zst on 5.1 over a plain output replaces it" "$PAYLOAD_SHA" "$(zstd -dc "$WORK/one/target.zst" 2>/dev/null | sha256sum | cut -d' ' -f1)"

# pwsh reports these through the error stream, as every other failure in
# archive/extract does, and terminates so the refusal reaches the process
# status: the message, exit 1 and the absence of an output are all asserted,
# the same three things the bash and zsh cases check.
echo "[pwsh] archive single-file refuses several sources and directories"
for _ext in $SINGLE_FMTS; do
    setup_single_file
    cp "$WORK/one/payload.bin" "$WORK/one/second.bin"
    err=$(run_pwsh_stderr "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive 'multi.$_ext' 'payload.bin' 'second.bin'")
    assert_contains "pwsh/archive .$_ext several sources usage" "$SINGLE_USAGE" "$err"
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive 'multi.$_ext' 'payload.bin' 'second.bin'" >/dev/null 2>&1
    assert_eq "pwsh/archive .$_ext several sources exits 1" "1" "$?"
    assert_not_exists "pwsh/archive .$_ext several sources wrote nothing" "$WORK/one/multi.$_ext"
    err=$(run_pwsh_stderr "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK'; archive 'dir.$_ext' 'one'")
    assert_contains "pwsh/archive .$_ext directory usage" "$SINGLE_USAGE" "$err"
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK'; archive 'dir.$_ext' 'one'" >/dev/null 2>&1
    assert_eq "pwsh/archive .$_ext directory exits 1" "1" "$?"
    assert_not_exists "pwsh/archive .$_ext directory wrote nothing" "$WORK/dir.$_ext"
done

echo "[pwsh] archive and extract report a missing compressor"
for _ext in $SINGLE_FMTS; do
    setup_single_file
    single_tools "$_ext"
    # run_pwsh_stderr_oneline, not run_pwsh_stderr: the double-prefix check is
    # only meaningful in ConciseView's compact "archive: <message>" form, which
    # PowerShell renders for a single-line command. The multi-line form puts
    # the prefix it adds and the message on separate lines, where a doubled
    # prefix is invisible to a substring match.
    err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_COMBINED" "\$env:PATH='$WORK/nobin'; Set-Location '$WORK/one'; archive 'gone.$_ext' 'payload.bin'")
    assert_contains "pwsh/archive missing $CTOOL message" "$CTOOL is not installed" "$err"
    assert_not_contains "pwsh/archive missing $CTOOL no double prefix" "archive: archive:" "$err"
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "\$env:PATH='$WORK/nobin'; Set-Location '$WORK/one'; archive 'gone.$_ext' 'payload.bin'" >/dev/null 2>&1
    assert_eq "pwsh/archive missing $CTOOL exits 1" "1" "$?"
    assert_not_exists "pwsh/archive missing $CTOOL wrote nothing" "$WORK/one/gone.$_ext"
    mkdir -p "$WORK/noload"
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive '$WORK/noload/payload.bin.$_ext' 'payload.bin'" 2>/dev/null
    err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_COMBINED" "\$env:PATH='$WORK/nobin'; Set-Location '$WORK/noload'; extract 'payload.bin.$_ext'")
    assert_contains "pwsh/extract missing $CTOOL message" "$CTOOL is not installed" "$err"
    assert_not_contains "pwsh/extract missing $CTOOL no double prefix" "extract: extract:" "$err"
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "\$env:PATH='$WORK/nobin'; Set-Location '$WORK/noload'; extract 'payload.bin.$_ext'" >/dev/null 2>&1
    assert_eq "pwsh/extract missing $CTOOL exits 1" "1" "$?"
    assert_not_exists "pwsh/extract missing $CTOOL wrote nothing" "$WORK/noload/payload.bin"
done

# A source that does not exist used to reach the compressor, which meant the
# output had already been created or truncated by the time it failed: naming
# an existing archive as the output destroyed it. Nothing may be written.
echo "[pwsh] archive single-file refuses a missing source"
for _ext in $SINGLE_FMTS; do
    setup_single_file
    printf 'PRECIOUS' > "$WORK/one/keep.$_ext"
    err=$(run_pwsh_stderr "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive 'keep.$_ext' missing.bin")
    assert_contains "pwsh/archive .$_ext missing source usage" "$SINGLE_USAGE" "$err"
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive 'keep.$_ext' missing.bin" >/dev/null 2>&1
    assert_eq "pwsh/archive .$_ext missing source exits 1" "1" "$?"
    assert_eq "pwsh/archive .$_ext missing source left the output untouched" "PRECIOUS" "$(cat "$WORK/one/keep.$_ext" 2>/dev/null)"
    assert_not_exists "pwsh/archive .$_ext missing source made no new output" "$WORK/one/missing.bin.$_ext"
done

# `archive f.gz f.gz` opened f.gz for the compressor's output before reading
# it, so the source came back as a compressed EMPTY stream — and gzip/bzip2/xz
# exited 0 doing it. Spellings that resolve to the same path are refused
# outright, with the file left exactly as it was; names that reach the source
# through a link are the next block's business.
echo "[pwsh] archive single-file refuses an output that is the source"
for _ext in $SINGLE_FMTS; do
    setup_single_file
    printf 'ORIGINAL' > "$WORK/one/self.$_ext"
    for _spell in "self.$_ext" "./self.$_ext"; do
        err=$(run_pwsh_stderr "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive '$_spell' 'self.$_ext'")
        assert_contains "pwsh/archive .$_ext output '$_spell' is the source" "is the source file" "$err"
        run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive '$_spell' 'self.$_ext'" >/dev/null 2>&1
        assert_eq "pwsh/archive .$_ext output '$_spell' exits 1" "1" "$?"
        assert_eq "pwsh/archive .$_ext output '$_spell' left the source intact" "ORIGINAL" "$(cat "$WORK/one/self.$_ext" 2>/dev/null)"
    done
done

# Comparing resolved paths does not establish identity: a hard link and a chain
# of symlinks name the same file by a different path, and a check that only
# compares strings lets them through. What actually keeps the source safe is
# that the compressor writes a temporary sibling of the output which is renamed
# into place afterwards — the source is never the file being written, whatever
# it is called — so what is asserted here is the source surviving, in the lane
# that refuses these and in the lane that goes ahead and compresses them.
echo "[pwsh] archive single-file cannot truncate the source through another name"
for _ext in $SINGLE_FMTS; do
    setup_single_file
    ln -s payload.bin "$WORK/one/hop1.$_ext"
    ln -s "hop1.$_ext" "$WORK/one/hop2.$_ext"
    for _hop in "hop1.$_ext" "hop2.$_ext"; do
        run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive '$_hop' payload.bin" >/dev/null 2>&1
        actual=$(sha256sum "$WORK/one/payload.bin" 2>/dev/null | cut -d' ' -f1)
        assert_eq "pwsh/archive .$_ext symlink '$_hop' left the source intact" "$PAYLOAD_SHA" "$actual"
    done
    if ln "$WORK/one/payload.bin" "$WORK/one/hard.$_ext" 2>/dev/null; then
        run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive 'hard.$_ext' payload.bin" >/dev/null 2>&1
        actual=$(sha256sum "$WORK/one/payload.bin" 2>/dev/null | cut -d' ' -f1)
        assert_eq "pwsh/archive .$_ext hard link left the source intact" "$PAYLOAD_SHA" "$actual"
    else
        echo "  SKIP: pwsh/archive .$_ext hard link (filesystem refused)"
    fi
done

# Get-Command matches functions and aliases too, but _ArCompressTo starts the
# compressor through ProcessStartInfo, which can only launch a program. With a
# gzip FUNCTION defined and no gzip on PATH, the check used to report success
# and Process.Start then threw; the branch has to say the tool is missing.
echo "[pwsh] archive does not mistake a function for the compressor"
setup_single_file
err=$(run_pwsh_stderr "$FUNCTIONS_PS1_COMBINED" "\$env:PATH='$WORK/nobin'; function gzip { 'not the real gzip' }; Set-Location '$WORK/one'; archive 'shadow.gz' 'payload.bin'")
assert_contains "pwsh/archive function-shadowed gzip reports it missing" "gzip is not installed" "$err"

# The other half of the same problem: with the real gzip ON PATH, a branch that
# invoked the bare name would run a same-named PowerShell function instead of
# the program that was checked for. Every invocation goes through the resolved
# program path, so the marker the shadow would leave never appears and the
# round trip still produces a real archive.
echo "[pwsh] archive and extract run the program, not a same-named function"
setup_single_file
SHADOW="function gzip { 'ran' > 'shadow-marker' }; function zstd { 'ran' > 'shadow-marker' }"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "$SHADOW; Set-Location '$WORK/one'; archive 'payload.bin.gz' 'payload.bin'; archive 'payload.bin.zst' 'payload.bin'" >/dev/null 2>&1
assert_not_exists "pwsh/archive ran no shadowing function" "$WORK/one/shadow-marker"
assert_exists "pwsh/archive still wrote the real .gz" "$WORK/one/payload.bin.gz"
assert_exists "pwsh/archive still wrote the real .zst" "$WORK/one/payload.bin.zst"
mkdir -p "$WORK/back"
cp "$WORK/one/payload.bin.gz" "$WORK/back/"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "$SHADOW; Set-Location '$WORK/back'; extract 'payload.bin.gz'" >/dev/null 2>&1
assert_not_exists "pwsh/extract ran no shadowing function" "$WORK/back/shadow-marker"
actual=$(sha256sum "$WORK/back/payload.bin" 2>/dev/null | cut -d' ' -f1)
assert_eq "pwsh/extract round-trips past the shadowing function" "$PAYLOAD_SHA" "$actual"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "\$env:PATH='$WORK/nobin'; function gzip { 'x' }; Set-Location '$WORK/one'; archive 'shadow.gz' 'payload.bin'" >/dev/null 2>&1
assert_eq "pwsh/archive function-shadowed gzip exits 1" "1" "$?"
assert_not_contains "pwsh/archive function-shadowed gzip did not start a process" "ProcessStartInfo" "$err"
assert_not_contains "pwsh/archive function-shadowed gzip threw no win32 error" "No such file or directory" "$err"
assert_not_exists "pwsh/archive function-shadowed gzip wrote nothing" "$WORK/one/shadow.gz"

# A directory sitting where the output should go is not an output. The
# single-file branch renamed its temporary INTO that directory and reported
# success with no archive written; the tar and zip branches only failed late,
# and pwsh's Compress-Archive -Force deleted the directory on the way.
echo "[pwsh] archive refuses a directory at the output path"
for _fmt in gz tar.gz zip; do
    setup_single_file
    mkdir -p "$WORK/one/out.$_fmt"
    err=$(run_pwsh_stderr "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive 'out.$_fmt' payload.bin")
    assert_contains "pwsh/archive .$_fmt directory output message" "is a directory" "$err"
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive 'out.$_fmt' payload.bin" >/dev/null 2>&1
    assert_eq "pwsh/archive .$_fmt directory output exits 1" "1" "$?"
    assert_exists "pwsh/archive .$_fmt directory output still there" "$WORK/one/out.$_fmt"
    assert_eq "pwsh/archive .$_fmt directory output stayed empty" "" "$(ls "$WORK/one/out.$_fmt")"
done

# Same as the bash case: a compressor that starts and then fails must not look
# like success. pwsh raises a terminating error naming the tool and its code,
# because a terminating error is the only thing that reaches the process status.
echo "[pwsh] archive reports a compressor that fails"
    setup_single_file
    mkdir -p "$WORK/stub3"
    printf '#!/bin/sh\nprintf PARTIAL\nexit 3\n' > "$WORK/stub3/gzip"
    chmod +x "$WORK/stub3/gzip"
    printf 'PRECIOUS' > "$WORK/one/keep.gz"
    err=$(run_pwsh_stderr "$FUNCTIONS_PS1_COMBINED" "\$env:PATH='$WORK/stub3:' + \$env:PATH; Set-Location '$WORK/one'; archive 'keep.gz' 'payload.bin'")
    assert_contains "pwsh/archive compressor failure names the tool and code" "gzip exited 3" "$err"
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "\$env:PATH='$WORK/stub3:' + \$env:PATH; Set-Location '$WORK/one'; archive 'keep.gz' 'payload.bin'" >/dev/null 2>&1
    assert_eq "pwsh/archive compressor failure exits 1" "1" "$?"
    assert_eq "pwsh/archive compressor failure left the output untouched" "PRECIOUS" "$(cat "$WORK/one/keep.gz" 2>/dev/null)"
    # pwsh stages as "<output>.tmp.<random>", not in a directory as POSIX does.
    assert_eq "pwsh/archive compressor failure left no temporary behind" "" "$(ls -A "$WORK/one" | grep -E '^\.archive\.|\.tmp\.' | tr -d '\n')"

# A destination that cannot be written has to fail too, rather than report an
# archive nobody can find. root ignores the mode bits, so there it is skipped.
echo "[pwsh] archive reports an unwritable destination"
setup_single_file
mkdir -p "$WORK/ro"
if [ "$(id -u)" -ne 0 ] && chmod 500 "$WORK/ro" 2>/dev/null; then
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive '$WORK/ro/out.gz' 'payload.bin'" >/dev/null 2>&1
    assert_eq "pwsh/archive unwritable destination exits 1" "1" "$?"
    assert_not_exists "pwsh/archive unwritable destination wrote nothing" "$WORK/ro/out.gz"
    chmod 700 "$WORK/ro"
else
    echo "  SKIP: pwsh/archive unwritable destination (running as root)"
fi

# _ArCompressTo used to start the compressor and only then open the
# destination, with just the file stream in a finally: when File.Create threw
# -- an unwritable directory, a path that does not exist -- a started child was
# left with nobody draining its pipe and was never waited on. The destination
# is opened first now, so a destination that cannot be opened means the
# compressor is never started at all. The stub records that it ran; the marker
# must not appear.
echo "[pwsh] archive opens the destination before starting the compressor"
setup_single_file
mkdir -p "$WORK/markbin"
printf '#!/bin/sh\ntouch "%s/one/compressor-ran"\ncat\n' "$WORK" > "$WORK/markbin/gzip"
chmod +x "$WORK/markbin/gzip"
err=$(run_pwsh_stderr "$FUNCTIONS_PS1_COMBINED" "\$env:PATH='$WORK/markbin:' + \$env:PATH; Set-Location '$WORK/one'; archive '$WORK/no-such-dir/out.gz' 'payload.bin'")
assert_not_exists "pwsh/archive unopenable destination started no compressor" "$WORK/one/compressor-ran"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "\$env:PATH='$WORK/markbin:' + \$env:PATH; Set-Location '$WORK/one'; archive '$WORK/no-such-dir/out.gz' 'payload.bin'" >/dev/null 2>&1
assert_eq "pwsh/archive unopenable destination exits 1" "1" "$?"
assert_not_exists "pwsh/archive unopenable destination wrote nothing" "$WORK/no-such-dir/out.gz"
# procps is not in tests/shell/Dockerfile, so the process sweep only runs where
# pgrep happens to exist; the marker above is the check that always runs.
if command -v pgrep >/dev/null 2>&1; then
    # By the path of the stub: another suite may run a gzip at the same time.
    assert_eq "pwsh/archive left no compressor process behind" "" "$(pgrep -f -- "$WORK/markbin/gzip" | tr -d '\n')"
else
    echo "  SKIP: pwsh/archive process sweep (pgrep not installed)"
fi

# Test-Path -PathType Leaf only means "not a container", so a FIFO, /dev/null
# and /dev/zero all passed it and `archive out.zst /dev/zero` would run until
# the disk filled. The POSIX twin refuses these with [ -f ]; pwsh has to ask
# the same question. The FIFO case runs under `timeout` on purpose: if this
# check ever regresses, the compressor blocks on the pipe forever rather than
# failing, and an unguarded run would hang the suite.
echo "[pwsh] archive single-file refuses a source that is not a regular file"
setup_single_file
if command -v mkfifo >/dev/null 2>&1 && mkfifo "$WORK/one/fifo.src" 2>/dev/null; then
    err=$(timeout 30 pwsh -NoProfile -NonInteractive -Command "
        . '$FUNCTIONS_PS1_COMBINED'
        Set-Location '$WORK/one'
        archive 'fifo.gz' 'fifo.src'
    " 2>&1 >/dev/null | sed 's/\x1b\[[0-9;]*m//g' | tr -d '\r')
    assert_contains "pwsh/archive fifo source usage" "$SINGLE_USAGE" "$err"
    assert_not_exists "pwsh/archive fifo source wrote nothing" "$WORK/one/fifo.gz"
    assert_eq "pwsh/archive fifo source left no temporary" "" "$(ls "$WORK/one" | grep '^fifo\.gz\.tmp' | tr -d '\n')"
else
    echo "  SKIP: pwsh/archive fifo source (mkfifo unavailable)"
fi
if [ -c /dev/null ]; then
    err=$(run_pwsh_stderr "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive 'dev.gz' '/dev/null'")
    assert_contains "pwsh/archive character-device source usage" "$SINGLE_USAGE" "$err"
    assert_not_exists "pwsh/archive character-device source wrote nothing" "$WORK/one/dev.gz"
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive 'dev.gz' '/dev/null'" >/dev/null 2>&1
    assert_eq "pwsh/archive character-device source exits 1" "1" "$?"
else
    echo "  SKIP: pwsh/archive character-device source (/dev/null not a device here)"
fi
# a plain regular file, and a symlink pointing at one, must still be accepted
ln -sf payload.bin "$WORK/one/via-link.bin"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive 'viaLink.gz' 'via-link.bin'" >/dev/null 2>&1
assert_eq "pwsh/archive still accepts a symlink to a regular file" "0" "$?"
assert_exists "pwsh/archive symlink source produced the archive" "$WORK/one/viaLink.gz"

# The refusal is load-bearing, not just a nicer message: staging keeps the
# source readable while the archive is built, but the final rename lands ON the
# output, so wherever the output and the source are one directory entry the
# source is replaced by its own compressed form. A case-sensitive path compare
# missed every alias -- hard link, symlink chain, and on a case-insensitive
# volume a different spelling. The check asks the filesystem now (device and
# inode), so these are refused outright rather than merely survived.
echo "[pwsh] archive refuses an output aliasing the source, by file identity"
for _ext in $SINGLE_FMTS; do
    setup_single_file
    ln -s payload.bin "$WORK/one/hop1.$_ext"
    ln -s "hop1.$_ext" "$WORK/one/hop2.$_ext"
    for _alias in "hop1.$_ext" "hop2.$_ext"; do
        err=$(run_pwsh_stderr "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive '$_alias' 'payload.bin'")
        assert_contains "pwsh/archive .$_ext '$_alias' refused as the source" "is the source file" "$err"
        actual=$(sha256sum "$WORK/one/payload.bin" 2>/dev/null | cut -d' ' -f1)
        assert_eq "pwsh/archive .$_ext '$_alias' left the source intact" "$PAYLOAD_SHA" "$actual"
    done
    if ln "$WORK/one/payload.bin" "$WORK/one/hard.$_ext" 2>/dev/null; then
        err=$(run_pwsh_stderr "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive 'hard.$_ext' 'payload.bin'")
        assert_contains "pwsh/archive .$_ext hard link refused as the source" "is the source file" "$err"
        actual=$(sha256sum "$WORK/one/payload.bin" 2>/dev/null | cut -d' ' -f1)
        assert_eq "pwsh/archive .$_ext hard link left the source intact" "$PAYLOAD_SHA" "$actual"
    else
        echo "  SKIP: pwsh/archive .$_ext hard link alias (filesystem refused)"
    fi
done

# The case-insensitive spelling that motivated all of this can only be
# exercised where the filesystem actually folds case. Linux CI cannot make such
# a volume, so this runs on Windows only.
echo "[pwsh] archive refuses a different-case spelling of the source"
if [ "$(run_pwsh "$FUNCTIONS_PS1_COMBINED" 'if ($IsWindows) { "yes" } else { "no" }' 2>/dev/null | tr -d '\r')" = "yes" ]; then
    setup_single_file
    cp "$WORK/one/payload.bin" "$WORK/one/self.gz"
    err=$(run_pwsh_stderr "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive 'SELF.GZ' 'self.gz'")
    assert_contains "pwsh/archive different-case output refused" "is the source file" "$err"
    assert_eq "pwsh/archive different-case output left the source intact" "$PAYLOAD_SHA" "$(sha256sum "$WORK/one/self.gz" | cut -d' ' -f1)"
else
    echo "  SKIP: pwsh/archive different-case output (needs a case-insensitive volume; Windows only)"
fi

# On Windows there is no 'test -ef', so identity is established from the item's
# own link information: a symlink is resolved to its target, and a hard link
# reports its OTHER names in .Target. Neither can be exercised on Linux -- the
# Windows branch is not even reached -- so the refusals are Windows-only. The
# helpers themselves are smoke-checked everywhere, since a shape they cannot
# handle would throw on the platform that does use them.
echo "[pwsh] archive same-file helpers behave on link input"
setup_single_file
ln -s payload.bin "$WORK/one/smoke-link.bin"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "
    Set-Location '$WORK/one'
    \$i = Get-Item -LiteralPath 'smoke-link.bin' -Force
    (_ArLinkTarget \$i) + '|' + (_ArVolumeRelative 'C:\Some\Where.gz') + '|' + (_ArVolumeRelative '/tmp/x')
" 2>/dev/null | tr -d '\r')
assert_contains "pwsh/_ArLinkTarget resolves a symlink to its target" "payload.bin" "$actual"
# The volume root is only recognised on the platform that has volumes, so all
# that holds everywhere is: the answer is backslash-rooted and keeps the tail.
assert_contains "pwsh/_ArVolumeRelative keeps the path tail" 'Some\Where.gz' "$actual"
assert_contains "pwsh/_ArVolumeRelative returns a rooted path" '|\' "$actual"

echo "[pwsh] archive refuses a Windows hard link or symlink aliasing the source"
if [ "$(run_pwsh "$FUNCTIONS_PS1_COMBINED" 'if ($IsWindows) { "yes" } else { "no" }' 2>/dev/null | tr -d '\r')" = "yes" ]; then
    actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "_ArVolumeRelative 'C:\Some\Where.gz'" 2>/dev/null | tr -d '\r')
    assert_eq "pwsh/_ArVolumeRelative drops the volume root on windows" '\Some\Where.gz' "$actual"
    setup_single_file
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "New-Item -ItemType HardLink -Path '$WORK/one/hardlink.gz' -Target '$WORK/one/payload.bin' | Out-Null" >/dev/null 2>&1
    err=$(run_pwsh_stderr "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive 'hardlink.gz' 'payload.bin'")
    assert_contains "pwsh/archive windows hard link refused as the source" "is the source file" "$err"
    assert_eq "pwsh/archive windows hard link left the source intact" "$PAYLOAD_SHA" "$(sha256sum "$WORK/one/payload.bin" | cut -d' ' -f1)"
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "New-Item -ItemType SymbolicLink -Path '$WORK/one/symlink.gz' -Target '$WORK/one/payload.bin' | Out-Null" >/dev/null 2>&1
    err=$(run_pwsh_stderr "$FUNCTIONS_PS1_COMBINED" "Set-Location '$WORK/one'; archive 'symlink.gz' 'payload.bin'")
    assert_contains "pwsh/archive windows symlink refused as the source" "is the source file" "$err"
    assert_eq "pwsh/archive windows symlink left the source intact" "$PAYLOAD_SHA" "$(sha256sum "$WORK/one/payload.bin" | cut -d' ' -f1)"
else
    echo "  SKIP: pwsh/archive windows link aliases (Windows only; the -ef path covers Unix)"
fi

echo "[pwsh] extract unsupported format"
touch "$WORK/test.foo"
err=$(run_pwsh_stderr "$FUNCTIONS_PS1_COMBINED" "extract '$WORK/test.foo'")
assert_contains "pwsh/extract unsupported" "unsupported" "$err"
rm -f "$WORK/test.foo"

echo "[pwsh] path"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "path | Out-String")
assert_contains "pwsh/path contains /usr" "/usr" "$actual"

echo "[pwsh] up"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "
    New-Item -ItemType Directory -Force -Path '$WORK/a/b/c' | Out-Null
    Set-Location '$WORK/a/b/c'
    up 2
    (Get-Location).Path
")
assert_eq "pwsh/up 2" "$WORK/a" "$actual"

# A bare .1 is the number 0.1 to PowerShell, not a call of den's .1 function
# (only `& '.1'` reaches that), so the docs mark .1-.9 as not on pwsh and point
# at up N there.
echo "[pwsh] .1 is a number to PowerShell; the docs point at up N"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "
    New-Item -ItemType Directory -Force -Path '$WORK/a/b/c' | Out-Null
    Set-Location '$WORK/a/b/c'
    .1
    (Get-Location).Path
")
assert_eq "pwsh/bare .1 prints 0.1 and stays put" "0.1
$WORK/a/b/c" "$actual"
# The shell test image copies only shell/ and tests/shell/, not COMMANDS.md.
if [ -f "$DOTFILES/COMMANDS.md" ]; then
    # The pwsh cell holds the legend's own "not provided" symbol.
    none=$(sed -n 's/.*`\([^`]*\)` not provided.*/\1/p' "$DOTFILES/COMMANDS.md" | head -n 1)
    row=$(grep -F '| `.1`-`.9` |' "$DOTFILES/COMMANDS.md" | head -n 1)
    assert_eq "docs/COMMANDS .1-.9 not provided on pwsh" "$none" \
        "$(printf '%s\n' "$row" | awk -F '|' '{ gsub(/ /, "", $5); print $5 }')"
    assert_contains "docs/COMMANDS .1-.9 row points at up N" '`up N`' "$row"
else
    echo "  SKIP: docs/COMMANDS .1-.9 row (no COMMANDS.md in $DOTFILES)"
fi
assert_eq "docs/README no .1-.9 on pwsh" 'no `.1`..`.9` on pwsh' \
    "$(grep -oF -- 'no `.1`..`.9` on pwsh' "$DOTFILES/shell/README.md" | head -n 1)"

# Given no arguments, cd and zd go to $HOME themselves and cdi and zdi call
# zoxide with none: splatting the $null an empty $Rest holds would hand zoxide
# one $null argument, and zoxide's own jump with no arguments is a bare
# Set-Location, which goes home only from PowerShell 6 on (on 5.1 it stays put,
# as the stub __zoxide_z here does). $HOME, unlike ~, works from Env:\ too.
echo "[pwsh] cd, zd alone go home; cdi, zdi alone pass zoxide none"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "
    \$env:_DEN_WRAPPERS = '1'
    function global:__zoxide_z { 'z:' + \$args.Count }
    function global:__zoxide_zi { 'zi:' + \$args.Count }
    \$h = (Resolve-Path ~).Path
    Set-Location '$WORK'; cd; 'cd home:' + ((Get-Location).Path -eq \$h)
    Set-Location '$WORK'; zd; 'zd home:' + ((Get-Location).Path -eq \$h)
    Set-Location Env:\\; cd; 'cd home from Env:' + ((Get-Location).Path -eq \$h)
    cdi; zdi; cd a; zd a b; cdi a; zdi a b
")
assert_eq "pwsh/cd, zd alone go home; the rest reach zoxide as given" "cd home:True
zd home:True
cd home from Env:True
zi:0
zi:0
z:1
z:2
zi:1
zi:2" "$actual"
# cd jumps through zoxide only when typed at the prompt. zoxide goes to its best
# match when the directory does not exist, so a script's `cd build`, in a
# project without build/, went to another project's build/ and carried on
# there. A cd with a Set-Location parameter goes to Set-Location too: zoxide
# took -LiteralPath and -Path for keywords, found no match, and stayed put. The
# stand-in zoxide jumps to elsewhere/ whatever it is given; again replays a typed
# line as typed. A session that is not interactive keeps PowerShell's cd alias.
echo "[pwsh] cd: zoxide only when typed; Set-Location in a script or with its parameters"
rm -rf "$WORK/cdz" && mkdir -p "$WORK/cdz/here/a[1]" "$WORK/cdz/here/my dir" "$WORK/cdz/elsewhere"
printf '%s\n' 'cd missing-dir' '"script is in: $((Get-Location).Path)"' > "$WORK/cdz/script.ps1"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "
    \$env:_DEN_WRAPPERS = '1'
    function global:__zoxide_z { Set-Location -LiteralPath '$WORK/cdz/elsewhere' }
    function global:Read-Host { 'y' }
    Set-Location -LiteralPath '$WORK/cdz/here'; & '$WORK/cdz/script.ps1'
    Set-Location -LiteralPath '$WORK/cdz/here'; cd -LiteralPath 'a[1]'; (Get-Location).Path
    Set-Location -LiteralPath '$WORK/cdz/here'; (cd -Path 'my dir' -PassThru).Path
    Set-Location -LiteralPath '$WORK/cdz/here'; cd anything; (Get-Location).Path
    Add-History -InputObject ([pscustomobject]@{
        CommandLine = 'cd anything'; ExecutionStatus = 'Completed'
        StartExecutionTime = [datetime]::Now; EndExecutionTime = [datetime]::Now
    })
    Set-Location -LiteralPath '$WORK/cdz/here'; again 6>\$null; (Get-Location).Path
" < /dev/null 2>/dev/null | tr -d '\r')
assert_eq "pwsh/cd from a script, with -LiteralPath, -Path; typed; again" "script is in: $WORK/cdz/here
$WORK/cdz/here/a[1]
$WORK/cdz/here/my dir
$WORK/cdz/elsewhere
$WORK/cdz/elsewhere" "$actual"
actual=$(run_pwsh "$HELPERS_PS1" "\$env:_DEN_FORCE_INTERACTIVE = '0'; . '$FUNCTIONS_PS1'; (Get-Command cd).CommandType" 2>/dev/null | tr -d '\r')
assert_eq "pwsh/cd stays PowerShell's alias when the session is not interactive" "Alias" "$actual"

# den's cmd shims (mkcd.cmd, dg.cmd, ...) live in %LOCALAPPDATA%\clink\bin, which
# den's Clink script puts on cmd's PATH, so a pwsh started from cmd has it too.
# They made mkcd, dg and the other commands den adds count as taking over a
# program, and a script got the shim: mkcd then made the directory but could not
# move pwsh into it. Stub shims stand in, with LOCALAPPDATA set off Windows.
echo "[pwsh] den's own cmd shims on PATH do not make a script's mkcd the shim's"
SHIM_LAD="$WORK/shim-lad"
rm -rf "$SHIM_LAD" "$WORK/shimtest" && mkdir -p "$SHIM_LAD/clink/bin" "$WORK/shimtest"
for t in mkcd dg; do
    printf '#!/bin/sh\necho "SHIM-%s $*"\n' "$t" > "$SHIM_LAD/clink/bin/$t"
    chmod +x "$SHIM_LAD/clink/bin/$t"
done
printf '%s\n' 'mkcd made-by-script' '"after mkcd: $(Split-Path -Leaf (Get-Location).Path)"' > "$WORK/shimtest/usemkcd.ps1"
actual=$(run_pwsh_den "\$env:LOCALAPPDATA = '$SHIM_LAD'; \$env:PATH = '$SHIM_LAD/clink/bin:/usr/bin:/bin'" "
    Set-Location -LiteralPath '$WORK/shimtest'
    & ./usemkcd.ps1
    'dg had a program: ' + (_DenHadApp 'dg' @{ Kind = 'App'; Value = \$null })
" 2>&1 | tr -d '\r')
assert_eq "pwsh/a script's mkcd is den's with the cmd shims on PATH" "after mkcd: made-by-script
dg had a program: False" "$actual"

# The same with the real zoxide loaded, when it is installed: cd and zd alone
# go home, as zoxide's own jump with no arguments and den's bash/zsh cd do.
# HOME, the init cache and zoxide's database all live in $WORK (.NET reports no
# LocalApplicationData, where the cache goes, until the directory exists).
if command -v zoxide >/dev/null 2>&1; then
    mkdir -p "$WORK/zo/home/sub" "$WORK/zo/home/.local/share" "$WORK/zo/data"
    actual=$(cd "$WORK/zo/home/sub" && HOME="$WORK/zo/home" XDG_DATA_HOME="$WORK/zo/home/.local/share" \
        _ZO_DATA_DIR="$WORK/zo/data" pwsh -NoProfile -NonInteractive -Command "
        . '$FUNCTIONS_PS1_COMBINED'
        \$env:_DEN_WRAPPERS = '1'
        cd; (Get-Location).Path
        Set-Location '$WORK/zo/home/sub'; zd; (Get-Location).Path
    " 2>/dev/null | tr -d '\r')
    assert_eq "pwsh/cd and zd alone go home with zoxide loaded" "$WORK/zo/home
$WORK/zo/home" "$actual"
    rm -rf "$WORK/zo"
else
    echo "  SKIP: pwsh/cd and zd alone with zoxide loaded (zoxide not installed)"
fi

echo "[pwsh] mkcd"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "mkcd '$WORK/newdir'; (Get-Location).Path")
assert_eq "pwsh/mkcd" "$WORK/newdir" "$actual"
assert_exists "pwsh/mkcd dir" "$WORK/newdir"
rm -rf "$WORK/newdir"

# --- again / sagain / back ---
echo "[pwsh] again no history"
err=$(run_pwsh_stderr "$FUNCTIONS_PS1_COMBINED" "again")
assert_contains "pwsh/again no history" "no command at position" "$err"

echo "[pwsh] sagain 0"
err=$(run_pwsh_stderr "$FUNCTIONS_PS1_COMBINED" "sagain -N 0")
assert_contains "pwsh/sagain 0 usage" "usage" "$err"

# Enter or y runs the line; any other answer cancels, and so does the end of
# input, where Read-Host returns $null: stdin at its end, or a -NonInteractive
# session, where it cannot ask. Only n used to cancel, so there the line ran
# unasked. Cancelling is a terminating error, as a declined prm is: a plain
# return let `again && ...` go on. PA_HIST puts a line that prints
# REPLAYED-42 in the history, and a sudo stub that prints what it was given.
PA_HIST="
    function global:sudo { \"sudo: \$args\" }
    Add-History -InputObject ([pscustomobject]@{
        CommandLine = \"'REPLAYED-' + (40+2)\"; ExecutionStatus = 'Completed'
        StartExecutionTime = [datetime]::Now; EndExecutionTime = [datetime]::Now
    })"
# pa_run <answer> [again's arguments] - again, with Read-Host stubbed to
# return <answer> (PowerShell: 'y', '', \$null, ...), then a && after it
pa_run() {
    run_pwsh "$FUNCTIONS_PS1_COMBINED" "$PA_HIST
        function global:Read-Host { $1 }
        again ${2-} 6>\$null && 'chain-ran'
    " 2>/dev/null | tr -d '\r'
}
echo "[pwsh] again runs the line on Enter, y and Y"
for ans in "''" "'y'" "'Y'"; do
    assert_eq "pwsh/again answered $ans runs the line" "REPLAYED-42
chain-ran" "$(pa_run "$ans")"
done
assert_eq "pwsh/again -Sudo answered y runs the line with sudo" "sudo: REPLAYED- + 42
chain-ran" "$(pa_run "'y'" -Sudo)"
echo "[pwsh] again cancels on any other answer and at the end of input, and stops a && chain"
for ans in "'n'" "'N'" "'x'" "'yes'" '$null'; do
    out=$(pa_run "$ans")
    assert_failure "pwsh/again answered $ans exits nonzero" "$?"
    assert_eq "pwsh/again answered $ans cancels" "" "$out"
done
assert_eq "pwsh/sagain at the end of input cancels" "" "$(pa_run '$null' -Sudo)"
err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_COMBINED" "function global:Read-Host { 'n' }; Add-History -InputObject ([pscustomobject]@{ CommandLine = 'Get-Date'; ExecutionStatus = 'Completed'; StartExecutionTime = [datetime]::Now; EndExecutionTime = [datetime]::Now }); again 6>\$null")
assert_contains "pwsh/again says it cancelled" "cancelled" "$err"
assert_not_contains "pwsh/again cancelled no double prefix" "again: again:" "$err"
# The real Read-Host: -NonInteractive refuses to ask, and stdin at its end
# (pwsh started without -NonInteractive, stdin /dev/null) gives $null.
out=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "$PA_HIST
    again 6>\$null && 'chain-ran'" 2>/dev/null | tr -d '\r')
assert_eq "pwsh/again in a -NonInteractive session cancels" "" "$out"
out=$(pwsh -NoProfile -Command ". '$FUNCTIONS_PS1_COMBINED'
    $PA_HIST
    again 6>\$null && 'chain-ran'" 2>/dev/null </dev/null | tr -d '\r')
assert_not_contains "pwsh/again with stdin at its end cancels" "REPLAYED-42" "$out"
assert_not_contains "pwsh/again with stdin at its end stops a && chain" "chain-ran" "$out"
out=$(printf '\n' | pwsh -NoProfile -Command ". '$FUNCTIONS_PS1_COMBINED'
    $PA_HIST
    again 6>\$null && 'chain-ran'" 2>/dev/null | tr -d '\r')
assert_contains "pwsh/again with an empty line on stdin runs the line" "REPLAYED-42" "$out"

# again replays the line inside a function (_DenReplay), as snippet run does.
# Unlike bash/zsh's eval, which sets the shell's own variables, that keeps
# $global: and $env: changes but not a plain assignment. The docs say so.
echo "[pwsh] again runs the line inside a function: a plain \$x = ... is not kept, \$global: and \$env: are"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "
    function global:Read-Host { 'y' }
    \$x = 'old'
    Add-History -InputObject ([pscustomobject]@{
        CommandLine = '\$x = ''new''; \$global:g = ''set''; \$env:DEN_AGAIN_PROBE = ''set'''; ExecutionStatus = 'Completed'
        StartExecutionTime = [datetime]::Now; EndExecutionTime = [datetime]::Now
    })
    again 6>\$null
    \"x=\$x g=\$g env=\$env:DEN_AGAIN_PROBE\"
" 2>/dev/null | tr -d '\r')
assert_eq "pwsh/again: what stays in the session" "x=old g=set env=set" "$actual"
assert_eq "docs/README: pwsh again keeps only global variables" 'on PowerShell a variable or function the line makes is not kept unless it is global' \
    "$(grep -oF -- 'on PowerShell a variable or function the line makes is not kept unless it is global' "$DOTFILES/shell/README.md" | head -n 1)"
# The shell test image copies only shell/ and tests/shell/, not COMMANDS.md.
if [ -f "$DOTFILES/COMMANDS.md" ]; then
    assert_eq "docs/COMMANDS: pwsh again runs the line inside a function" 'On pwsh, `again` runs the line inside a function' \
        "$(grep -oF -- 'On pwsh, `again` runs the line inside a function' "$DOTFILES/COMMANDS.md" | head -n 1)"
else
    echo "  SKIP: docs/COMMANDS pwsh again paragraph (no COMMANDS.md in $DOTFILES)"
fi

# back N>1 is supported now (browser-style history); with nothing recorded
# yet it reports the empty history instead of "only N=1".
echo "[pwsh] back 2 with no history"
err=$(run_pwsh_stderr "$FUNCTIONS_PS1_COMBINED" "back -N 2")
assert_contains "pwsh/back 2 with no history" "history has 0 back entries" "$err"

echo "[pwsh] back returns to the previous directory"
actual=$(run_pwsh "$FUNCTIONS_PS1_COMBINED" "cd '$WORK'; cd /; back *>\$null; (Get-Location).Path" 2>/dev/null | tr -d '\r')
assert_eq "pwsh/back previous dir" "$WORK" "$actual"

# --- directory history: back / fwd (browser-style) ---
# Same fixture as the bash/zsh cases: a fresh pwsh in $DH/start with HOME=$DH.
# pwsh records moves at the prompt (init.ps1 installs _DenDirHookPrompt), and
# den's navigation commands record at once when typed there. A command at the
# top level of -Command counts as typed (CommandOrigin Runspace, as at an
# interactive prompt); a case that needs the prompt installs the hook and calls
# `prompt` where one would come.
setup_dirhist

# dh_pwsh <commands> - stdout; dh_pwsh_err <commands> - stderr (one line, so
# errors show as "<function>: <message>"). back/fwd errors are terminating, so
# `try { ... } catch { 'failed' }` lets a case go on to check where it stayed.
dh_pwsh() {
    (cd "$DH/start" && HOME="$DH" pwsh -NoProfile -NonInteractive -Command ". '$FUNCTIONS_PS1_COMBINED'; $1" 2>/dev/null | tr -d '\r')
}
dh_pwsh_err() {
    (cd "$DH/start" && HOME="$DH" pwsh -NoProfile -NonInteractive -Command ". '$FUNCTIONS_PS1_COMBINED'; $1" 2>&1 >/dev/null |
        sed 's/\x1b\[[0-9;]*m//g' | tr -d '\r')
}

echo "[pwsh] back N / fwd N"
out=$(dh_pwsh "cd '$DH/a'; cd '$DH/b'; Set-Location '$DH/c'; back 2; (Get-Location).Path; fwd; (Get-Location).Path; fwd; (Get-Location).Path")
assert_eq "pwsh/back 2, fwd, fwd" "$DH/a
$DH/b
$DH/c" "$out"
out=$(dh_pwsh "cd '$DH/a'; cd '$DH/b'; back 2; fwd 2; (Get-Location).Path")
assert_eq "pwsh/back 2 then fwd 2 returns" "$DH/b" "$out"

echo "[pwsh] back -l"
out=$(dh_pwsh "cd '$DH'; cd /; cd '$DH/b'; cd '$DH/c'; back 2; back -l")
assert_eq "pwsh/back -l lists back, current and forward" "  2  ~/start
  1  ~
  *  /
 +1  ~/b
 +2  ~/c" "$out"

echo "[pwsh] a consecutive duplicate is recorded once"
out=$(dh_pwsh "cd '$DH/a'; cd '$DH/a'; Set-Location .; back -l")
assert_eq "pwsh/no consecutive duplicates" "  1  ~/start
  *  ~/a" "$out"

echo "[pwsh] a new move clears the forward list"
out=$(dh_pwsh "cd '$DH/a'; cd '$DH/b'; back; cd '$DH/c'; try { fwd } catch { 'failed' }; (Get-Location).Path")
assert_eq "pwsh/new move clears forward (stays)" "failed
$DH/c" "$out"
err=$(dh_pwsh_err "cd '$DH/a'; cd '$DH/b'; back; cd '$DH/c'; fwd")
assert_eq "pwsh/new move clears forward (message)" "fwd: history has 0 forward entries, cannot go forward 1" "$err"

echo "[pwsh] N larger than the history"
out=$(dh_pwsh "cd '$DH/a'; cd '$DH/b'; try { back 5 } catch { 'failed' }; (Get-Location).Path")
assert_eq "pwsh/back 5 stays" "failed
$DH/b" "$out"
dh_pwsh "cd '$DH/a'; back 5" >/dev/null
assert_eq "pwsh/back 5 exits 1" "1" "$?"
err=$(dh_pwsh_err "cd '$DH/a'; cd '$DH/b'; back 5")
assert_eq "pwsh/back 5 says how many" "back: history has 2 back entries, cannot go back 5" "$err"
err=$(dh_pwsh_err "cd '$DH/a'; back 99999999999999999999")
assert_eq "pwsh/back huge N" "back: history has 1 back entry, cannot go back 99999999999999999999" "$err"

echo "[pwsh] N not a positive integer"
for bad in abc 01; do
    err=$(dh_pwsh_err "back $bad")
    assert_eq "pwsh/back $bad usage" "back: usage: [N | -l | -i]  (N=positive integer, default 1)" "$err"
done
err=$(dh_pwsh_err "fwd 0")
assert_eq "pwsh/fwd 0 usage" "fwd: usage: [N]  (N=positive integer, default 1)" "$err"
dh_pwsh "fwd 0" >/dev/null
assert_eq "pwsh/fwd 0 exits 1" "1" "$?"

echo "[pwsh] a target that no longer exists is dropped"
out=$(dh_pwsh "cd '$DH/a'; cd '$DH/b'; Remove-Item '$DH/a'; try { back } catch { 'failed' }; (Get-Location).Path; back -l")
assert_eq "pwsh/removed target dropped, stays put" "failed
$DH/b
  1  ~/start
  *  ~/b" "$out"
mkdir -p "$DH/a"
err=$(dh_pwsh_err "cd '$DH/a'; cd '$DH/b'; Remove-Item '$DH/a'; back")
assert_eq "pwsh/removed target message" "back: $DH/a no longer exists, dropped from history" "$err"
mkdir -p "$DH/a"
out=$(dh_pwsh "cd '$DH/a'; cd '$DH/b'; cd '$DH/c'; back 2; Remove-Item '$DH/b'; try { fwd } catch { 'failed' }; (Get-Location).Path; back -l")
assert_eq "pwsh/removed forward target dropped, stays put" "failed
$DH/a
  1  ~/start
  *  ~/a
 +1  ~/c" "$out"
mkdir -p "$DH/b"
err=$(dh_pwsh_err "cd '$DH/a'; cd '$DH/b'; cd '$DH/c'; back 2; Remove-Item '$DH/b'; fwd")
assert_eq "pwsh/removed forward target message" "fwd: $DH/b no longer exists, dropped from history" "$err"
mkdir -p "$DH/b"

echo "[pwsh] Push-Location / Pop-Location are recorded at the prompt"
out=$(dh_pwsh "_DenDirHookPrompt; Push-Location '$DH/a'; \$null = prompt; Push-Location '$DH/b'; \$null = prompt; Pop-Location; \$null = prompt; back -l")
assert_eq "pwsh/Push-Location and Pop-Location recorded" "  3  ~/start
  2  ~/a
  1  ~/b
  *  ~/a" "$out"

echo "[pwsh] the back list keeps 50 entries"
out=$(dh_pwsh "_DenDirHookPrompt; 1..30 | ForEach-Object { Set-Location '$DH/a'; \$null = prompt; Set-Location '$DH/b'; \$null = prompt }; @(back -l).Count")
assert_eq "pwsh/back list capped at 50" "51" "$out"

echo "[pwsh] back -i picks an entry with fzf"
out=$(dh_pwsh "\$env:PATH = '$DH/fzfbin:' + \$env:PATH; \$env:FZF_PICK = '2'; cd '$DH/a'; cd '$DH/b'; cd '$DH/c'; back -i; (Get-Location).Path; \$env:FZF_PICK = '+2'; back -i; (Get-Location).Path; \$env:FZF_PICK = '*'; back -i; (Get-Location).Path")
assert_eq "pwsh/back -i back, forward, current" "$DH/a
$DH/c
$DH/c" "$out"
err=$(dh_pwsh_err "\$env:PATH = '$DH/nobin'; back -i")
assert_contains "pwsh/back -i without fzf" "back: fzf is not installed." "$err"
dh_pwsh "\$env:PATH = '$DH/nobin'; back -i" >/dev/null
assert_eq "pwsh/back -i without fzf exits 1" "1" "$?"

# LocationChangedAction also fires for every move a script makes, so den does
# not hook it; a handler set before den loads stays as it was and keeps running.
echo "[pwsh] LocationChangedAction is left alone"
out=$(cd "$DH/start" && HOME="$DH" pwsh -NoProfile -NonInteractive -Command "\$global:hits = 0; \$ExecutionContext.InvokeCommand.LocationChangedAction = { \$global:hits++ }; \$before = \$ExecutionContext.InvokeCommand.LocationChangedAction; . '$FUNCTIONS_PS1_COMBINED'; \"kept=\$([object]::ReferenceEquals(\$before, \$ExecutionContext.InvokeCommand.LocationChangedAction))\"; cd '$DH/a'; cd '$DH/b'; back; \"hits=\$global:hits\"; (Get-Location).Path" 2>/dev/null | tr -d '\r')
assert_eq "pwsh/LocationChangedAction not replaced, still runs" "kept=True
hits=3
$DH/a" "$out"

# The prompt is the recorder on every PowerShell (Windows PowerShell 5.1 has no
# LocationChangedAction at all); init.ps1 wraps starship's prompt with it.
echo "[pwsh] prompt hook"
out=$(dh_pwsh "function global:prompt { 'st=' + \$global:? }; _DenDirHookPrompt; _DenDirHookPrompt; Set-Location '$DH/a'; \$null = prompt; Set-Location '$DH/b'; \$null = prompt; Get-Item '$DH/missing' -ErrorAction SilentlyContinue; prompt; \$null = 1; prompt; back -l")
assert_eq "pwsh/prompt hook records, keeps \$?, wraps once" "st=False
st=True
  2  ~/start
  1  ~/a
  *  ~/b" "$out"
out=$(dh_pwsh "_DenDirHookPrompt; cd '$DH/a'; cd '$DH/b'; back; \$null = prompt; fwd; (Get-Location).Path")
assert_eq "pwsh/prompt does not record back as a new move" "$DH/b" "$out"
# VS Code's shell integration wraps the prompt once, after the profile, and
# calls the prompt it found there (den's wrapper); `. $PROFILE` then hooks den
# again, around VS Code's wrapper. Each den wrapper calls the prompt it wrapped
# itself: when both read the prompt to call from one shared variable, the older
# one called VS Code's wrapper again, which called it again, until the call
# depth overflowed after half a minute. The stand-in for VS Code's wrapper fails
# at once when it is entered a second time within one prompt.
echo "[pwsh] prompt hook again around another program's wrapper"
out=$(dh_pwsh "function global:prompt { 'base>' }; _DenDirHookPrompt
    \$global:vsOld = \$function:prompt; \$global:vsIn = \$false
    function global:prompt { if (\$global:vsIn) { throw 'entered twice' }; \$global:vsIn = \$true; try { 'vs:' + \$global:vsOld.Invoke() } finally { \$global:vsIn = \$false } }
    _DenDirHookPrompt; Set-Location '$DH/a'; try { prompt } catch { 'failed: ' + \$_.Exception.Message }; back -l")
assert_eq "pwsh/prompt hooked again around VS Code's wrapper runs each once" "vs:base>
  1  ~/start
  *  ~/a" "$out"

# Only where the session is at each prompt counts, as with bash's
# PROMPT_COMMAND: moves on the way there (several Set-Location on one line, the
# moves a script or a function makes, den's cd among them) are not history.
echo "[pwsh] moves between two prompts count once"
out=$(dh_pwsh "_DenDirHookPrompt; cd '$DH/a'; cd '$DH/b'; Set-Location '$DH/c'; Set-Location '$DH/start'; \$null = prompt; back -l")
assert_eq "pwsh/Set-Location twice on one line is one move" "  3  ~/start
  2  ~/a
  1  ~/b
  *  ~/start" "$out"
mkdir -p "$DH/scr"
printf '%s\n' 'Push-Location $PSScriptRoot' 'try {} finally { Pop-Location }' > "$DH/scr/pushpop.ps1"
out=$(dh_pwsh "_DenDirHookPrompt; cd '$DH/a'; cd ../b; back; \$null = prompt; & '$DH/scr/pushpop.ps1'; \$null = prompt; back -l; fwd; (Get-Location).Path")
assert_eq "pwsh/script Push-Location, Pop-Location leave the history" "  1  ~/start
  *  ~/a
 +1  ~/b
$DH/b" "$out"
printf '%s\n' 'Set-Location $PSScriptRoot' 'cd ../a' 'Push-Location ../b' 'mkcd ../c' > "$DH/scr/net.ps1"
out=$(dh_pwsh "_DenDirHookPrompt; cd '$DH/b'; & '$DH/scr/net.ps1'; \$null = prompt; back -l")
assert_eq "pwsh/script ending elsewhere is one move" "  2  ~/start
  1  ~/b
  *  ~/c" "$out"
out=$(dh_pwsh "function global:proj { cd '$DH/a'; mkcd '$DH/b'; up }; proj; back -l")
assert_eq "pwsh/function's den cd, mkcd, up are one move" "  1  ~/start
  *  ~" "$out"

# Typed at the prompt, each den navigation command records its move at once;
# the Set-Location after them only shows up through back -l. `.1` is called as
# `& '.1'`: a bare .1 is the number 0.1 to PowerShell.
echo "[pwsh] den's navigation commands typed at the prompt record at once"
out=$(dh_pwsh "mkcd '$DH/a/n/m'; up; & '.1'; ..; Set-Location '$DH/c'; back -l")
assert_eq "pwsh/mkcd, up, .1, .. each recorded" "  5  ~/start
  4  ~/a/n/m
  3  ~/a/n
  2  ~/a
  1  ~
  *  ~/c" "$out"
rm -rf "$DH/a/n"
# The same for zd, zdi, cdi, cdf and y, each through a stub: __zoxide_z /
# __zoxide_zi just Set-Location, fzf is the fixture's stub (fd is left off PATH
# so cdf lists full paths), and yazi writes $YAZI_CWD to its --cwd-file.
mkdir -p "$DH/c/d" "$DH/ybin"
cat > "$DH/ybin/yazi" <<'STUB'
#!/bin/sh
for a; do
    case $a in --cwd-file=*) printf '%s\n' "$YAZI_CWD" > "${a#--cwd-file=}" ;; esac
done
STUB
chmod +x "$DH/ybin/yazi"
out=$(dh_pwsh "\$env:PATH = '$DH/fzfbin:$DH/ybin'; function global:__zoxide_z { Set-Location @args }; function global:__zoxide_zi { Set-Location @args }; zd '$DH/a'; zdi '$DH/b'; cdi '$DH/c'; \$env:FZF_PICK = '$DH/c/d'; cdf; \$env:YAZI_CWD = '$DH/a'; y; Set-Location '$DH/start'; back -l")
assert_eq "pwsh/zd, zdi, cdi, cdf, y each recorded" "  6  ~/start
  5  ~/a
  4  ~/b
  3  ~/c
  2  ~/c/d
  1  ~/a
  *  ~/start" "$out"
rm -rf "$DH/c/d"

# cdf, mkcd and y move with Set-Location -LiteralPath: [ ] in a directory name
# (Next.js app/[slug]) are not wildcards. Read as wildcards, such a directory
# was "not found", or a sibling that the brackets match (c for [cd]) was
# entered instead. The same fzf and yazi stubs; each line is where the command
# left the session, and each starts from $DH/w.
echo "[pwsh] cdf, mkcd and y take [ ] in a path literally"
mkdir -p "$DH/w/c" "$DH/w/[cd]" "$DH/w/app/[slug]"
out=$(dh_pwsh "\$env:PATH = '$DH/fzfbin:$DH/ybin'; foreach (\$p in '[cd]', 'app/[slug]') { Set-Location -LiteralPath '$DH/w'; \$env:FZF_PICK = '$DH/w/' + \$p; cdf; (Get-Location).Path }; foreach (\$p in '[cd]', 'app/[slug]') { Set-Location -LiteralPath '$DH/w'; \$env:YAZI_CWD = '$DH/w/' + \$p; y; (Get-Location).Path }" | sed "s|$DH/w|~w|")
assert_eq "pwsh/cdf and y enter [cd] and app/[slug]" "~w/[cd]
~w/app/[slug]
~w/[cd]
~w/app/[slug]" "$out"
rm -rf "$DH/w/[cd]"
out=$(dh_pwsh "foreach (\$p in '[cd]', 'app/[new] dir') { Set-Location -LiteralPath '$DH/w'; mkcd \$p; (Get-Location).Path }; Set-Location -LiteralPath '$DH/w'; mkcd -Name named; (Get-Location).Path" | sed "s|$DH/w|~w|")
assert_eq "pwsh/mkcd makes and enters [cd] and app/[new] dir; -Name still works" "~w/[cd]
~w/app/[new] dir
~w/named" "$out"
# Tab completion escapes [ ] for a parameter named anything but LiteralPath
# ('./app/`[slug`]'), and New-Item then made a directory with backticks in its
# name; mkcd's parameter is named LiteralPath, so it completes as it is.
out=$(dh_pwsh "Set-Location -LiteralPath '$DH/w'; (TabExpansion2 -inputScript 'mkcd app/[s' -cursorColumn 11).CompletionMatches.CompletionText")
assert_eq "pwsh/mkcd completes app/[slug] without escapes" "./app/[slug]" "$out"
rm -rf "$DH/w"

# fzf prints its pick as UTF-8, and cdf reads it as UTF-8 whatever
# [Console]::OutputEncoding is (on Windows the console's code page: 932 on
# Japanese Windows); read in 932, 資料 came back garbled and was not found. It
# also pipes the list into fzf as UTF-8, where Windows PowerShell 5.1's
# $OutputEncoding is ASCII (so fzf got ? for each such character). Both are set
# before cdf here, and must be the same after it. fd is off PATH, so cdf pipes
# the list itself.
echo "[pwsh] cdf reads and writes fzf's text as UTF-8"
mkdir -p "$DH/w/資料"
out=$(dh_pwsh "\$env:PATH = '$DH/fzfbin'; [Text.Encoding]::RegisterProvider([Text.CodePagesEncodingProvider]::Instance); \$env:FZF_PICK = '$DH/w/資料'
    [Console]::OutputEncoding = [Text.Encoding]::GetEncoding(932); Set-Location -LiteralPath '$DH/w'; cdf; 'console 932: ' + ((Get-Location).Path -eq \$env:FZF_PICK) + ' ' + [Console]::OutputEncoding.CodePage
    [Console]::OutputEncoding = [Text.UTF8Encoding]::new(\$false); \$OutputEncoding = [Text.Encoding]::ASCII; Set-Location -LiteralPath '$DH/w'; cdf; 'pipe ASCII: ' + ((Get-Location).Path -eq \$env:FZF_PICK) + ' ' + \$OutputEncoding.WebName")
assert_eq "pwsh/cdf reaches 資料 under a 932 console and an ASCII pipe, and leaves both" "console 932: True 932
pipe ASCII: True us-ascii" "$out"
# yazi writes its directory as UTF-8, which Get-Content reads in the ANSI code
# page on Windows PowerShell 5.1; a Latin-1 default stands in for that here.
echo "[pwsh] y reads yazi's directory as UTF-8"
out=$(dh_pwsh "\$env:PATH = '$DH/ybin'; \$PSDefaultParameterValues['Get-Content:Encoding'] = 'Latin1'; \$env:YAZI_CWD = '$DH/w/資料'; y; (Get-Location).Path -eq \$env:YAZI_CWD")
assert_eq "pwsh/y reaches 資料 when Get-Content defaults to another encoding" "True" "$out"
rm -rf "$DH/w"

# init.ps1 installs the recorder: it wraps the prompt after starship's init has
# replaced it. A stub starship stands in for the real one, and HOME /
# XDG_DATA_HOME / _ZO_DATA_DIR point into the fixture, so the init cache and
# the database that a real zoxide adds to (den's wrapper runs its hook) stay
# there, never over the user's own.
echo "[pwsh] init.ps1 wraps starship's prompt with the recorder"
mkdir -p "$DH/stbin" "$DH/.local/share"
cat > "$DH/stbin/starship" <<'STUB'
#!/bin/sh
printf '%s\n' 'function global:prompt { "stub:$($global:?)>" }'
STUB
chmod +x "$DH/stbin/starship"
dh_pwsh_init() {
    (cd "$DH/start" && HOME="$DH" XDG_DATA_HOME="$DH/.local/share" _ZO_DATA_DIR="$DH/.local/share/zoxide" \
        PATH="$DH/stbin:$PATH" \
        pwsh -NoProfile -NonInteractive -Command ". '$DOTFILES/shell/pwsh/init.ps1'; $1" 2>/dev/null | tr -d '\r')
}
# The prompt den's wrapper calls is the $wrapped that its closure holds.
DH_WRAPPED="\$global:_DenDirPrompt.Module.SessionState.PSVariable.GetValue('wrapped')"
out=$(dh_pwsh_init "\$function:prompt -eq \$global:_DenDirPrompt; \"\$($DH_WRAPPED)\".Trim(); Get-Item '$DH/missing' -ErrorAction SilentlyContinue; prompt")
assert_eq "pwsh/init.ps1 prompt is den's wrapper around starship's, which still gets \$?" 'True
"stub:$($global:?)>"
stub:False>' "$out"
out=$(dh_pwsh_init "Set-Location '$DH/a'; \$null = prompt; Set-Location '$DH/b'; \$null = prompt; back; \$null = prompt; & '$DH/scr/pushpop.ps1'; \$null = prompt; back -l; fwd; (Get-Location).Path")
assert_eq "pwsh/init.ps1 prompt records moves, not a script's Push-/Pop-Location" "  1  ~/start
  *  ~/a
 +1  ~/b
$DH/b" "$out"

# On PowerShell zoxide learns a directory only from its prompt hook: its init
# (functions.ps1, before starship) wraps the prompt to call __zoxide_hook, and
# starship's init replaces the prompt without calling that wrapper, so den's
# wrapper calls the hook itself. The stub zoxide prints the part of zoxide
# 0.10's `init powershell --no-cmd` that learns (the hook and the prompt wrapper
# that calls it, verbatim) and logs each `zoxide add`.
echo "[pwsh] zoxide learns moves behind starship's prompt"
mkdir -p "$DH/zobin" "$DH/stexit"
cat > "$DH/zobin/zoxide" <<'STUB'
#!/bin/sh
if [ "$1" = add ]; then printf '%s\n' "$*" >> "$ZO_ADDS"; exit 0; fi
[ "$1" = init ] || exit 0
cat <<'INIT'
function global:__zoxide_pwd {
    $cwd = Microsoft.PowerShell.Management\Get-Location
    if ($cwd.Provider.Name -eq "FileSystem") {
        $cwd.ProviderPath
    }
}
$global:__zoxide_oldpwd = __zoxide_pwd
function global:__zoxide_hook {
    $result = __zoxide_pwd
    if ($result -ne $global:__zoxide_oldpwd) {
        if ($null -ne $result) {
            zoxide add "--" $result
        }
        $global:__zoxide_oldpwd = $result
    }
}
$global:__zoxide_hooked = (Microsoft.PowerShell.Utility\Get-Variable __zoxide_hooked -ErrorAction Ignore -ValueOnly)
if ($global:__zoxide_hooked -ne 1) {
    $global:__zoxide_hooked = 1
    $global:__zoxide_prompt_old = $function:prompt

    function global:prompt {
        if ($null -ne $__zoxide_prompt_old) {
            & $__zoxide_prompt_old
        }
        $null = __zoxide_hook
    }
}
INIT
STUB
chmod +x "$DH/zobin/zoxide"
# A starship whose prompt shows the $LASTEXITCODE it was handed, too
cat > "$DH/stexit/starship" <<'STUB'
#!/bin/sh
printf '%s\n' 'function global:prompt { "stub:$($global:?):$($global:LASTEXITCODE)>" }'
STUB
chmod +x "$DH/stexit/starship"
# dh_pwsh_zo <PATH> <commands> - dh_pwsh_init with the stub zoxide first on
# <PATH> and a fresh init cache; each `zoxide add` follows the output, with $DH
# shown as ~.
dh_pwsh_zo() {
    local pwsh_bin
    pwsh_bin=$(command -v pwsh)
    rm -rf "$DH/zodata" "$DH/zo.log"
    mkdir -p "$DH/zodata"
    (cd "$DH/start" && HOME="$DH" XDG_DATA_HOME="$DH/zodata" ZO_ADDS="$DH/zo.log" PATH="$DH/zobin:$1" \
        "$pwsh_bin" -NoProfile -NonInteractive -Command ". '$DOTFILES/shell/pwsh/init.ps1'; $2" 2>/dev/null | tr -d '\r')
    if [ -f "$DH/zo.log" ]; then sed "s|$DH|~|" "$DH/zo.log"; fi
}
# A move is added once, however many prompts follow it, and still once after a
# reload (init.ps1 sourced again: starship's init replaces den's wrapper, which
# then wraps the new prompt).
out=$(dh_pwsh_zo "$DH/stbin:$PATH" "\"hooked=\$global:__zoxide_hooked\"; Set-Location '$DH/a'; \$null = prompt; \$null = prompt; Set-Location '$DH/b'; \$null = prompt; . '$DOTFILES/shell/pwsh/init.ps1'; \$null = prompt; Set-Location '$DH/c'; \$null = prompt; \$null = prompt")
assert_eq "pwsh/zoxide adds each move once behind starship's prompt, and after a reload" "hooked=1
add -- ~/a
add -- ~/b
add -- ~/c" "$out"
out=$(dh_pwsh_zo "$DH/stexit:$PATH" "Set-Location '$DH/a'; sh -c 'exit 3'; prompt; \"after=\$LASTEXITCODE\"")
assert_eq "pwsh/zoxide's add keeps the \$? and \$LASTEXITCODE starship sees" "stub:False:3>
after=3
add -- ~/a" "$out"
# Without starship zoxide's own wrapper survives inside den's: its hook call
# after den's adds nothing, and a reload leaves one den wrapper.
out=$(dh_pwsh_zo "$(path_without starship)" "\"zoxide's wrapper kept: \$(\"\$($DH_WRAPPED)\" -match '__zoxide_hook')\"; Set-Location '$DH/a'; \$null = prompt; \$null = prompt; Set-Location '$DH/b'; \$null = prompt; . '$DOTFILES/shell/pwsh/init.ps1'; _DenDirHookPrompt; Set-Location '$DH/c'; (prompt).Trim(); back -l")
assert_eq "pwsh/zoxide adds each move once without starship, and one wrapper after a reload" "zoxide's wrapper kept: True
PS $DH/c>
  3  ~/start
  2  ~/a
  1  ~/b
  *  ~/c
add -- ~/a
add -- ~/b
add -- ~/c" "$out"
# The real zoxide, where installed, against the stub starship
if command -v zoxide >/dev/null 2>&1; then
    rm -rf "$DH/zodata" "$DH/zoreal"
    mkdir -p "$DH/zodata" "$DH/zoreal"
    out=$(cd "$DH/start" && HOME="$DH" XDG_DATA_HOME="$DH/zodata" _ZO_DATA_DIR="$DH/zoreal" PATH="$DH/stbin:$PATH" \
        pwsh -NoProfile -NonInteractive -Command ". '$DOTFILES/shell/pwsh/init.ps1'; Set-Location '$DH/a'; \$null = prompt; Set-Location '$DH/b'; \$null = prompt; zoxide query -l | Sort-Object" 2>/dev/null | tr -d '\r')
    assert_eq "pwsh/real zoxide learns moves behind starship's prompt" "$DH/a
$DH/b" "$out"
else
    echo "  SKIP: pwsh/real zoxide behind starship's prompt (zoxide not installed)"
fi
# Without zoxide there is no hook to run: a prompt after a move shows the
# prompt, with nothing on stderr and nothing new in $Error.
out=$(pwsh_bin=$(command -v pwsh); nozo_path=$(path_without zoxide)
    cd "$DH/start" && HOME="$DH" XDG_DATA_HOME="$DH/.local/share" PATH="$DH/stbin:$nozo_path" \
    "$pwsh_bin" -NoProfile -NonInteractive -Command ". '$DOTFILES/shell/pwsh/init.ps1'; \"zoxide: \$([bool](Get-Command zoxide -ErrorAction Ignore))\"; Set-Location '$DH/a'; \$n = \$Error.Count; prompt; \"new errors: \$(\$Error.Count - \$n)\"" 2>&1 | tr -d '\r')
assert_eq "pwsh/init.ps1 prompt without zoxide shows no error" "zoxide: False
stub:True>
new errors: 0" "$out"

# init.ps1's history handler keeps again/sagain out of the history and hands
# every other line to the handler PSReadLine had: on PSReadLine 2.2+ the default
# one, which answers MemoryOnly (kept out of the history file) for a line that
# looks like it holds a secret. Loading init.ps1 a second time keeps that
# handler, not den's own. PSReadLine loads first, as in an interactive session.
echo "[pwsh] init.ps1's history handler keeps PSReadLine's secret filter"
HIST_PS1="$TESTTMP/history_handler.ps1"
cat > "$HIST_PS1" <<'PS1'
param([string]$Den)
Import-Module PSReadLine
if ((Get-Module PSReadLine).Version -lt [version]'2.2') { 'SKIP'; return }
$pre = (Get-PSReadLineOption).AddToHistoryHandler
. (Join-Path $Den 'init.ps1')
. (Join-Path $Den 'init.ps1')
$h = (Get-PSReadLineOption).AddToHistoryHandler
foreach ($l in '$env:GITHUB_TOKEN = "ghp_probe"', '$password = "hunter2"',
    'ConvertTo-SecureString "p" -AsPlainText -Force', 'Get-Date', 'again 2', '  sagain') {
    "$($h.Invoke($l))"
}
"kept: $([object]::ReferenceEquals($pre, $global:_DenPrevHistoryHandler))"
PS1
out=$(cd "$DH/start" && HOME="$DH" XDG_DATA_HOME="$DH/.local/share" PATH="$DH/stbin:$PATH" \
    pwsh -NoProfile -NonInteractive -File "$HIST_PS1" "$DOTFILES/shell/pwsh" 2>/dev/null | tr -d '\r')
if [ "$out" = SKIP ]; then
    echo "  SKIP: pwsh/init.ps1 history handler (PSReadLine before 2.2 has no secret filter)"
else
    assert_eq "pwsh/init.ps1 history handler keeps secrets out of the file and drops again" "MemoryOnly
MemoryOnly
MemoryOnly
MemoryAndFile
False
False
kept: True" "$out"
fi

# A line that runs proxy add with a url that holds a password is kept in memory
# only (out of the history file), whether the handler before den's is
# PSReadLine's default one or a user's own; a line that handler leaves out stays
# out, and a proxy line without a password, or a line that only names proxy and
# add, gets that handler's answer.
echo "[pwsh] init.ps1's history handler keeps a proxy password out of the file"
HIST_PROXY_PS1="$TESTTMP/history_proxy.ps1"
cat > "$HIST_PROXY_PS1" <<'PS1'
param([string]$Den, [string]$User)
Import-Module PSReadLine
if ((Get-Module PSReadLine).Version -lt [version]'2.2') { 'SKIP'; return }
if ($User) {
    Set-PSReadLineOption -AddToHistoryHandler { param($l) if ($l -match 'mine') { return $false }; return $true }
}
. (Join-Path $Den 'init.ps1')
$h = (Get-PSReadLineOption).AddToHistoryHandler
foreach ($l in "proxy add c 'http://al:S3cr3t@p.corp:8080'", 'Proxy  Add c al:pw@p:1',
    "proxy add mine 'http://al:pw@p:1'", 'proxy add u http://bob@p:1', 'proxy add h http://p:3128 .corp',
    "cd ~/proxy; git add .; git commit -m 'fix: x'; git push git@github.com:me/proxy.git", 'echo mine', 'again') {
    "$($h.Invoke($l))"
}
PS1
for who in default user; do
    out=$(cd "$DH/start" && HOME="$DH" XDG_DATA_HOME="$DH/.local/share" PATH="$DH/stbin:$PATH" \
        pwsh -NoProfile -NonInteractive -File "$HIST_PROXY_PS1" "$DOTFILES/shell/pwsh" "$([ "$who" = user ] && echo 1)" 2>/dev/null | tr -d '\r')
    if [ "$out" = SKIP ]; then
        echo "  SKIP: pwsh/init.ps1 history handler and proxy passwords (PSReadLine before 2.2)"
    elif [ "$who" = default ]; then
        assert_eq "pwsh/init.ps1 history handler, PSReadLine's default before it: a proxy password is kept in memory only" "MemoryOnly
MemoryOnly
MemoryOnly
MemoryAndFile
MemoryAndFile
MemoryAndFile
MemoryAndFile
False" "$out"
    else
        assert_eq "pwsh/init.ps1 history handler, the user's before it: a proxy password is kept in memory only" "MemoryOnly
MemoryOnly
False
True
True
True
False
False" "$out"
    fi
done

# =============================================================================
# Stderr format tests — Write-Error double-prefix prevention
# =============================================================================
echo ""
echo "================================================"
echo "  Testing stderr format (no double-prefix)"
echo "================================================"
# These cases go through run_pwsh_stderr_oneline on purpose: see the runner's
# comment in helpers.sh. With the multi-line run_pwsh_stderr the forbidden
# "<fn>: <fn>:" shape is split across two lines and every assertion below
# passes whether or not the bug is present.

echo "[pwsh] digest usage stderr"
err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_COMBINED" "digest sha256")
assert_contains "pwsh/digest stderr has usage" "usage:" "$err"
assert_not_contains "pwsh/digest no double prefix" "digest: digest:" "$err"
run_pwsh "$FUNCTIONS_PS1_COMBINED" "digest sha256" >/dev/null 2>&1
assert_eq "pwsh/digest usage exits 1" "1" "$?"

echo "[pwsh] mkcd usage stderr"
err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_COMBINED" "mkcd")
assert_contains "pwsh/mkcd stderr has usage" "usage:" "$err"
assert_not_contains "pwsh/mkcd no double prefix" "mkcd: mkcd:" "$err"

echo "[pwsh] again usage stderr"
err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_COMBINED" "again -N 0")
assert_contains "pwsh/again stderr has usage" "usage:" "$err"
assert_not_contains "pwsh/again no double prefix" "again: again:" "$err"

echo "[pwsh] back usage stderr"
err=$(run_pwsh_stderr_oneline "$FUNCTIONS_PS1_COMBINED" "back -N 0")
assert_contains "pwsh/back stderr has usage" "usage:" "$err"
assert_not_contains "pwsh/back no double prefix" "back: back:" "$err"

# =============================================================================
# cmd: the directory-history promptfilter in starship.lua (Lua, stubbed Clink)
# =============================================================================
# cmd and Clink cannot run here, but the filter is plain Lua: load starship.lua
# against a stub of the Clink calls it makes and drive it prompt by prompt. The
# shim() below does what back.cmd does to the lists: back N takes the Nth entry
# from the END of _DEN_DIRBACK (stored farthest first), fwd N the Nth of
# _DEN_DIRFWD, then it changes directory and leaves its note in _DEN_DIRNAV.
echo ""
echo "================================================"
echo "  Testing starship.lua (cmd) directory history with Lua"
echo "================================================"

LUA_BIN=$(command -v lua5.4 || command -v lua5.3 || command -v lua || true)
if [ -z "$LUA_BIN" ]; then
    echo "  SKIP: cmd/directory history filter (no lua interpreter)"
else
    cat > "$WORK/dirhist_harness.lua" <<'LUA'
local env = { LOCALAPPDATA = "C:\\L", PATH = "", STARSHIP_CPU_INTEL = "stub",
              _DEN_DIRBACK = "C:\\old", _DEN_DIRFWD = "C:\\old", _DEN_DIRNAV = "back:1" }
local cwd = "C:\\start"
local gone = {}
settings = { set = function() end }
os.getenv = function(n) return env[n] end
os.setenv = function(n, v) env[n] = v; return true end
os.getcwd = function() return cwd end
os.isdir = function(p) return not gone[p:lower()] end
os.execute = function() return true end
local filters = {}
clink = { promptfilter = function() local f = {}; filters[#filters + 1] = f; return f end }
dofile(arg[1])

local function prompt() for _, f in ipairs(filters) do f:filter("") end end
local function state(label)
    print(label .. ": back=" .. (env._DEN_DIRBACK or "") .. " fwd=" .. (env._DEN_DIRFWD or "")
        .. " nav=" .. (env._DEN_DIRNAV or "") .. " oldpwd=" .. (env._OLDPWD or ""))
end
local function cd(d) cwd = d; prompt() end
local function shim(cmd, n)
    local t = {}
    for x in ((cmd == "back" and env._DEN_DIRBACK or env._DEN_DIRFWD) or ""):gmatch("[^|]+") do
        t[#t + 1] = x
    end
    local target = t[cmd == "back" and (#t - n + 1) or n]
    if gone[target:lower()] then
        env._DEN_DIRNAV = "drop" .. cmd .. ":" .. n
    else
        env._DEN_DIRNAV = cmd .. ":" .. n
        cwd = target
    end
    prompt()
end

state("load")
cd("C:\\a"); cd("C:\\b"); cd("C:\\c"); state("moves")
cd("c:\\C"); state("same dir, other case")
shim("back", 2); state("back 2")
shim("fwd", 1); state("fwd 1")
shim("back", 1); cd("C:\\d"); state("back 1, then a move")
gone["c:\\a"] = true; shim("back", 1); state("back 1 to a removed dir")
env._DEN_DIRNAV = "back:1"; prompt(); state("note without a move")
cd("C:\\e"); cd("C:\\f"); shim("back", 3); state("back 3")
gone["c:\\e"] = true; shim("fwd", 2); state("fwd 2 to a removed dir")
shim("fwd", 2); state("fwd 2 after the drop")
for i = 1, 30 do cd("C:\\a"); cd("C:\\b") end
local n = 0
for _ in env._DEN_DIRBACK:gmatch("[^|]+") do n = n + 1 end
print("entries after 60 moves: " .. n)
LUA
    out=$("$LUA_BIN" "$WORK/dirhist_harness.lua" "$DOTFILES/shell/cmd/starship.lua" 2>&1)
    assert_eq "cmd/filter lists: start empty, record, rotate, drop, cap" 'load: back= fwd= nav= oldpwd=
moves: back=C:\start|C:\a|C:\b fwd= nav= oldpwd=C:\b
same dir, other case: back=C:\start|C:\a|C:\b fwd= nav= oldpwd=C:\c
back 2: back=C:\start fwd=C:\b|c:\C nav= oldpwd=c:\C
fwd 1: back=C:\start|C:\a fwd=c:\C nav= oldpwd=C:\a
back 1, then a move: back=C:\start|C:\a fwd= nav= oldpwd=C:\a
back 1 to a removed dir: back=C:\start fwd= nav= oldpwd=C:\a
note without a move: back=C:\start fwd= nav= oldpwd=C:\a
back 3: back= fwd=C:\d|C:\e|C:\f nav= oldpwd=C:\f
fwd 2 to a removed dir: back= fwd=C:\d|C:\f nav= oldpwd=C:\f
fwd 2 after the drop: back=C:\start|C:\d fwd= nav= oldpwd=C:\start
entries after 60 moves: 25' "$out"
fi

echo "[pwsh] the pwsh runs above kept their caches in this suite's directory"
assert_pwsh_data_private "pwsh/LocalApplicationData in the suite's directory"

# =============================================================================
# Summary
# =============================================================================
print_summary "test_functions"
[ "$FAIL" -eq 0 ]
