#!/bin/bash
# Runs sandbox_exec.py on a job directory without network and without the Windows drives, as user nobody.
#   bash sandbox.sh <jobdir>     (as root inside the WSL VM)
set -e
JOBDIR="$1"
EXEC=/tmp/qeval-sandbox_exec.py
cp "$(dirname "$0")/sandbox_exec.py" "$EXEC"
chmod 755 "$EXEC"
chmod -R a+rwX "$JOBDIR"
unshare --mount --net --fork --propagation private -- bash -c '
  for m in $(awk "\$2 ~ /^\/mnt\// {print \$2}" /proc/mounts | sort -r); do umount -l "$m" 2>/dev/null || true; done
  if awk "\$2 ~ /^\/mnt\/[a-z]$/" /proc/mounts | grep -q .; then echo "windows drives still mounted" >&2; exit 1; fi
  exec setpriv --reuid=65534 --regid=65534 --clear-groups python3 -I '"$EXEC"' '"$JOBDIR"'
'
