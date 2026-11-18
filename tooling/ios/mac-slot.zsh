#!/bin/zsh
# Run a command in one of MAC_SLOTS (default 2) shared slots on the Mac, so several checkouts working
# at the same time don't pile builds and simulators onto it at once (a loaded Mac kills simulators).
#
#   zsh tooling/ios/mac-slot.zsh <command…>      # waits for a free slot, runs, frees it; exit = the command's
#
# Slots are /tmp/dsh-go-slot.<n>; one whose holder is gone is reclaimed.
N=${MAC_SLOTS:-2}
SLOT=""
trap '[[ -n $SLOT ]] && rm -rf -- $SLOT' EXIT
trap 'exit 130' INT TERM HUP
while [[ -z $SLOT ]]; do
  for i in {1..$N}; do
    d=/tmp/dsh-go-slot.$i
    if mkdir $d 2>/dev/null; then
      print $$ > $d/pid; SLOT=$d; break
    fi
    p=$(cat $d/pid 2>/dev/null)
    [[ -n $p ]] && ! kill -0 $p 2>/dev/null && rm -rf -- $d
  done
  [[ -z $SLOT ]] && sleep 15
done
echo "slot $SLOT"
"$@"
