# shellcheck shell=bash
# Sourced on the host by deploy.sh, which calls the two functions.

# Waits while a student's terminal had input or output in the last 30 minutes. A
# session that someone forgot does not stop the updates.
busy() {
  local recent
  recent=$(find /dev/pts -mindepth 1 -type c ! -user root -mmin -30) || return 0
  [[ -n $recent ]]
}

# The students need their homes, a login and a compiler that makes a program.
healthy() {
  mountpoint -q /home && timeout 5 bash -c '
    exec 3<>/dev/tcp/127.0.0.1/22
    read -r banner <&3
    [[ $banner == SSH-2.0-* ]]' &&
    (
      dir=$(mktemp -d) && trap 'rm -rf "$dir"' EXIT &&
        echo '#include <curses.h>
int main(void) { return 0; }' | timeout 60 gcc -x c - -o "$dir/a" -lcurses && "$dir/a"
    )
}
