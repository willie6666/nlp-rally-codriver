# NLU：用 Laya（編碼器分類模型）把玩家的話轉成指令

遊戲裡的另一個解析器（F6 切換）。規則解析器（`game/note_parser.gd`）是基準線，也是備援。
接下來要做什麼見 [PLAN.md](PLAN.md)。

模型：[Laya](https://huggingface.co/convaiinnovations/laya) 的 `multilingual` 版（mmBERT-base 編碼器，322M，Apache-2.0），
在本機 RTX 4070 上用合成資料微調。不產生文字，只對每一題的選項給機率。

![遊戲裡用 Laya 解析（右上角顯示延遲）](../data/laya_ingame.png)

## 流程

```
「一百後左九十接右四五」
  └ pre.py（規則，不判斷語意）：正規化、中文數字 → 阿拉伯數字（「四五」= 45、「一百五」= 150）、切子句
      「100後左90」數字 [100, 90]　「接右45」數字 [45]
  └ 每個子句問 Laya 一組選擇題（schema.py）；state = 這段、整句、車手剛問了什麼（左還是右？／什麼時候轉？／沒有）
      種類（轉彎／平移／超車／直線／煞車／減速／停車／出發／修正／補充／只有距離／回答車手／閒聊）
      方向（左／右／沒講）、形容彎多急的詞、平移多少、補充（收緊…）
      修正哪種（不是／反了／多一點／少一點／近一點／遠一點／打直／全部取消）與幅度（一點／很多）
      什麼時候（沒講／現在／前面／等一下）、新的指令還是改掉上一條（「改成右40」）
      每個數字各一題：距離／角度／平移公尺／其他
  └ schema.assemble()：組回 actions（和 NoteParser 同格式）
      沒數字的時機：現在 = 0、前面 = 50 m、等一下 = 100 m（有數字就用數字）
      轉彎或平移的方向信心 < 0.6 或沒講方向 → 路書的 dir = 0，車手回問「左還是右？」
      回答車手 → {"type": "answer", dir?, dist?}；「不是，改成左45」的「不是」併進取代
```

數字由規則讀，模型只決定「這個數字是距離還是角度」，所以數字本身不會讀錯。
其他語意（取代、打直、微調、時機、是不是在回答車手）都由模型判斷，規則只負責讀數字和切子句。
切子句也是規則：標點、空白、連接詞（然後／接／再來）、一段裡有兩個方向字（「右90左45」）。
`gen.py` 每次產生資料時都會檢查切句規則，切不對的比例約 0.1–0.3%。

## 結果

整句完全正確的比例（`python nlu/eval.py`）。規則 = `note_parser.gd`。

| 評測句 | 句數 | 規則 | Laya v1 | Laya v2 | Laya v3 |
|---|---|---|---|---|---|
| 人寫・v3 新功能（`testset_v3.tsv`，產生 v3 資料前寫的） | 43 | 79.1% | – | – | **100%** |
| 人寫（`testset.tsv`） | 105 | 91.4% | – | 98.1% | **98.1%** |
| 人寫・困難（`testset_hard.tsv`，用詞避開 v1 的模板） | 40 | 52.5% | 67.5% | 87.5%* | 82.5% |
| 人寫・困難 2（`testset_hard2.tsv`，看到 v2 結果前寫的） | 30 | 60.0% | 66.7% | 90.0%** | 83.3% |
| 合成（`dev_v3_utt.jsonl`，和訓練同一個產生器） | 400 | 65.0% | – | – | 99.8% |

`testset.tsv` 加了 15 句 v3 的新說法（90 → 105 句），困難 1／2 有 3 句的標準答案改成「沒講方向 → 回問」，
所以規則和 v2 都是用新的標準答案重算（v2 那欄是 v2 加上當時的規則捷徑）。v1 那欄是舊標準答案的數字，只供參考。
\* v2 的資料是看了困難句 1 的錯誤之後補的（換了說法，但類型一樣），所以這格偏樂觀。
\*\* v2 剛訓練完是 83.3%，看了錯誤、改了兩條切句／組裝規則後變 90.0%。

**v3**：「多一點／遠一點／前面／等一下／打直／不要轉了／改成…／回答車手的問題」全部由 Laya 判斷，
`pre.py` 只剩切句和讀數字，沒有任何關鍵字捷徑；車手剛問的問題（`asked`）放進模型的 state 一起看。
9000 句（約 12.6 萬題）、2 輪，從 v2 繼續訓練（4070 約 90 分鐘）。

- 新功能（`testset_v3.tsv` 43 句，訓練前寫好、沒拿來調資料）：Laya 全對，規則 79.1%。
- 困難 1／2 從 v2 的 87.5%／90.0% 掉到 82.5%／83.3%。主要是三類錯誤：
  - 沒講方向的轉彎被學得太寬（「這彎好恐怖」「往哪轉都行」→ 回問左右）
  - 「轉太少了啦」「太早轉了」被當成少轉一點（「少」字被 v3 的「少一點」帶偏）
  - 「往左閃」「向右」在轉彎和平移之間搖擺
  v2 那兩格本來就偏樂觀（\*、\*\*），但退步是真的。
- **延遲**：GPU（4070）中位數約 45 ms、最慢約 200 ms（多子句）；遊戲裡加上 HTTP 來回約 100 ms。CPU 約 1.5 秒。
- v1：6000 句（約 6.8 萬題）、3 輪；v2：8000 句（約 9 萬題）、2 輪，加了沒講方向的轉彎／平移（→ 回問）、
  抱怨式修正（「轉過頭了」= 少轉一點、「轉得太早」= 晚一點）、句尾的距離（「右90 一百」）、更多動詞與閒聊。

## 檔案

| 檔案 | 用途 |
|---|---|
| `pre.py` | 正規化、讀數字、切子句 |
| `schema.py` | 題目與選項、組回 actions、比較用的 `canon()` |
| `dsl.py` | 短指令文字（`turn L 90 @100; turn R 45 +0`）↔ actions，寫標準答案用 |
| `gen.py` | 合成訓練資料：先決定答案再寫成各種說法；切句對不上的丟掉（比例會印出來） |
| `nlu.py` | `LayaNLU.parse(text, asked=None)` |
| `server.py` | 本機 HTTP 服務，遊戲呼叫它（`POST /parse {"text": ..., "asked": null／"dir"／"dist"}`） |
| `eval.py` | 規則 vs Laya 的整句正確率（規則那邊用 Godot headless 批次解析） |
| `testset*.tsv` | 人寫的評測句（不拿來訓練）；第三欄 = 車手剛問了什麼 |
| `PLAN.md` | 已決定的事、接下來要做的 |

## 跑法

```bash
nix-shell                       # 第一次會建 .venv
uv pip install "laya[serve]==0.6.0"

# 產生資料、微調（4070 上約 90 分鐘）；v3 從 v2 繼續訓練，從頭訓練就把 --base 換成 $BASE
python nlu/gen.py --n 9000 --seed 11 --out data/nlu/train_v3.jsonl
python nlu/gen.py --n 400 --seed 12 --out data/nlu/dev_v3.jsonl --utterances data/nlu/dev_v3_utt.jsonl
BASE=$(ls -d ~/.cache/huggingface/hub/models--convaiinnovations--laya/snapshots/*/multilingual)
laya-train --data data/nlu/train_v3.jsonl --eval data/nlu/dev_v3.jsonl --base nlu/ckpt_v2 \
           --out nlu/ckpt_v3 --epochs 2 --micro-batch 32 --grad-accum 2

# 評測
python nlu/eval.py                                    # testset.tsv
python nlu/eval.py --tsv nlu/testset_v3.tsv --show
python nlu/eval.py --synthetic data/nlu/dev_v3_utt.jsonl --show

# 遊戲按 F6 會自己啟動服務（帶 --parent-pid，遊戲結束就結束）；想讓它一直開著就手動開：
python nlu/server.py
```

基底模型第一次用時會從 Hugging Face 下載到 `~/.cache/huggingface`（`laya.load` 時也會）。
`nlu/ckpt_*/`（每個約 1.3 GB）和 `data/nlu/` 不進 git，照上面的指令可以重新產生。

遊戲裡送出後子彈時間會維持到模型回覆（最多 1.5 秒），服務沒開或逾時就改用規則解析器，右上角會顯示原因。
遊玩紀錄（`data/rally_*.jsonl`）每句存兩種解析器的結果、各題答案與信心、延遲，之後拿來補訓練資料。
