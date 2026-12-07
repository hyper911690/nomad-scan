#!/bin/bash
# Usage: GH_TOKEN=... ./scan_nomad_shard.sh <SHARD_ID 1..3>
# На всеки от 3-те Cloud Shell акаунта — РАЗЛИЧЕН SHARD_ID.

SHARD_TOTAL=3
SHARD_ID="${1:-}"
SEED=1234567890          # ⚠️ ЕДНАКЪВ на трите акаунта!

if [ -z "$SHARD_ID" ] || [ "$SHARD_ID" -lt 1 ] || [ "$SHARD_ID" -gt "$SHARD_TOTAL" ]; then
  echo "Usage: GH_TOKEN=... $0 <SHARD_ID 1..${SHARD_TOTAL}>"
  exit 1
fi

GH_USER="hyper911690"
GH_REPO="nomad-scan"
GH_BRANCH="main"

if [ -z "${GH_TOKEN:-}" ]; then
  echo "ERROR: Задай GH_TOKEN=github_pat_xxx преди да пуснеш скрипта."
  exit 1
fi

RAW_IPS="https://raw.githubusercontent.com/${GH_USER}/${GH_REPO}/refs/heads/${GH_BRANCH}/ips.txt"
REPO_URL="https://${GH_TOKEN}@github.com/${GH_USER}/${GH_REPO}.git"

WORKDIR="shard_${SHARD_ID}"
mkdir -p "$WORKDIR" && cd "$WORKDIR" || exit 1

echo "=== SHARD ${SHARD_ID}/${SHARD_TOTAL} in $(pwd) ==="
echo "Egress IP: $(curl -s ifconfig.me)"
echo "Seed: $SEED"

# 1) Изтегли IPS.txt от raw GitHub
curl -fsSL "$RAW_IPS" -o IPS.txt || { echo "Failed to download ips.txt"; exit 1; }
echo "IPS.txt: $(cat IPS.txt)"

# Проверка, че не сканираме грешен блок
if ! grep -q "205.0.0.0/8" IPS.txt; then
  echo "❌ ГРЕШКА: IPS.txt не съдържа 205.0.0.0/8. Спри!"
  echo "Съдържание: $(cat IPS.txt)"
  exit 1
fi

LOG="scan_shard_${SHARD_ID}.log"
OUT="nomad_shard_${SHARD_ID}.txt"
: > "$OUT"; : > "$LOG"

# 2) Първи 30-секунден прозорец
START=$(date +%s)
timeout -s INT 30 masscan \
  -p4646 -iL IPS.txt --rate=50000 \
  --seed ${SEED} \
  --shards ${SHARD_ID}/${SHARD_TOTAL} \
  -oL "run_000.txt" 2>&1 | tee -a "$LOG"
[ -f run_000.txt ] && grep '^open' run_000.txt >> "$OUT"

# 3) Цикли работа 30s / пауза 180s
RUN=0
while [ -f paused.conf ]; do
  RUN=$((RUN + 1))
  printf -v RUNPAD "%03d" "$RUN"
  echo "--- Cycle $RUN: пауза 180s ---"
  sleep 180
  grep -v "nocapture" paused.conf > paused_fixed.conf && mv paused_fixed.conf paused.conf
  START=$(date +%s)
  timeout -s INT 30 masscan --resume paused.conf -oL "run_${RUNPAD}.txt" 2>&1 | tee -a "$LOG"
  ELAPSED=$(($(date +%s) - START))
  [ -f "run_${RUNPAD}.txt" ] && grep '^open' "run_${RUNPAD}.txt" >> "$OUT"
  if [ "$ELAPSED" -lt 30 ]; then
    echo "✅ Shard ${SHARD_ID} завърши (работи $ELAPSED s)"
    rm -f paused.conf
    break
  fi
done

sort -u "$OUT" -o "$OUT"
COUNT=$(wc -l < "$OUT")
echo "=== SHARD ${SHARD_ID} готов. Отворени порта: $COUNT ==="

# 4) Push в GitHub → results/shard_N.txt
git clone "$REPO_URL" repo 2>/dev/null || (cd repo && git pull --rebase)
mkdir -p repo/results
cp "$OUT" "repo/results/shard_${SHARD_ID}.txt"
cd repo
git config user.email "shard${SHARD_ID}@nomad-scan.local"
git config user.name  "shard${SHARD_ID}"
git add "results/shard_${SHARD_ID}.txt"
git commit -m "Shard ${SHARD_ID}: ${COUNT} open ports" || echo "No changes"

# Retry при race condition между 3-те шарда
for i in 1 2 3 4 5; do
  git pull --rebase && git push && { echo "✅ Push OK"; break; }
  echo "Push опит $i неуспешен, чакам 5s..."
  sleep 5
done
cd ..

echo "=== Качено: results/shard_${SHARD_ID}.txt ==="