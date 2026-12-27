#!/bin/bash
mkdir -p ~/.agent/queue ~/.agent/results ~/.agent/logs
nohup python3 ~/.agent/termux_agent_service.py > ~/.agent/logs/service_stdout.log 2>&1 &
echo "Termux agent service started in background."
echo "Logs: ~/.agent/logs"
echo "Queue: ~/.agent/queue"
