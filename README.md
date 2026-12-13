# NLP 拉力領航（研究用）

用中文自然語言當「領航員」指揮車手的 Godot 4 小遊戲。研究問題：自架的小模型（編碼器分類模型）
能把玩家的話聽懂到什麼程度，換算成遊戲表現是多少。非商業、研究用。

玩法：車手不看路，只照你講的「距離 + 動作」開（「100後右90」「靠左」「從右超車」）；
打字或按住 V 說話時進入子彈時間，看著預定路線決定怎麼講。你的話只由 Laya 模型解析（沒有規則解析器）；
語音用 Qwen3-ASR-0.6B 轉成文字。

![打字時的子彈時間畫面](data/rally10.png)

| 資料夾 | 內容 |
|---|---|
| [`game/`](game/README.md) | 遊戲本體（Godot 4.7，GL Compatibility）：玩法、指令、按鍵、車手、基準測試 |
| [`nlu/`](nlu/README.md) | Laya 解析器、[逐句標註資料](nlu/hand/README.md)、微調、模型服務、評測結果與[計畫](nlu/PLAN.md) |
| `data/` | 截圖；遊玩紀錄與產生的資料（不進 git） |
| `shell.nix` | NixOS 開發環境（Python、uv、CUDA 驅動路徑、Colab CLI） |

```bash
godot --path .                  # 玩（遊戲會自己啟動 NLU 服務，載入約 20 秒；模型要先照 nlu/README.md 微調好）
```

遊戲預設使用 **Laya v9.2**：全部用逐句手寫的 3,126 句訓練（不用產生器），從原始 Laya 微調 6 輪。
真人語句 95.8%、日常調整（彎加大、更早入彎、煞車後往左轉、轉很多）100%，15 組評測合計 86.0%（v9.1 83.4%）。
[各組結果及限制](nlu/README.md#v92-補寫資料訓練-6-輪)。

## 隨身碟（離線）版

隨身碟上的 `nlp-rally/` 是這個 repo（含 `.git`）加上兩個不進 git 的模型，不用上網：

| 路徑 | 內容 |
|---|---|
| `nlu/ckpt_v92/` | 微調好的 Laya v9.2（約 650 MB，含編碼器和 tokenizer，不需要下載原始 Laya） |
| `models/Qwen3-ASR-0.6B-hf/` | 語音辨識模型（約 1.5 GB）；`nlu/asr.py` 看到它就不從網路下載 |

另一台電腦需要：Godot 4.7、Python 3.13 和套件（`uv pip install "laya[serve]==0.6.0" soundfile soxr opencc`；
NixOS 直接 `nix-shell`）。隨身碟是 exFAT，建議先整個資料夾複製到電腦上再跑（`.venv` 不在隨身碟上，第一次會重建）。
沒有 NVIDIA 顯示卡也能跑（CPU，較慢）。

## 分機執行

遊戲可以直接連兩台主機。打字只送到 Laya，按住 V 說話時，遊戲會先把錄音送到 Qwen，再把辨識出的文字送到 Laya。
遊戲機只需要 Godot 4.7 和專案。[準備伺服器的套件與模型](nlu/README.md#分機部署)後，在各台的專案根目錄執行下列指令，把範例 IP 換成各自主機的區網 IP。

```bash
# 主機 A（Laya）
python nlu/server.py --no-asr --host 192.168.1.10 --port 8765

# 主機 B（Qwen）
python nlu/server.py --asr-only --host 192.168.1.11 --port 8766

# 遊戲機（第一次取得專案時先匯入一次，已用編輯器開過可略過）
godot --headless --path . --import
godot --path . -- --nlu_url http://192.168.1.10:8765 --asr_url http://192.168.1.11:8766
```

兩個模型也能放同一台遠端主機。主機 A 執行 `python nlu/server.py --host 192.168.1.10`，遊戲機只傳 `--nlu_url http://192.168.1.10:8765`。
服務使用明文 HTTP，沒有登入驗證。請只在可信任的區網或 VPN 內使用，防火牆只允許遊戲機連入。
