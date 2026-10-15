#!/bin/bash
# Wait for the va_/adm_ spot-weld run (pid 73317) to exit, then run the
# 94 ED / inpatient / new-patient cases on the same Linux CPU path.
cd /home/grey/dev/graiai/sensorium
while kill -0 73317 2>/dev/null; do sleep 30; done
echo "$(date +%T) first run exited; starting er/ip/oi" >> results/spot_weld_adds/queue_er_ip_oi.log
/home/grey/dev/graiai/thalamus/venv/bin/python tool/spot_weld_baseline/run_spot_weld_linux.py \
  --prompts results/spot_weld_adds/prompts_er_ip_oi.jsonl \
  --out results/spot_weld_adds/raw_er_ip_oi_2026-10-15.jsonl \
  > results/spot_weld_adds/run_er_ip_oi_2026-10-15.log 2>&1
echo "$(date +%T) er/ip/oi run exited $?" >> results/spot_weld_adds/queue_er_ip_oi.log
