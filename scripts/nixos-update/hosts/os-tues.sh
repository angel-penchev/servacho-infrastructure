# shellcheck shell=bash
# Sourced on the host by deploy.sh, which calls the two functions.

# Waits while a student's terminal had input in the last 30 minutes. Output does
# not count, because a program that someone forgot in tmux writes all the time. A
# session without a terminal, such as an editor over SSH, is not seen.
busy() {
  local recent
  recent=$(find /dev/pts -mindepth 1 -type c ! -user root -amin -30) || return 0
  [[ -n $recent ]]
}

# The students need their homes, a login and a compiler that makes a program.
healthy() {
  mountpoint -q /home && [[ -n $(ssh-keyscan -T 5 127.0.0.1 2>/dev/null) ]] &&
    (
      dir=$(mktemp -d) && trap 'rm -rf "$dir"' EXIT &&
        echo '#include <curses.h>
int main(void) { return curses_version() == 0; }' | timeout 60 gcc -x c - -o "$dir/a" -lcurses && "$dir/a"
    )
}
