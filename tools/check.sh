#!/usr/bin/env bash
# tools/check.sh -- the cheap checks and the coherence checks. No Omarchy
# session needed: what needs the real session (screenshots, toggles, the boot
# preview) lives in CONTRIBUTING.md's clean-room test instead.
#
#   ./tools/check.sh
#
# Docker is used for exactly one thing: shellcheck, when it is not installed
# on the host. Everything else runs here.

set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")

failures=0
fail() {
  echo "  FAIL: $*" >&2
  failures=$((failures + 1))
}
section() {
  echo "· $*"
}

# --- shell ---------------------------------------------------------------

check_shell() { # <files...>
  section "bash -n and shellcheck"
  local f
  for f in "$@"; do
    bash -n "$f" || fail "bash -n: $f"
  done
  if command -v shellcheck >/dev/null 2>&1; then
    shellcheck -S warning "$@" || fail "shellcheck"
  elif command -v docker >/dev/null 2>&1; then
    docker run --rm -v "$ROOT:$ROOT" -w "$ROOT" koalaman/shellcheck:stable \
      -S warning "$@" || fail "shellcheck (docker)"
  else
    fail "neither shellcheck nor docker is available"
  fi
}

# --- python --------------------------------------------------------------

check_python() { # <files...>
  section "python compile (pycache kept out of the tree)"
  local cache
  cache=$(mktemp -d)
  PYTHONPYCACHEPREFIX="$cache" python3 -m py_compile "$@" || fail "py_compile"
  rm -rf "$cache"
}

# --- QML -----------------------------------------------------------------

check_qml() { # <files...>
  section "qmllint"
  local omarchy="${OMARCHY_PATH:-/usr/share/omarchy}" lint=""
  # The pack is Qt6 QML (typed function signatures and all). A Qt5 qmllint --
  # still the one on PATH on some machines -- dies silently on that syntax,
  # so only a 6.x binary counts.
  for candidate in qmllint /usr/lib/qt6/bin/qmllint; do
    if command -v "$candidate" >/dev/null 2>&1 &&
       [[ $("$candidate" --version 2>/dev/null) == *" 6."* ]]; then
      lint="$candidate"
      break
    fi
  done
  if [[ -z $lint ]]; then
    echo "  skip: no Qt6 qmllint installed" >&2
    return 0
  fi
  "$lint" -I "$omarchy/shell" "$@" || fail "qmllint"
}

# --- plugin validation ----------------------------------------------------

check_validate() { # <dir>
  section "omarchy-plugin-validate $1"
  if ! command -v omarchy-plugin-validate >/dev/null 2>&1; then
    fail "omarchy-plugin-validate is not installed"
    return 0
  fi
  omarchy-plugin-validate "$1" >/dev/null || fail "plugin validation"
}

# --- coherence: main repo --------------------------------------------------

check_main_coherence() {
  section "coherence with provider.json"
  if python3 - "$ROOT" <<'PY'
import hashlib, json, pathlib, re, sys
root = pathlib.Path(sys.argv[1])
errors = []
def bad(message):
    errors.append(message)
provider = json.loads((root / "provider.json").read_text())
slug, cli = provider["slug"], provider["cli"]
service = (root / "Service.qml").read_text()
manifest = json.loads((root / "manifest.json").read_text())
cli = (root / "bin" / "omarchy-matrix").read_text()
plymouth = (root / "lib" / "derive-plymouth.py").read_text()
# No switches: Omarchy's own choices decide every piece. Up to 1.2.x a settings
# file and a bar widget of the pack's own duplicated them.
if re.search(r'\.config/omarchy/[^"]*\.json', service):
    bad("Service.qml reads a settings file: the rain must follow Omarchy's choices")
if "read_setting" in cli or "write_setting" in cli:
    bad("bin/omarchy-matrix keeps settings: the pieces follow Omarchy's choices")
if "widget" in provider:
    bad("provider.json names a widget: the pack has none since 1.3")
# The IPC target the service registers is the provider's ipc.
m = re.search(r'target:\s*"([^"]+)"', service)
if not m or m.group(1) != provider["ipc"]:
    bad(f"Service.qml IPC target is {m.group(1) if m else 'missing'}, want {provider['ipc']}")
# The manifest is the provider's plugin.
if manifest.get("id") != provider["plugin"]["id"]:
    bad(f"manifest id is {manifest.get('id')}, want {provider['plugin']['id']}")
for kind, path in manifest.get("entryPoints", {}).items():
    if not (root / path).is_file():
        bad(f"entryPoint {kind} points at missing {path}")
plugindir = root / provider["plugin"]["dir"]
for name in provider["plugin"]["files"]:
    if not (plugindir / name).is_file():
        bad(f"plugin file missing: {name}")
# The rain's background: a file of its own, marked by -live-, and never in the
# carousel as well. There, the theme alone would offer a still that never moves,
# and the pack would list the rain twice.
live = provider.get("liveBackground", "")
if "-live-" not in pathlib.Path(live).name:
    bad(f"liveBackground is {live!r}, want a file name with -live- in it")
elif not (root / live).is_file():
    bad(f"liveBackground {live} is missing")
stray = sorted(p.name for p in (root / "backgrounds").glob("*-live-*"))
if stray:
    bad(f"backgrounds/ holds {stray}: the rain's still goes in liveBackground only")
# The still is the thumbnail, the marker and what the desktop shows during the
# one-second lead-in, so it must stay a 16:10 superset in the live palette.
import struct
try:
    with open(root / live, "rb") as fh:
        header = fh.read(24)
    if header[12:16] != b"IHDR":
        bad(f"liveBackground {live} is not a PNG")
    elif struct.unpack(">II", header[16:24]) != (3840, 2400):
        bad(f"liveBackground {live} is not 3840x2400")
except OSError:
    pass
# Keep the curated carousel free of byte-identical copies. A duplicate makes
# the background menu longer without offering another scene.
backgrounds = root / "backgrounds"
for name in ("11-falling-code.jpg", "12-mono-rain.jpg", "13-after-hours.jpg"):
    if not (backgrounds / name).is_file():
        bad(f"curated background is missing: {name}")
seen_backgrounds = {}
for image in sorted(backgrounds.glob("*")):
    if not image.is_file():
        continue
    digest = hashlib.sha256(image.read_bytes()).hexdigest()
    other = seen_backgrounds.get(digest)
    if other:
        bad(f"duplicate background: {other.name} and {image.name}")
    else:
        seen_backgrounds[digest] = image
# License: the manifest says MIT and the file to back it is there.
if manifest.get("license") != "MIT":
    bad(f"manifest license is {manifest.get('license')!r}, want 'MIT'")
if not (root / "LICENSE").is_file():
    bad("LICENSE is missing")
# The update fetches from a URL written out in the CLI, not read from the
# provider: see the updates section of bin/omarchy-matrix for why. It must stay
# the provider's own repository, and it must stay a fetch of one named commit:
# no branch pull may ever run downloaded code again.
urls = re.findall(r'git -C "\$dir" fetch --quiet (\S+) ', cli)
if len(urls) != 2 or set(urls) != {provider["repoUrl"]}:
    bad(f"the update URLs in bin/omarchy-matrix are {urls}, want {provider['repoUrl']} twice")
if "pull --ff-only" in cli:
    bad("bin/omarchy-matrix pulls a branch: updates must name one commit")
if "merge --ff-only" not in cli or "^[0-9a-f]{40}$" not in cli:
    bad("bin/omarchy-matrix does not gate updates on a full commit SHA with a fast-forward merge")
# The rain covers Omarchy's screensaver and never decides when it runs. A
# third-party service gets a scoped shell that cannot see Stay Awake, the idle
# timings or the lock. Up to 1.2.0 each of these left the pack with no
# screensaver at all, while every check here passed.
for needle in ("IdleMonitor", "firstPartyServiceFor", "shellConfig", "_services"):
    if needle in service:
        bad(f"Service.qml uses {needle}: the rain must follow Omarchy's screensaver, not decide on its own")
if '"org.omarchy.screensaver"' not in service:
    bad("Service.qml does not follow Omarchy's screensaver layer (org.omarchy.screensaver)")
# Since Omarchy 4.6 the screensaver is a layer surface. A window list never
# shows it, and the rain then never covers it.
if "ToplevelManager" in service or "openlayer" not in service or "closelayer" not in service:
    bad("Service.qml does not follow the screensaver through compositor layer events")
# The binary refuses to start while any command line holds its layer name, so
# the service's own probe must not spell it in the command it runs.
if "org[.]omarchy[.]screensaver" not in service:
    bad("Service.qml probes for the screensaver with a command line that blocks its launch")
if "omarchy-toggle screensaver-off on" in cli:
    bad("bin/omarchy-matrix switches Omarchy's screensaver off: that flag belongs to the user")
# The backlight hook is a complete, removable initramfs layer. It must run
# before Plymouth and its generated config must survive into the active theme.
for path in (
    root / "initcpio/hooks/omarchy-matrix-backlight",
    root / "initcpio/install/omarchy-matrix-backlight",
    root / "initcpio/99-omarchy-matrix-backlight.conf",
):
    if not path.is_file():
        bad(f"early backlight source is missing: {path.relative_to(root)}")
initcpio_config = (root / "initcpio/99-omarchy-matrix-backlight.conf").read_text()
if 'omarchy-matrix-backlight' not in initcpio_config or 'plymouth' not in initcpio_config:
    bad("the early backlight hook is not ordered before Plymouth")
# The splash keeps its named tuning knobs and helpers. Names and structure,
# not values: values are tuned by eye against preview-plymouth.sh, and the
# check must not freeze them.
for name in ('BOOT_BACKGROUND_HEX', 'CRT_VIGNETTE_OPACITY', 'CAPS_POLL_FRAMES',
             'PANEL_ROW_CENTER'):
    if not re.search(rf'^{name}\s*=', plymouth, re.M):
        bad(f"derive-plymouth.py no longer defines {name}")
for name in ('write_early_backlight_config', 'install_early_backlight'):
    if f'def {name}' not in plymouth:
        bad(f"derive-plymouth.py no longer defines {name}")
if 'crt-vignette.png' not in plymouth:
    bad("derive-plymouth.py no longer stages crt-vignette.png")
if 'mx_vignette' not in plymouth:
    bad("derive-plymouth.py no longer paints the vignette layer")
rain = (root / "MatrixRain.qml").read_text()
for needle in (
    'property int startDelayMs: 1000',
    'property bool delayingStart: false',
    'now - root.lastFrameAt >= root.suspendGapMs',
    'root.restart()\n        return',
    'Component.onCompleted: if (root.running',
    'visible: !root.delayingStart',
):
    if needle not in rain:
        bad(f"MatrixRain.qml does not preserve the delayed restart ({needle!r})")
if service.count('startDelayMs: 1000') < 2 or 'startDelayMs: 0' in service:
    bad("Service.qml does not hold the desktop and the screensaver for one second each")
if service.count('onRunningChanged: if (running) restart()') < 2:
    bad("Service.qml does not restart the hold once running is true (desktop and screensaver)")
# Both rain panels are black: while the shader hides during the one-second
# hold, a transparent panel would show Omarchy's still instead of black.
if service.count('color: "black"') < 2:
    bad('Service.qml does not hold black behind the desktop and the screensaver')
lock_deriver = (root / "lib/derive-lock.py").read_text()
for needle in ('startDelayMs: 1000', 'onRunningChanged: if (running) restart()'):
    if needle not in lock_deriver:
        bad(f"derive-lock.py does not restart with the black lead-in ({needle!r})")
callback = plymouth.find('Plymouth.SetDisplayPasswordFunction(mx_password_callback)')
crt = plymouth.find('Optional CRT vignette')
if callback == -1 or crt == -1 or callback > crt:
    bad("the CRT layer is initialized before the password callback")
for needle in (
    'if (shown == previous) return;',
    'if (was_open == 0) {',
    'global.mx_caps_frames >= $CAPS_POLL_FRAMES',
):
    if needle not in plymouth:
        bad(f"derive-plymouth.py does not keep the low-work password path ({needle!r})")
early_sudo = plymouth.find('subprocess.run(["sudo", "-v"], check=True)')
asset_stage = plymouth.find('font, face, early_backlight = stage(staging, colours, theme_dir)')
if early_sudo == -1 or asset_stage == -1 or early_sudo > asset_stage:
    bad("derive-plymouth.py does not authenticate before generating splash assets")
for needle in (
    'remove_early_backlight',
    'initramfs_rebuild',
    'early_backlight_present',
    'current_plymouth_theme',
):
    if needle not in cli:
        bad(f"bin/omarchy-matrix does not remove its early backlight layer ({needle})")
pack = (root / "lib/pack.sh").read_text()
for needle in (
    'EARLY_HOOK',
    'EARLY_INSTALL',
    'EARLY_CONFIG',
    'early_backlight_present',
    'initramfs_rebuild',
    'current_plymouth_theme',
):
    if needle not in pack:
        bad(f"lib/pack.sh does not hold the single copy ({needle})")
for message in errors:
    print(f"  FAIL: {message}")
sys.exit(1 if errors else 0)
PY
  then
    :
  else
    failures=$((failures + 1))
  fi
}

check_repo_hygiene() {
  section "no agent files, no symlinks"
  local tracked
  tracked=$(git -C "$ROOT" ls-files)
  grep -qx "AGENTS.md" <<<"$tracked" && fail "AGENTS.md is tracked"
  grep -qx "CLAUDE.md" <<<"$tracked" && fail "CLAUDE.md is tracked"
  grep -q "^\.claude/" <<<"$tracked" && fail ".claude/ is tracked"
  grep -q "^120000" <<<"$(git -C "$ROOT" ls-files -s)" && fail "a symlink is tracked"
  # And none hiding untracked in the tree either (outside ignored paths).
  local f links
  links=$(git -C "$ROOT" status --porcelain --ignored=no | awk '$1 == "??" {print $2}')
  for f in $links; do
    if [[ -L $ROOT/$f ]]; then fail "symlink on disk: $f"; fi
  done
  return 0
}

# --- initramfs backlight ----------------------------------------------------

check_early_backlight() {
  section "early initramfs backlight hook"
  local tmp hook order
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' RETURN
  hook="$ROOT/initcpio/hooks/omarchy-matrix-backlight"
  mkdir -p "$tmp/etc/initcpio/install"
  touch "$tmp/etc/initcpio/install/omarchy-matrix-backlight"
  local splash
  for splash in plymouth omarchy-splash; do
    order=$(OMARCHY_MATRIX_ETC_ROOT="$tmp" bash -c 'HOOKS=(base udev "$2" keyboard); source "$1"; printf "%s " "${HOOKS[@]}"' \
      bash "$ROOT/initcpio/99-omarchy-matrix-backlight.conf" "$splash")
    [[ $order == "base udev omarchy-matrix-backlight $splash keyboard " ]] || {
      fail "the early backlight hook is not immediately before $splash: [$order]"
      return 0
    }
  done
  mkdir -p "$tmp/backlight/intel_backlight"
  printf '100\n' >"$tmp/backlight/intel_backlight/max_brightness"
  printf '1\n' >"$tmp/backlight/intel_backlight/brightness"
  printf 'DEVICE=intel_backlight\nPERCENT=20\n' >"$tmp/config"
  OMARCHY_MATRIX_BACKLIGHT_CONFIG="$tmp/config" \
    OMARCHY_MATRIX_BACKLIGHT_ROOT="$tmp/backlight" \
      sh -c 'root=/dev/mapper/root; . "$1"; run_hook; [[ $root == /dev/mapper/root ]]' sh "$hook" || {
        fail "the early backlight hook does not preserve mkinitcpio root"
      return 0
    }
  [[ $(<"$tmp/backlight/intel_backlight/brightness") == 20 ]] ||
    fail "the early backlight hook did not set 20%"

  printf 'DEVICE=../../bad\nPERCENT=20\n' >"$tmp/config"
  printf '1\n' >"$tmp/backlight/intel_backlight/brightness"
  OMARCHY_MATRIX_BACKLIGHT_CONFIG="$tmp/config" \
    OMARCHY_MATRIX_BACKLIGHT_ROOT="$tmp/backlight" \
    sh -c '. "$1"; run_hook' sh "$hook" || fail "the malformed hook fixture failed"
  [[ $(<"$tmp/backlight/intel_backlight/brightness") == 1 ]] ||
    fail "the early backlight hook accepts an unsafe device name"
}

# --- the boot screen over Omarchy's splash ------------------------------------
# The hook edits the screen that asks for the disk's password. Runs the real
# build() with mkinitcpio's helpers stubbed, against this machine's Omarchy
# splash when there is one, and against a fixture that has the same two places.

check_splash_overlay() {
  section "boot screen over Omarchy's splash"
  local tmp hook conf order ui assets name source
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' RETURN
  hook="$ROOT/initcpio/install/omarchy-matrix-splash"
  conf="$ROOT/initcpio/99-omarchy-matrix-splash.conf"
  ui="$tmp/buildroot/usr/lib/omarchy-splash/ui"
  assets="$tmp/assets"

  # Order, and the guard against a drop-in left without its hook.
  mkdir -p "$tmp/etc/initcpio/install"
  order=$(OMARCHY_MATRIX_ETC_ROOT="$tmp" bash -c 'HOOKS=(base omarchy-splash block); source "$1"; source "$1"; printf "%s " "${HOOKS[@]}"' bash "$conf")
  [[ $order == 'base omarchy-splash block ' ]] ||
    fail "the splash drop-in adds a hook that is not installed: [$order]"
  touch "$tmp/etc/initcpio/install/omarchy-matrix-splash"
  order=$(OMARCHY_MATRIX_ETC_ROOT="$tmp" bash -c 'HOOKS=(base omarchy-splash block); source "$1"; source "$1"; printf "%s " "${HOOKS[@]}"' bash "$conf")
  [[ $order == 'base omarchy-splash omarchy-matrix-splash block ' ]] ||
    fail "the splash hook is not right after omarchy-splash, once: [$order]"

  mkdir -p "$assets" "$tmp/fixture"
  for name in MatrixSplash.qml Story.js box-key.png box-bar.png box-granted.png box-denied.png \
    keydots.png bar.png digits.png crt-vignette.png line-boot-0.png lineglow-boot-0.png; do
    echo "$name" >"$assets/$name"
  done
  cat >"$tmp/fixture/shell.qml" <<'QML'
ShellRoot {
  property string phase: "splash"
  readonly property Password password: Password {
  }
  readonly property Layouts layouts: Layouts {
  }
  property real progress: 0
  property string message: ""
  function settle() {
  }
}
QML
  cat >"$tmp/fixture/Splash.qml" <<'QML'
PanelWindow {
  // Keys arrive through an invisible TextInput rather than a plain Item
  TextInput {
  }
}
QML

  run_hook_build() { # <splash ui sources>
    rm -rf "$tmp/buildroot"
    mkdir -p "$ui"
    cp "$1/shell.qml" "$1/Splash.qml" "$ui/"
    BUILDROOT="$tmp/buildroot" OMARCHY_MATRIX_SPLASH_ASSETS="$assets" bash -c '
      warning() { echo "WARNING: $*"; }
      add_file() { mkdir -p "$BUILDROOT${2%/*}" && cp "$1" "$BUILDROOT$2"; }
      source "$1"
      build
    ' bash "$hook"
  }

  local sources=("$tmp/fixture")
  source=/usr/share/omarchy/default/splash/ui
  [[ -f $source/shell.qml ]] && sources+=("$source")
  for source in "${sources[@]}"; do
    run_hook_build "$source" >/dev/null || fail "the splash hook fails on $source"
    # Exactly these lines are added: a cut brace would break the whole screen.
    diff <(diff "$source/Splash.qml" "$ui/Splash.qml" | grep '^[<>]') - >/dev/null <<'WANT' ||
>   Loader {
>     anchors.fill: parent
>     Component.onCompleted: setSource("MatrixSplash.qml", { shell: window.shell })
>   }
> 
WANT
      fail "the splash hook does not add exactly the Loader to $source/Splash.qml"
    diff <(diff "$source/shell.qml" "$ui/shell.qml" | grep '^[<>]') - >/dev/null <<'WANT' ||
>   property int matrixGranted: 0
> 
>     matrixGranted++
WANT
      fail "the splash hook does not add exactly the unlock counter to $source/shell.qml"
    [[ -f $ui/MatrixSplash.qml && -f $ui/mx/Story.js && -f $ui/mx/line-boot-0.png ]] ||
      fail "the splash hook does not add the screen and its pictures"
  done

  # Omarchy's screen stays byte for byte when anything is off.
  untouched() { # <what>
    cmp -s "$1/shell.qml" "$ui/shell.qml" && cmp -s "$1/Splash.qml" "$ui/Splash.qml" &&
      [[ ! -e $ui/MatrixSplash.qml ]]
  }
  mv "$assets/box-denied.png" "$tmp/kept"
  grep -q WARNING <<<"$(run_hook_build "$tmp/fixture")" || fail "a missing picture is not reported"
  untouched "$tmp/fixture" || fail "the splash hook edits the screen with a picture missing"
  mv "$tmp/kept" "$assets/box-denied.png"

  local broken
  for broken in 's/function settle()/function done()/' 's/property real progress:/property real done:/'; do
    mkdir -p "$tmp/changed"
    cp "$tmp/fixture/"*.qml "$tmp/changed/"
    sed -i "$broken" "$tmp/changed/shell.qml"
    grep -q WARNING <<<"$(run_hook_build "$tmp/changed")" || fail "a changed Omarchy splash is not reported ($broken)"
    untouched "$tmp/changed" || fail "the splash hook edits a changed Omarchy splash ($broken)"
  done

  # The CLI asks the hook itself whether it still fits.
  HOME="$tmp" OMARCHY_PATH="$tmp/omarchy" bash -c 'source "$0" -h >/dev/null; splash_overlay_fits "$1"' \
    "$ROOT/bin/omarchy-matrix" "$ROOT" && fail "splash_overlay_fits accepts an Omarchy without the splash"
  mkdir -p "$tmp/omarchy/default/splash/ui"
  cp "$tmp/fixture/"*.qml "$tmp/omarchy/default/splash/ui/"
  HOME="$tmp" OMARCHY_PATH="$tmp/omarchy" bash -c 'source "$0" -h >/dev/null; splash_overlay_fits "$1"' \
    "$ROOT/bin/omarchy-matrix" "$ROOT" || fail "splash_overlay_fits rejects a splash that fits"
  unset -f run_hook_build untouched
}

# --- boot off removes the hook ------------------------------------------------
# Off must leave nothing in /etc, or the next rebuild looks for a missing
# hook. Runs the real remove_early_backlight with a stub sudo and a scratch
# ETC_ROOT, so no real sudo runs and /etc is never touched.

check_early_backlight_removal() {
  section "boot off removes the early backlight hook"
  local tmp
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' RETURN
  mkdir -p "$tmp/home" "$tmp/fakebin" \
    "$tmp/etc/initcpio/hooks" "$tmp/etc/initcpio/install" "$tmp/etc/mkinitcpio.conf.d"
  touch "$tmp/etc/initcpio/hooks/omarchy-matrix-backlight" \
    "$tmp/etc/initcpio/install/omarchy-matrix-backlight" \
    "$tmp/etc/mkinitcpio.conf.d/99-omarchy-matrix-backlight.conf"
  cat >"$tmp/fakebin/sudo" <<'SH'
#!/bin/bash
# Test double: no privilege, just log and run. Refuse any path outside the
# scratch root, so a run as root can never touch the real /etc.
echo "$*" >>"$SUDO_LOG"
for arg in "${@:2}"; do [[ $arg == -* || $arg == "$SCRATCH"/* ]] || exit 1; done
exec "$@"
SH
  chmod +x "$tmp/fakebin/sudo"
  if ! HOME="$tmp/home" OMARCHY_MATRIX_ETC_ROOT="$tmp" SUDO_LOG="$tmp/sudo.log" SCRATCH="$tmp" \
    PATH="$tmp/fakebin:$PATH" \
    bash -c 'source "$0" -h >/dev/null; set +e; remove_early_backlight' \
    "$ROOT/bin/omarchy-matrix"; then
    fail "remove_early_backlight did not remove the hook files"
    return 0
  fi
  local f
  for f in \
    "$tmp/etc/initcpio/hooks/omarchy-matrix-backlight" \
    "$tmp/etc/initcpio/install/omarchy-matrix-backlight" \
    "$tmp/etc/mkinitcpio.conf.d/99-omarchy-matrix-backlight.conf"; do
    if [[ -e $f ]]; then
      fail "hook file stayed: ${f#"$tmp"}"
    fi
  done
  if HOME="$tmp/home" OMARCHY_MATRIX_ETC_ROOT="$tmp" \
    PATH="$tmp/fakebin:$PATH" \
    bash -c 'source "$0" -h >/dev/null; set +e; early_backlight_present' \
    "$ROOT/bin/omarchy-matrix"; then
    fail "early_backlight_present is still true after removal"
  fi
  grep -q "99-omarchy-matrix-backlight.conf" "$tmp/sudo.log" 2>/dev/null ||
    fail "sudo was not asked to remove the drop-in with its .conf suffix"
}

check_early_backlight_paths() {
  section "early backlight paths agree"
  if python3 - "$ROOT" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
errors = []
def bad(message):
    errors.append(message)
want = {
    "hook": "/etc/initcpio/hooks/omarchy-matrix-backlight",
    "install": "/etc/initcpio/install/omarchy-matrix-backlight",
    "config": "/etc/mkinitcpio.conf.d/99-omarchy-matrix-backlight.conf",
}
pack = (root / "lib/pack.sh").read_text()
cli = (root / "bin/omarchy-matrix").read_text()
uninstall = (root / "uninstall.sh").read_text()
# The single copy lives in lib/pack.sh, with the test-overridable etc root.
for path in want.values():
    if path not in pack:
        bad(f"lib/pack.sh does not define {path}")
if "OMARCHY_MATRIX_ETC_ROOT" not in pack:
    bad("lib/pack.sh has no test-overridable etc root")
# Neither consumer repeats a path literal. The user-facing skip message names
# /etc/initcpio, so it is out of the comparison, not out of the script.
code = "\n".join(
    line for line in uninstall.splitlines()
    if "skipped \u2014" not in line
)
if any(path in cli for path in want.values()):
    bad("bin/omarchy-matrix repeats an early backlight path; use lib/pack.sh")
for path in want.values():
    if path in code:
        bad(f"uninstall.sh repeats {path}; use lib/pack.sh")
# Both read through the shared names instead.
for name in ("$EARLY_HOOK", "$EARLY_INSTALL", "$EARLY_CONFIG",
             "early_backlight_present", "initramfs_rebuild",
             "current_plymouth_theme"):
    if name not in cli:
        bad(f"bin/omarchy-matrix does not use the shared {name}")
    if name not in uninstall:
        bad(f"uninstall.sh does not use the shared {name}")
# uninstall must not call boot_off: with --keep-theme a still splash carrying
# this theme stays, while boot_off would reset it.
if re.search(r"^\s*boot_off\b", code, re.M):
    bad("uninstall.sh calls boot_off, which resets a still splash --keep-theme keeps")
# The drop-in without its suffix is the bug this guards.
for text, owner in ((pack, "lib/pack.sh"), (cli, "bin/omarchy-matrix"),
                    (code, "uninstall.sh")):
    if re.search(r"99-omarchy-matrix-backlight(?!\.conf)", text):
        bad(f"{owner} names the drop-in without its .conf suffix")
plymouth = (root / "lib/derive-plymouth.py").read_text()
names = {"hook": "INITCPIO_HOOK", "install": "INITCPIO_INSTALL", "config": "INITCPIO_CONFIG"}
for key, name in names.items():
    m = re.search(rf'^{name}\s*=\s*Path\("([^"]+)"\)', plymouth, re.M)
    if not m:
        bad(f"derive-plymouth.py does not define {name}")
    elif m.group(1) != want[key]:
        bad(f"derive-plymouth.py {name} is {m.group(1)}, want {want[key]}")
for message in errors:
    print(f"  FAIL: {message}")
sys.exit(1 if errors else 0)
PY
  then
    :
  else
    failures=$((failures + 1))
  fi
}

# --- uninstall removes the boot splash ---------------------------------------
# The uninstall path, end to end, with a stub sudo and a scratch machine: a
# scratch HOME, a scratch /etc (OMARCHY_MATRIX_ETC_ROOT) and a scratch
# /usr/share, which the sudo stub maps in. sudo only logs and runs, and
# refuses any other absolute system path, so the real /etc and /usr are never
# touched. Each case asserts every removal and the exact rebuild behavior.
# The negative control mutates one removal out of a scratch copy of
# uninstall.sh and requires the same assertions to fail.

uninstall_write_stubs() { # <root>: canned commands reading $STUB_STATE
  local root="$1" quiet
  mkdir -p "$root/fakebin"
  cat >"$root/fakebin/sudo" <<'SH'
#!/bin/bash
# Test double: no privilege, just log and run. /usr/share maps into the
# scratch root; any other absolute system path is refused, so a run as root
# could never touch the real machine.
echo "$*" >>"$SUDO_LOG"
mapped=()
for arg in "$@"; do
  case "$arg" in
    /usr/share/*) mapped+=("$SCRATCH$arg") ;;
    *) mapped+=("$arg") ;;
  esac
done
for arg in "${mapped[@]}"; do
  case "$arg" in
    /etc/*|/usr/*) echo "stub sudo refuses $arg" >&2; exit 1 ;;
  esac
done
exec "${mapped[@]}"
SH
  cat >"$root/fakebin/plymouth-set-default-theme" <<'SH'
#!/bin/bash
cat "$STUB_STATE/current_plymouth"
SH
  cat >"$root/fakebin/omarchy-plymouth-current" <<'SH'
#!/bin/bash
cat "$STUB_STATE/omarchy_current"
SH
  cat >"$root/fakebin/omarchy-plymouth-reset" <<'SH'
#!/bin/bash
echo "reset" >>"$STUB_STATE/calls.log"
if [[ -f $STUB_STATE/reset_fail ]]; then exit 1; fi
printf 'omarchy\n' >"$STUB_STATE/current_plymouth"
SH
  cat >"$root/fakebin/limine-mkinitcpio" <<'SH'
#!/bin/bash
echo "rebuild" >>"$STUB_STATE/calls.log"
SH
  cat >"$root/fakebin/mkinitcpio" <<'SH'
#!/bin/bash
echo "rebuild" >>"$STUB_STATE/calls.log"
SH
  for quiet in omarchy-plugin-remove fc-cache omarchy-shell omarchy-theme-bg-next \
    omarchy-theme-set omarchy-theme-switcher; do
    printf '#!/bin/bash\nexit 0\n' >"$root/fakebin/$quiet"
  done
  chmod +x "$root/fakebin/"*
}

uninstall_setup_case() { # <root> <theme> <current> <omarchy>: fresh fixtures
  local root="$1" theme="$2"
  rm -rf "${root:?}/home" "${root:?}/state" "${root:?}/etc" "${root:?}/usr" \
    "$root/sudo.log" "$root/out.log"
  mkdir -p "$root/home" "$root/state" \
    "$root/etc/initcpio/hooks" "$root/etc/initcpio/install" \
    "$root/etc/mkinitcpio.conf.d" \
    "$root/usr/share/plymouth/themes/$theme" \
    "$root/usr/share/fonts/omarchy-matrix"
  touch "$root/etc/initcpio/hooks/omarchy-matrix-backlight" \
    "$root/etc/initcpio/install/omarchy-matrix-backlight" \
    "$root/etc/mkinitcpio.conf.d/99-omarchy-matrix-backlight.conf"
  printf 'x\n' >"$root/usr/share/plymouth/themes/$theme/$theme.plymouth"
  printf 'x\n' >"$root/usr/share/fonts/omarchy-matrix/face.ttf"
  printf '%s\n' "$3" >"$root/state/current_plymouth"
  printf '%s\n' "$4" >"$root/state/omarchy_current"
  chmod +x "$root/fakebin/limine-mkinitcpio"
}

uninstall_run() { # <root> <script> [args...]
  local root="$1" script="$2"
  shift 2
  HOME="$root/home" OMARCHY_MATRIX_PROVIDER="$ROOT/provider.json" \
    OMARCHY_MATRIX_ETC_ROOT="$root" SUDO_LOG="$root/sudo.log" SCRATCH="$root" \
    STUB_STATE="$root/state" PATH="$root/fakebin:$PATH" \
    bash "$script" "$@" >"$root/out.log" 2>&1
}

uninstall_assert_gone() { # <root> <theme>: every splash file is gone
  local root="$1" theme="$2" f ok=0
  for f in \
    "$root/etc/initcpio/hooks/omarchy-matrix-backlight" \
    "$root/etc/initcpio/install/omarchy-matrix-backlight" \
    "$root/etc/mkinitcpio.conf.d/99-omarchy-matrix-backlight.conf" \
    "$root/usr/share/plymouth/themes/$theme" \
    "$root/usr/share/fonts/omarchy-matrix"; do
    if [[ -e $f ]]; then
      echo "left behind: ${f#"$root"}" >&2
      ok=1
    fi
  done
  return $ok
}

uninstall_rebuilds() { # <root>: how many initramfs rebuilds sudo ran
  local root="$1" n
  n=$(grep -c -e "^limine-mkinitcpio$" -e "^mkinitcpio -P$" \
    "$root/sudo.log" 2>/dev/null) || n=0
  printf '%s\n' "$n"
}

uninstall_did_reset() { # <root>
  grep -qc "^reset$" "$1/state/calls.log" 2>/dev/null
}

check_uninstall_removal() {
  section "uninstall removes the boot splash (stub sudo)"
  local tmp slug theme
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' RETURN
  slug=$(jq -r .slug "$ROOT/provider.json")
  theme=$(jq -r .plymouth.theme "$ROOT/provider.json")
  uninstall_write_stubs "$tmp"

  # The animation is the default, so uninstall resets instead of rebuilding.
  # Every file goes, the reset runs, no rebuild runs.
  uninstall_setup_case "$tmp" "$theme" "$theme" "other"
  uninstall_run "$tmp" "$ROOT/uninstall.sh" ||
    fail "uninstall exits nonzero on the reset path"
  uninstall_assert_gone "$tmp" "$theme" ||
    fail "uninstall leaves splash files behind on the reset path"
  uninstall_did_reset "$tmp" ||
    fail "uninstall does not reset while the animation is the default"
  [[ $(uninstall_rebuilds "$tmp") == 0 ]] ||
    fail "uninstall rebuilds after a reset"

  # No Matrix splash is the default, so the hook removal ends in exactly one
  # rebuild and no reset.
  uninstall_setup_case "$tmp" "$theme" "other" "other"
  uninstall_run "$tmp" "$ROOT/uninstall.sh" ||
    fail "uninstall exits nonzero on the rebuild path"
  uninstall_assert_gone "$tmp" "$theme" ||
    fail "uninstall leaves splash files behind on the rebuild path"
  uninstall_did_reset "$tmp" &&
    fail "uninstall resets when no Matrix splash is the default"
  [[ $(uninstall_rebuilds "$tmp") == 1 ]] ||
    fail "uninstall does not rebuild exactly once on the rebuild path"
  grep -q "^limine-mkinitcpio$" "$tmp/sudo.log" 2>/dev/null ||
    fail "uninstall rebuilds without limine-mkinitcpio"

  # --keep-theme: a still splash carrying this theme stays (no reset), but the
  # files go and the rebuild still runs exactly once.
  uninstall_setup_case "$tmp" "$theme" "other" "$slug"
  uninstall_run "$tmp" "$ROOT/uninstall.sh" --keep-theme ||
    fail "uninstall --keep-theme exits nonzero"
  uninstall_assert_gone "$tmp" "$theme" ||
    fail "uninstall --keep-theme leaves splash files behind"
  uninstall_did_reset "$tmp" &&
    fail "uninstall --keep-theme resets a still splash it must keep"
  [[ $(uninstall_rebuilds "$tmp") == 1 ]] ||
    fail "uninstall --keep-theme does not rebuild exactly once"

  # Nothing installed, nothing live: no reset, no rebuild, no failure.
  uninstall_setup_case "$tmp" "$theme" "other" "other"
  rm -f "$tmp/etc/initcpio/hooks/omarchy-matrix-backlight" \
    "$tmp/etc/initcpio/install/omarchy-matrix-backlight" \
    "$tmp/etc/mkinitcpio.conf.d/99-omarchy-matrix-backlight.conf"
  rm -rf "$tmp/usr/share/plymouth/themes/$theme" \
    "$tmp/usr/share/fonts/omarchy-matrix"
  uninstall_run "$tmp" "$ROOT/uninstall.sh" ||
    fail "uninstall exits nonzero with nothing installed"
  uninstall_did_reset "$tmp" &&
    fail "uninstall resets with nothing installed"
  [[ $(uninstall_rebuilds "$tmp") == 0 ]] ||
    fail "uninstall rebuilds with nothing installed"

  # Without Limine's wrapper the plain rebuild runs instead, still once. The
  # live machine has a real limine-mkinitcpio, so hide the name behind an
  # exported `command` while the uninstall runs, then undefine it again.
  uninstall_setup_case "$tmp" "$theme" "other" "other"
  command() {
    if [[ ${1:-} == -v && ${2:-} == limine-mkinitcpio ]]; then return 1; fi
    builtin command "$@"
  }
  export -f command
  uninstall_run "$tmp" "$ROOT/uninstall.sh" ||
    fail "uninstall exits nonzero on the mkinitcpio path"
  unset -f command
  uninstall_assert_gone "$tmp" "$theme" ||
    fail "uninstall leaves splash files behind on the mkinitcpio path"
  grep -q "^mkinitcpio -P$" "$tmp/sudo.log" 2>/dev/null ||
    fail "uninstall does not fall back to mkinitcpio -P"
  [[ $(uninstall_rebuilds "$tmp") == 1 ]] ||
    fail "uninstall does not rebuild exactly once on the mkinitcpio path"

  # Negative control: the same assertions must fail when any removal line is
  # omitted. Each mutation copies uninstall.sh beside symlinks to the repo's
  # lib/ and provider.json, neuters one removal, and must leave its file
  # behind (or skip the rebuild).
  mkdir -p "$tmp/mut"
  ln -sfn "$ROOT/lib" "$tmp/mut/lib"
  # Without the /etc removal the hook files stay.
  sed 's|sudo rm -f "$EARLY_HOOK" "$EARLY_INSTALL" "$EARLY_CONFIG"|false|' \
    "$ROOT/uninstall.sh" >"$tmp/mut/uninstall.sh"
  uninstall_setup_case "$tmp" "$theme" "other" "other"
  uninstall_run "$tmp" "$tmp/mut/uninstall.sh" >/dev/null 2>&1 || true
  if uninstall_assert_gone "$tmp" "$theme" 2>/dev/null; then
    fail "negative control: omitting the hook removal still passes"
  fi
  # Without the theme removal the theme folder stays.
  sed 's|sudo rm -rf "/usr/share/plymouth/themes/\$PLYMOUTH_THEME"|false|' \
    "$ROOT/uninstall.sh" >"$tmp/mut/uninstall.sh"
  uninstall_setup_case "$tmp" "$theme" "other" "other"
  uninstall_run "$tmp" "$tmp/mut/uninstall.sh" >/dev/null 2>&1 || true
  if uninstall_assert_gone "$tmp" "$theme" 2>/dev/null; then
    fail "negative control: omitting the theme removal still passes"
  fi
  # Without the boot face removal the fonts folder stays.
  sed 's|sudo rm -rf /usr/share/fonts/omarchy-matrix|false|' \
    "$ROOT/uninstall.sh" >"$tmp/mut/uninstall.sh"
  uninstall_setup_case "$tmp" "$theme" "other" "other"
  uninstall_run "$tmp" "$tmp/mut/uninstall.sh" >/dev/null 2>&1 || true
  if uninstall_assert_gone "$tmp" "$theme" 2>/dev/null; then
    fail "negative control: omitting the boot face removal still passes"
  fi
  # Without the rebuild the initramfs is never rebuilt.
  sed 's#initramfs_rebuild || {#true || {#' \
    "$ROOT/uninstall.sh" >"$tmp/mut/uninstall.sh"
  uninstall_setup_case "$tmp" "$theme" "other" "other"
  uninstall_run "$tmp" "$tmp/mut/uninstall.sh" >/dev/null 2>&1 || true
  if [[ $(uninstall_rebuilds "$tmp") == 1 ]]; then
    fail "negative control: omitting the rebuild still passes"
  fi
}

# --- theme sync ---------------------------------------------------------------
# doctor --sync fires when the theme directory moves on. A pull that touches
# only the initcpio hook must resync too, or `boot on` installs a stale hook.
# Runs the real files_outdated with a scratch HOME, so the share dir stays in
# a mktemp dir and nothing real is read or written.

check_sync_files() {
  section "theme sync notices newer initcpio sources"
  local tmp share
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' RETURN
  mkdir -p "$tmp/home" "$tmp/theme/initcpio/hooks" "$tmp/theme/initcpio/install"
  share="$tmp/home/.local/share/$(jq -r .cli "$ROOT/provider.json")"
  mkdir -p "$share/initcpio/hooks" "$share/initcpio/install"
  # A newer provider.json in the theme is staleness, as before.
  printf '{}\n' >"$tmp/theme/provider.json"
  printf '{}\n' >"$share/provider.json"
  touch -d '2026-01-01 00:00:00' "$share/provider.json"
  touch -d '2026-01-02 00:00:00' "$tmp/theme/provider.json"
  if ! HOME="$tmp/home" THEME_DIR="$tmp/theme" bash -c '
    source "$0" -h >/dev/null
    files_outdated "$THEME_DIR"
  ' "$ROOT/bin/omarchy-matrix"; then
    fail "files_outdated misses a newer provider.json"
  fi
  # Same age everywhere except the initcpio hook: only its newness may report.
  touch -d '2026-01-01 00:00:00' "$tmp/theme/provider.json"
  printf 'hook\n' >"$tmp/theme/initcpio/hooks/omarchy-matrix-backlight"
  printf 'hook\n' >"$share/initcpio/hooks/omarchy-matrix-backlight"
  touch -d '2026-01-01 00:00:00' "$share/initcpio/hooks/omarchy-matrix-backlight"
  touch -d '2026-01-02 00:00:00' "$tmp/theme/initcpio/hooks/omarchy-matrix-backlight"
  if ! HOME="$tmp/home" THEME_DIR="$tmp/theme" bash -c '
    source "$0" -h >/dev/null
    files_outdated "$THEME_DIR"
  ' "$ROOT/bin/omarchy-matrix"; then
    fail "files_outdated misses a newer initcpio hook"
  fi
}

# --- M4 ownership fixtures ---------------------------------------------------
# The one rule, in both languages: clonedFrom == omarchy.lock AND
# (derivedBy == cli OR the rain QML inside). A hand-made clone matches only the
# first half and must come back as foreign everywhere.

check_ownership() {
  section "ownership fixtures (lock clones, legacy files)"
  # In a subshell: the fixture provider would clobber this shell's names.
  (
    local tmp rain="CheckRain.qml"
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    # shellcheck source=../lib/pack.sh
    . "$ROOT/lib/pack.sh"
    cat >"$tmp/provider.json" <<JSON
{"slug": "check", "cli": "check-cli", "rainFiles": ["$rain"],
 "plugin": {"id": "check.rain"}}
JSON
    pack_load_provider "$tmp/provider.json" >/dev/null || exit 1
    PLUGINS_DIR="$tmp/plugins"
    mkdir -p "$PLUGINS_DIR"
    mkplugin() { # <dir> <manifest> [rain]
      mkdir -p "$PLUGINS_DIR/$1"
      printf '%s' "$2" >"$PLUGINS_DIR/$1/manifest.json"
      if [[ ${3:-} == rain ]]; then touch "$PLUGINS_DIR/$1/$rain"; fi
      return 0
    }
    mkplugin "ours-derived.lock" '{"id":"ours-derived.lock","omarchy":{"clonedFrom":"omarchy.lock","derivedBy":"check-cli"}}'
    mkplugin "ours-rain.lock" '{"id":"ours-rain.lock","omarchy":{"clonedFrom":"omarchy.lock"}}' rain
    mkplugin "handmade.lock" '{"id":"handmade.lock","omarchy":{"clonedFrom":"omarchy.lock"}}'
    mkplugin "other.lock" '{"id":"other.lock"}'
    lock_is_ours "$PLUGINS_DIR/ours-derived.lock" || { echo "  FAIL: bash: derived clone is not ours" >&2; exit 1; }
    lock_is_ours "$PLUGINS_DIR/ours-rain.lock" || { echo "  FAIL: bash: rain-carrying clone is not ours" >&2; exit 1; }
    lock_is_ours "$PLUGINS_DIR/handmade.lock" && { echo "  FAIL: bash: hand-made clone counts as ours" >&2; exit 1; }
    lock_is_ours "$PLUGINS_DIR/other.lock" && { echo "  FAIL: bash: non-clone counts as ours" >&2; exit 1; }
    OMARCHY_MATRIX_PROVIDER="$tmp/provider.json" python3 - "$ROOT/lib/derive-lock.py" "$tmp" <<'PY' || exit 1
import importlib.util as u, sys
from pathlib import Path
deriver, tmp = sys.argv[1], Path(sys.argv[2])
s = u.spec_from_file_location("d", deriver)
m = u.module_from_spec(s)
s.loader.exec_module(m)
m.PLUGINS = tmp / "plugins"
assert m.is_ours(tmp / "plugins/ours-derived.lock"), "derived clone is not ours"
assert m.is_ours(tmp / "plugins/ours-rain.lock"), "rain-carrying clone is not ours"
assert not m.is_ours(tmp / "plugins/handmade.lock"), "hand-made clone counts as ours"
assert not m.is_ours(tmp / "plugins/other.lock"), "non-clone counts as ours"
# handmade.lock sorts before both of ours: discovery must still hand back ours.
target, _ = m.existing_clone()
assert target is not None, "discovery finds no clone at all"
assert m.is_ours(target), f"discovery prefers a foreign clone over ours: {target}"

# The first Matrix derive must publish a complete clone itself. The old route
# published a raw clone through omarchy-plugin-clone, then patched it after the
# shell had activated it. Use a small installed-lock fixture to cover creation,
# re-derivation of an existing Matrix clone, and protection of a foreign clone.
source = tmp / "omarchy-lock"
source.mkdir()
(source / "manifest.json").write_text('''{
  "id": "omarchy.lock", "name": "Lock Screen",
  "omarchy": {"clonePaths": [{"source": "old", "target": "new"}]}
}\n''')
(source / "Service.qml").write_text("Item {}\n")
# Omarchy 4.5 draws the wallpaper with BackgroundMedia (4.0 used Image, which
# this pack no longer patches). The patch finds the element by its id.
(source / "LockView.qml").write_text('''Item {
  BackgroundMedia {
    id: wallpaper
    path: "wallpaper"
  }
  MultiEffect {
    source: wallpaper
  }
}
''')
rain_source = tmp / "rain"
rain_source.mkdir()
(rain_source / "CheckRain.qml").write_text("import QtQuick\nItem {\n"
                                            "  property int startDelayMs: 1000\n"
                                            "  property bool running: false\n"
                                            "  function restart() {}\n"
                                            "}\n")
m.SOURCE = source
m.shutil.which = lambda _: None

new_target = tmp / "plugins/new.lock"
assert m.stage_clone(new_target, "new.lock", rain_source), "new clone was not published"
new_manifest = __import__("json").loads((new_target / "manifest.json").read_text())
assert new_manifest["id"] == "new.lock", "new clone has the wrong id"
assert new_manifest["name"] == "My Lock Screen", "new clone has the wrong name"
assert new_manifest["omarchy"] == {
    "clonedFrom": "omarchy.lock", "derivedBy": "check-cli"
}, "new clone manifest is not Omarchy's clone manifest with the ownership mark"
derived_lock = (new_target / "LockView.qml").read_text()
assert "CheckRain" in derived_lock and "id: wallpaper" not in derived_lock, \
    "new clone was not patched before publication"
import re as _re
code_only = "\n".join(line for line in derived_lock.splitlines()
                      if not _re.match(r"^[ \t]*//", line))
assert not _re.search(r"\bwallpaper\b", code_only), \
    "new clone keeps a reference to the removed wallpaper element"
assert "MultiEffect" not in derived_lock, \
    "new clone keeps the blur that covered the wallpaper"

# The real installed lock, when this machine has one: derive into a temp dir
# (never the live plugins dir) and check the same two properties. Skip with
# a note where no Omarchy lock is installed.
import os as _os
import subprocess as _sp
_real_qml = Path(_os.environ.get("OMARCHY_PATH", "/usr/share/omarchy")) / "shell/plugins/lock/LockView.qml"
if not _real_qml.is_file():
    print("  note: no installed LockView.qml, skipping the real-lock case", file=sys.stderr)
else:
    m.SOURCE = _real_qml.parent
    real_target = tmp / "plugins/real.lock"
    assert m.stage_clone(real_target, "real.lock", rain_source), "real lock clone was not published"
    real_derived = (real_target / "LockView.qml").read_text()
    real_code = "\n".join(line for line in real_derived.splitlines()
                          if not _re.match(r"^[ \t]*//", line))
    assert not _re.search(r"\bwallpaper\b", real_code), \
        "real derived lock keeps a reference to the removed wallpaper element"
    assert "MultiEffect" not in real_derived, \
        "real derived lock keeps the blur that covered the wallpaper"
    _lint = None
    for _c in ("qmllint", "/usr/lib/qt6/bin/qmllint"):
        try:
            _v = _sp.run([_c, "--version"], capture_output=True, text=True)
        except OSError:
            continue
        if " 6." in (_v.stdout + _v.stderr):
            _lint = _c
            break
    if _lint is None:
        print("  note: no Qt6 qmllint, skipping the real-lock lint comparison", file=sys.stderr)
    else:
        _inc = str(_real_qml.parent.parent.parent)
        _orig = _sp.run([_lint, "-I", _inc, str(_real_qml)],
                        capture_output=True, text=True)
        _new = _sp.run([_lint, "-I", _inc, str(real_target / "LockView.qml")],
                       capture_output=True, text=True)
        def _diag(res, path):
            found = []
            for _line in (res.stdout + res.stderr).splitlines():
                _line = _line.strip()
                if not (_line.startswith("Warning:") or _line.startswith("Info:")
                        or _line.startswith("Error:")):
                    continue
                _line = _line.replace(str(path), "LockView.qml")
                found.append(_re.sub(r"LockView\.qml:\d+:\d+", "LockView.qml", _line))
            return sorted(set(found))
        _extra = [line for line in _diag(_new, real_target / "LockView.qml")
                  if line not in _diag(_orig, _real_qml)]
        if _extra:
            print(f"  note: qmllint new warnings on the derived lock: {_extra}", file=sys.stderr)
        else:
            print("  note: qmllint reports no new warnings on the derived lock", file=sys.stderr)
    m.SOURCE = source

# An existing Matrix clone is rebuilt from the installed lock, not from itself.
(source / "Service.qml").write_text('Item { property string revision: "new" }\n')
assert m.stage_clone(new_target, "new.lock", rain_source), "existing Matrix clone was not rebuilt"
assert 'revision: "new"' in (new_target / "Service.qml").read_text(), \
    "existing Matrix clone was not rebuilt from Omarchy's source"

foreign_plugins = tmp / "foreign-plugins"
foreign_plugins.mkdir()
foreign = foreign_plugins / "foreign-only.lock"
foreign.mkdir()
(foreign / "manifest.json").write_text(
    '{"id":"foreign-only.lock","omarchy":{"clonedFrom":"omarchy.lock"}}'
)
m.PLUGINS = foreign_plugins
target, _ = m.existing_clone()
assert target == foreign and not m.is_ours(target), "foreign clone lost its protection"

source_text = Path(deriver).read_text()
assert "omarchy-plugin-clone" not in source_text, "deriver still runs omarchy-plugin-clone"
assert "rescanPlugins" not in source_text, "deriver still forces a plugin rescan"
PY
  ) || failures=$((failures + 1))
}

# --- Unlock row ------------------------------------------------------------
# The derived row, against this machine's Omarchy menu, in a scratch HOME. Each
# choice runs through a fake switcher and a fake launcher, so every branch is
# seen without sudo and without a terminal.

# One menu per case: the installed one, and a 4.5 fixture with an Unlock row.
# Omarchy 4.6 removed that row, so the installed menu alone would not cover it.
check_menu() {
  section "Unlock row (lib/derive-menu.py)"
  local omarchy="${OMARCHY_PATH:-/usr/share/omarchy}" fixture
  if [[ ! -f $omarchy/default/omarchy/omarchy-menu.jsonc ]]; then
    echo "  skip: no Omarchy menu installed" >&2
    return 0
  fi
  check_menu_case "$omarchy"

  fixture=$(mktemp -d)
  mkdir -p "$fixture/default/omarchy" "$fixture/config/omarchy/extensions"
  cp "$omarchy/config/omarchy/extensions/omarchy-menu.jsonc" "$fixture/config/omarchy/extensions/"
  cat >"$fixture/default/omarchy/omarchy-menu.jsonc" <<'JSON'
{
  "appearance.unlock": {"icon":"u","label":"Unlock","action":"unlock=$(omarchy-plymouth-switcher); if [[ $unlock == default ]]; then omarchy-launch-floating-terminal-with-presentation omarchy-plymouth-reset; elif [[ -n $unlock ]]; then omarchy-launch-floating-terminal-with-presentation \"omarchy-plymouth-set-by-theme $(printf %q \"$unlock\")\"; fi"},
  "remove.theme": {"icon":"t","label":"Theme","action":"omarchy-theme-remove"}
}
JSON
  check_menu_case "$fixture"
  rm -rf "$fixture"
}

check_menu_case() { # <omarchy path>
  local omarchy="$1"
  (
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    mkdir -p "$tmp/home" "$tmp/fake"
    export HOME="$tmp/home" OMARCHY_PATH="$omarchy" OMARCHY_MATRIX_PROVIDER="$ROOT/provider.json"
    menu="$HOME/.config/omarchy/extensions/omarchy-menu.jsonc"
    slug=$(jq -r .slug "$ROOT/provider.json")
    cli="$HOME/.local/bin/$(jq -r .cli "$ROOT/provider.json")"

    python3 - "$ROOT/lib/derive-menu.py" <<'PYCODE' || exit 1
import runpy, sys
module = runpy.run_path(sys.argv[1])
base = module["omarchy_menu"]()
present = [key for key in module["UNLOCK_IDS"] if key in base]
assert set(module["patches_for"](base)) == {*present, module["REMOVE"]}
for key in present:
    row = base[key]
    menu = {key: row, module["REMOVE"]: base[module["REMOVE"]]}
    patches = module["patches_for"](menu)
    assert key in patches
    derived = module["derive"](menu, key, patches)
    assert "boot on" in derived["action"] and "boot off" in derived["action"]
    bad = dict(row, action="unexpected command")
    try:
        module["derive"]({key: bad}, key, patches)
    except LookupError:
        pass
    else:
        raise AssertionError("changed upstream action must be rejected")
PYCODE

    "$ROOT/lib/derive-menu.py" >/dev/null || { echo "  FAIL: no derive into an empty HOME" >&2; exit 1; }
    first=$(cat "$menu")
    "$ROOT/lib/derive-menu.py" >/dev/null && [[ $(cat "$menu") == "$first" ]] ||
      { echo "  FAIL: a second derive changed the file" >&2; exit 1; }

    # Read back with the same two rules as Omarchy's stripJsonc (MenuModel.js).
    row_action() { # <row id>
      python3 - "$menu" "$1" <<'PY'
import json, re, sys
raw = open(sys.argv[1], encoding="utf-8").read()
raw = re.sub(r"^\s*//[^\n]*(\n|$)", "", raw, flags=re.M)
raw = re.sub(r",(\s*[}\]])", r"\1", raw)
print(json.loads(raw)[sys.argv[2]]["action"])
PY
    }
    remove=$(row_action remove.theme) ||
      { echo "  FAIL: the menu does not parse the way Omarchy parses it" >&2; exit 1; }

    # Remove > Theme: Omarchy's command first and unchanged, then ours.
    want="omarchy-theme-remove; [[ ! -x '$cli' ]] || '$cli' hook theme-remove"
    [[ $remove == "$want" ]] || { echo "  FAIL: remove.theme runs [$remove], want [$want]" >&2; exit 1; }
    bash -n -c "$remove" || { echo "  FAIL: remove.theme is not a command that bash can read" >&2; exit 1; }

    if grep -q '"appearance\.unlock"' "$omarchy/default/omarchy/omarchy-menu.jsonc"; then
      action=$(row_action appearance.unlock) ||
        { echo "  FAIL: no Unlock row although Omarchy ships one" >&2; exit 1; }
      printf '#!/bin/bash\necho "$CHOICE"\n' >"$tmp/fake/omarchy-plymouth-switcher"
      printf '#!/bin/bash\nprintf "%%s" "$*" >"$OUT"\n' >"$tmp/fake/omarchy-launch-floating-terminal-with-presentation"
      chmod +x "$tmp/fake"/*
      expect() { # <choice> <the command that the terminal must run>
        local got
        CHOICE="$1" OUT="$tmp/out" PATH="$tmp/fake:$PATH" bash -c "$action"
        got=$(cat "$tmp/out")
        rm -f "$tmp/out"
        [[ $got == "$2" ]] || { echo "  FAIL: $1 runs [$got], want [$2]" >&2; exit 1; }
        bash -n -c "$got" || { echo "  FAIL: $1 hands the terminal a command that bash cannot read" >&2; exit 1; }
      }
      expect "$slug" "'$cli' boot on"
      expect default "omarchy-plymouth-reset && '$cli' boot off"
      expect tokyo-night "omarchy-plymouth-set-by-theme tokyo-night && '$cli' boot off"
    else
      ! row_action appearance.unlock >/dev/null 2>&1 ||
        { echo "  FAIL: an Unlock row that Omarchy does not ship" >&2; exit 1; }
    fi

    "$ROOT/lib/derive-menu.py" --remove >/dev/null
    cmp -s "$menu" "$omarchy/config/omarchy/extensions/omarchy-menu.jsonc" ||
      { echo "  FAIL: --remove did not give back Omarchy's template" >&2; exit 1; }
  ) || failures=$((failures + 1))
}

# --- boot leftovers ---------------------------------------------------------
# status and doctor name leftovers of the Matrix splash, doctor warns about
# Omarchy's own splash folder permissions, and the post-update hook notifies.
# Every branch runs the real functions from bin/omarchy-matrix with stubbed
# primitives (no sudo, no writes outside a mktemp dir).

check_boot_leftovers() {
  section "boot leftovers (status, doctor, post-update)"
  local tmp out warn_out dir_val boot_line
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' RETURN
  mkdir -p "$tmp/home"
  # The hook files of this machine are not part of any case.
  local -x OMARCHY_MATRIX_ETC_ROOT="$tmp"

  # boot_leftovers branches: (boot_applied, early, matrix dir, still) -> leftovers?
  if HOME="$tmp/home" bash -c '
    source "$0" -h >/dev/null
    boot_applied() { return 1; }
    early_backlight_present() { return 1; }
    matrix_theme_dir_present() { return 1; }
    omarchy_boot_is_ours() { return 1; }
    boot_leftovers
  ' "$ROOT/bin/omarchy-matrix"; then
    fail "boot_leftovers is true with nothing left behind"
  fi

  if ! HOME="$tmp/home" bash -c '
    source "$0" -h >/dev/null
    boot_applied() { return 1; }
    early_backlight_present() { return 0; }
    matrix_theme_dir_present() { return 1; }
    omarchy_boot_is_ours() { return 1; }
    boot_leftovers
  ' "$ROOT/bin/omarchy-matrix"; then
    fail "boot_leftovers misses the early hook leftover"
  fi

  if ! HOME="$tmp/home" bash -c '
    source "$0" -h >/dev/null
    boot_applied() { return 1; }
    early_backlight_present() { return 1; }
    matrix_theme_dir_present() { return 0; }
    omarchy_boot_is_ours() { return 1; }
    boot_leftovers
  ' "$ROOT/bin/omarchy-matrix"; then
    fail "boot_leftovers misses the theme dir leftover"
  fi

  if ! HOME="$tmp/home" bash -c '
    source "$0" -h >/dev/null
    boot_applied() { return 1; }
    early_backlight_present() { return 1; }
    matrix_theme_dir_present() { return 1; }
    omarchy_boot_is_ours() { return 0; }
    boot_leftovers
  ' "$ROOT/bin/omarchy-matrix"; then
    fail "boot_leftovers misses the still-splash leftover"
  fi

  if HOME="$tmp/home" bash -c '
    source "$0" -h >/dev/null
    boot_applied() { return 0; }
    early_backlight_present() { return 0; }
    matrix_theme_dir_present() { return 0; }
    omarchy_boot_is_ours() { return 0; }
    boot_leftovers
  ' "$ROOT/bin/omarchy-matrix"; then
    fail "boot_leftovers is true while the splash is applied"
  fi

  # status boot row: still-splash leftover names the card and the remedy.
  out=$(HOME="$tmp/home" bash -c '
    source "$0" -h >/dev/null
    pack_version() { echo ""; }
    theme_removed() { return 1; }
    pack_in_effect() { return 1; }
    plugin_enabled() { return 1; }
    lock_clone_id() { return 1; }
    current_theme() { echo other; }
    boot_applied() { return 1; }
    early_backlight_present() { return 1; }
    matrix_theme_dir_present() { return 1; }
    omarchy_boot_is_ours() { return 0; }
    cmd_status
  ' "$ROOT/bin/omarchy-matrix" || true)
  [[ $out == *"still splash"* ]] || fail "status does not name the still-splash leftover"
  [[ $out == *"boot off"* ]] || fail "status leftover row names no boot off remedy"
  [[ $out == *"Appearance"* ]] || fail "status leftover row does not use Appearance"
  boot_line=$(printf "%s\n" "$out" | grep -i boot || true)
  [[ $boot_line != *"Style"* ]] || fail "status leftover row still says Style"

  # status boot row: files leftover.
  out=$(HOME="$tmp/home" bash -c '
    source "$0" -h >/dev/null
    pack_version() { echo ""; }
    theme_removed() { return 1; }
    pack_in_effect() { return 1; }
    plugin_enabled() { return 1; }
    lock_clone_id() { return 1; }
    current_theme() { echo other; }
    boot_applied() { return 1; }
    early_backlight_present() { return 0; }
    matrix_theme_dir_present() { return 1; }
    omarchy_boot_is_ours() { return 1; }
    cmd_status
  ' "$ROOT/bin/omarchy-matrix" || true)
  [[ $out == *"left behind"* ]] || fail "status does not name the files leftover"

  # status boot row: applied and plain off keep their meaning.
  out=$(HOME="$tmp/home" bash -c '
    source "$0" -h >/dev/null
    pack_version() { echo ""; }
    theme_removed() { return 1; }
    pack_in_effect() { return 1; }
    plugin_enabled() { return 1; }
    lock_clone_id() { return 1; }
    current_theme() { echo other; }
    boot_applied() { return 0; }
    cmd_status
  ' "$ROOT/bin/omarchy-matrix" || true)
  [[ $out == *"lines from the film"* ]] || fail "status applied row changed"
  out=$(HOME="$tmp/home" bash -c '
    source "$0" -h >/dev/null
    pack_version() { echo ""; }
    theme_removed() { return 1; }
    pack_in_effect() { return 1; }
    plugin_enabled() { return 1; }
    lock_clone_id() { return 1; }
    current_theme() { echo other; }
    boot_applied() { return 1; }
    early_backlight_present() { return 1; }
    matrix_theme_dir_present() { return 1; }
    omarchy_boot_is_ours() { return 1; }
    cmd_status
  ' "$ROOT/bin/omarchy-matrix" || true)
  [[ $out == *"Omarchy's splash"* ]] || fail "status plain off row changed"

  # The permission check takes its path from a variable tests can override.
  dir_val=$(OMARCHY_MATRIX_OMARCHY_SPLASH_DIR="$tmp/custom" HOME="$tmp/home" bash -c '
    source "$0" -h >/dev/null; printf "%s" "$OMARCHY_SPLASH_DIR"
  ' "$ROOT/bin/omarchy-matrix" || true)
  [[ $dir_val == "$tmp/custom" ]] || fail "OMARCHY_SPLASH_DIR ignores its test override"

  # Bad permissions: owned by the user, or writable by group or others.
  mkdir -p "$tmp/omarchy"
  if ! HOME="$tmp/home" STUB_OWNER=user STUB_PERMS=755 bash -c '
    source "$0" -h >/dev/null
    stat() {
      if [[ $2 == "%U" ]]; then printf "%s\n" "$STUB_OWNER"; else printf "%s\n" "$STUB_PERMS"; fi
    }
    omarchy_splash_permissions_bad "$1"
  ' "$ROOT/bin/omarchy-matrix" "$tmp/omarchy"; then
    fail "permission check misses a user-owned splash folder"
  fi
  if ! HOME="$tmp/home" STUB_OWNER=root STUB_PERMS=775 bash -c '
    source "$0" -h >/dev/null
    stat() {
      if [[ $2 == "%U" ]]; then printf "%s\n" "$STUB_OWNER"; else printf "%s\n" "$STUB_PERMS"; fi
    }
    omarchy_splash_permissions_bad "$1"
  ' "$ROOT/bin/omarchy-matrix" "$tmp/omarchy"; then
    fail "permission check misses a group-writable splash folder"
  fi
  if HOME="$tmp/home" STUB_OWNER=root STUB_PERMS=755 bash -c '
    source "$0" -h >/dev/null
    stat() {
      if [[ $2 == "%U" ]]; then printf "%s\n" "$STUB_OWNER"; else printf "%s\n" "$STUB_PERMS"; fi
    }
    omarchy_splash_permissions_bad "$1"
  ' "$ROOT/bin/omarchy-matrix" "$tmp/omarchy"; then
    fail "permission check flags a root-owned 755 splash folder"
  fi
  if HOME="$tmp/home" bash -c '
    source "$0" -h >/dev/null
    omarchy_splash_permissions_bad "$1"
  ' "$ROOT/bin/omarchy-matrix" "$tmp/missing"; then
    fail "permission check flags a missing splash folder"
  fi

  # doctor warning names the repair and changes no exit code path here.
  warn_out=$(HOME="$tmp/home" STUB_OWNER=user STUB_PERMS=755 bash -c '
    source "$0" -h >/dev/null
    stat() {
      if [[ $2 == "%U" ]]; then printf "%s\n" "$STUB_OWNER"; else printf "%s\n" "$STUB_PERMS"; fi
    }
    warn_omarchy_splash_permissions "$1" 2>&1
  ' "$ROOT/bin/omarchy-matrix" "$tmp/omarchy" || true)
  [[ $warn_out == *"sudo chown root:root"* ]] || fail "permission warning names no chown repair"
  [[ $warn_out == *"sudo chmod 755"* ]] || fail "permission warning names no chmod repair"
  warn_out=$(HOME="$tmp/home" STUB_OWNER=root STUB_PERMS=755 bash -c '
    source "$0" -h >/dev/null
    stat() {
      if [[ $2 == "%U" ]]; then printf "%s\n" "$STUB_OWNER"; else printf "%s\n" "$STUB_PERMS"; fi
    }
    warn_omarchy_splash_permissions "$1" 2>&1
  ' "$ROOT/bin/omarchy-matrix" "$tmp/omarchy" || true)
  [[ -z $warn_out ]] || fail "permission warning fires on good permissions"

  # post-update notifies once with leftovers, stays quiet without.
  rm -f "$tmp/notify.log"
  HOME="$tmp/home" NOTIFY_LOG="$tmp/notify.log" bash -c '
    source "$0" -h >/dev/null
    cmd_doctor() { return 0; }
    boot_applied() { return 1; }
    pack_in_effect() { return 1; }
    apply_unlock_menu() { return 0; }
    lock_clone_enabled() { return 0; }
    forget_plugin_list() { return 0; }
    boot_leftovers() { return 0; }
    omarchy_boot_is_ours() { return 1; }
    omarchy-notification-send() { printf "%s\n" "$*" >>"$NOTIFY_LOG"; return 0; }
    cmd_hook_post_update
  ' "$ROOT/bin/omarchy-matrix"
  [[ $(grep -c "boot off" "$tmp/notify.log" 2>/dev/null) == 1 ]] ||
    fail "post-update does not send exactly one notice with leftovers"

  rm -f "$tmp/notify.log"
  HOME="$tmp/home" NOTIFY_LOG="$tmp/notify.log" bash -c '
    source "$0" -h >/dev/null
    cmd_doctor() { return 0; }
    boot_applied() { return 1; }
    pack_in_effect() { return 1; }
    apply_unlock_menu() { return 0; }
    lock_clone_enabled() { return 0; }
    forget_plugin_list() { return 0; }
    boot_leftovers() { return 1; }
    omarchy-notification-send() { printf "%s\n" "$*" >>"$NOTIFY_LOG"; return 0; }
    cmd_hook_post_update
  ' "$ROOT/bin/omarchy-matrix"
  [[ ! -s $tmp/notify.log ]] || fail "post-update notifies without leftovers"
}

# --- keyline guard ------------------------------------------------------------
# The install overlays, it never wipes: a `keyline.png` from before the
# placeholder row was dropped must still go from the installed theme, or it
# rides along in every initramfs. The staged theme never carries it (fresh
# mkdtemp), so no staging-time unlink may come back either.

check_keyline_guard() {
  section "installed keyline.png is still removed"
  if python3 - "$ROOT" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
errors = []
def bad(message):
    errors.append(message)
plymouth = (root / "lib/derive-plymouth.py").read_text()
if not re.search(
        r'\["sudo",\s*"rm",\s*"-f",\s*str\(TARGET / "keyline\.png"\)',
        plymouth):
    bad("derive-plymouth.py no longer removes the installed keyline.png")
if '(target / "keyline.png").unlink' in plymouth:
    bad("derive-plymouth.py unlinks keyline.png from the fresh staging dir again")
for message in errors:
    print(f"  FAIL: {message}")
sys.exit(1 if errors else 0)
PY
  then
    :
  else
    failures=$((failures + 1))
  fi
}

# --- menu names ---------------------------------------------------------------
# Omarchy 4.5 renamed the Style group to Appearance (rows appearance.theme,
# appearance.background and appearance.unlock; Remove is remove.theme, on its
# own). No user-facing string may still name the old group. The old name
# survives in exactly one line: the 1.x block marker that legacy_install_present
# matches in lib/pack.sh, which refuses to install over a 1.x install.
# The two grep needles are built from a prefix so that this file holds no
# literal of its own for the check to trip over.

check_menu_names() {
  section "menu names follow Appearance, not Style"
  local prefix="Style" hits rest
  hits=$(git -C "$ROOT" ls-files -z -- . |
    (cd "$ROOT" && xargs -0 -r grep -Hn -I -e "$prefix ›" -e "$prefix >" || true))
  if [[ -z $hits ]]; then
    return 0
  fi
  rest=$(printf '%s\n' "$hits" \
    | grep -v -e "^lib/pack.sh:.*$prefix > Unlock" || true)
  if [[ -n ${rest//[[:space:]]/} ]]; then
    printf '%s\n' "$rest" >&2
    fail "user-facing text still names the Style menu group"
  fi
  return 0
}

# --- rain atlas grid -----------------------------------------------------------
# The grid lives once in tools/generate-atlas.py (COLS, ROWS, CW, CH).
# tools/generate-showcase.py reads it from there instead of repeating it, and
# the shader cannot import Python, so this checks its copy agrees.

check_atlas_grid() {
  section "rain atlas grid agrees (atlas, showcase, shader)"
  if python3 - "$ROOT" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
errors = []
def bad(message):
    errors.append(message)
atlas = (root / "tools/generate-atlas.py").read_text()
m = re.search(r"^COLS,\s*ROWS\s*=\s*(\d+),\s*(\d+)", atlas, re.M)
n = re.search(r"^CW,\s*CH\s*=\s*(\d+),\s*(\d+)", atlas, re.M)
if not m or not n:
    bad("tools/generate-atlas.py does not define COLS, ROWS, CW, CH")
    cols = rows = cw = ch = None
else:
    cols, rows, cw, ch = int(m.group(1)), int(m.group(2)), int(n.group(1)), int(n.group(2))
showcase = (root / "tools/generate-showcase.py").read_text()
if "tools" not in showcase or "generate-atlas.py" not in showcase:
    bad("tools/generate-showcase.py no longer reads its grid from generate-atlas.py")
if re.search(r"ATLAS_CELL\s*=\s*\(\d+,\s*\d+\)", showcase):
    bad("tools/generate-showcase.py repeats the cell size instead of reading it")
if re.search(r"ATLAS_GRID\s*=\s*\(\d+,\s*\d+\)", showcase):
    bad("tools/generate-showcase.py repeats the grid instead of reading it")
frag = (root / "tools/matrix.frag").read_text()
mc = re.search(r"ATLAS_COLS\s*=\s*([\d.]+)", frag)
mr = re.search(r"ATLAS_ROWS\s*=\s*([\d.]+)", frag)
if not mc or not mr:
    bad("tools/matrix.frag does not define ATLAS_COLS/ATLAS_ROWS")
elif cols is not None and (float(mc.group(1)) != cols or float(mr.group(1)) != rows):
    bad(f"tools/matrix.frag grid is {mc.group(1)}x{mr.group(1)}, want {cols}x{rows}")
for message in errors:
    print(f"  FAIL: {message}")
sys.exit(1 if errors else 0)
PY
  then
    :
  else
    failures=$((failures + 1))
  fi
}

# --- main ----------------------------------------------------------------------

check_shell install.sh uninstall.sh bin/omarchy-matrix lib/pack.sh tools/preview-plymouth.sh \
  tools/capture-showcase.sh tools/check.sh initcpio/hooks/omarchy-matrix-backlight \
  initcpio/install/omarchy-matrix-backlight initcpio/install/omarchy-matrix-splash
check_python lib/*.py tools/*.py
check_qml Service.qml MatrixRain.qml
check_validate "$ROOT"
check_main_coherence
check_repo_hygiene
check_early_backlight
check_early_backlight_removal
check_early_backlight_paths
check_splash_overlay
check_uninstall_removal
check_keyline_guard
check_sync_files
check_ownership
check_menu
check_menu_names
check_atlas_grid
check_boot_leftovers

if ((failures > 0)); then
  echo "$failures check(s) failed" >&2
  exit 1
fi
echo "all checks passed"
