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
  └ 每個子句問 Laya 一組選擇題（schema.py）
      種類（轉彎／平移／超車／直線／煞車／減速／停車／出發／修正／補充／只有距離／閒聊）
      方向（左／右／沒講）、形容彎多急的詞、平移多少、補充（收緊…）、修正哪種、有沒有叫馬上做
      每個數字各一題：距離／角度／平移公尺／其他
  └ schema.assemble()：組回 actions（和 NoteParser 同格式）
      轉彎或平移的方向信心 < 0.6 或沒講方向 → 路書的 dir = 0，車手回問「左還是右？」
      （沒講角度、距離也一樣由車手回問；玩家的簡短回答由遊戲端規則補上，不經過模型）
```

數字由規則讀，模型只決定「這個數字是距離還是角度」，所以數字本身不會讀錯。
「改成／換成…」（取代上一條）、「不要轉了／改直走」（全部取消）、「打直」、整句只有「多一點／少一點／遠一點／近一點」的微調，
以及沒講數字的距離（「前面」= 50 m、「等一下」= 100 m）目前也由規則判斷（`pre.edit_intent()`、`pre.nudge()`、`pre.vague_dist()`），
下次重訓時再加進合成資料。
切子句也是規則：標點、空白、連接詞（然後／接／再來）、一段裡有兩個方向字（「右90左45」）。
`gen.py` 每次產生資料時都會檢查切句規則，切不對的比例約 0.1–0.3%。

## 結果

整句完全正確的比例（`python nlu/eval.py`）。規則 = `note_parser.gd`。

| 評測句 | 句數 | 規則 | Laya v1 | Laya v2 |
|---|---|---|---|---|
| 人寫（`testset.tsv`） | 90 | 90.0% | 96.7% | **97.8%** |
| 人寫・困難（`testset_hard.tsv`，用詞避開 v1 的模板） | 40 | 47.5% | 67.5% | 87.5%* |
| 人寫・困難 2（`testset_hard2.tsv`，看到 v2 結果前寫的） | 30 | 53.3% | 66.7% | **83.3%** → 90.0%** |
| 合成（`dev_v2_utt.jsonl`，和訓練同一個產生器） | 400 | 60.5% | 90.2% | 99.5% |

\* v2 的資料是看了困難句 1 的錯誤之後補的（換了說法，但類型一樣），所以這格偏樂觀。
\** 83.3% 是 v2 剛訓練完的結果；之後看了錯誤，改了兩條切句／組裝規則（「再接」、「再五十左轉」），變成 90.0%。
最乾淨的泛化數字是困難 2 的 83.3%。

- **延遲**：GPU（4070）中位數約 30 ms、最慢約 150 ms（多子句）；遊戲裡加上 HTTP 來回約 100 ms。CPU 約 1.5 秒。
- v1：6000 句（約 6.8 萬題）、3 輪；v2：8000 句（約 9 萬題）、2 輪，加了沒講方向的轉彎／平移（→ 回問）、
  抱怨式修正（「轉過頭了」= 少轉一點、「轉得太早」= 晚一點）、句尾的距離（「右90 一百」）、更多動詞與閒聊。
- 還會錯的：「向右」（轉彎還是平移，標準答案本身有爭議）、「起步」、「慢慢來」、閒聊被當成回問。

## 檔案

| 檔案 | 用途 |
|---|---|
| `pre.py` | 正規化、讀數字、切子句 |
| `schema.py` | 題目與選項、組回 actions、比較用的 `canon()` |
| `dsl.py` | 短指令文字（`turn L 90 @100; turn R 45 +0`）↔ actions，寫標準答案用 |
| `gen.py` | 合成訓練資料：先決定答案再寫成各種說法；切句對不上的丟掉（比例會印出來） |
| `nlu.py` | `LayaNLU.parse(text)` |
| `server.py` | 本機 HTTP 服務，遊戲呼叫它（`POST /parse {"text": ...}`） |
| `eval.py` | 規則 vs Laya 的整句正確率（規則那邊用 Godot headless 批次解析） |
| `testset*.tsv` | 人寫的評測句（不拿來訓練） |
| `PLAN.md` | 已決定的事、接下來要做的 |

## 跑法

```bash
nix-shell                       # 第一次會建 .venv
uv pip install "laya[serve]==0.6.0"

# 產生資料、微調（4070 上約 70 分鐘）
python nlu/gen.py --n 8000 --seed 1 --out data/nlu/train_v2.jsonl
python nlu/gen.py --n 400 --seed 2 --out data/nlu/dev_v2.jsonl --utterances data/nlu/dev_v2_utt.jsonl
BASE=$(ls -d ~/.cache/huggingface/hub/models--convaiinnovations--laya/snapshots/*/multilingual)
laya-train --data data/nlu/train_v2.jsonl --eval data/nlu/dev_v2.jsonl --base $BASE \
           --out nlu/ckpt_v2 --epochs 2 --micro-batch 32 --grad-accum 2

# 評測
python nlu/eval.py                                    # testset.tsv
python nlu/eval.py --tsv nlu/testset_hard2.tsv
python nlu/eval.py --synthetic data/nlu/dev_v2_utt.jsonl --show

# 遊戲按 F6 會自己啟動服務（帶 --parent-pid，遊戲結束就結束）；想讓它一直開著就手動開：
python nlu/server.py
```

基底模型第一次用時會從 Hugging Face 下載到 `~/.cache/huggingface`（`laya.load` 時也會）。
`nlu/ckpt_*/`（每個約 1.3 GB）和 `data/nlu/` 不進 git，照上面的指令可以重新產生。

遊戲裡送出後子彈時間會維持到模型回覆（最多 1.5 秒），服務沒開或逾時就改用規則解析器，右上角會顯示原因。
遊玩紀錄（`data/rally_*.jsonl`）每句存兩種解析器的結果、各題答案與信心、延遲，之後拿來補訓練資料。
