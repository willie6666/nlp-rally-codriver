# 評測筆記

## 2026-12-12　第一次煙霧測試（Colab T4）

**環境**：Colab T4 16GB、llama.cpp b13171（官方預編 CUDA 12.8 版）、兩個模型都是 Q8_0。
- APUS-Reflex-4B（`apus-ailab/APUS-Reflex-4B-GGUF`，Apache-2.0，System One 微調）→ port 8090
- Qwen3.5-4B 原版（`ggml-org/Qwen3.5-4B-GGUF`）→ port 8081

**測試集**：`smoke_cases.json` 12 句中文駕駛指令 × `actions.json` 12 個動作（Choice）。
樣本太少，以下只能看趨勢，不能下結論。

### 指令語言（車況與教練的話一律中文）

| 模型 | 中文指令 | 英文指令 |
|---|---|---|
| APUS 4B | 10/12 | 11/12 |
| Qwen3.5 4B | 10/12 | 11/12 |

- APUS 對正確答案的信心明顯較高（平均 p≈0.97，Qwen≈0.86），Qwen 常在 brake_hard / slow_down 之間五五波。
- 「等一下下個路口要左轉喔」兩個模型都答錯，但標準答案本身有爭議（減速也合理）→ 正式評測集要允許多個可接受答案，或改成評分。

### Prompt 順序與快取（英文指令）

| 模型/模式 | 正確 | 延遲中位數 | 實際處理 token |
|---|---|---|---|
| APUS / state_first（訓練格式） | 11/12 | 268 ms | 366 |
| APUS / state_last | 9/12 | 283 ms | 366 |
| APUS / state_last + prime | 9/12 | **150 ms** | 90 |
| Qwen / state_first | 11/12 | 268 ms | 366 |
| Qwen / state_last | 11/12 | 263 ms | 366 |
| Qwen / state_last + prime | 11/12 | **164 ms** | 90 |

- **延遲幾乎全花在 prompt 處理**，輸出只有 1 個 token。
- Qwen3.5 是混合（遞迴）架構，llama.cpp 不能把快取回捲到任意位置，只能從 context checkpoint 恢復；
  checkpoint 只建在 prompt 結尾前 4 與 4+n_ubatch 個 token。所以單純把固定內容放前面**沒用**，
  必須先送一次固定前綴（`sysone.prime()`）並固定 `id_slot`，才能只算車況那段。
- APUS 換成非訓練順序後準確度下降；原版 Qwen 不受影響 → 若要用 prime 加速，APUS 可能要用新順序再微調。

### 操作上的坑
- Colab 的 8080 埠被佔用，llama-server 改用 8090。
- `colab exec` 預設 30 秒沒輸出就逾時，長時間指令要加 `--timeout`。
- `colab upload` 不會自動建資料夾。
- 沙盒內 `colab ssh` 不能用（Nix store 擁有者顯示為 nobody），改用 `colab exec` + `%%bash`。
- 本次用量約 0.2 運算單元。

## 重現

```bash
nix-shell
colab new -s eval --gpu T4
colab exec -s eval --timeout 600 < colab/install_llamacpp.sh
colab exec -s eval --timeout 600 < colab/serve.sh
colab/run_eval.sh smoke.py
colab/run_eval.sh order_test.py   # 先重跑 serve.sh 清空快取
colab stop -s eval
```

---

# 2026-12-12 正式評測（300 題，T4）

完整報告：`results/REPORT.md`；逐題結果：`results/*.jsonl`。

| 模型 | 動作 zh | 動作 en | 急迫 exact | 延遲中位數 |
|---|---|---|---|---|
| qwen4b (Q8) | 70.0 | 74.7 | 72.7 | 280 ms |
| apus4b (Q8) | 82.0 | 84.7 | 56.7 | 290 ms |
| qwen9b (Q8) | 80.3 | 81.0 | 69.0 | 460 ms |
| apus9b (Q8) | 83.0 | 84.7 | 62.0 | 470 ms |
| openjev27b (Q4_K_M, 部分層在 CPU) | **94.7** | **94.7** | 55.3 | 2.6 s |
| apus35b (Q4_K_M) | 90.0*（259 題） | – | – | 22 s |

- APUS 微調對 4B 幫助大（+12 分），到 9B 只剩 +3。
- 27B 在責備反諷、台語、隱含類別明顯勝出；4B/9B 主要錯在 sc（責備反諷）、tw（台語）、em（緊急）。
- 急迫程度題：APUS/OpenJev 反而比原版 Qwen 差、而且過度自信（ECE 0.2–0.3）——它們很少答 low（標準答案 low 有 174 題，APUS-4B 只答 68 次，OpenJev 72 次），把平常的話也判成 mid/high。
- 35B-A3B：T4 機器只有 12GB RAM，21GB 權重大部分得從硬碟 mmap，22 秒/題，不可行。要 ≥32GB RAM（本機 31GB 勉強）或 L4/A100。
- L4、A100 在 `colab new` 一直卡在分配，T4 可以。
- 所有模型都錯的 9 題中，有幾題可能是標註本身有爭議（em24、em25、as01），需人工複查。
- 用量：約 5.2 運算單元（20.82 → 15.60）。

## 重現（正式評測）

```bash
nix-shell
colab new -s bench --gpu T4
colab exec -s bench --timeout 600 < colab/install_llamacpp.sh
colab/bench.sh bench            # 背景依 colab/models.tsv 下載、逐一評測
# 進度：printf '%%bash\ntail /content/bench.log\n' | colab exec -s bench
colab/fetch_results.sh bench
python3 eval/analyze.py eval/results > eval/results/REPORT.md
colab stop -s bench
```
