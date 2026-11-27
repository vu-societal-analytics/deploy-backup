#!/usr/bin/env bash
# Run restic with this server's settings (/etc/restic/env), e.g.: sudo ./restic.sh snapshots
# With --offsite first, on the off-site copy (OFFSITE_REPOSITORY), e.g.: sudo ./restic.sh --offsite snapshots
set -euo pipefail
if [ -f /etc/restic/env ]; then
	set -a
	# shellcheck disable=SC1091
	. /etc/restic/env
	set +a
fi
export RESTIC_REPOSITORY="${RESTIC_REPOSITORY:-/var/backups/restic}"
export RESTIC_PASSWORD_FILE="${RESTIC_PASSWORD_FILE:-/etc/restic/password}"
if [ "${1:-}" = --offsite ]; then
	shift
	[ -n "${OFFSITE_REPOSITORY:-}" ] || { echo "ERROR: no OFFSITE_REPOSITORY in /etc/restic/env" >&2; exit 1; }
	export RESTIC_REPOSITORY="$OFFSITE_REPOSITORY"
	export RESTIC_PASSWORD_FILE="${OFFSITE_PASSWORD_FILE:-$RESTIC_PASSWORD_FILE}"
fi
exec restic "$@"
