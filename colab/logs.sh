%%bash
cat /content/models/server-8080.log; echo ====; cat /content/models/server-8081.log; echo ====; curl -s localhost:8081/health; nvidia-smi --query-gpu=memory.used --format=csv
