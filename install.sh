#!/bin/sh
# Touchbar Claude installer.
#   ./install.sh               install (or reinstall) and start it
#   ./install.sh --login       also start it whenever you log in (remembered from then on)
#   ./install.sh --update      get the latest version and reinstall
#   ./install.sh --check       check it may switch Terminal tabs
#   ./install.sh --uninstall   remove it
#
# Everything is inside main(), so the whole file is read before anything runs: `--update` can
# safely replace this script while it is running.

HOOK_DIR="$HOME/.claude/claudebar"
SETTINGS="$HOME/.claude/settings.json"
AGENT="$HOME/Library/LaunchAgents/com.touchbarclaude.app.plist"
BUNDLE_ID="com.touchbarclaude.app"
# A status line script line that reads all its input into a variable, e.g. input=$(cat), INPUT="$(cat)",
# local data=$(cat -), export x=$(cat /dev/stdin). Group 1 is the indentation, group 2 the variable name.
# Used both to detect such a line and to add the Touchbar Claude line after it, so the two always agree.
CLAUDEBAR_READ_RE='^([ \t]*)(?:(?:local|export|declare|readonly)[ \t]+)?([A-Za-z_][A-Za-z0-9_]*)=(?:\$\(cat(?:[ \t]+(?:-|/dev/stdin))?\)|"\$\(cat(?:[ \t]+(?:-|/dev/stdin))?\)")[ \t]*$'
export CLAUDEBAR_READ_RE

usage() {
  sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'
}

need_tools() {
  if ! xcrun --find swiftc >/dev/null 2>&1 || ! python3 -c '' >/dev/null 2>&1; then
    echo "Touchbar Claude needs Apple's Command Line Tools to build. Install them with:"
    echo
    echo "  xcode-select --install"
    echo
    echo "then run this again."
    exit 1
  fi
}

# Your own status line, if it is a shell script: prints "<state>\t<script>\t<variable>", where state is
#   chained  it already passes its input on to Touchbar Claude
#   ready    it reads its input into a variable (see CLAUDEBAR_READ_RE above), so one line can be added after it
#   manual   anything else: see "Already have a status line?" in the README
statusline_script() {
  python3 - "$SETTINGS" <<'PY'
import json, os, re, shlex, sys
try: cmd = json.load(open(sys.argv[1])).get("statusLine", {}).get("command", "")
except Exception: sys.exit()
if not cmd or "claudebar" in cmd: sys.exit()
try: words = shlex.split(cmd)
except ValueError: words = cmd.split()
shells = {"sh", "bash", "zsh", "/bin/sh", "/bin/bash", "/bin/zsh"}
if words and words[0] in shells: words = words[1:]
if not words: sys.exit()
script = os.path.expanduser(os.path.expandvars(words[0]))
try: text = open(script).read()
except Exception: print("manual\t" + script + "\t"); sys.exit()
if "claudebar-statusline.sh" in text: print("chained\t" + script + "\t"); sys.exit()
first = text.split("\n", 1)[0]
is_shell = script.endswith(".sh") or re.match(r"#!.*\b(ba|z)?sh\b", first)
m = re.search(os.environ["CLAUDEBAR_READ_RE"], text, re.M)
print(("ready" if is_shell and m else "manual") + "\t" + script + "\t" + (m.group(2) if m else ""))
PY
}

uninstall() {
  if [ -f "$SETTINGS" ]; then
    python3 - "$SETTINGS" <<'PY'
import json, sys
p = sys.argv[1]
s = json.load(open(p))
hooks = s.get("hooks", {})
for ev in list(hooks):
    hooks[ev] = [g for g in hooks[ev] if not any("claudebar-hook" in h.get("command", "") for h in g.get("hooks", []))]
    if not hooks[ev]: del hooks[ev]
if not hooks: s.pop("hooks", None)
if "claudebar" in s.get("statusLine", {}).get("command", ""): s.pop("statusLine")
json.dump(s, open(p, "w"), indent=2)
PY
  fi
  statusline_script 2>/dev/null | while IFS="$(printf '\t')" read -r kind script var; do
    [ "$kind" = "chained" ] || continue
    python3 - "$script" <<'PY'
import sys
p = sys.argv[1]
lines = open(p).read().split("\n")
out, skip = [], False
for l in lines:
    if l.lstrip().startswith("# Touchbar Claude (added by install.sh"): skip = True; continue
    if skip and "claudebar-statusline.sh" in l: skip = False; continue
    skip = False
    out.append(l)
open(p, "w").write("\n".join(out))
print("Removed Touchbar Claude from", p)
PY
  done
  launchctl unload "$AGENT" 2>/dev/null || true
  rm -f "$AGENT"
  pkill -x TouchbarClaude 2>/dev/null || true
  rm -rf "$HOOK_DIR"
  tccutil reset AppleEvents "$BUNDLE_ID" >/dev/null 2>&1 || true   # its permission to control Terminal
  echo "Touchbar Claude removed: its Claude Code hooks, files and start-at-login are gone."
  echo "To delete the app too, delete this folder: $(pwd)"
}

install() {
  login=$1
  need_tools
  ./build.sh
  mkdir -p "$HOOK_DIR"
  cp hooks/claudebar-hook.sh hooks/claudebar-statusline.sh "$HOOK_DIR/"
  chmod +x "$HOOK_DIR/claudebar-hook.sh" "$HOOK_DIR/claudebar-statusline.sh"

  mkdir -p "$(dirname "$SETTINGS")"
  [ -f "$SETTINGS" ] && cp "$SETTINGS" "$SETTINGS.claudebar-backup"
  python3 - "$SETTINGS" <<'PY'
import json, os, sys
p = sys.argv[1]
s = json.load(open(p)) if os.path.exists(p) else {}
cmd = lambda st: '"$HOME/.claude/claudebar/claudebar-hook.sh" ' + st
wanted = [
    ("SessionStart", None, "idle"),
    ("UserPromptSubmit", None, "working"),
    ("PreToolUse", "*", "working"),
    ("PostToolUse", "*", "working"),
    ("Notification", "permission_prompt", "waiting"),
    ("Stop", None, "done"),
    ("SessionEnd", None, "end"),
]
hooks = s.setdefault("hooks", {})
for ev, matcher, st in wanted:
    groups = [g for g in hooks.get(ev, []) if not any("claudebar-hook" in h.get("command", "") for h in g.get("hooks", []))]
    g = {"hooks": [{"type": "command", "command": cmd(st), "timeout": 5}]}
    if matcher: g = {"matcher": matcher, **g}
    groups.append(g)
    hooks[ev] = groups
# Status line: only claim it if you don't already have one (it prints nothing).
if "statusLine" not in s:
    s["statusLine"] = {"type": "command", "command": '"$HOME/.claude/claudebar/claudebar-statusline.sh"'}
json.dump(s, open(p, "w"), indent=2)
print("Claude Code hooks installed in", p)
PY

  # Already have a status line? It can pass what Claude Code sends it on to Touchbar Claude too,
  # so the context limit and plan usage still show up on the Touch Bar.
  statusline_script | while IFS="$(printf '\t')" read -r kind script var; do
    case "$kind" in
      chained) echo "Your status line already passes its input on to Touchbar Claude." ;;
      ready)
        # Only ask when there is a terminal to answer in (not when run from a script or CI).
        if ! { true < /dev/tty; } 2>/dev/null; then
          echo "You already have a status line ($script). Run ./install.sh in Terminal to have it set up, or see \"Already have a status line?\" in the README."
          continue
        fi
        printf 'You already have a status line (%s).\nAdd one line to it so the Touch Bar can show context and plan usage? A backup is kept. [y/N] ' "$script"
        answer=""
        read -r answer < /dev/tty || true
        case "$answer" in
          y|Y|yes|Yes|YES)
            cp "$script" "$script.claudebar-backup"
            python3 - "$script" "$var" <<'PY'
import os, re, sys
p, var = sys.argv[1], sys.argv[2]
text = open(p).read()
m = next((m for m in re.finditer(os.environ["CLAUDEBAR_READ_RE"], text, re.M) if m.group(2) == var), None)
if not m:
    print("Couldn't find where to add the line, so", p, "was left as it is. See \"Already have a status line?\" in the README.")
    sys.exit()
ind = m.group(1)
add = ("\n" + ind + "# Touchbar Claude (added by install.sh; ./install.sh --uninstall removes it)\n" + ind +
       '[ -x "$HOME/.claude/claudebar/claudebar-statusline.sh" ] && printf \'%s\' "$' + var
       + '" | "$HOME/.claude/claudebar/claudebar-statusline.sh"')
open(p, "w").write(text[:m.end()] + add + text[m.end():])
print("Added Touchbar Claude to", p, "(backup:", p + ".claudebar-backup)")
PY
            ;;
          *) echo "Left it as it is. To add it yourself, see \"Already have a status line?\" in the README." ;;
        esac ;;
      manual) echo "You already have a status line, so context and plan usage won't show on the Touch Bar. See \"Already have a status line?\" in the README." ;;
    esac
  done

  # Start at login: when asked, or kept if it was set up before (the folder may have moved).
  if [ "$login" = yes ] || [ -f "$AGENT" ]; then
    mkdir -p "$(dirname "$AGENT")"
    cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$BUNDLE_ID</string>
  <key>ProgramArguments</key><array><string>$(pwd)/build/Touchbar Claude.app/Contents/MacOS/TouchbarClaude</string></array>
  <key>RunAtLoad</key><true/>
</dict></plist>
PLIST
    launchctl unload "$AGENT" 2>/dev/null || true
    launchctl load "$AGENT"
    login_note="It starts by itself when you log in."
  else
    login_note="To start it whenever you log in: ./install.sh --login"
  fi

  pkill -x TouchbarClaude 2>/dev/null || true
  sleep 0.5
  open "build/Touchbar Claude.app"
  echo
  echo "Touchbar Claude is running. Look at your Touch Bar."
  echo "Claude sessions already open show up after their next prompt."
  echo "$login_note"
}

check() {
  # Launched with `open` so macOS checks Touchbar Claude's own permission, not this terminal's.
  out=$(mktemp)
  open -n --stdout "$out" "build/Touchbar Claude.app" --args --check-terminal-permission
  i=0
  while [ ! -s "$out" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done   # it answers at once
  if [ -s "$out" ]; then cat "$out"; else echo "Couldn't check: Touchbar Claude didn't answer. Is it built? Run ./install.sh"; fi
  rm -f "$out"
}

update() {
  if ! git pull --ff-only; then
    echo "Couldn't update: git pull failed (see above). Nothing was changed."
    exit 1
  fi
  exec ./install.sh   # the new version, which keeps start-at-login if it was on
}

main() {
  set -e
  cd "$(dirname "$0")"
  case "$1" in
    "") install no ;;
    --login) install yes ;;
    --update) update ;;
    --check) check ;;
    --uninstall) uninstall ;;
    --statusline-script) statusline_script ;;
    -h|--help) usage ;;
    *) echo "Unknown option: $1"; echo; usage; exit 1 ;;
  esac
}

main "$@"
exit
