# NLP 拉力領航（研究用）

用中文自然語言當「領航員」指揮車手的 Godot 4 小遊戲。研究目的：之後用自架的語言模型取代規則解析器，
把玩家的話轉成駕駛計畫。非商業、研究用。

玩法：車手不看路，只照你講的「距離 + 動作」開（「100後右90」「靠左」「從右超車」）；
打字時進入子彈時間，看著預定路線決定怎麼講。

![打字時的子彈時間畫面](data/rally10.png)

- `game/`：遊戲本體（Godot 4，GL Compatibility）。玩法、指令、基準測試見 [game/README.md](game/README.md)
- `nlu/`：Laya 編碼器分類模型解析玩家的話（前處理、合成資料、微調、本機服務、評測），見 [nlu/README.md](nlu/README.md)
- `eval/`：早期直接操控版的模型評測
- `finetune/`：接上語言模型的計畫（[PLAN.md](finetune/PLAN.md)）
- `colab/`：在 Colab 上跑模型伺服器／評測的腳本
- `shell.nix`：NixOS 開發環境

```bash
nix-shell
godot --path . res://game/rally.tscn
```
