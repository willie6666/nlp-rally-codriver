"""兩個從同一個原始 Laya 微調出來的版本，參數取平均（不用再訓練）。用法：python nlu/soup.py A B OUT [t=0.5]"""
import pathlib, shutil, sys
import torch
from safetensors.torch import load_file, save_file
a, b, out = map(pathlib.Path, sys.argv[1:4])
t = float(sys.argv[4]) if len(sys.argv) > 4 else 0.5
shutil.copytree(a, out, ignore=shutil.ignore_patterns("model.safetensors", "train_report.json", "checkpoint_latest"), dirs_exist_ok=True)
w, v = load_file(a / "model.safetensors"), load_file(b / "model.safetensors")
assert w.keys() == v.keys()
for k, x in w.items():
    if x.is_floating_point():
        w[k] = torch.lerp(x.float(), v[k].float(), t).to(x.dtype)
save_file(w, out / "model.safetensors")
print("→", out)
