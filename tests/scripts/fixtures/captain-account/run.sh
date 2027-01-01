#!/usr/bin/env bash
# Boots systemd in a throwaway container and runs container.sh in it, so the captain's real units are what is tested.
#   bash tests/scripts/fixtures/captain-account/run.sh
# CAPTAIN_DOCKER_FLAGS replaces the flags systemd is given, for a Docker without writable-cgroups.
set -euo pipefail
repo="$(cd "$(dirname "$0")/../../../.." && pwd -P)"
image=captain-account-test
name="captain-account-$$"
read -ra flags <<<"${CAPTAIN_DOCKER_FLAGS:---cap-add SYS_ADMIN --security-opt writable-cgroups=true --security-opt apparmor=unconfined --security-opt seccomp=unconfined}"

build() {
    docker build -q -t "$image" - <<'DOCKERFILE'
FROM ubuntu:24.04
RUN apt-get -o Acquire::Retries=5 update -qq && DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=5 \
    install -qq -y systemd dbus-user-session sudo python3 git util-linux passwd >/dev/null
CMD ["/lib/systemd/systemd"]
DOCKERFILE
}
# The required check depends on this, so a mirror's bad minute is not a failure.
for attempt in 1 2 3; do
    build && break
    [ "$attempt" != 3 ] || exit 1
    sleep $((attempt * 20))
done

trap 'docker rm -f -v "$name" >/dev/null 2>&1 || true' EXIT
docker run -d --name "$name" --cgroupns=private "${flags[@]}" --tmpfs /run --tmpfs /run/lock \
    -v "$repo:/repo:ro" "$image" >/dev/null
for _ in $(seq 60); do
    state="$(docker exec "$name" systemctl is-system-running 2>/dev/null || true)"
    case "$state" in running | degraded) break ;; esac
    sleep 1
done
docker exec "$name" bash /repo/tests/scripts/fixtures/captain-account/container.sh
