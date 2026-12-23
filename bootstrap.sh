#!/bin/bash
# csg-noc/hermes launcher: bootstrap.sh
#
# Sets a Mac up to download the csg-noc Hermes kit. Every step is safe to re-run;
# each run picks up where the last one stopped.
#
#   1. Download GitHub's official `gh` command-line tool (pinned version, checked
#      against sha256 values written below) into ~/hermes-noc/bin. No admin, no Homebrew.
#   2. Sign the person in to GitHub with a one-time browser code
#      (`gh auth login --web`). gh keeps the login in the macOS keychain.
#   3. Check the person is an active member of the csg-noc GitHub organization.
#   4. Download the latest hermes-kit release into ~/hermes-noc/kit-<version>, and use it only
#      if two different keys from the list below signed it and every file matches (a folder
#      already there is checked the same way; one that fails is moved aside, never used).
#
# Writes only inside ~/hermes-noc, plus the gh login (macOS keychain, and gh's own
# settings in ~/.config/gh). Never uses sudo. Never reads, prints or stores a token.
#
# Usage:
#   /bin/bash ~/hermes-noc/bootstrap.sh            run the steps
#   /bin/bash ~/hermes-noc/bootstrap.sh --check    only report state; changes nothing
#   options: --kit-tag TAG   download this kit release instead of the latest one
#            --wait SECONDS  how long to wait for a pending GitHub sign-in (default 300)
#            --no-browser    don't open the sign-in page in the browser
#            --help
#
# Exit codes (the step that stopped):
#   0  done: kit downloaded; the last line names its START-HERE.md
#   2  wrong usage
#   3  this computer can't run it (not macOS, macOS older than 13.5, or run as root/sudo)
#  10  gh download failed (network); safe to re-run
#  11  CHECKSUM MISMATCH: stop, don't retry, don't work around it
#  12  gh downloaded and verified but won't run
#  20  waiting for the person to approve the GitHub sign-in (code printed); re-run after
#  21  sign-in couldn't start or failed
#  30  csg-noc invite not accepted yet
#  31  not a member of csg-noc and no invite
#  32  membership check failed for another reason
#  40  no hermes-kit release yet
#  41  signed in and a member, but can't see the hermes-kit repo
#  42  kit download or unpack failed; safe to re-run
#  43  the kit download has no START-HERE.md
#  44  (--check only) a kit release exists but isn't downloaded yet
#  45  KIT RELEASE NOT SIGNED OR CHANGED: stop, don't retry, don't work around it

set -u
umask 022

LAUNCHER_VERSION="0.1.3"
ORG="csg-noc"
KIT_REPO="csg-noc/hermes-kit"
GH_HOSTNAME="github.com"

# ---- Pinned GitHub CLI --------------------------------------------------------
# From https://github.com/cli/cli/releases/tag/v2.106.0 (pinned one release back from the newest, Dec 4 2026)
# (gh_2.106.0_checksums.txt, also matching the asset digests in GitHub's release API).
# The binary hashes are of bin/gh inside each verified zip.
GH_VERSION="2.106.0"
GH_RELEASE_URL="https://github.com/cli/cli/releases/download/v${GH_VERSION}"
GH_ZIP_SHA256_arm64="22b2b723dfbc69b6022b1b08604ff51c0db5aa8b6774b4ced1a47b8413a995d6"
GH_ZIP_SHA256_amd64="f43a04a5ffe0717e2e39d7591cbc50db24c6c38d09d0ea4998be27cd197758e3"
GH_BIN_SHA256_arm64="0a46446a5eb024301670cde2fc78025e5489849809bc3597234a9a01b08e18ff"
GH_BIN_SHA256_amd64="77b48ef833beeebc9f0e1692d6fda27a7587e1b35b68e82b592be9bb973d633b"
# gh binaries earlier launcher releases pinned (sha256, space-separated). One of these in ~/hermes-noc/bin is an
# older but genuine gh that a normal run replaces; any other differing gh is a checksum mismatch (stop).
GH_BIN_SHA256_PREVIOUS=""

# ---- Release signatures ---------------------------------------------------------
# A kit release is used only when at least SIGNING_REQUIRED different keys from this list signed its
# RELEASE-MANIFEST (ssh-keygen -Y sign, namespace below) and the files match it. The kit pins the same list; the
# launcher is released again whenever the list changes. Public keys only.
SIGNING_REQUIRED=2
SIGNING_SERIAL=1
SIGNING_NAMESPACE="csg-noc-release"
SIGNING_KEYS='signer1 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILeUPGvhK/nrWXw4Lf9fD72hINmQ9uNPQ+hJsvjCA3OR
signer2 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHGQ8GPGXw8ifisv6RKK659WAVUVaLgsS3XMGsHitBgR'
MANIFEST_FIELDS="format kind repo tag version tree-file tree-sha256 tarball tarball-sha256 keylist-serial"
OPENSSH_MIN=9
# Oldest kit this launcher accepts: "latest" and pre-release flags are unsigned GitHub metadata, so an
# older signed kit is refused even when GitHub points at it. Raised with each launcher release.
KIT_MIN_VERSION="1.0.0-pre.8"

NOC_HOME="${HOME}/hermes-noc"
BIN_DIR="${NOC_HOME}/bin"
GH="${BIN_DIR}/gh"
STATE_DIR="${NOC_HOME}/state"
LOG_DIR="${NOC_HOME}/logs"
SIGNIN_LOG="${STATE_DIR}/signin.log"
SIGNIN_PID="${STATE_DIR}/signin.pid"
SIGNIN_URL="https://github.com/login/device"
INVITE_URL="https://github.com/orgs/${ORG}/invitation"

LOG_FILE=""
CHECK_ONLY=0
KIT_TAG=""
SIGNIN_WAIT=300
OPEN_BROWSER=1
ARCH=""

# Keep gh quiet and non-interactive in the calls this script makes.
export GH_NO_UPDATE_NOTIFIER=1 GH_NO_EXTENSION_UPDATE_NOTIFIER=1 GH_SPINNER_DISABLED=1 NO_COLOR=1

# ---- Output -------------------------------------------------------------------
say() {
  printf '%s\n' "$*"
  if [ -n "$LOG_FILE" ]; then
    printf '%s %s\n' "$(/bin/date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$LOG_FILE" 2>/dev/null || true
  fi
}
ok()   { say "  OK    $*"; }
info() { say "        $*"; }
todo() { say "  TODO  $*"; }
bad()  { say "  STOP  $*"; }
step() { say ""; say "== $* =="; }

finish() {
  # finish CODE MESSAGE...
  local code="$1"; shift
  say ""
  if [ "$code" -eq 0 ]; then say "RESULT: OK (exit 0)"; else say "RESULT: stopped (exit $code)"; fi
  for line in "$@"; do say "$line"; done
  exit "$code"
}

usage() {
  /usr/bin/sed -n '/^# Usage:/,/^#  45/p' "${BASH_SOURCE[0]:-$0}" 2>/dev/null | /usr/bin/sed 's/^# \{0,1\}//'
}

# ---- Helpers ------------------------------------------------------------------
sha256_of() { /usr/bin/shasum -a 256 "$1" 2>/dev/null | /usr/bin/awk '{print $1}'; }

detect_arch() {
  if [ "$(/usr/sbin/sysctl -n hw.optional.arm64 2>/dev/null)" = "1" ]; then
    ARCH="arm64"            # Apple silicon (also when the shell runs under Rosetta)
  elif [ "$(/usr/bin/uname -m)" = "x86_64" ]; then
    ARCH="amd64"            # Intel
  else
    ARCH=""
  fi
}

pinned_zip_sha() { if [ "$ARCH" = "arm64" ]; then echo "$GH_ZIP_SHA256_arm64"; else echo "$GH_ZIP_SHA256_amd64"; fi; }
pinned_bin_sha() { if [ "$ARCH" = "arm64" ]; then echo "$GH_BIN_SHA256_arm64"; else echo "$GH_BIN_SHA256_amd64"; fi; }

# 0 = installed and matches the pin, 1 = missing, 2 = present but different, 3 = a gh an earlier launcher pinned
gh_state() {
  [ -f "$GH" ] || return 1
  local s; s="$(sha256_of "$GH")"
  [ "$s" = "$(pinned_bin_sha)" ] && return 0
  case " $GH_BIN_SHA256_PREVIOUS " in *" $s "*) [ -n "$s" ] && return 3 ;; esac
  return 2
}

# --active: only the account gh uses counts. Without it, one stale saved account fails the check even when the
# active one is fine, and every run starts a new sign-in.
signed_in() { "$GH" auth status --active --hostname "$GH_HOSTNAME" >/dev/null 2>&1; }
gh_login_name() { "$GH" api user --jq .login 2>/dev/null; }

signin_pending() {
  # A background `gh auth login` started by this script is still waiting for approval.
  [ -f "$SIGNIN_PID" ] || return 1
  local pid
  pid="$(/bin/cat "$SIGNIN_PID" 2>/dev/null)"
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  /bin/kill -0 "$pid" 2>/dev/null || return 1
  /bin/ps -p "$pid" -o command= 2>/dev/null | /usr/bin/grep -q 'auth login' || return 1
  return 0
}

signin_code() {
  [ -f "$SIGNIN_LOG" ] || return 1
  # gh prints the code as "! One-time code (ABCD-1234) copied to clipboard" (the pinned gh), or as
  # "! First copy your one-time code: ABCD-1234" (older gh, or when the clipboard can't be used).
  /usr/bin/grep -i 'one-time code' "$SIGNIN_LOG" 2>/dev/null | /usr/bin/tail -n 1 \
    | /usr/bin/grep -Eo '[A-Z0-9]{4}-[A-Z0-9]{4}' | /usr/bin/tail -n 1
}

print_code_block() {
  local code="$1"
  say ""
  say "  +------------------------------------------------------------+"
  say "  |  GitHub sign-in code:  $code"
  say "  |  Page: $SIGNIN_URL"
  say "  +------------------------------------------------------------+"
  say ""
  say "  Person at the keyboard: on that page, sign in to GitHub with your work"
  say "  account (two-step sign-in), type the code above, and click Authorize"
  say "  GitHub CLI. The code is also on your clipboard. It expires in about 15 minutes."
  say "  Then tell the AI agent you're done; it runs this script again."
}

# ---- Platform -----------------------------------------------------------------
macos_version() { /usr/bin/sw_vers -productVersion 2>/dev/null; }
# The kit needs macOS 13.5 or newer (its VERSIONS.lock MACOS_MIN), and checking the kit's signatures needs the
# OpenSSH that comes with it (9 or newer): an older Mac would otherwise get "failed its signature" at the end.
# Returns 0 when this Mac is below the floor; MACOS_VER holds the version it read. Used by the run and by --check.
macos_too_old() {
  local major minor rest
  MACOS_VER="$(macos_version)"
  major="${MACOS_VER%%.*}"; rest="${MACOS_VER#*.}"; [ "$rest" = "$MACOS_VER" ] && rest=0; minor="${rest%%.*}"
  case "$major" in ''|*[!0-9]*) major=0 ;; esac
  case "$minor" in ''|*[!0-9]*) minor=0 ;; esac
  [ "$major" -lt 13 ] || { [ "$major" -eq 13 ] && [ "$minor" -lt 5 ]; }
}
macos_floor_stop() {
  bad "macOS $MACOS_VER is too old. The NOC kit needs macOS 13.5 or newer."
  finish 3 "Update macOS (Apple menu > System Settings > General > Software Update), then try again."
}
check_platform() {
  if [ "$(/usr/bin/uname -s)" != "Darwin" ]; then
    bad "This launcher is for macOS only. This computer reports $(/usr/bin/uname -s)."
    finish 3 "Ask the person who sent you this link what to use on this computer."
  fi
  if [ "$(/usr/bin/id -u)" = "0" ]; then
    bad "Don't run this as root or with sudo. It needs no admin rights."
    finish 3 "Run it again as the normal user: /bin/bash ~/hermes-noc/bootstrap.sh"
  fi
  detect_arch
  if [ -z "$ARCH" ]; then
    bad "Unknown processor type ($(/usr/bin/uname -m))."
    finish 3 "Ask the person who sent you this link for help."
  fi
  if macos_too_old; then macos_floor_stop; fi
  ok "macOS $MACOS_VER, $( [ "$ARCH" = arm64 ] && echo 'Apple silicon' || echo 'Intel' ) ($ARCH)"
}

# ---- Step 1: gh ---------------------------------------------------------------
step_gh() {
  step "Step 1 of 4: GitHub's gh tool ($GH_VERSION)"
  gh_state; local st=$?
  if [ $st -eq 0 ]; then
    ok "gh $GH_VERSION is in $BIN_DIR and matches the pinned checksum."
    return 0
  fi
  if [ $st -eq 2 ]; then
    info "$GH is not the pinned gh $GH_VERSION; replacing it with the verified download."
  elif [ $st -eq 3 ]; then
    info "$GH is the gh an earlier launcher pinned; updating it to $GH_VERSION."
  fi

  local zipname="gh_${GH_VERSION}_macOS_${ARCH}.zip"
  local url="${GH_RELEASE_URL}/${zipname}"
  local work
  /bin/mkdir -p "$BIN_DIR" "$NOC_HOME" || finish 12 "Couldn't create $BIN_DIR."
  work="$(/usr/bin/mktemp -d "${NOC_HOME}/.tmp-gh.XXXXXX")" || finish 12 "Couldn't create a temporary folder in $NOC_HOME."

  info "Downloading $url"
  if ! /usr/bin/curl -fsSL --http1.1 --retry 4 --retry-delay 15 --connect-timeout 30 -o "$work/$zipname" "$url"; then
    /bin/rm -rf "$work"
    bad "Couldn't download gh from GitHub (network problem or GitHub busy)."
    finish 10 "Check the internet connection and run the script again in a minute."
  fi

  local got want
  got="$(sha256_of "$work/$zipname")"; want="$(pinned_zip_sha)"
  if [ "$got" != "$want" ]; then
    /bin/mkdir -p "${NOC_HOME}/rejected"
    /bin/mv "$work/$zipname" "${NOC_HOME}/rejected/$zipname" 2>/dev/null
    /bin/rm -rf "$work"
    bad "CHECKSUM MISMATCH for $zipname."
    info "expected sha256 $want"
    info "got      sha256 $got"
    finish 11 "The download is not the file this launcher trusts. Nothing was installed." \
      "AI agent: STOP here. Do not retry, do not download gh some other way, do not work around this." \
      "Person: send this output to the person who sent you the link. The file is kept in ${NOC_HOME}/rejected."
  fi
  ok "Download matches the pinned sha256 ($want)."

  if ! /usr/bin/unzip -q -o "$work/$zipname" "gh_${GH_VERSION}_macOS_${ARCH}/bin/gh" -d "$work/x"; then
    /bin/rm -rf "$work"
    finish 12 "Couldn't unpack $zipname. Run the script again; if it repeats, send this output to the person who sent you the link."
  fi
  local newbin="$work/x/gh_${GH_VERSION}_macOS_${ARCH}/bin/gh"
  got="$(sha256_of "$newbin")"; want="$(pinned_bin_sha)"
  if [ "$got" != "$want" ]; then
    /bin/rm -rf "$work"
    bad "CHECKSUM MISMATCH for the gh program inside the zip."
    info "expected sha256 $want"
    info "got      sha256 $got"
    finish 11 "Nothing was installed. AI agent: STOP here; do not work around this." \
      "Person: send this output to the person who sent you the link."
  fi
  /bin/chmod 755 "$newbin"
  /bin/mv -f "$newbin" "$GH.new" && /bin/mv -f "$GH.new" "$GH"
  /bin/rm -rf "$work"

  local v
  if ! v="$("$GH" --version 2>&1 | /usr/bin/head -n 1)"; then
    bad "gh was installed but won't run: $v"
    finish 12 "Send this output to the person who sent you the link."
  fi
  ok "Installed $v at $GH"
}

# ---- Step 2: sign in ----------------------------------------------------------
start_signin() {
  /bin/mkdir -p "$STATE_DIR"
  : >"$SIGNIN_LOG"
  # Started in its own session so it keeps waiting for the approval after this script
  # (and the AI agent's command) ends. gh prints a one-time code and polls GitHub.
  if [ -x /usr/bin/perl ]; then
    /usr/bin/nohup /usr/bin/perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV or exit 127' \
      "$GH" auth login --hostname "$GH_HOSTNAME" --git-protocol https --web --clipboard \
      </dev/null >>"$SIGNIN_LOG" 2>&1 &
  else
    /usr/bin/nohup "$GH" auth login --hostname "$GH_HOSTNAME" --git-protocol https --web --clipboard \
      </dev/null >>"$SIGNIN_LOG" 2>&1 &
  fi
  echo $! >"$SIGNIN_PID"
  local i=0
  while [ $i -lt 30 ]; do
    [ -n "$(signin_code)" ] && return 0
    signin_pending || break
    /bin/sleep 1; i=$((i + 1))
  done
  [ -n "$(signin_code)" ]
}

step_signin() {
  step "Step 2 of 4: GitHub sign-in"
  if signed_in; then
    ok "Signed in to GitHub as $(gh_login_name)."
    return 0
  fi

  if signin_pending && [ -n "$(signin_code)" ]; then
    local code; code="$(signin_code)"
    info "A sign-in is waiting for approval (code $code). Waiting up to $SIGNIN_WAIT seconds..."
    local waited=0
    while [ $waited -lt "$SIGNIN_WAIT" ]; do
      if signed_in; then
        ok "Signed in to GitHub as $(gh_login_name)."
        /bin/rm -f "$SIGNIN_PID"
        return 0
      fi
      signin_pending || break
      /bin/sleep 5; waited=$((waited + 5))
    done
    if signed_in; then ok "Signed in to GitHub as $(gh_login_name)."; /bin/rm -f "$SIGNIN_PID"; return 0; fi
    if signin_pending; then
      todo "Still waiting for the approval in the browser."
      print_code_block "$code"
      finish 20 "AI agent: show the person the code above, wait until they say it's approved, then run the script again."
    fi
    info "The sign-in attempt ended without a login. Last lines from gh:"
    /usr/bin/tail -n 5 "$SIGNIN_LOG" 2>/dev/null | while IFS= read -r l; do info "  $l"; done
    info "Starting a new sign-in."
  fi

  # A leftover sign-in with no code shown is no use to anyone; end it before starting fresh.
  if signin_pending; then /bin/kill "$(/bin/cat "$SIGNIN_PID")" 2>/dev/null || true; fi

  local attempts=0
  [ -f "$STATE_DIR/signin.attempts" ] && attempts="$(/bin/cat "$STATE_DIR/signin.attempts" 2>/dev/null)"
  case "$attempts" in ''|*[!0-9]*) attempts=0 ;; esac
  attempts=$((attempts + 1))
  /bin/mkdir -p "$STATE_DIR"; echo "$attempts" >"$STATE_DIR/signin.attempts"

  if ! start_signin; then
    bad "Couldn't start the GitHub sign-in. Last lines from gh:"
    /usr/bin/tail -n 10 "$SIGNIN_LOG" 2>/dev/null | while IFS= read -r l; do info "  $l"; done
    finish 21 "Check the internet connection and run the script again." \
      "If it repeats, send this output to the person who sent you the link."
  fi
  if [ "$OPEN_BROWSER" -eq 1 ]; then /usr/bin/open "$SIGNIN_URL" >/dev/null 2>&1 || true; fi
  todo "Waiting for the person to approve the sign-in in the browser."
  print_code_block "$(signin_code)"
  if [ "$attempts" -ge 3 ]; then
    info "This is sign-in attempt $attempts. If the code keeps changing before it can be used, the"
    info "background sign-in is being stopped early. AI agent: run this instead, as a background"
    info "task you can read while it runs, and give the person the code it prints:"
    info "  $GH auth login --hostname $GH_HOSTNAME --git-protocol https --web"
  fi
  finish 20 "AI agent: show the person the code above, wait until they say it's approved, then run the script again."
}

# ---- Step 3: membership -------------------------------------------------------
# Sets MEMBER_STATE to active|pending|none|error and MEMBER_DETAIL.
MEMBER_STATE=""; MEMBER_DETAIL=""
membership() {
  local out err rc
  err="$(/usr/bin/mktemp "${TMPDIR:-/tmp}/hermes-noc.XXXXXX")"
  out="$("$GH" api "user/memberships/orgs/${ORG}" --jq .state 2>"$err")"; rc=$?
  MEMBER_DETAIL="$(/usr/bin/head -c 300 "$err" 2>/dev/null | /usr/bin/tr '\n' ' ')"
  /bin/rm -f "$err"
  if [ $rc -eq 0 ]; then
    case "$out" in
      active)  MEMBER_STATE="active" ;;
      pending) MEMBER_STATE="pending" ;;
      *)       MEMBER_STATE="error"; MEMBER_DETAIL="unexpected state '$out'" ;;
    esac
  elif printf '%s' "$out $MEMBER_DETAIL" | /usr/bin/grep -q 'HTTP 404'; then
    MEMBER_STATE="none"
  else
    MEMBER_STATE="error"
  fi
}

step_member() {
  step "Step 3 of 4: csg-noc membership"
  local who; who="$(gh_login_name)"
  membership
  case "$MEMBER_STATE" in
    active)
      ok "$who is an active member of $ORG." ;;
    pending)
      bad "$who has an invite to $ORG that isn't accepted yet."
      finish 30 "Person: open $INVITE_URL while signed in as $who, accept the invite" \
        "(GitHub asks for two-step sign-in first if it isn't on yet), then tell the AI agent." \
        "AI agent: wait for the person, then run the script again."
      ;;
    none)
      bad "$who is not a member of $ORG and has no invite."
      finish 31 "Person: ask the person who sent you this link to invite the GitHub account '$who' to $ORG." \
        "Check it's the right account: it should be the one with your work email." \
        "AI agent: stop here; re-run the script after the person has accepted the invite."
      ;;
    *)
      bad "Couldn't check membership: $MEMBER_DETAIL"
      finish 32 "Run the script again in a minute. If it repeats, send this output to the person who sent you the link."
      ;;
  esac
}

# ---- Step 4: kit --------------------------------------------------------------
# Sets KIT_STATE to ok|norepo|norelease|error and KIT_TAG_FOUND.
KIT_STATE=""; KIT_TAG_FOUND=""; KIT_DETAIL=""
kit_release() {
  local out err rc
  err="$(/usr/bin/mktemp "${TMPDIR:-/tmp}/hermes-noc.XXXXXX")"
  "$GH" api "repos/${KIT_REPO}" --jq .full_name >/dev/null 2>"$err"; rc=$?
  if [ $rc -ne 0 ]; then
    KIT_DETAIL="$(/usr/bin/head -c 300 "$err" | /usr/bin/tr '\n' ' ')"; /bin/rm -f "$err"
    if printf '%s' "$KIT_DETAIL" | /usr/bin/grep -q 'HTTP 404'; then KIT_STATE="norepo"; else KIT_STATE="error"; fi
    return
  fi
  if [ -n "$KIT_TAG" ]; then
    out="$("$GH" api "repos/${KIT_REPO}/releases/tags/${KIT_TAG}" --jq .tag_name 2>"$err")"; rc=$?
  else
    # "latest" = newest release that is not a pre-release or a draft.
    out="$("$GH" api "repos/${KIT_REPO}/releases/latest" --jq .tag_name 2>"$err")"; rc=$?
  fi
  KIT_DETAIL="$(/usr/bin/head -c 300 "$err" | /usr/bin/tr '\n' ' ')"; /bin/rm -f "$err"
  if [ $rc -eq 0 ] && [ -n "$out" ]; then
    KIT_STATE="ok"; KIT_TAG_FOUND="$out"
  elif printf '%s' "$out $KIT_DETAIL" | /usr/bin/grep -q 'HTTP 404'; then
    KIT_STATE="norelease"
  else
    KIT_STATE="error"
  fi
}

kit_dir_for() { local v="${1#v}"; echo "${NOC_HOME}/kit-${v}"; }

step_kit() {
  step "Step 4 of 4: hermes-kit release"
  kit_release
  case "$KIT_STATE" in
    norepo)
      bad "Signed in and a member of $ORG, but GitHub doesn't show the hermes-kit repo to this account."
      finish 41 "Person: ask the person who sent you this link to give your account access to hermes-kit." ;;
    norelease)
      if [ -n "$KIT_TAG" ]; then
        bad "hermes-kit has no release called $KIT_TAG."
      else
        bad "The kit hasn't been released yet (hermes-kit has no release)."
      fi
      finish 40 "Nothing more to do now. Try again after the person who sent you this link says the kit is out." ;;
    error)
      bad "Couldn't look up the kit release: $KIT_DETAIL"
      finish 42 "Run the script again in a minute. If it repeats, send this output to the person who sent you the link." ;;
  esac

  local tag="$KIT_TAG_FOUND" dir work
  dir="$(kit_dir_for "$tag")"
  work="$(/usr/bin/mktemp -d "${NOC_HOME}/.tmp-kit.XXXXXX")" || finish 42 "Couldn't create a temporary folder in $NOC_HOME."
  /bin/mkdir -p "$work/dl" "$work/x"

  if [ -d "$dir" ]; then
    # A folder from an earlier run is used only if it still matches the signed release (an older launcher
    # never checked it). One that doesn't is moved aside, never deleted and never used.
    if ! kit_fetch "$tag" "$work/dl" meta; then
      /bin/rm -rf "$work"; [ "$KIT_SIG_REFUSED" = 1 ] && { kit_aside "$dir" >/dev/null; kit_refused "$tag" "$KV_WHY"; }
      finish 42 "Couldn't download the kit's signature files. Check the internet connection and run the script again."
    fi
    KV_WHY=""
    if kit_verify_signed "$tag" "$work/dl" meta && kit_verify_tree "$dir" "$work/dl/RELEASE-MANIFEST" existing; then
      /bin/rm -rf "$work"
      ok "Kit $tag is already downloaded in $dir (signatures and files checked)"
      kit_done "$tag" "$dir"
    fi
    if [ "${KIT_SIG_REFUSED:-0}" = 1 ]; then /bin/rm -rf "$work"; kit_aside "$dir" >/dev/null; kit_refused "$tag" "$KV_WHY"; fi
    local aside; aside="$(kit_aside "$dir")" || { /bin/rm -rf "$work"; finish 42 "Couldn't move the old kit folder aside. Run the script again."; }
    info "The kit folder from an earlier run doesn't match the signed release ($KV_WHY); moved to $aside. Downloading it again."
    /bin/rm -rf "$work/dl"; /bin/mkdir -p "$work/dl"
  fi

  info "Downloading kit $tag from $KIT_REPO"
  if ! kit_fetch "$tag" "$work/dl" full; then
    /bin/rm -rf "$work"; [ "$KIT_SIG_REFUSED" = 1 ] && kit_refused "$tag" "$KV_WHY"
    bad "Couldn't download kit $tag."; finish 42 "Check the internet connection and run the script again."
  fi
  # Signatures and the tarball are checked BEFORE anything is unpacked.
  kit_verify_signed "$tag" "$work/dl" full || { /bin/rm -rf "$work"; kit_refused "$tag" "$KV_WHY"; }
  local tgz="$work/dl/hermes-kit-${tag#v}.tar.gz"
  if ! /usr/bin/tar -xzf "$tgz" -C "$work/x"; then
    /bin/rm -rf "$work"
    finish 42 "Couldn't unpack the kit download. Run the script again."
  fi
  local top count
  count="$(/bin/ls -1A "$work/x" | /usr/bin/wc -l | /usr/bin/tr -d ' ')"
  top="$work/x/$(/bin/ls -1A "$work/x" | /usr/bin/head -n 1)"
  if [ "$count" != "1" ] || [ ! -d "$top" ] || [ -L "$top" ]; then
    /bin/rm -rf "$work"; kit_refused "$tag" "the release archive does not hold exactly one folder"
  fi
  kit_verify_tree "$top" "$work/dl/RELEASE-MANIFEST" fresh || { /bin/rm -rf "$work"; kit_refused "$tag" "$KV_WHY"; }
  if [ ! -f "$top/START-HERE.md" ]; then
    /bin/rm -rf "$work"
    bad "The kit release $tag has no START-HERE.md."
    finish 43 "Send this output to the person who sent you the link."
  fi
  # One rename, so a half-finished download never looks like a finished kit.
  if ! /bin/mv "$top" "$dir"; then
    /bin/rm -rf "$work"
    finish 42 "Couldn't move the kit into $dir. Run the script again."
  fi
  /bin/rm -rf "$work"
  ok "Kit $tag downloaded to $dir (signed by $KIT_SIGNERS different keys; every file checked)"
  kit_done "$tag" "$dir"
}

# kit_aside DIR: move a kit folder that failed its checks out of the way (never deleted, never used) and forget
# it in kit.txt. Prints the new path.
kit_aside() {
  local aside; aside="$1.unverified-$(/bin/date +%Y%m%d-%H%M%S)"
  [ -d "$1" ] || return 0
  /bin/mv "$1" "$aside" || return 1
  if [ -f "$STATE_DIR/kit.txt" ] && /usr/bin/grep -qxF "dir=$1" "$STATE_DIR/kit.txt"; then /bin/rm -f "$STATE_DIR/kit.txt"; fi
  echo "$aside"
}

kit_refused() { # tag reason
  bad "KIT RELEASE $1 FAILED ITS SIGNATURE OR FILE CHECK: $2"
  finish 45 "AI agent: STOP here. Don't retry, don't download the kit another way, don't work around this. Nothing was installed. Tell the person to send this output to the person who sent them the link."
}

# kit_fetch TAG DIR full|meta: the release's RELEASE-MANIFEST and signatures (meta), plus the tarball (full).
# GitHub's source archive is never used: it has no signatures.
kit_fetch() {
  local tag="$1" d="$2" mode="$3" tries=0 names
  # A release without RELEASE-MANIFEST is not signed: a refusal (KIT_SIG_REFUSED=1), not a download problem.
  KIT_SIG_REFUSED=0
  names="$("$GH" release view "$tag" --repo "$KIT_REPO" --json assets --jq '.assets[].name' 2>>"${LOG_FILE:-/dev/null}")" || return 1
  printf '%s\n' "$names" | /usr/bin/grep -qx RELEASE-MANIFEST || { KIT_SIG_REFUSED=1; KV_WHY="the release has no RELEASE-MANIFEST (not a signed release)"; return 1; }
  set -- --pattern RELEASE-MANIFEST --pattern 'RELEASE-MANIFEST.*.sig'
  [ "$mode" = full ] && set -- "$@" --pattern "hermes-kit-${tag#v}.tar.gz"
  until "$GH" release download "$tag" --repo "$KIT_REPO" "$@" --dir "$d" --clobber >>"${LOG_FILE:-/dev/null}" 2>&1; do
    tries=$((tries + 1)); [ $tries -ge 3 ] && return 1
    info "Download failed; trying again in 15 seconds ($tries of 3)."; /bin/sleep 15
  done
  return 0
}

# ver_ge A B: A >= B (a final release ranks above its pre-releases; same rule as the kit's ver_ge)
ver_ge() {
  local A="${1#v}" B="${2#v}" pa="" pb=""
  case "$A" in *-*) pa="${A#*-}"; A="${A%%-*}" ;; esac
  case "$B" in *-*) pb="${B#*-}"; B="${B%%-*}" ;; esac
  local IFS=.; local -a a=($A) b=($B); local i
  for i in 0 1 2 3; do
    local x=${a[$i]:-0} y=${b[$i]:-0}
    x=${x%%[!0-9]*}; y=${y%%[!0-9]*}; x=${x:-0}; y=${y:-0}
    ((10#$x > 10#$y)) && return 0
    ((10#$x < 10#$y)) && return 1
  done
  [ -z "$pa" ] && return 0
  [ -z "$pb" ] && return 1
  local -a c=($pa) d=($pb); i=0
  while [ $i -lt ${#c[@]} ] && [ $i -lt ${#d[@]} ]; do
    x="${c[$i]}"; y="${d[$i]}"; i=$((i+1))
    [ "$x" = "$y" ] && continue
    case "$x" in *[!0-9]*|"") case "$y" in *[!0-9]*|"") ;; *) return 0 ;; esac ;;
      *) case "$y" in *[!0-9]*|"") return 1 ;; *) ((10#$x > 10#$y)) && return 0; return 1 ;; esac ;; esac
    [ "$(printf '%s\n%s\n' "$x" "$y" | LC_ALL=C /usr/bin/sort | /usr/bin/head -n 1)" = "$y" ] && return 0; return 1
  done
  [ ${#c[@]} -ge ${#d[@]} ]
}

mf_get() { /usr/bin/sed -n "s/^$2=//p" "$1" | /usr/bin/head -n 1; }

# kit_verify_signed TAG DIR full|meta: sets KV_WHY to the reason and returns 1 when the release must not be used.
# Sets KIT_SIGNERS (distinct keys that signed) and KIT_SIG_REFUSED=1 (a refusal, not a download problem).
kit_verify_signed() {
  local tag="$1" d="$2" m="$2/RELEASE-MANIFEST" line fields="" f ver
  KIT_SIG_REFUSED=1; KIT_SIGNERS=0
  [ -f "$m" ] || { KV_WHY="the release has no RELEASE-MANIFEST (not a signed release)"; return 1; }
  [ "$(/usr/bin/wc -c < "$m" | /usr/bin/tr -d ' ')" -le 4096 ] || { KV_WHY="RELEASE-MANIFEST is too big"; return 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    printf '%s\n' "$line" | /usr/bin/grep -qE '^[a-z0-9-]+=[!-~]+$' || { KV_WHY="RELEASE-MANIFEST has a malformed line"; return 1; }
    fields="$fields ${line%%=*}"
  done < "$m"
  [ "${fields# }" = "$MANIFEST_FIELDS" ] || { KV_WHY="RELEASE-MANIFEST fields are not the expected ones"; return 1; }
  ver="${tag#v}"
  [ "$(mf_get "$m" format)" = "csg-noc-release-manifest/1" ] && [ "$(mf_get "$m" kind)" = kit ] \
    && [ "$(mf_get "$m" repo)" = "$KIT_REPO" ] && [ "$(mf_get "$m" tag)" = "$tag" ] && [ "$(mf_get "$m" version)" = "$ver" ] \
    && [ "$(mf_get "$m" tree-file)" = KIT-TREE.sha256 ] && [ "$(mf_get "$m" tarball)" = "hermes-kit-$ver.tar.gz" ] \
    || { KV_WHY="RELEASE-MANIFEST is not for $KIT_REPO $tag"; return 1; }
  ver_ge "$ver" "$KIT_MIN_VERSION" || { KV_WHY="kit $ver is older than $KIT_MIN_VERSION, the oldest this launcher accepts"; return 1; }
  for f in tree-sha256 tarball-sha256; do
    mf_get "$m" "$f" | /usr/bin/grep -qE '^[0-9a-f]{64}$' || { KV_WHY="RELEASE-MANIFEST $f is malformed"; return 1; }
  done
  # ssh-keygen by absolute path, empty environment (no agent), OpenSSH 9 or newer
  local sv; sv="$(env -i /usr/bin/ssh -V 2>&1 | /usr/bin/sed -n 's/^OpenSSH_\([0-9]*\)\..*/\1/p')"
  [ -n "$sv" ] && [ "$sv" -ge "$OPENSSH_MIN" ] || { KV_WHY="this Mac's OpenSSH is older than $OPENSSH_MIN.0 (can't check signatures)"; return 1; }
  local al="$d/allowed_signers" n t k s seen="" count=0 names nm
  : > "$al"
  printf '%s\n' "$SIGNING_KEYS" | while read -r n t k; do
    [ -n "$n" ] && [ "$t" = ssh-ed25519 ] && printf '%s namespaces="%s" %s %s\n' "$n" "$SIGNING_NAMESPACE" "$t" "$k"; done > "$al"
  for s in "$d"/RELEASE-MANIFEST.*.sig; do
    [ -f "$s" ] || continue
    count=$((count + 1)); [ $count -le 8 ] || { KV_WHY="more than 8 signature files"; return 1; }
    [ "$(/usr/bin/wc -c < "$s" | /usr/bin/tr -d ' ')" -le 4096 ] || continue
    names="$(env -i /usr/bin/ssh-keygen -Y find-principals -s "$s" -f "$al" 2>/dev/null)"
    for nm in $names; do
      if env -i /usr/bin/ssh-keygen -Y verify -f "$al" -I "$nm" -n "$SIGNING_NAMESPACE" -s "$s" < "$m" >/dev/null 2>&1; then
        k="$(printf '%s\n' "$SIGNING_KEYS" | /usr/bin/awk -v n="$nm" '$1 == n {print $3}')"
        [ -n "$k" ] && seen="$seen
$k"
      fi
    done
  done
  KIT_SIGNERS="$(printf '%s\n' "$seen" | /usr/bin/grep . | /usr/bin/sort -u | /usr/bin/wc -l | /usr/bin/tr -d ' ')"
  [ "$KIT_SIGNERS" -ge "$SIGNING_REQUIRED" ] && [ "$SIGNING_REQUIRED" -ge 2 ] \
    || { KV_WHY="$KIT_SIGNERS valid signature(s) from the pinned keys; $SIGNING_REQUIRED needed"; return 1; }
  if [ "$3" = full ]; then
    local tgz="$d/hermes-kit-$ver.tar.gz"
    [ -f "$tgz" ] && [ "$(/usr/bin/shasum -a 256 "$tgz" | /usr/bin/awk '{print $1}')" = "$(mf_get "$m" tarball-sha256)" ] \
      || { KV_WHY="the downloaded archive does not match the signed manifest"; return 1; }
  fi
  KIT_SIG_REFUSED=0
  return 0
}

# kit_verify_tree FOLDER MANIFEST fresh|existing: every file listed in KIT-TREE.sha256 matches, nothing else is
# there (no links), KIT-TREE.sha256 and KIT_VERSION match the signed manifest. "existing" also accepts the
# Python caches and Finder files a used kit folder gains (__pycache__, .pyc, .DS_Store) and the install stages'
# own logs/ folder (every install step writes there).
kit_verify_tree() {
  local top="$1" m="$2" tf="$1/KIT-TREE.sha256" listed found extra
  [ -f "$tf" ] && [ "$(/usr/bin/shasum -a 256 "$tf" | /usr/bin/awk '{print $1}')" = "$(mf_get "$m" tree-sha256)" ] \
    || { KV_WHY="KIT-TREE.sha256 does not match the signed manifest"; return 1; }
  [ "$(/usr/bin/sed -n 's/^KIT_VERSION=//p' "$top/VERSIONS.lock" 2>/dev/null | /usr/bin/tr -d '\r' | /usr/bin/head -n 1)" = "$(mf_get "$m" version)" ] \
    || { KV_WHY="the kit's VERSIONS.lock does not say version $(mf_get "$m" version)"; return 1; }
  [ -z "$(cd "$top" && /usr/bin/find . -type l | /usr/bin/head -n 1)" ] || { KV_WHY="the kit folder holds a link"; return 1; }
  (cd "$top" && /usr/bin/shasum -a 256 -c --quiet KIT-TREE.sha256 >/dev/null 2>&1) || { KV_WHY="a kit file does not match KIT-TREE.sha256"; return 1; }
  listed="$(/usr/bin/sed -E 's/^[0-9a-f]{64} [ *]//' "$tf" | /usr/bin/sort)"
  found="$(cd "$top" && /usr/bin/find . -type f ! -path ./KIT-TREE.sha256 | /usr/bin/sed 's|^\./||' | /usr/bin/sort)"
  if [ "$3" = existing ]; then found="$(printf '%s\n' "$found" | /usr/bin/grep -vE '(^|/)(__pycache__/.*|[^/]*\.pyc|\.DS_Store)$|^logs/')"; fi
  extra="$(/usr/bin/comm -13 <(printf '%s\n' "$listed") <(printf '%s\n' "$found") | /usr/bin/head -n 3 | /usr/bin/tr '\n' ' ')"
  [ -z "$extra" ] || { KV_WHY="files the release does not list: $extra"; return 1; }
  return 0
}

kit_done() {
  /bin/mkdir -p "$STATE_DIR"
  printf 'tag=%s\ndir=%s\n' "$1" "$2" >"$STATE_DIR/kit.txt"
  /bin/rm -f "$STATE_DIR/signin.attempts"
  finish 0 "KIT_DIR=$2" \
    "NEXT: AI agent, read $2/START-HERE.md in full and follow it exactly, using full paths."
}

# ---- --check ------------------------------------------------------------------
run_check() {
  local first=0
  note_first() { [ $first -eq 0 ] && first=$1; }
  say "hermes-noc launcher $LAUNCHER_VERSION: --check (reports only; changes nothing)"
  say ""
  if [ "$(/usr/bin/uname -s)" != "Darwin" ]; then bad "Not macOS."; finish 3; fi
  if macos_too_old; then macos_floor_stop; fi   # same floor as a normal run; --check stays read-only
  detect_arch
  ok "macOS $MACOS_VER, ${ARCH:-unknown processor}"
  say "  home folder for the launcher: $NOC_HOME"

  gh_state; local st=$?
  case $st in
    0) ok "gh: $("$GH" --version 2>/dev/null | /usr/bin/head -n 1) at $GH, sha256 matches the pin" ;;
    1) todo "gh: not installed yet (would download gh $GH_VERSION to $GH)"; note_first 10 ;;
    2) todo "gh: $GH is present but NOT the pinned $GH_VERSION (sha256 $(sha256_of "$GH")); a normal run replaces it"; note_first 11 ;;
    3) todo "gh: $GH is the gh an earlier launcher pinned; a normal run updates it to $GH_VERSION"; note_first 10 ;;
  esac
  local other; other="$(command -v gh 2>/dev/null || true)"
  if [ -n "$other" ] && [ "$other" != "$GH" ]; then info "(another gh is on PATH at $other; the launcher doesn't use it)"; fi

  if [ $st -ne 0 ]; then
    info "sign-in, membership and kit: not checked (needs the launcher's gh first)"
  elif ! signed_in; then
    if signin_pending && [ -n "$(signin_code)" ]; then
      todo "GitHub sign-in: waiting for approval, code $(signin_code) at $SIGNIN_URL"
    else
      todo "GitHub sign-in: not signed in"
    fi
    note_first 20
    info "membership and kit: not checked (needs sign-in)"
  else
    local who; who="$(gh_login_name)"
    ok "GitHub sign-in: $who"
    membership
    case "$MEMBER_STATE" in
      active)  ok "$ORG membership: active" ;;
      pending) todo "$ORG membership: invite not accepted yet ($INVITE_URL)"; note_first 30 ;;
      none)    todo "$ORG membership: not a member, no invite"; note_first 31 ;;
      *)       todo "$ORG membership: couldn't check ($MEMBER_DETAIL)"; note_first 32 ;;
    esac
    if [ "$MEMBER_STATE" = "active" ]; then
      kit_release
      case "$KIT_STATE" in
        ok)
          local d; d="$(kit_dir_for "$KIT_TAG_FOUND")"
          if [ -d "$d" ]; then
            # a folder already there counts as ready only if it still matches the signed release
            local w; w="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/hermes-noc-check.XXXXXX")"; /bin/mkdir -p "$w/dl"
            KV_WHY="couldn't download the release's signature files"
            if kit_fetch "$KIT_TAG_FOUND" "$w/dl" meta && kit_verify_signed "$KIT_TAG_FOUND" "$w/dl" meta \
               && kit_verify_tree "$d" "$w/dl/RELEASE-MANIFEST" existing && [ -f "$d/START-HERE.md" ]; then
              ok "kit: $KIT_TAG_FOUND downloaded at $d (signatures and files checked)"
            else
              todo "kit: the folder at $d is not verified ($KV_WHY); a normal run checks it again"
              if [ "${KIT_SIG_REFUSED:-0}" = 1 ]; then note_first 45; else note_first 44; fi
            fi
            /bin/rm -rf "$w"
          else todo "kit: release $KIT_TAG_FOUND available, not downloaded yet"; note_first 44; fi ;;
        norelease) todo "kit: no hermes-kit release yet"; note_first 40 ;;
        norepo)    todo "kit: this account can't see $KIT_REPO"; note_first 41 ;;
        *)         todo "kit: couldn't check ($KIT_DETAIL)"; note_first 42 ;;
      esac
    else
      info "kit: not checked (needs active membership)"
    fi
  fi
  local k
  for k in "$NOC_HOME"/kit-*; do [ -d "$k" ] && info "kit folder on disk: $k"; done
  say ""
  if [ $first -eq 0 ]; then say "RESULT: everything is ready (exit 0)"; else say "RESULT: not ready yet (exit $first)"; fi
  exit $first
}

# ---- Main ---------------------------------------------------------------------
main() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --check) CHECK_ONLY=1 ;;
      --kit-tag) shift; KIT_TAG="${1:-}"; [ -n "$KIT_TAG" ] || { usage; exit 2; } ;;
      --kit-tag=*) KIT_TAG="${1#*=}" ;;
      --wait) shift; SIGNIN_WAIT="${1:-}" ;;
      --wait=*) SIGNIN_WAIT="${1#*=}" ;;
      --no-browser) OPEN_BROWSER=0 ;;
      -h|--help) usage; exit 0 ;;
      *) say "Unknown option: $1"; usage; exit 2 ;;
    esac
    shift
  done
  case "$SIGNIN_WAIT" in ''|*[!0-9]*) say "--wait needs a number of seconds"; exit 2 ;; esac

  if [ $CHECK_ONLY -eq 1 ]; then run_check; fi

  /bin/mkdir -p "$LOG_DIR" 2>/dev/null && LOG_FILE="$LOG_DIR/bootstrap.log"
  say "hermes-noc launcher $LAUNCHER_VERSION ($(/bin/date '+%Y-%m-%d %H:%M'))"
  check_platform
  step_gh
  step_signin
  step_member
  step_kit
}

# Run only when executed, not when sourced (the tests source it).
if [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then main "$@"; fi
