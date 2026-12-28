#!/bin/bash
# Tries ZUI on this Mac, in a small window that leaves you to your work:
#   curl -fsSL https://github.com/KevinTheDuck/zui-mac-test/releases/download/latest/run.sh | bash
# The results are saved to the home folder, as the desktop needs a permission. Nothing is sent or
# installed.
main() {
  local app results saved=~/zui-report.zip
  # Not local: the trap runs after this function.
  dir=$(mktemp -d) || return
  trap 'rm -rf "$dir"' EXIT
  app="$dir/Trying ZUI.app" results="$dir/results"
  mkdir "$results" && touch "$dir/log.txt"
  echo "Trying ZUI. A small window shows in the corner for about half a minute; just go on with your work."
  curl -fsSL https://github.com/KevinTheDuck/zui-mac-test/releases/download/latest/zui-test.zip -o "$dir/zui-test.zip" &&
    ditto -xk "$dir/zui-test.zip" "$dir" &&
    # In the background, and waited for.
    open -g -W --stderr "$dir/log.txt" "$app" --args "$results" ||
    echo "It could not be started: macOS $(sw_vers -productVersion), $(uname -m)" >> "$results/report.txt"
  cp "$dir/log.txt" "$results/"
  ditto -ck "$results" "$saved" || return
  echo "Done, thank you! Please send back zui-report.zip from your home folder: Finder has it open, behind your windows."
  open -g -R "$saved"
}
main
