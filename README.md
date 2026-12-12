# NLP 拉力領航（研究用）

用中文自然語言當「領航員」指揮車手的 Godot 4 小遊戲。研究問題：自架的小模型（編碼器分類模型）
能把玩家的話聽懂到什麼程度，換算成遊戲表現是多少。非商業、研究用。

玩法：車手不看路，只照你講的「距離 + 動作」開（「100後右90」「靠左」「從右超車」）；
打字時進入子彈時間，看著預定路線決定怎麼講。你的話由規則解析器或 Laya 模型解析（F6 切換）。

![打字時的子彈時間畫面](data/rally10.png)

| 資料夾 | 內容 |
|---|---|
| [`game/`](game/README.md) | 遊戲本體（Godot 4.7，GL Compatibility）：玩法、指令、按鍵、車手、基準測試 |
| [`nlu/`](nlu/README.md) | Laya 解析器：前處理、題目設計、合成資料、微調、本機服務、評測結果；[計畫](nlu/PLAN.md) |
| `data/` | 截圖；遊玩紀錄與產生的資料（不進 git） |
| `shell.nix` | NixOS 開發環境（Python、uv、CUDA 驅動路徑、Colab CLI） |

```bash
godot --path .                                  # 玩（規則解析器）
nix-shell --run "python nlu/server.py"          # 另開一個終端機：Laya 服務（要先照 nlu/README.md 微調）
godot --path . -- --nlu laya                    # 用 Laya 解析
```

目前結果（整句完全正確）：人寫評測句規則 90.0%、Laya 97.8%；刻意用新說法寫的困難句規則 53.3%、Laya 83.3%；
Laya 在 4070 上約 30 ms 一句。詳見 [nlu/README.md](nlu/README.md#結果)。
