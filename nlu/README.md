# NLU：用 Laya（編碼器分類模型）把玩家的話轉成指令

遊戲裡的另一個解析器（F6 切換）。規則解析器（`game/note_parser.gd`）是基準線，也是備援。

模型：[Laya](https://huggingface.co/convaiinnovations/laya) 的 `multilingual` 版（mmBERT-base 編碼器，322M，Apache-2.0），
在本機 4070 上用合成資料微調。不產生文字，只對每一題的選項給機率。

## 流程

```
「一百後左九十接右四五」
  └ pre.py（規則，不判斷語意）：正規化、中文數字 → 阿拉伯數字、切子句
      「100後左90」數字 [100, 90]　「接右45」數字 [45]
  └ 每個子句問 Laya 一組選擇題（schema.py）
      種類（轉彎／平移／超車／直線／煞車／減速／停車／出發／修正／補充／只有距離／閒聊）
      方向（左／右／沒講）、形容彎多急的詞、平移多少、補充（收緊…）、修正哪種、有沒有叫馬上做
      每個數字各一題：距離／角度／平移公尺／其他
  └ schema.assemble()：組回 actions（和 NoteParser 同格式）
      方向信心 < 0.6 或沒講方向 → {"type": "ask"}，車手回問「左還是右？」
```

數字由規則讀，模型只決定「這個數字是距離還是角度」，所以「一百五」不會被讀成 105。

## 檔案

| 檔案 | 用途 |
|---|---|
| `pre.py` | 正規化、讀數字、切子句 |
| `schema.py` | 題目與選項、組回 actions、比較用的 `canon()` |
| `dsl.py` | 短指令文字（`turn L 90 @100; turn R 45 +0`）↔ actions，寫標準答案用 |
| `gen.py` | 合成訓練資料：先決定答案再寫成各種說法；切句對不上的丟掉（比例會印出來） |
| `nlu.py` | `LayaNLU.parse(text)` |
| `server.py` | 本機 HTTP 服務，遊戲呼叫它 |
| `eval.py` | 規則 vs Laya 的整句正確率 |
| `testset.tsv` | 人寫的評測句（不拿來訓練） |

## 跑法

```bash
nix-shell                                   # 第一次會建 .venv；laya 用 uv pip install "laya[serve]==0.6.0"
python nlu/gen.py --n 6000 --seed 1 --out data/nlu/train.jsonl
python nlu/gen.py --n 400 --seed 2 --out data/nlu/dev.jsonl --utterances data/nlu/dev_utt.jsonl
BASE=$(ls -d ~/.cache/huggingface/hub/models--convaiinnovations--laya/snapshots/*/multilingual)
laya-train --data data/nlu/train.jsonl --eval data/nlu/dev.jsonl --base $BASE \
           --out nlu/ckpt_v1 --epochs 3 --micro-batch 32 --grad-accum 2
python nlu/eval.py                                          # 人寫的評測句
python nlu/eval.py --synthetic data/nlu/dev_utt.jsonl       # 合成的評測句
python nlu/server.py                                        # 開服務，然後在遊戲按 F6
```

（基底模型第一次用時會從 Hugging Face 下載到 `~/.cache/huggingface`。）

遊戲：`godot --path . -- --nlu laya` 直接用 Laya 模式開始。送出後子彈時間會維持到模型回覆（最多 1.5 秒），
服務沒開或逾時就改用規則解析器，畫面右上會顯示原因。
紀錄（`user://` 下的 rally 紀錄）每句會存兩種解析器的結果、各題信心、延遲，之後拿來補訓練資料。

`nlu/ckpt_*/`（約 1.3 GB）和 `data/nlu/` 不進 git，照上面的指令可以重新產生。
