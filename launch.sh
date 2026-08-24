#!/bin/sh
# Favorites Manager. A NextUI pak for browsing and editing a Favorites collection.
# Mike Cosentino
#
# Opens straight onto your favorites. A launches the game -- the pak resolves the
# emulator from the Roms folder's (TAG) exactly the way NextUI does, appends to
# Recently Played and starts gametimectl, so a game played from here is
# indistinguishable from one started off the home screen. X resumes NextUI's
# own last save state for the highlighted game, the same as X on NextUI's own
# home screen; it does nothing on a game with no state to resume.
#
# "Edit Favorites", pinned at the top of the list, opens edit mode: every
# Roms folder that has games in it, browsable, with A toggling a heart on the
# highlighted game. Toggles are written through to the favorites file
# immediately -- there is no save step to forget.
#
# The favorites file is a plain NextUI collection: one SD-card-relative path per
# line, eg. "/Roms/SNES (SFC)/Super Metroid.sfc". If the card already has a
# favorites-ish .txt in /mnt/SDCARD/Collections the pak adopts it, so the list is
# shared with NextUI's own Collections screen rather than duplicated. Otherwise
# it creates Collections/Favorites.txt -- but not until the first game is
# hearted, because an empty file would show up as an empty Collection.

PAK_DIR="$(cd "$(dirname "$0")" && pwd)" || PAK_DIR="$(dirname "$0")"
PAK_NAME="$(basename "$PAK_DIR")"
PAK_NAME="${PAK_NAME%.*}"

# NextUI launches this with no arguments; the maintenance commands at the bottom
# are run by hand over ssh, where output belongs on the terminal unadorned -- so
# the trace and the log redirect are both scoped to the NextUI path.
if [ $# -eq 0 ] && [ -n "$LOGS_PATH" ]; then
    rm -f "$LOGS_PATH/$PAK_NAME.txt"
    exec >>"$LOGS_PATH/$PAK_NAME.txt"
    exec 2>&1
    set -x
fi

###############################################################################
# Environment
###############################################################################

# $PLATFORM is set by NextUI when it launches a pak. The maintenance commands at
# the bottom are run by hand over ssh, where it is not set, so fall back to the
# pak's own location: paks are installed as Tools/<platform>/<name>.pak, which
# makes the parent directory's name the platform.
PLATFORM="${PLATFORM:-$(basename "$(dirname "$PAK_DIR")")}"

SDCARD_PATH="${SDCARD_PATH:-/mnt/SDCARD}"
ROMS_PATH="${ROMS_PATH:-$SDCARD_PATH/Roms}"
SYSTEM_PATH="${SYSTEM_PATH:-$SDCARD_PATH/.system/$PLATFORM}"
SHARED_USERDATA_PATH="${SHARED_USERDATA_PATH:-$SDCARD_PATH/.userdata/shared}"
COLLECTIONS_PATH="$SDCARD_PATH/Collections"
RECENT_PATH="$SHARED_USERDATA_PATH/.minui/recent.txt"
USERDATA_DIR="${USERDATA_PATH:-$SDCARD_PATH/.userdata/$PLATFORM}/$PAK_NAME"

# Some Brick firmwares report tg3040 but run the tg5040 binaries. Only the
# binary directory falls back -- $PLATFORM itself is left alone, because
# everything else (userdata, Emus, .system) is keyed off what NextUI reported.
BIN_DIR="$PAK_DIR/bin/$PLATFORM"
[ -d "$BIN_DIR" ] || BIN_DIR="$PAK_DIR/bin/tg5040"
export PATH="$BIN_DIR:$PATH"

# The badge drawn on hearted rows. minui-list hands the path to access(), so it
# has to be absolute -- a relative one would only resolve while the working
# directory happened to be right.
HEART_IMG="$PAK_DIR/resources/favorite.png"
[ -f "$HEART_IMG" ] || HEART_IMG=""

# Joins multiple Roms folders into one merged system row's path field.
# A control character rather than a path-legal one so it can never collide
# with a real folder or file name.
US="$(printf '\037')"

# Where the cursor was when the favorites screen was last drawn, so backing out
# of a game or out of edit mode lands on the row you left from.
FAV_SEL_NAME=""

# Set once resolve_fav_file has run.
FAV_FILE=""

CR="$(printf '\r')"

WORK_DIR="/tmp/$PAK_NAME.$$"
mkdir -p "$WORK_DIR" 2>/dev/null

cleanup() {
    killall minui-presenter >/dev/null 2>&1
    rm -rf "$WORK_DIR"
    rm -f /tmp/stay_awake
}

###############################################################################
# minui-presenter wrappers
###############################################################################

# $2 is a timeout in seconds; omit it for a message that stays up until
# something else kills the presenter.
show_message() {
    killall minui-presenter >/dev/null 2>&1
    if [ -z "$2" ]; then
        minui-presenter --message "$1" --message-alignment middle --timeout -1 &
    else
        minui-presenter --message "$1" --message-alignment middle --timeout "$2"
    fi
}

# Succeeds (exit 0) when the user picks the confirm button.
# $1=message $2=confirm label $3=cancel label
show_confirm() {
    killall minui-presenter >/dev/null 2>&1
    minui-presenter --message "$1" --message-alignment middle --timeout 0 \
        --confirm-show --confirm-text "${2:-Yes}" \
        --cancel-show --cancel-text "${3:-No}"
}

###############################################################################
# Shared awk library
#
# dispname() is a transcription of NextUI's getDisplayName() (workspace/all/
# common/utils.c), not an approximation of it: strip the directory, strip
# extensions of 2-4 characters repeatedly (so "game.p8.png" -> "game"), strip
# trailing parenthesised and bracketed groups from the right, trim. Matching it
# exactly is what makes a row here read the same as the same game on the home
# screen -- and getting it wrong is invisible until a name quietly disagrees.
###############################################################################

AWK_LIB='
function lastidx(s, c,   j) {
    for (j = length(s); j >= 1; j--) if (substr(s, j, 1) == c) return j
    return 0
}
function esc(s) {
    gsub(/\\/, "\\\\", s); gsub(/"/, "\\\"", s)
    gsub(/\t/, " ", s); gsub(/\r/, "", s)
    return s
}
function basename(p,   n) { n = p; sub(/^.*\//, "", n); return n }
function stripext(p,   n, i, l) {
    n = basename(p)
    while (1) {
        i = lastidx(n, ".")
        if (i == 0) break
        l = length(n) - i + 1
        if (l > 2 && l <= 5) n = substr(n, 1, i - 1); else break
    }
    return n
}
function dispname(p,   n, work, i) {
    n = stripext(p)
    work = n
    while (1) {
        i = lastidx(n, "(")
        if (i == 0) i = lastidx(n, "[")
        if (i <= 1) break
        n = substr(n, 1, i - 1)
    }
    sub(/[ \t]+$/, "", n)
    if (n == "") { n = work; sub(/[ \t]+$/, "", n) }
    return n
}
function emutag(p,   rel, sys, i, j) {
    rel = p
    if (index(rel, ROMS "/") == 1) rel = substr(rel, length(ROMS) + 2)
    i = index(rel, "/")
    sys = (i > 0) ? substr(rel, 1, i - 1) : rel
    i = lastidx(sys, "(")
    if (i == 0) return sys
    sys = substr(sys, i + 1)
    j = index(sys, ")")
    if (j > 0) sys = substr(sys, 1, j - 1)
    return sys
}
# The display name of the Roms folder holding rom path p, with its trailing
# "(TAG)" stripped, eg. "Sony PlayStation" for "/Roms/Sony PlayStation (PS)/
# x.cue". Shared by the favorites-screen headers and the edit-mode system
# list so a console reads the same way in both.
function sysname(p,   rel, i, s) {
    rel = p
    if (index(rel, ROMS "/") == 1) rel = substr(rel, length(ROMS) + 2)
    i = index(rel, "/")
    s = (i > 0) ? substr(rel, 1, i - 1) : rel
    sub(/ \([^()]*\)$/, "", s)
    if (s == "") s = (i > 0) ? substr(rel, 1, i - 1) : rel
    return s
}
# NextUI lets a Roms folder override display names with a map.txt of
# "<filename>\t<alias>" lines, and treats an alias that hide() would reject as
# "do not list this at all". Honouring both here keeps a curated folder looking
# the same in this pak as it does on the home screen.
function alias_of(abspath,   dir, fn, mp, line, t, k) {
    dir = abspath; sub(/\/[^\/]*$/, "", dir)
    fn = basename(abspath)
    if (!(dir in maploaded)) {
        maploaded[dir] = 1
        mp = dir "/map.txt"
        while ((getline line < mp) > 0) {
            sub(/\r$/, "", line)
            t = index(line, "\t")
            if (t > 0) mapv[dir SUBSEP substr(line, 1, t - 1)] = substr(line, t + 1)
        }
        close(mp)
    }
    k = dir SUBSEP fn
    return (k in mapv) ? mapv[k] : ""
}
# Rows are TSV and esc() flattens tabs for the JSON, so the row has to flatten
# them the same way -- otherwise a name holding a tab is written one way into the
# file the selection is looked up in and another into the list that drew it.
function rowsafe(s) { gsub(/\t/, " ", s); gsub(/\r/, "", s); return s }
function hidden_name(n) {
    return (substr(n, 1, 1) == "." || n == "map.txt" || n ~ /\.disabled$/)
}
'

###############################################################################
# The favorites file
###############################################################################

# Prints the collection file the pak should read and write. Preference order:
# an existing favorites-ish .txt in Collections (so the list is shared rather
# than duplicated), then the private file an older install may have left in
# userdata, then the default Collections path.
#
# The default is only a path -- nothing is created here. An empty .txt in
# Collections shows up on the home screen as an empty collection, so the file
# is not written until there is something to put in it.
resolve_fav_file() {
    for _f in "$COLLECTIONS_PATH"/*.txt; do
        [ -f "$_f" ] || continue
        _b="$(basename "$_f" .txt | tr 'A-Z' 'a-z')"
        case "$_b" in
            *favorite*|*favourite*) printf '%s\n' "$_f"; return 0 ;;
        esac
    done
    [ -s "$USERDATA_DIR/favorites.txt" ] && {
        printf '%s\n' "$USERDATA_DIR/favorites.txt"; return 0
    }
    printf '%s\n' "$COLLECTIONS_PATH/Favorites.txt"
}

# One-time move of a private favorites.txt into Collections, so a list built by
# an older install becomes visible to NextUI. Only ever fires when Collections
# has no favorites file of its own, so it cannot clobber a real one, and a move
# that fails leaves the original readable where it is rather than losing it.
migrate_legacy_favorites() {
    _legacy="$USERDATA_DIR/favorites.txt"
    [ -s "$_legacy" ] || return 0
    for _f in "$COLLECTIONS_PATH"/*.txt; do
        [ -f "$_f" ] || continue
        _b="$(basename "$_f" .txt | tr 'A-Z' 'a-z')"
        case "$_b" in *favorite*|*favourite*) return 0 ;; esac
    done
    mkdir -p "$COLLECTIONS_PATH" 2>/dev/null || return 0
    mv "$_legacy" "$COLLECTIONS_PATH/Favorites.txt" 2>/dev/null &&
        echo "migrated favorites.txt into $COLLECTIONS_PATH"
}

# Prints the SD-card-relative form of absolute path $1, which is the shape a
# NextUI collection stores: "/Roms/SNES (SFC)/Super Metroid.sfc".
to_rel() {
    case "$1" in
        "$SDCARD_PATH"/*) printf '%s\n' "${1#$SDCARD_PATH}" ;;
        /*)               printf '%s\n' "$1" ;;
        *)                printf '/%s\n' "$1" ;;
    esac
}

# Succeeds (exit 0) if absolute path $1 is currently favorited.
is_fav() {
    [ -f "$FAV_FILE" ] || return 1
    _r="$(to_rel "$1")"
    awk -v r="$_r" '{ sub(/\r$/, ""); if ($0 == r) { f = 1; exit } } END { exit f ? 0 : 1 }' "$FAV_FILE"
}

# Rewrites the favorites file from $1, sorted by display name so the pak's list
# and NextUI's Collections view agree, then drops the file entirely when the
# last entry goes -- an empty collection is worse than no collection.
#
# Sorting happens on a display-name key that is built and then thrown away, so
# the file itself stays a plain list of paths that anything else can read.
write_favs() {
    _src="$1"
    mkdir -p "$(dirname "$FAV_FILE")" 2>/dev/null
    if [ ! -s "$_src" ]; then
        rm -f "$FAV_FILE"
        return 0
    fi
    _sorted="$WORK_DIR/favs.sorted"
    awk "$AWK_LIB"'
        { sub(/\r$/, ""); if (length($0)) print tolower(dispname($0)) "\t" $0 }
    ' "$_src" | sort -f | cut -f2- >"$_sorted"
    mv "$_sorted" "$FAV_FILE"
}

# Adds or removes absolute path $1. Operates on the raw file rather than on the
# pruned view the screens draw from, so an entry whose rom is temporarily
# missing (an unplugged card, a folder mid-rename) survives a toggle instead of
# being silently dropped.
toggle_fav() {
    _abs="$1"
    _rel="$(to_rel "$_abs")"
    _raw="$WORK_DIR/favs.raw"
    : >"$_raw"
    [ -f "$FAV_FILE" ] && awk '{ sub(/\r$/, ""); if (length($0)) print }' "$FAV_FILE" >"$_raw"

    if is_fav "$_abs"; then
        echo "unfavorite: $_rel"
        awk -v r="$_rel" '$0 != r' "$_raw" >"$_raw.new"
        mv "$_raw.new" "$_raw"
    else
        echo "favorite: $_rel"
        printf '%s\n' "$_rel" >>"$_raw"
    fi
    write_favs "$_raw"
}

###############################################################################
# Roms
###############################################################################

# Prints the emulator tag for absolute rom path $1 -- the text in the last
# parentheses of its Roms folder, eg. "SFC" for "/Roms/SNES (SFC)/x.sfc".
emu_tag() {
    _rel="${1#$ROMS_PATH/}"
    _sys="${_rel%%/*}"
    case "$_sys" in
        *\(*\)*) _t="${_sys##*\(}"; printf '%s\n' "${_t%%\)*}" ;;
        *)       printf '%s\n' "$_sys" ;;
    esac
}

# Prints the path to the resume marker NextUI's own home screen writes for
# absolute rom path $1: SHARED_USERDATA_PATH/.minui/<TAG>/<filename>.txt --
# identical to nextui.c's readyResumePath(), tag for tag, since emu_tag() is
# the same string as its getEmuName(). If NextUI has ever saved a state for
# this rom, the file exists and its contents are a single integer: the last
# slot used. Reading it (rather than tracking our own resume state) is what
# makes X here resume the same save NextUI's own home screen would.
resume_slot_file() {
    printf '%s\n' "$SHARED_USERDATA_PATH/.minui/$(emu_tag "$1")/${1##*/}.txt"
}

# Prints the launch.sh for emulator tag $1, preferring a user-installed pak over
# the bundled one -- the same order NextUI's getEmuPath() uses.
emu_launch() {
    _p="$SDCARD_PATH/Emus/$PLATFORM/$1.pak/launch.sh"
    [ -f "$_p" ] && { printf '%s\n' "$_p"; return 0; }
    _p="$SYSTEM_PATH/paks/Emus/$1.pak/launch.sh"
    [ -f "$_p" ] && { printf '%s\n' "$_p"; return 0; }
    return 1
}

# Prints the first disc that actually exists in .m3u $1. Lines are relative to
# the .m3u's own folder; an absolute one is honoured too rather than mangled.
m3u_first_disc() {
    _m="$1"
    _d="${_m%/*}"
    while IFS= read -r _line || [ -n "$_line" ]; do
        _line="${_line%$CR}"
        [ -z "$_line" ] && continue
        case "$_line" in
            /*) _c="$_line" ;;
            *)  _c="$_d/$_line" ;;
        esac
        [ -f "$_c" ] && { printf '%s\n' "$_c"; return 0; }
    done <"$_m"
    return 1
}

# Puts absolute path $1 at the top of Recently Played, deduped, capped at the 24
# rows NextUI keeps. $2, optional, is a map.txt alias -- written only when there
# is one, so an ordinary game keeps letting NextUI compute its own display name
# and cannot drift from it.
add_recent() {
    _rel="$(to_rel "$1")"
    mkdir -p "$(dirname "$RECENT_PATH")" 2>/dev/null || return 0
    _tmp="$WORK_DIR/recent.new"
    if [ -n "$2" ]; then
        printf '%s\t%s\n' "$_rel" "$2" >"$_tmp"
    else
        printf '%s\n' "$_rel" >"$_tmp"
    fi
    [ -f "$RECENT_PATH" ] && awk -F'\t' -v p="$_rel" '{ sub(/\r$/, "") } $1 != p' "$RECENT_PATH" >>"$_tmp"
    head -n 24 "$_tmp" >"$RECENT_PATH"
    rm -f "$_tmp"
}

# Launches absolute rom path $1, display name $2, alias $3. $4 "1" resumes
# NextUI's own last-used save slot for this rom instead of starting fresh --
# see resume_slot_file(). Falls back to starting fresh if the marker vanished
# between the row being drawn and A/X being pressed.
#
# Deliberately not via /tmp/next: NextUI's outer loop deletes that file straight
# after the pak it launched returns, so anything this pak wrote there would be
# thrown away unread. Running the emulator directly works because the pak is
# already a child of that loop and inherits the same exported environment -- and
# it means the emulator exits back into the favorites list rather than out to
# the home screen.
launch_rom() {
    _rom="$1"
    _tag="$(emu_tag "$_rom")"
    if ! _emu="$(emu_launch "$_tag")"; then
        show_message "No emulator installed for ($_tag)" 3
        return 1
    fi

    # An .m3u is a playlist, not a rom: the emulator gets the first disc, while
    # Recently Played gets the .m3u, exactly as NextUI's openRom() splits them.
    _target="$_rom"
    case "$_rom" in
        *.m3u) _first="$(m3u_first_disc "$_rom")" && _target="$_first" ;;
    esac

    add_recent "$_rom" "$3"
    # 8 is NextUI's "no resume slot" sentinel. Without it the emulator would
    # inherit whatever the last launch left behind and silently resume a state.
    _slot_file="$(resume_slot_file "$_rom")"
    if [ "$4" = "1" ] && [ -f "$_slot_file" ]; then
        cat "$_slot_file" >/tmp/resume_slot.txt
    else
        echo 8 >/tmp/resume_slot.txt
    fi
    command -v gametimectl.elf >/dev/null 2>&1 && gametimectl.elf start "$_target"

    echo "launching: '$_emu' '$_target' resume=$4"
    killall minui-presenter >/dev/null 2>&1
    "$_emu" "$_target"
}

###############################################################################
# Tools and shortcuts
###############################################################################

# Runs a favorited Tools/$PLATFORM/*.pak's own launch.sh, absolute pak
# directory $1. Not exec'd -- unlike launch_rom, this pak needs to still be
# running once the tool exits, to redraw the favorites list. PLATFORM,
# SDCARD_PATH and the rest are already exported into this process by NextUI,
# so the tool sees exactly the environment it would if NextUI had launched it
# directly off the home screen.
launch_tool() {
    _pak_dir="$1"
    _script="$_pak_dir/launch.sh"
    if [ ! -f "$_script" ]; then
        show_message "Tool is missing its launch.sh" 3
        return 1
    fi
    chmod +x "$_script" 2>/dev/null

    echo "launching tool: '$_script'"
    killall minui-presenter >/dev/null 2>&1
    ( cd "$_pak_dir" && exec "$_script" )
}

# Writes "0) Favorites (SHORTCUT)" under Roms/ -- the same shape NextUI's own
# Shortcuts.pak writes for a tool shortcut (a ".shortcut" marker, a
# same-named .m3u holding a card-relative target, and an absolute "target"
# file), reverse-engineered from one that pak had already created on a real
# card rather than from its source. Written directly instead of shelling out
# to Shortcuts.pak so this keeps working even on a card that doesn't have it
# installed.
create_favorites_shortcut() {
    _pak_file="$(basename "$PAK_DIR")"
    _label="Favorites"
    _sc_name="0) $_label (SHORTCUT)"
    _sc_dir="$ROMS_PATH/$_sc_name"

    if [ -f "$_sc_dir/.shortcut" ]; then
        show_message "Shortcut already exists" 2
        return 0
    fi

    if ! mkdir -p "$_sc_dir" 2>/dev/null; then
        show_message "Could not create shortcut" 2
        return 1
    fi
    printf '%s' "$_label" >"$_sc_dir/.shortcut"
    printf '../../Tools/%s/%s' "$PLATFORM" "$_pak_file" >"$_sc_dir/$_sc_name.m3u"
    printf '%s/Tools/%s/%s' "$SDCARD_PATH" "$PLATFORM" "$_pak_file" >"$_sc_dir/target"
    echo "created shortcut: $_sc_dir"
    show_message "Shortcut created!" 2
}

###############################################################################
# Row building
#
# Every screen is built the same way: a TSV of "name<TAB>kind<TAB>fav<TAB>path"
# rows, then rows_to_json. Keeping the two apart means the index a selection
# maps back to is read from the same file that drew the screen, so a row can
# never resolve to a different game than the one under the cursor.
###############################################################################

# Emits minui-list JSON from TSV $1. $2 picks the per-row confirm label:
# "play" for the favorites screen, "edit" for the browser, "" for neither.
#
# The heart badge only ever draws on a "rom" row -- never on "sys" (a system
# holding a favorite says nothing about which game in it is one, so the badge
# there was just noise) and never on "play" (every row on the favorites
# screen is already a favorite, so the badge there is just noise -- it only
# earns its keep on "edit", browsing a folder where favorited and
# unfavorited games are mixed together). A "hdr" row (a system divider on the
# favorites screen) draws as an unselectable header instead: no badge, no
# confirm label, and minui-list itself keeps it from ever being reported as
# the pick. Its muted look comes from minui-list itself (is_header/
# unselectable get it a fixed, always-different text color); background_color
# would do nothing here -- it only repaints the *whole screen* while that row
# happens to be the one under the cursor, which an unselectable row can never
# be. What actually marks a header or the pinned Remove Favorites row as not
# a game is the text build_fav_rows/screen_edit already wrap it in.
#
# On "play" specifically, X is Unfavorite rather than a game action, so
# hide_action there keeps it from firing on anything that isn't a favorited
# "rom" row (a header, Edit Favorites, Create Favorites Shortcut) -- it
# stops the button press itself, not just the label (minui-list.c gates the
# press on it). $6 (only build_fav_rows and build_tool_fav_rows set it --
# see resume_slot_file) says whether NextUI has a save state for this rom;
# on a "rom" row in "play" mode it swaps the confirm_text from the screen's
# default "Play" to "Resume" so A still resumes that state, same as X used
# to before it became Unfavorite -- screen_favorites decides which one to
# actually do from the same $6, not from which text happened to be drawn.
#
# Every string built below is joined with an explicit "sep" variable rather
# than the more natural `feat (expr)` juxtaposition: BusyBox awk's parser
# reads a bare identifier immediately followed by "(" as a call to a
# function named after that identifier -- even across a space -- and aborts
# with "Call to undefined function" since no such function exists. That
# silently broke every "edit" row (games shown while browsing or on the
# Remove Favorites screen), which is why systems opened but never showed
# anything inside.
rows_to_json() {
    awk -F'\t' -v img="$HEART_IMG" -v mode="$2" '
        function esc(s) { gsub(/\\/, "\\\\", s); gsub(/"/, "\\\"", s); return s }
        BEGIN { printf "{\"items\":[" }
        {
            printf "%s{\"name\":\"%s\"", (n++ ? "," : ""), esc($1)
            feat = ""
            if ($2 == "hdr") {
                feat = "\"is_header\":true,\"unselectable\":true,\"alignment\":\"center\""
            } else {
                if ($2 == "editlist" || $2 == "createshortcut") {
                    feat = "\"alignment\":\"center\""
                }
                if (mode != "play" && $2 == "rom" && $3 == "1" && img != "") {
                    sep = (feat == "") ? "" : ","
                    feat = feat sep "\"images\":{\"default\":\"" esc(img) "\"}"
                }
                if (mode == "edit") {
                    if ($2 == "dir")       ct = "Open"
                    else if ($3 == "1")    ct = "Unfavorite"
                    else                   ct = "Favorite"
                    sep = (feat == "") ? "" : ","
                    feat = feat sep "\"confirm_text\":\"" ct "\""
                }
                if (mode == "play" && $2 == "rom" && $6 == "1") {
                    sep = (feat == "") ? "" : ","
                    feat = feat sep "\"confirm_text\":\"Resume\""
                }
                if (mode == "play" && $2 != "rom") {
                    sep = (feat == "") ? "" : ","
                    feat = feat sep "\"hide_action\":true"
                }
            }
            if (feat != "") printf ",\"features\":{%s}", feat
            printf "}"
        }
        END { print "],\"selected\":0}" }
    ' "$1"
}

# Prints the 0-based index of the row named $2 in TSV $1, or 0.
row_index() {
    [ -n "$2" ] || { echo 0; return 0; }
    _i="$(awk -F'\t' -v n="$2" '$1 == n { print NR - 1; exit }' "$1")"
    [ -n "$_i" ] && printf '%s\n' "$_i" || echo 0
}

# Prints field $3 of the row named $2 in TSV $1.
row_field() {
    awk -F'\t' -v n="$2" -v f="$3" '$1 == n { print $f; exit }' "$1"
}

# Writes the favorites screen's rows to $1, newest resolution of the file.
#
# Entries whose rom is missing are dropped from the view but left in the file --
# a card that is mid-copy or a folder being renamed should not cost you the
# list. Names that would collide (the same game on two systems, which is the
# common case for a favorites list) get their emulator tag appended, because the
# selection is mapped back through the name and two identical rows would make
# that ambiguous.
#
# Grouped under an unselectable system header, sorted by system then by the
# name actually drawn. The persisted favorites file stays sorted purely by
# display name (write_favs) -- this ordering exists only for what's drawn
# here, same as the disambiguation above.
build_fav_rows() {
    _out="$1"
    : >"$_out"
    [ -f "$FAV_FILE" ] || return 0

    _exists="$WORK_DIR/fav.exists"
    : >"$_exists"
    while IFS= read -r _rel || [ -n "$_rel" ]; do
        _rel="${_rel%$CR}"
        [ -z "$_rel" ] && continue
        case "$_rel" in /*) ;; *) _rel="/$_rel" ;; esac
        # Favorited tools are drawn by build_tool_fav_rows instead, in their
        # own group rather than sorted in among the systems.
        case "$_rel" in "/Tools/$PLATFORM/"*) continue ;; esac
        [ -e "$SDCARD_PATH$_rel" ] && printf '%s\n' "$SDCARD_PATH$_rel" >>"$_exists"
    done <"$FAV_FILE"

    [ -s "$_exists" ] || return 0

    # Which of these have a NextUI resume marker (resume_slot_file) -- a side
    # lookup set built here rather than checked in the awk pass below, same
    # as build_system_rows's hasfav and build_browse_rows's fav set, since
    # awk has no portable "does this file exist" beyond abusing getline.
    _resumeset="$WORK_DIR/fav.resumeset"
    : >"$_resumeset"
    while IFS= read -r _p || [ -n "$_p" ]; do
        [ -z "$_p" ] && continue
        [ -f "$(resume_slot_file "$_p")" ] && printf '%s\n' "$_p" >>"$_resumeset"
    done <"$_exists"

    # Sort key columns (lowercased system, lowercased name) lead the line so a
    # plain whole-line `sort -f` sorts by system then by name -- the same
    # leading-key trick write_favs uses -- then cut drops them again, leaving
    # system, name, fav, path, alias, canresume.
    _sorted="$WORK_DIR/fav.sorted"
    awk -v ROMS="$ROMS_PATH" -v RESUME="$_resumeset" "$AWK_LIB"'
        BEGIN {
            FS = "\n"
            while ((getline l < RESUME) > 0) canresume[l] = 1
            close(RESUME)
        }
        {
            path[NR] = $0
            a = alias_of($0)
            nm = (a != "") ? a : dispname($0)
            alias[NR] = a
            name[NR] = nm
            seen[nm]++
        }
        END {
            for (i = 1; i <= NR; i++) {
                nm = name[i]
                if (seen[nm] > 1) nm = nm " (" emutag(path[i]) ")"
                sy = sysname(path[i])
                cr = (path[i] in canresume) ? "1" : "0"
                printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n", \
                    tolower(rowsafe(sy)), tolower(rowsafe(nm)), \
                    rowsafe(sy), rowsafe(nm), "1", path[i], rowsafe(alias[i]), cr
            }
        }
    ' "$_exists" | sort -f | cut -f3- >"$_sorted"

    # "-- SYSTEM --" rather than the bare name: minui-list's own muted color
    # for a header row is a fixed, subtle constant, not guaranteed to read as
    # different from a normal row on every theme. Dashes in the text itself
    # always render as different, regardless of theme.
    awk -F'\t' '
        $1 != prev { printf "%s\thdr\t0\t\t\n", $1; prev = $1 }
        { printf "%s\t%s\t%s\t%s\t%s\t%s\n", $2, "rom", $3, $4, $5, $6 }
    ' "$_sorted" >"$_out"
}

# Writes one row per favorited Tools/$PLATFORM/*.pak to $1, sorted by display
# name. Same six-column shape as build_fav_rows's output (name, kind, fav,
# path, alias, canresume) so rows_to_json's "play" mode draws and dispatches
# a favorited tool exactly like a favorited game -- canresume is always "0"
# since a tool has no NextUI save state to resume, which is also what keeps X
# a no-op on these rows (see rows_to_json).
build_tool_fav_rows() {
    _out="$1"
    : >"$_out"
    [ -f "$FAV_FILE" ] || return 0

    _tprefix="/Tools/$PLATFORM/"
    _exists="$WORK_DIR/favtools.exists"
    : >"$_exists"
    while IFS= read -r _rel || [ -n "$_rel" ]; do
        _rel="${_rel%$CR}"
        [ -z "$_rel" ] && continue
        case "$_rel" in /*) ;; *) _rel="/$_rel" ;; esac
        case "$_rel" in "$_tprefix"*) ;; *) continue ;; esac
        [ -d "$SDCARD_PATH$_rel" ] && printf '%s\n' "$SDCARD_PATH$_rel" >>"$_exists"
    done <"$FAV_FILE"
    [ -s "$_exists" ] || return 0

    awk "$AWK_LIB"'
        { path[NR] = $0; nm = dispname($0); name[NR] = nm; seen[nm]++ }
        END {
            for (i = 1; i <= NR; i++) {
                nm = name[i]
                if (seen[nm] > 1) nm = basename(path[i])
                printf "%s\t%s\trom\t1\t%s\t\t0\n", tolower(rowsafe(nm)), rowsafe(nm), path[i]
            }
        }
    ' "$_exists" | sort -f | cut -f2- >"$_out"
}

# Writes the edit-mode system list to $1: one row per console, never hearted
# -- a system containing a favorite says nothing about which game in it is
# one, so the badge belongs on the game, not the folder.
#
# A row's path field ($4) is one directory, or several joined by $US when the
# console has more than one Roms folder -- a second core, an alt region tag,
# eg. "Game Boy Advance (GBA)" and "Game Boy Advance (MGBA)". NextUI treats
# those as different emulators for the same console, not different consoles,
# so browsing "Game Boy Advance" once shows every game from both rather than
# splitting them across two entries that both claim to be the system.
build_system_rows() {
    _out="$1"
    _raw="$WORK_DIR/sys.raw"
    : >"$_raw"
    for _d in "$ROMS_PATH"/*; do
        [ -d "$_d" ] || continue
        _b="${_d##*/}"
        # (SHORTCUT) folders are NextUI's own mechanism for pinning a Tool
        # pak to the Roms-based home screen -- not a console, and not
        # something this pak's edit mode has anything to do with.
        case "$_b" in .*|*.disabled|*\(SHORTCUT\)) continue ;; esac
        # A folder with nothing listable in it is a folder the user cannot do
        # anything with; a glob that matches nothing leaves the literal, hence
        # the -e test rather than a count.
        _has=0
        for _e in "$_d"/*; do
            [ -e "$_e" ] || continue
            _eb="${_e##*/}"
            case "$_eb" in .*|map.txt|*.disabled) continue ;; esac
            _has=1
            break
        done
        [ "$_has" -eq 1 ] && printf '%s\n' "$_d" >>"$_raw"
    done

    : >"$_out"
    if [ -s "$_raw" ]; then
        # BusyBox awk mishandles a ternary whose true branch reads the very
        # array element being assigned (dirs[short] = (short in dirs) ?
        # dirs[short] ... : ...): even on a system with only one Roms folder
        # -- condition false, true branch never conceptually taken -- the
        # result came out with a stray leading $US before the path. An
        # explicit if/else avoids whatever eager or out-of-order evaluation
        # causes that. Silent when it happens: the browse screen for that
        # system winds up scanning "" -- the filesystem root -- and lists
        # /bin, /dev, /etc alongside (or instead of) the actual games.
        awk -v US="$US" "$AWK_LIB"'
            BEGIN { FS = "\n" }
            {
                b = basename($0)
                short = b
                sub(/ \([^()]*\)$/, "", short)
                if (short == "") short = b
                if (!(short in seen)) { order[++n] = short; seen[short] = 1 }
                if (short in dirs) dirs[short] = dirs[short] US $0
                else dirs[short] = $0
            }
            END {
                for (i = 1; i <= n; i++) {
                    s = order[i]
                    printf "%s\t%s\t%s\t%s\t\n", rowsafe(s), "sys", "0", dirs[s]
                }
            }
        ' "$_raw" | sort -f >"$_out"
    fi

    # Tools/$PLATFORM/*.pak folders are favoritable the same way a game is --
    # pinned as one more browsable "system" after every real console rather
    # than sorted in among them, since it isn't one. build_browse_rows treats
    # any *.pak entry as a leaf to favorite instead of a folder to open.
    _tools_dir="$SDCARD_PATH/Tools/$PLATFORM"
    _has_tool=0
    for _t in "$_tools_dir"/*.pak; do
        [ -d "$_t" ] || continue
        _has_tool=1
        break
    done
    [ "$_has_tool" -eq 1 ] && printf 'Tools\tsys\t0\t%s\t\n' "$_tools_dir" >>"$_out"
}

# Writes the rows for browsing $2 to $1 -- one directory, or several joined by
# $US when build_system_rows merged more than one Roms folder into the
# system row this came from. Each source directory contributes its own
# entries; the collision handling below (seen[]/raw[]) already disambiguates
# across all of them the same way it would within a single folder.
#
# What counts as listable is NextUI's hide(): no dotfiles, no map.txt, no
# .disabled. Nothing beyond that is filtered, so the folder reads the same here
# as it does on the home screen -- including the .bin beside a .cue. Hiding
# "obvious" non-roms would mean guessing, and guessing wrong hides a game.
build_browse_rows() {
    _out="$1"
    _raw="$WORK_DIR/browse.raw"
    : >"$_raw"

    _oldifs="$IFS"
    IFS="$US"
    set -- $2
    IFS="$_oldifs"

    for _dir in "$@"; do
        # Each row carries the path that should actually be recorded, which
        # for a disc game is not the thing on screen. A disc game is a folder
        # of tracks, and the launchable thing inside it is the .m3u
        # (multi-disc) or .cue (single disc) sharing the folder's name -- the
        # convention NextUI's hasM3u()/hasCue() encode. Recording the folder
        # would hand the emulator a directory to choke on. A single disc
        # picked out of a multi-disc folder resolves to that folder's .m3u
        # for the same reason NextUI's recents do: the game is the set, not
        # the disc.
        #
        # The folder's own .m3u is probed once here rather than once per
        # entry, which is the difference between instant and visibly slow in
        # a folder of several hundred games.
        _dname="${_dir##*/}"
        _sib_m3u=""
        [ -f "$_dir/$_dname.m3u" ] && _sib_m3u="$_dir/$_dname.m3u"

        for _e in "$_dir"/*; do
            [ -e "$_e" ] || continue
            _b="${_e##*/}"
            case "$_b" in .*|map.txt|*.disabled) continue ;; esac
            # A tool pak, most relevantly under Tools/$PLATFORM but not
            # excluded elsewhere: a leaf to favorite, never a folder to open
            # -- descending into one would show its bin/resources innards.
            case "$_b" in
                *.pak) printf 'rom\t%s\t%s\n' "$_e" "$_e" >>"$_raw"; continue ;;
            esac
            if [ -d "$_e" ]; then
                if [ -f "$_e/$_b.m3u" ]; then
                    printf 'rom\t%s\t%s\n' "$_e" "$_e/$_b.m3u" >>"$_raw"
                elif [ -f "$_e/$_b.cue" ]; then
                    printf 'rom\t%s\t%s\n' "$_e" "$_e/$_b.cue" >>"$_raw"
                else
                    printf 'dir\t%s\t%s\n' "$_e" "$_e" >>"$_raw"
                fi
            elif [ -n "$_sib_m3u" ]; then
                printf 'rom\t%s\t%s\n' "$_e" "$_sib_m3u" >>"$_raw"
            else
                printf 'rom\t%s\t%s\n' "$_e" "$_e" >>"$_raw"
            fi
        done
    done

    : >"$_out"
    [ -s "$_raw" ] || return 0

    _favset="$WORK_DIR/browse.favset"
    : >"$_favset"
    [ -f "$FAV_FILE" ] && awk -v sd="$SDCARD_PATH" '{ sub(/\r$/, ""); if (length($0)) print sd $0 }' "$FAV_FILE" >"$_favset"

    awk -F'\t' -v FAVSET="$_favset" -v ROMS="$ROMS_PATH" "$AWK_LIB"'
        BEGIN { while ((getline l < FAVSET) > 0) fav[l] = 1; close(FAVSET) }
        {
            kind = $1; shown = $2; canon = $3
            nm = alias_of(shown)
            if (nm == "") nm = dispname(shown)
            if (hidden_name(nm)) next
            n++
            name[n] = nm; k[n] = kind; c[n] = canon; raw[n] = stripext(shown)
            seen[nm]++
        }
        END {
            for (i = 1; i <= n; i++) {
                nm = (seen[name[i]] > 1) ? raw[i] : name[i]
                printf "%s\t%s\t%s\t%s\t\n", rowsafe(nm), k[i], (c[i] in fav) ? "1" : "0", c[i]
            }
        }
    ' "$_raw" | sort -f >"$_out"
}

###############################################################################
# Screens
###############################################################################

# Browses $1 -- one directory, or several joined by $US for a merged system.
# Recurses into subfolders; returns 9 to say "the user pressed Done", which
# unwinds every level at once instead of making them back out of a deep
# folder one press at a time.
#
# $3 is the title to show; passed explicitly by screen_edit (the system row's
# own merged, already-deduped name) since a title guessed from $1 would only
# see one of several joined directories. Recursion into a real subfolder
# passes "" so the title falls back to that folder's own name, same as
# always.
#
# A subshell body, not a braced one: the recursion needs each level to keep its
# own cursor and folder, and sh has no other way to scope a variable.
screen_browse() (
    _dirs="$1"
    _sel=""
    _rows="$WORK_DIR/browse.$2.tsv"
    _json="$WORK_DIR/browse.$2.json"
    _pick="$WORK_DIR/browse.$2.pick"

    _title="$3"
    if [ -z "$_title" ]; then
        _title="${_dirs##*/}"
        case "$_title" in *\ \(*\)) _title="${_title% (*}" ;; esac
    fi

    while true; do
        build_browse_rows "$_rows" "$_dirs"
        if [ ! -s "$_rows" ]; then
            show_message "Nothing in $_title" 2
            return 0
        fi

        rows_to_json "$_rows" edit >"$_json"
        # --background-color "" (every minui-list call below has this too):
        # minui-list's own default for this flag, when it's left off
        # entirely, is the literal string "#000000" rather than NULL -- so
        # its documented "falls back to the NextUI theme background" only
        # actually triggers if something *explicitly* passes an empty
        # value. Left off, every screen renders flat black no matter the
        # theme (confirmed via a raw /dev/fb0 capture: background sampled
        # as exact (0,0,0) while every other themed element matched the
        # active palette). Passing "" here is what makes the background
        # follow the user's palette instead.
        minui-list --format json --file "$_json" \
            --background-color "" \
            --title "$_title" \
            --scroll-method wrap --alphabetic-scroll \
            --allow-filter true --filter-button SELECT \
            --disable-auto-sleep \
            --confirm-button A --confirm-text "Favorite" \
            --action-button X --action-text "Done" \
            --cancel-text "Back" \
            --selected "$(row_index "$_rows" "$_sel")" \
            --write-location "$_pick"
        _ret=$?
        _name="$(cat "$_pick" 2>/dev/null | tr -d '\n')"
        rm -f "$_pick"

        echo "browse: dirs='$_dirs' ret=$_ret name='$_name'"

        # X -- done editing, all the way back to the favorites list.
        [ "$_ret" -eq 4 ] && return 9
        # B, Menu, or an error.
        [ "$_ret" -ne 0 ] && return 0
        [ -z "$_name" ] && continue

        _sel="$_name"
        _kind="$(row_field "$_rows" "$_name" 2)"
        _path="$(row_field "$_rows" "$_name" 4)"
        [ -z "$_path" ] && continue

        if [ "$_kind" = "dir" ]; then
            screen_browse "$_path" "$(($2 + 1))" ""
            [ $? -eq 9 ] && return 9
        else
            toggle_fav "$_path"
        fi
    done
)

# Edit mode: pick a system, then browse it.
screen_edit() {
    _rows="$WORK_DIR/sys.tsv"
    _json="$WORK_DIR/sys.json"
    _pick="$WORK_DIR/sys.pick"
    _sel=""

    while true; do
        build_system_rows "$_rows"
        # No --alphabetic-scroll on this screen: it would resort the systems
        # by name (compare_items_alphabetic), losing the pinned Tools row's
        # fixed spot after every real console (build_system_rows). The list
        # is short enough that L1/R1 jumping isn't missed.
        if [ ! -s "$_rows" ]; then
            show_message "No games found in\n$ROMS_PATH" 3
            return 0
        fi

        rows_to_json "$_rows" "" >"$_json"
        minui-list --format json --file "$_json" \
            --background-color "" \
            --title "Edit Favorites" \
            --scroll-method wrap \
            --disable-auto-sleep \
            --confirm-button A --confirm-text "Open" \
            --cancel-text "Done" \
            --selected "$(row_index "$_rows" "$_sel")" \
            --write-location "$_pick"
        _ret=$?
        _name="$(cat "$_pick" 2>/dev/null | tr -d '\n')"
        rm -f "$_pick"

        echo "edit: ret=$_ret name='$_name'"

        [ "$_ret" -ne 0 ] && return 0
        [ -z "$_name" ] && continue

        _sel="$_name"
        _dirs="$(row_field "$_rows" "$_name" 4)"
        [ -z "$_dirs" ] && continue

        screen_browse "$_dirs" 0 "$_name"
        [ $? -eq 9 ] && return 0
    done
}

# The favorites list. A plays (or opens Edit Favorites, below the games at
# the bottom); X unfavorites the highlighted row without leaving the list;
# B leaves the pak. A reads "Play" or "Resume" per row (rows_to_json sets
# each rom row's own confirm_text) and does whichever it says -- resuming
# NextUI's own last save state for that game when there is one, same as X
# used to before it became Unfavorite.

# Builds the whole favorites-screen row list into $1: build_fav_rows's
# grouped games, then build_tool_fav_rows's tools under a pinned "Tools"
# header, then the pinned Edit Favorites / Create Favorites Shortcut rows.
# $2 is scratch space for the tool rows. Failure (exit 1, $1 left empty)
# means there is nothing favorited at all -- games or tools -- which is the
# screen's own empty-state condition, not a error.
#
# Factored out of the main loop so unfavoriting (below) can rebuild the same
# row set immediately after a removal, to work out which row now sits where
# the removed one did -- rather than recomputing it inline and risking the
# two copies drifting apart.
build_home_rows() {
    _hr_rows="$1"
    _hr_tools="$2"
    build_fav_rows "$_hr_rows"
    build_tool_fav_rows "$_hr_tools"
    if [ ! -s "$_hr_rows" ] && [ ! -s "$_hr_tools" ]; then
        return 1
    fi

    _hr_pinned="$WORK_DIR/home.pinned"
    {
        cat "$_hr_rows"
        if [ -s "$_hr_tools" ]; then
            printf 'Tools\thdr\t0\t\t\n'
            cat "$_hr_tools"
        fi
        printf 'Edit Favorites\teditlist\t0\t\t\n'
        printf 'Create Favorites Shortcut\tcreateshortcut\t0\t\t\n'
    } >"$_hr_pinned"
    mv "$_hr_pinned" "$_hr_rows"
    return 0
}

screen_favorites() {
    _rows="$WORK_DIR/fav.tsv"
    _toolrows="$WORK_DIR/fav.tools.tsv"
    _json="$WORK_DIR/fav.json"
    _pick="$WORK_DIR/fav.pick"

    while true; do
        if ! build_home_rows "$_rows" "$_toolrows"; then
            if show_confirm "No favorites yet.\n\nPick some games to heart." "Edit" "Exit"; then
                screen_edit
                continue
            fi
            return 0
        fi

        rows_to_json "$_rows" play >"$_json"
        # No --alphabetic-scroll: it would resort the whole item list by
        # name (compare_items_alphabetic, no is_header exception), breaking
        # the header rows build_fav_rows groups games under -- a resort
        # would float every header to the top by name instead of keeping
        # each under its own system.
        minui-list --format json --file "$_json" \
            --background-color "" \
            --title "Favorites" \
            --scroll-method wrap \
            --allow-filter true --filter-button SELECT \
            --disable-auto-sleep \
            --confirm-button A --confirm-text "Play" \
            --action-button X --action-text "Unfavorite" \
            --cancel-text "Exit" \
            --selected "$(row_index "$_rows" "$FAV_SEL_NAME")" \
            --write-location "$_pick"
        _ret=$?
        _name="$(cat "$_pick" 2>/dev/null | tr -d '\n')"
        rm -f "$_pick"

        echo "favorites: ret=$_ret name='$_name'"

        [ -n "$_name" ] && FAV_SEL_NAME="$_name"

        # B, Menu, or an error -- ret 4 (X/Unfavorite) is handled below
        # instead, since which row to unfavorite depends on which one fired
        # it.
        [ "$_ret" -ne 0 ] && [ "$_ret" -ne 4 ] && return 0
        [ -z "$_name" ] && continue

        _kind="$(row_field "$_rows" "$_name" 2)"
        if [ "$_kind" = "editlist" ]; then
            screen_edit
            continue
        fi
        if [ "$_kind" = "createshortcut" ]; then
            create_favorites_shortcut
            continue
        fi

        _path="$(row_field "$_rows" "$_name" 4)"
        _alias="$(row_field "$_rows" "$_name" 5)"
        [ -z "$_path" ] && continue

        # X unfavorites the highlighted row in place and redraws -- hide_action
        # (rows_to_json) already keeps it from firing on anything but a "rom"
        # row, so $_path is always a real favorite here.
        #
        # Removing a row shifts everything below it up by one, so re-landing
        # by name (the normal FAV_SEL_NAME path) would miss -- the removed
        # row's own name is gone from the rebuilt list, and row_index falls
        # back to 0. Landing by position instead keeps the cursor where the
        # player's eyes already are: whatever row slides up into the removed
        # one's old spot, or the row above it if the removed one was last.
        if [ "$_ret" -eq 4 ]; then
            _idx="$(row_index "$_rows" "$_name")"
            toggle_fav "$_path"
            if build_home_rows "$_rows" "$_toolrows"; then
                _count="$(wc -l <"$_rows")"
                [ "$_idx" -ge "$_count" ] && _idx=$((_count - 1))
                FAV_SEL_NAME="$(awk -F'\t' -v i="$_idx" 'NR - 1 == i { print $1; exit }' "$_rows")"
            else
                FAV_SEL_NAME=""
            fi
            continue
        fi

        case "$_path" in
            "$SDCARD_PATH/Tools/$PLATFORM/"*)
                launch_tool "$_path"
                ;;
            *)
                # A resumes when the row itself says "Resume" (canresume,
                # column 6 -- see build_fav_rows), plays from scratch
                # otherwise; the label already told the player which one is
                # about to happen.
                if [ "$(row_field "$_rows" "$_name" 6)" = "1" ]; then
                    launch_rom "$_path" "$_name" "$_alias" 1
                else
                    launch_rom "$_path" "$_name" "$_alias"
                fi
                ;;
        esac
    done
}

###############################################################################
# Maintenance commands, run by hand over ssh
###############################################################################

case "$1" in
    list)
        FAV_FILE="$(resolve_fav_file)"
        echo "favorites file: $FAV_FILE"
        [ -f "$FAV_FILE" ] && cat "$FAV_FILE"
        exit 0
        ;;
    where)
        echo "PLATFORM=$PLATFORM"
        echo "BIN_DIR=$BIN_DIR"
        echo "ROMS_PATH=$ROMS_PATH"
        echo "COLLECTIONS_PATH=$COLLECTIONS_PATH"
        echo "RECENT_PATH=$RECENT_PATH"
        echo "favorites file: $(resolve_fav_file)"
        exit 0
        ;;
esac

###############################################################################
# Main
###############################################################################

trap cleanup EXIT INT TERM HUP QUIT
echo 1 >/tmp/stay_awake

chmod +x "$BIN_DIR"/* 2>/dev/null
for _bin in minui-list minui-presenter; do
    command -v "$_bin" >/dev/null 2>&1 && continue
    echo "missing $_bin in $BIN_DIR" >&2
    exit 1
done

mkdir -p "$USERDATA_DIR" 2>/dev/null
migrate_legacy_favorites
FAV_FILE="$(resolve_fav_file)"
echo "favorites file: $FAV_FILE"

screen_favorites
