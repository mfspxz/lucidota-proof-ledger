#!/bin/bash
# backup_tree.sh <slug> <abspath> [extra tar excludes...]
# Tar (excl target/node_modules + extras) -> gzip -1 -> sha256 -> split 90MiB ->
# upload each part to Drive folder -> verify all parts by folder listing -> delete staging.
set -u
SLUG="$1"; SRC="$2"; shift 2
FOLDER=1I8HfQhF9piDl3fS0ZRqzV-EiAMnsoG4f
STAGE=~/workspace/full-send/.tmp/data-backup
mkdir -p "$STAGE"
LOG="$STAGE/$SLUG.log"
NAME="data-$SLUG.tar.gz"
echo "=== $SLUG start $(date -u +%FT%TZ) src=$SRC" >> "$LOG"
FREE_BEFORE=$(df -B1 /home/hatch | tail -1 | awk '{print $4}')
AVAIL_MB=$(free -m | awk '/^Mem:/{print $7}')
echo "free_before=$FREE_BEFORE ram_avail_mb=$AVAIL_MB" >> "$LOG"
if [ "$FREE_BEFORE" -lt 21474836480 ]; then echo "ABORT disk guard: free < 20G" >> "$LOG"; echo "ABORT-DISK"; exit 2; fi
if [ "$AVAIL_MB" -lt 800 ]; then echo "ABORT ram gate" >> "$LOG"; echo "ABORT-RAM"; exit 2; fi
rm -f "$STAGE/$SLUG".part-*
PARENT=$(dirname "$SRC"); BASE=$(basename "$SRC")
tar --exclude='target' --exclude='node_modules' "$@" -cf - -C "$PARENT" "$BASE" 2>>"$LOG" \
  | gzip -1 \
  | tee >(sha256sum | awk '{print $1}' > "$STAGE/$SLUG.sha") \
  | split -b 94371840 -d -a 3 - "$STAGE/$SLUG.part-"
TAR_RC=${PIPESTATUS[0]}
sleep 1
SHA=$(cat "$STAGE/$SLUG.sha" 2>/dev/null)

# --- stall watchdog (BKX-106, 2026-11-24) ---
# State: $STAGE/$SLUG.watchdog (last_part_epoch, last_part_name, alerted 0/1).
# A background loop checks every 60s (BACKUP_WATCHDOG_POLL overrides for drills);
# if no part lands for BACKUP_STALL_SECONDS (default 1800 = 30 min) it appends ONE
# ledger alert naming the tree + last completed part via the standard ledger.py path.
# When a new part lands after an alert, the driver clears the alert state and
# appends a ledger clear entry. BACKUP_PAUSE_FILE (drill/ops hook): while the
# named file exists, the driver waits before the next upload.
STALL_SECONDS="${BACKUP_STALL_SECONDS:-1800}"
POLL="${BACKUP_WATCHDOG_POLL:-60}"
WSTATE="$STAGE/$SLUG.watchdog"
ledger_append() { python3 ~/ledger/ledger.py "{\"ts\": \"$(date -u +%FT%T.%6NZ)\", \"actor\": \"backup_tree.sh\", \"type\": \"backup-watchdog\", \"access\": \"private\", \"summary\": \"$1\", \"detail\": \"$2\"}" >> "$LOG" 2>&1; }
echo "$(date +%s) none 0" > "$WSTATE"
( while :; do sleep "$POLL"; [ -f "$WSTATE" ] || exit 0
    read -r last_epoch last_part alerted < "$WSTATE" || exit 0
    now=$(date +%s)
    if [ "$alerted" = "0" ] && [ $((now - last_epoch)) -ge "$STALL_SECONDS" ]; then
      echo "$(date +%s) $last_part 1" > "$WSTATE.alerted"; mv "$WSTATE.alerted" "$WSTATE"
      ledger_append "STALL ALERT tree=$SLUG last_part=$last_part" "backup_tree.sh watchdog: no part landed for ${STALL_SECONDS}s on tree $SLUG; last completed part: $last_part"
      echo "watchdog ALERT slug=$SLUG last_part=$last_part at $(date -u +%FT%TZ)" >> "$LOG"
    fi
  done ) &
WPID=$!
trap 'kill $WPID 2>/dev/null; rm -f "$WSTATE"' EXIT

PARTS=$(ls "$STAGE/$SLUG".part-* 2>/dev/null)
NPARTS=$(echo "$PARTS" | grep -c .)
TOTAL=$(du -s -B1 "$STAGE" | cut -f1)
echo "tar_rc=$TAR_RC sha=$SHA parts=$NPARTS" >> "$LOG"
if [ "$TAR_RC" -ne 0 ] || [ "$NPARTS" -eq 0 ]; then echo "TAR-FAILED rc=$TAR_RC" >> "$LOG"; echo "TAR-FAILED"; exit 3; fi
# upload parts sequentially
UPLOADED_OK=0
for p in $PARTS; do
  pn=$(basename "$p")
  dname="$NAME.part-${pn##*part-}"
  if [ -n "${BACKUP_PAUSE_FILE:-}" ]; then while [ -f "$BACKUP_PAUSE_FILE" ]; do sleep 2; done; fi
  out=$(/opt/hatch/bin/hatch_gws_cli drive +upload "$p" --parent "$FOLDER" --name "$dname" 2>&1)
  echo "upload $dname -> $out" >> "$LOG"
  UPLOADED_OK=$((UPLOADED_OK+1))
  read -r _lp_epoch _lp_part _lp_alerted < "$WSTATE" 2>/dev/null || _lp_alerted=0
  echo "$(date +%s) $dname 0" > "$WSTATE"
  if [ "${_lp_alerted:-0}" = "1" ]; then ledger_append "STALL CLEARED tree=$SLUG part=$dname" "backup_tree.sh watchdog: uploads resumed on tree $SLUG; part $dname landed, alert state cleared"; echo "watchdog CLEARED slug=$SLUG part=$dname" >> "$LOG"; fi
done
# verify by listing -- paginated (defect ledger 20263: a single pageSize=1000
# listing silently truncates at 1000 files, so parts beyond page 1 verified as
# missing). Follow nextPageToken until exhausted; merge all pages into the
# single {files:[...]} document the verifier below consumes.
rm -f "$STAGE/$SLUG".listing.page-*.json
PAGE_TOKEN=""; PAGE_N=0
while :; do
  PAGE_N=$((PAGE_N+1))
  TOKEN_PARAM=""
  if [ -n "$PAGE_TOKEN" ]; then TOKEN_PARAM=",\"pageToken\":\"$PAGE_TOKEN\""; fi
  /opt/hatch/bin/hatch_gws_cli drive files list --params "{\"q\":\"'$FOLDER' in parents and trashed=false\",\"pageSize\":1000,\"fields\":\"files(id,name,size),nextPageToken\"$TOKEN_PARAM}" > "$STAGE/$SLUG.listing.page-$PAGE_N.json" 2>>"$LOG"
  PAGE_TOKEN=$(python3 -c "import json,sys; print(json.load(open('$STAGE/$SLUG.listing.page-$PAGE_N.json')).get('nextPageToken',''))" 2>/dev/null)
  [ -n "$PAGE_TOKEN" ] || break
done
python3 - "$STAGE" "$SLUG" "$PAGE_N" <<'PYEOF' >> "$LOG"
import json, sys
stage, slug, npages = sys.argv[1], sys.argv[2], int(sys.argv[3])
files = []
for i in range(1, npages + 1):
    files.extend(json.load(open(f"{stage}/{slug}.listing.page-{i}.json")).get("files", []))
json.dump({"files": files}, open(f"{stage}/{slug}.listing.json", "w"))
print(f"LISTING merged {npages} page(s): {len(files)} files")
PYEOF
python3 - "$SLUG" "$NAME" "$STAGE" <<'PYEOF' >> "$LOG"
import json, os, sys
slug, name, stage = sys.argv[1], sys.argv[2], sys.argv[3]
listing = json.load(open(f"{stage}/{slug}.listing.json"))
files = {f["name"]: f for f in listing.get("files", [])}
ok, bad = [], []
for pn in sorted(os.listdir(stage)):
    if pn.startswith(slug + ".part-"):
        dname = f"{name}.part-{pn.split('part-')[1]}"
        local = os.path.getsize(os.path.join(stage, pn))
        f = files.get(dname)
        if f and int(f.get("size", -1)) == local:
            ok.append((dname, f["id"], local))
        else:
            bad.append((dname, local, f.get("size") if f else None))
print(f"VERIFY ok={len(ok)} bad={len(bad)}")
for dname, fid, sz in ok:
    print(f"PART {dname} id={fid} size={sz}")
for dname, local, remote in bad:
    print(f"BAD {dname} local={local} remote={remote}")
with open(f"{stage}/{slug}.verify", "w") as fh:
    fh.write(f"ok={len(ok)} bad={len(bad)}\n")
    for dname, fid, sz in ok:
        fh.write(f"{dname}\t{fid}\t{sz}\n")
sys.exit(0 if not bad else 4)
PYEOF
VRC=$?
FREE_AFTER=$(df -B1 /home/hatch | tail -1 | awk '{print $4}')
echo "verify_rc=$VRC free_after=$FREE_AFTER" >> "$LOG"
if [ "$VRC" -eq 0 ]; then
  rm -f "$STAGE/$SLUG".part-*
  echo "VERIFIED $SLUG sha=$SHA parts=$NPARTS free_before=$FREE_BEFORE free_after=$FREE_AFTER"
else
  echo "PARTIAL $SLUG sha=$SHA verify_rc=$VRC (staging kept)" >> "$LOG"
  echo "PARTIAL $SLUG verify_rc=$VRC"
fi
