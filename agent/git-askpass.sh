#!/bin/sh

# Git askpass helper for HTTPS remotes.
#
# Git calls this program with a prompt such as
#   Username for 'https://github.com':
#   Password for 'https://user@github.com':
# and reads the answer from stdout. Keeping the values in the environment
# means they never appear in remote URLs, command lines, or the image.
#
#   GIT_ACCOUNT  account name
#   GIT_TOKEN     password or personal access token
#
# The shared entrypoint only points GIT_ASKPASS here when GIT_TOKEN is set.

set -eu

case "${1:-}" in
    *[Uu]sername*) printf '%s\n' "${GIT_ACCOUNT:-}" ;;
    *[Pp]assword*) printf '%s\n' "${GIT_TOKEN:-}" ;;
    *) exit 1 ;;
esac
