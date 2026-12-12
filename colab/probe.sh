%%bash
nvidia-smi --query-gpu=name,memory.total,driver_version --format=csv
nvcc --version | tail -2
python3 --version
echo "cpus: $(nproc)"
free -h | head -2
df -h /content | tail -1
cmake --version | head -1
python3 -c "import torch, transformers; print('torch', torch.__version__, 'cuda', torch.version.cuda, 'transformers', transformers.__version__)"
