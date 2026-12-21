#!/bin/sh

# Git askpass helper for HTTPS remotes.
#
# Git calls this program with a prompt such as
#   Username for 'https://github.com':
#   Password for 'https://user@github.com':
# and reads the answer from stdout. Keeping the values in the environment
# means they never appear in remote URLs, command lines, or the image.
#
#   GIT_ACCOUNT   account name
#   GH_TOKEN      GitHub personal access token (for https://github.com/)
#   GITLAB_TOKEN  GitLab personal access token (for hosts matching GITLAB_HOST)
#   GITLAB_HOST   GitLab host name (e.g. gitlab.example.com) for token routing
#   GIT_TOKEN     legacy fallback if GH/GITLAB tokens not set
#
# The shared entrypoint only points GIT_ASKPASS here when any token is set.

set -eu

case "${1:-}" in
    *[Uu]sername*) printf '%s\n' "${GIT_ACCOUNT:-}" ;;
    *[Pp]assword*)
        case "${1:-}" in
            *github.com*) printf '%s\n' "${GH_TOKEN:-${GIT_TOKEN:-}}" ;;
            *)
                if [ -n "${GITLAB_HOST:-}" ]; then
                    case "${1:-}" in
                        *"${GITLAB_HOST}"*) printf '%s\n' "${GITLAB_TOKEN:-${GLAB_TOKEN:-${GIT_TOKEN:-}}}" ;;
                        *) printf '%s\n' "${GIT_TOKEN:-}" ;;
                    esac
                else
                    printf '%s\n' "${GITLAB_TOKEN:-${GLAB_TOKEN:-${GIT_TOKEN:-}}}"
                fi
                ;;
        esac
        ;;
    *) exit 1 ;;
esac
