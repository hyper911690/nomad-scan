#!/bin/bash
# Usage: GH_TOKEN=... ./scan_nomad_shard.sh <SHARD_ID 1..3>
# Спира при 100.00% done (като scan_loop_nomad.sh)

SHARD_TOTAL=3
SHARD_ID="${1:-}"
SEED=1234567890

if [ -z "$SHARD_ID" ] || [ "$SHARD_ID" -lt 1 ] || [ "$SHARD_ID" -gt "$SHARD_TOTAL" ]; then
  echo "Usage: GH_TOKEN=... $0 <SHARD_ID 1..${SHARD_TOTAL}>"
  exit 1
fi

GH_USER="hyper911690"; GH_REPO="nomad-scan"; GH_BRANCH="main"
[ -z "${GH_TOKEN:-}" ] && { echo "ERROR: задай GH_TOKEN"; exit 1; }

RAW_IPS="https://raw.githubusercontent.com/${GH_USER}/${GH_REPO}/refs/heads/${GH_BRANCH}/ips.txt"
REPO_URL="https://${GH_TOKEN}@github.com/${GH_USER}/${GH_REPO}.git"

WORKDIR="shard_${SHARD_ID}"
mkdir -p "$WORKDIR" && cd "$WORKDIR" || exit 1

echo "=== SHARD ${SHARD_ID}/${SHARD_TOTAL} ==="
echo "Egress IP: $(curl -s ifconfig.me)"
echo "Seed: $SEED"

curl -fsSL "$RAW_IPS" -o IPS.txt || exit 1
echo "IPS.txt: $(cat IPS.txt)"

LOG="scan_shard_${SHARD_ID}.log"
OUT="nomad_shard_${SHARD_ID}.txt"
: > "$OUT"
rm -f run_*.txt paused.conf paused_fixed.conf

# === Cycle 1 ===
echo "--- Cycle 1 ---"
timeout -s INT 30 masscan \
  -p4646 -iL IPS.txt --rate=50000 \
  --seed ${SEED} --shards ${SHARD_ID}/${SHARD_TOTAL} \
  -oL "run_000.txt" 2>&1 | tee "$LOG"

# === Цикли 2+ : докато има paused.conf И няма 100% в лога ===
RUN=0
while [ -f paused.conf ]; do
  if grep -q "100.00% done" "$LOG"; then
    echo "✅ Shard ${SHARD_ID}: достигна 100% - приключвам!"
    rm -f paused.conf
    break
  fi

  RUN=$((RUN + 1))
  printf -v RUNPAD "%03d" "$RUN"
  echo "--- Cycle $((RUN+1)): пауза 180s ---"
  sleep 180

  grep -v "nocapture" paused.conf > paused_fixed.conf && mv paused_fixed.conf paused.conf

  echo "--- Cycle $((RUN+1)): resume ---"
  timeout -s INT 30 masscan --resume paused.conf \
    -oL "run_${RUNPAD}.txt" 2>&1 | tee "$LOG"
done

# Събери всички open редове от всички run файлове
grep -h '^open' run_*.txt 2>/dev/null | sort -u > "$OUT"
COUNT=$(wc -l < "$OUT")
echo "=== SHARD ${SHARD_ID} готов. Отворени порта: $COUNT ==="

# === Push в GitHub ===
git clone "$REPO_URL" repo 2>/dev/null || (cd repo && git pull --rebase)
mkdir -p repo/results
cp "$OUT" "repo/results/shard_${SHARD_ID}.txt"
cd repo
git config user.email "shard${SHARD_ID}@local"
git config user.name "shard${SHARD_ID}"
git add "results/shard_${SHARD_ID}.txt"
git commit -m "Shard ${SHARD_ID}: ${COUNT} open ports" || echo "No changes"
for i in 1 2 3 4 5; do
  git pull --rebase && git push && { echo "✅ Push OK"; break; }
  echo "Push retry $i..."; sleep 5
done
echo "=== Качено: results/shard_${SHARD_ID}.txt ==="
