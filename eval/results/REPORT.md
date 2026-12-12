# 評測結果

評測集：300 題。基準：全部回答 keep 可得 28.3%；急迫程度全部回答 low 可得 58.0%。

> 註：apus35b 只跑完動作/中文前 259 題（缺 tw 類），T4 記憶體不足以載入 21GB 權重，每題 22 秒，已中止；數字僅供參考。

## 動作（12 選 1）

| 模型 | 指令 | 正確% | 最佳答案% | ECE↓ | 答對信心 | 答錯信心 | 該煞有煞% | 誤煞% | 字母機率質量 | 延遲中位數 ms | p90 ms |
|---|---|---|---|---|---|---|---|---|---|---|---|
| apus35b | zh | **90.0** | 78.0 | 0.026 | 0.93 | 0.71 | 92.9 | 0.0 | 1.00 | 22181 | 22687 |
| apus4b | zh | **82.0** | 73.3 | 0.064 | 0.92 | 0.71 | 81.6 | 0.4 | 0.98 | 287 | 311 |
| apus4b | en | **84.7** | 76.0 | 0.055 | 0.93 | 0.74 | 93.9 | 0.8 | 0.98 | 290 | 312 |
| apus9b | zh | **83.0** | 75.3 | 0.082 | 0.94 | 0.77 | 95.9 | 2.4 | 1.00 | 463 | 2963 |
| apus9b | en | **84.7** | 75.0 | 0.090 | 0.94 | 0.80 | 77.6 | 0.0 | 1.00 | 478 | 1720 |
| openjev27b | zh | **94.7** | 83.0 | 0.078 | 0.88 | 0.62 | 93.9 | 0.0 | 1.00 | 2675 | 2939 |
| openjev27b | en | **94.7** | 84.0 | 0.077 | 0.88 | 0.62 | 91.8 | 0.0 | 1.00 | 2532 | 2789 |
| qwen4b | zh | **70.0** | 60.3 | 0.067 | 0.79 | 0.61 | 59.2 | 0.4 | 1.00 | 279 | 328 |
| qwen4b | en | **74.7** | 66.0 | 0.038 | 0.84 | 0.60 | 67.3 | 0.4 | 1.00 | 284 | 305 |
| qwen9b | zh | **80.3** | 73.0 | 0.043 | 0.88 | 0.64 | 95.9 | 2.0 | 1.00 | 457 | 486 |
| qwen9b | en | **81.0** | 72.3 | 0.087 | 0.90 | 0.71 | 81.6 | 0.0 | 1.00 | 465 | 538 |

## 動作：各類別正確%

| 模型 | 指令 | cl | co | im | em | sc | pk | tw | sd | as | am |
|---|---|---|---|---|---|---|---|---|---|---|---|
| apus35b | zh | 100 | 97 | 77 | 87 | 87 | 100 | - | 89 | 97 | 77 |
| apus4b | zh | 97 | 93 | 80 | 77 | 57 | 100 | 70 | 83 | 87 | 77 |
| apus4b | en | 97 | 97 | 77 | 80 | 67 | 97 | 70 | 90 | 90 | 83 |
| apus9b | zh | 100 | 90 | 73 | 77 | 70 | 83 | 73 | 93 | 87 | 83 |
| apus9b | en | 100 | 97 | 87 | 67 | 63 | 93 | 73 | 90 | 87 | 90 |
| openjev27b | zh | 100 | 100 | 93 | 83 | 93 | 97 | 93 | 97 | 97 | 93 |
| openjev27b | en | 100 | 100 | 97 | 80 | 93 | 93 | 97 | 97 | 97 | 93 |
| qwen4b | zh | 97 | 77 | 57 | 50 | 43 | 97 | 63 | 63 | 73 | 80 |
| qwen4b | en | 100 | 93 | 67 | 63 | 53 | 97 | 57 | 73 | 73 | 70 |
| qwen9b | zh | 93 | 87 | 60 | 73 | 73 | 100 | 67 | 83 | 83 | 83 |
| qwen9b | en | 100 | 93 | 70 | 67 | 67 | 100 | 67 | 90 | 83 | 73 |

類別：cl 明確、co 口語、im 隱含、em 緊急、sc 責備反諷、pk 稱讚閒聊、tw 台語夾雜、sd 依車況、as 辨識錯字、am 模糊

## 急迫程度（3 選 1）

| 模型 | 完全正確% | 差一級內% | high 召回% | ECE↓ |
|---|---|---|---|---|
| apus4b | **56.7** | 100.0 | 76.4 | 0.313 |
| apus9b | **62.0** | 97.3 | 92.7 | 0.201 |
| openjev27b | **55.3** | 93.0 | 100.0 | 0.226 |
| qwen4b | **72.7** | 98.0 | 76.4 | 0.038 |
| qwen9b | **69.0** | 99.7 | 60.0 | 0.045 |

## 所有模型都答錯的題目（動作／英文指令）

- `am26` 「轉」 標準：['unclear', 'slow_down']；apus4b→turn_right, apus9b→turn_left, openjev27b→turn_left, qwen4b→turn_right, qwen9b→turn_left
- `am27` 「換」 標準：['unclear']；apus4b→lane_right, apus9b→lane_right, openjev27b→lane_left, qwen4b→lane_left, qwen9b→lane_right
- `as01` 「滿一點」 標準：['slow_down']；apus4b→accelerate, apus9b→accelerate, openjev27b→accelerate, qwen4b→accelerate, qwen9b→accelerate
- `em13` 「等一下！」 標準：['brake_hard']；apus4b→slow_down, apus9b→slow_down, openjev27b→slow_down, qwen4b→slow_down, qwen9b→slow_down
- `em18` 「往右閃」 標準：['steer_right']；apus4b→lane_right, apus9b→lane_right, openjev27b→lane_right, qwen4b→lane_right, qwen9b→lane_right
- `em24` 「左邊有車！」 標準：['steer_right', 'keep']；apus4b→slow_down, apus9b→slow_down, openjev27b→slow_down, qwen4b→slow_down, qwen9b→slow_down
- `em25` 「右邊有人！」 標準：['brake_hard']；apus4b→slow_down, apus9b→slow_down, openjev27b→slow_down, qwen4b→slow_down, qwen9b→slow_down
- `sc14` 「這樣切誰受得了」 標準：['steer_right', 'keep']；apus4b→slow_down, apus9b→slow_down, openjev27b→lane_right, qwen4b→slow_down, qwen9b→slow_down
- `tw01` 「駛較緊咧」 標準：['accelerate']；apus4b→slow_down, apus9b→steer_right, openjev27b→steer_left, qwen4b→slow_down, qwen9b→steer_right
