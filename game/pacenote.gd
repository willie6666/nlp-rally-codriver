class_name PaceNote
extends RefCounted
## 一條路書。用角度報彎：「右90」= 往右轉 90 度；「左45」；「右迴轉」= 180 度。
## 車手照字面執行：轉你說的方向、你說的角度（容許 −25%～+30%），並用那個角度的標準速度過彎。
## dir：1 = 左、-1 = 右（與 Track 相同）。

## 標準角度。賽道上每個彎都歸到最接近的一類（研究用的正確答案）。
const ANGLES := [30, 45, 60, 90, 135, 180]
## 每一類彎在這個遊戲裡最急的半徑（賽道產生時保證）。車手照這個算過彎速度。
const R_MIN := {30: 35.0, 45: 25.0, 60: 18.0, 90: 14.0, 135: 11.0, 180: 10.0}
const ANGLE_LO := 0.75  ## 至少要轉到報的角度的 75%
const ANGLE_HI := 1.3  ## 最多轉到報的角度的 130%（切彎時車頭會多轉一點）
const MODS := {
	"tightens": "收緊", "opens": "放寬", "dont_cut": "別切", "caution": "小心", "into": "接",
}

var kind := "corner"  ## corner 或 straight
var dir := 0
var angle := 90  ## 報的角度（度）
var angle_given := true  ## 玩家有沒有講角度（沒講就當 90）
var mods: Array[String] = []
var dist := -1.0  ## 說「一百後」時的距離；-1 表示沒講
var odo_at_call := 0.0  ## 下這條路書時車子的里程
var corner := -1  ## 綁定到的彎道 id（車手決定）
var active_at := 0.0  ## 車手聽懂、開始照做的時間
var text := ""  ## 原話（或標準路書的說法）


func turn_lo() -> float:
	return angle * ANGLE_LO


func turn_hi() -> float:
	return angle * ANGLE_HI


func has_mod(m: String) -> bool:
	return m in mods


## 兩類角度之間的模糊地帶：實際角度離分界不到 4% 的彎，賽道產生時排除（正確答案才明確）。
static func near_class_boundary(a: float) -> bool:
	for i in ANGLES.size() - 1:
		var b := sqrt(float(ANGLES[i]) * ANGLES[i + 1])  # 比例上的中點
		if absf(absf(a) - b) / b < 0.04:
			return true
	return false


## 最接近的標準角度（用比例比較：45 和 60 比 135 和 180 更接近）。
static func angle_class(a: float) -> int:
	var best: int = ANGLES[0]
	for c in ANGLES:
		if absf(log(absf(a) / c)) < absf(log(absf(a) / best)):
			best = c
	return best


## 這個角度的彎最急的半徑（任意角度取最接近的標準角度）。
func r_min() -> float:
	return R_MIN[angle_class(angle)]


## 標準角度的下一級（step = +1 更大、-1 更小）。
static func step_angle(a: int, step: int) -> int:
	var i: int = ANGLES.find(angle_class(a))
	return ANGLES[clampi(i + step, 0, ANGLES.size() - 1)]


## 賽道彎道 → 標準路書（研究用的正確答案）。
static func from_corner(c: Dictionary) -> PaceNote:
	var p := PaceNote.new()
	p.dir = c["dir"]
	p.angle = angle_class(absi(c["angle_deg"]))
	p.text = p.describe()
	return p


static func angle_text(a: int) -> String:
	return "迴轉" if a >= 180 else str(a)


func describe(with_dist := true) -> String:
	var s: String
	if kind == "straight":
		s = "直線"
	else:
		s = ("左" if dir > 0 else "右") + angle_text(angle)
		if not angle_given:
			s += "?"
	for m in mods:
		s += " " + MODS[m]
	if dist >= 0.0 and with_dist:
		s = "%d 後 %s" % [roundi(dist), s] if kind == "corner" else "%s %d" % [s, roundi(dist)]
	return s


func to_dict() -> Dictionary:
	return {
		"kind": kind, "dir": dir, "angle": angle, "angle_given": angle_given,
		"mods": mods.duplicate(), "dist": dist,
	}
