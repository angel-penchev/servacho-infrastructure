# shellcheck shell=bash
# Sourced on the host by deploy.sh, which calls the two functions.

# A deploy restarts the game, so it waits while someone plays.
busy() {
  [[ -n $(ss -Htn state established '( sport = :25565 )') ]]
}

# Asks for the status that the game's server list shows. The server answers
# only after it has loaded the world. The request is a handshake (protocol 767,
# "localhost", port 25565, next state 1) and an empty status request.
healthy() {
  timeout 5 bash -c '
    exec 3<>/dev/tcp/127.0.0.1/25565
    printf "\x10\x00\xff\x05\x09localhost\x63\xdd\x01\x01\x00" >&3
    head -c 20 <&3' | grep -a '{"' >/dev/null
}
