class_name PaceNote
extends RefCounted
## 一條路書（駕駛指令）。車手完全照字面執行，不看路。
##   corner：「100後右90」= 再開 100 m，開始往右轉 90 度（轉彎半徑依角度，見 radius()）
##   lane  ：「靠左」「50後靠右2公尺」= 平移車線（預設 3 m），移過去就待在那邊；
##           temp（「暫時靠左」「先靠右再回來」）= 移過去開 Driver.TEMP_HOLD 公尺再自己回來
##   pass  ：「從左超車」= 往左平移 4 m 超過前車，超過後回來
## dir：1 = 左、-1 = 右（與 Track 相同）。
## dist：從講的當下車子的位置量；同一句話裡的第二條以後，從上一條做完的地方量（after_prev）。

## 標準角度。賽道上每個彎都歸到最接近的一類（研究用的正確答案）。
const ANGLES := [30, 45, 60, 90, 135, 180]
## 每一類彎在這個遊戲裡最急的半徑（賽道產生時保證）。車手照這個算過彎速度。
const R_MIN := {30: 35.0, 45: 25.0, 60: 18.0, 90: 14.0, 135: 11.0, 180: 10.0}
const ANGLE_LO := 0.75  ## 至少要轉到報的角度的 75%
const ANGLE_HI := 1.3  ## 最多轉到報的角度的 130%（切彎時車頭會多轉一點）
const MODS := {
	"tightens": "收緊", "opens": "放寬", "dont_cut": "別切", "caution": "小心", "into": "接",
	"gentle": "慢慢", "sharp": "快速",
}
## 怎麼轉（Laya 判斷）：慢慢／輕輕 → 弧線（平移距離）放大；快速／用力／重 → 縮小。角度不變。
const MANNER_SCALE := {"gentle": 1.6, "sharp": 0.6}
const LANE_DEFAULT := 3.0  ## 「靠左」沒講幾公尺
const LANE_SMALL := 3.0  ## 「靠左一點」「左左左」（跟 nlu/schema.py 的 LANE_AMOUNT["small"] 一樣）
const PASS_SHIFT := 4.0  ## 超車時平移的距離

var kind := "corner"  ## corner／lane／pass／straight
var amount := 0.0  ## lane：平移幾公尺
var temp := false  ## lane：暫時平移，開一段自己回來
var after_prev := false  ## dist 從同一句話的上一條做完的地方算
var replace := false  ## 「改成右40」：取代上一條（沒講距離就沿用上一條的開始點）
var target := 1  ## replace 時取代哪一條：車手清單裡第幾近講的（1 = 最近）
var dir := 0
var angle := 90  ## 報的角度（度）
var exact := false  ## 自動領航員看賽道算好的路書：車子照算好的線精確追（玩家的「現在…」是打方向盤，只管車頭方向）
var angle_given := true  ## 玩家有沒有講角度（沒講：車手一直轉到說「好」，最多 Driver.OPEN_MAX 度）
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


## 車手照這條路書轉彎時用的半徑：依角度在標準表上內插（角度越大越急），收緊 ×0.75、放寬 ×1.5。
func radius() -> float:
	var a := clampf(float(angle), ANGLES[0], ANGLES[-1])
	var r: float = R_MIN[ANGLES[-1]]
	for i in ANGLES.size() - 1:
		var a0: float = ANGLES[i]
		var a1: float = ANGLES[i + 1]
		if a <= a1:
			var t := log(a / a0) / log(a1 / a0)
			r = exp(lerpf(log(R_MIN[ANGLES[i]]), log(R_MIN[ANGLES[i + 1]]), t))
			break
	if has_mod("tightens"):
		r *= 0.75
	if has_mod("opens"):
		r *= 1.5
	return r * manner_scale()


func manner_scale() -> float:
	for m in MANNER_SCALE:
		if has_mod(m):
			return MANNER_SCALE[m]
	return 1.0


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
	var side := "左" if dir > 0 else ("右" if dir < 0 else "？")
	if kind == "straight":
		s = "直線"
	elif kind == "lane":
		s = ("暫時" if temp else "") + "靠%s %s m" % [side, String.num(snappedf(amount, 0.5))]
	elif kind == "pass":
		s = "從%s超車" % side
	else:
		if angle_given:
			s = ("左" if dir > 0 else ("右" if dir < 0 else "轉")) + angle_text(angle)
		else:
			s = ("左" if dir > 0 else ("右" if dir < 0 else "轉")) + "（一直轉，說「好」停）"  # 沒講多急：像打方向盤，先轉一點
	for m in mods:
		s += " " + MODS[m]
	if dist > 0.0 and with_dist:
		s = "%s%d 後 %s" % ["再 " if after_prev else "", roundi(dist), s]
	elif dist == 0.0 and with_dist and kind == "corner":
		s = ("接 " if after_prev else "馬上 ") + s
	if replace:
		s = ("改成 " if target == 1 else "倒數第 %d 條改成 " % target) + s
	return s


func to_dict() -> Dictionary:
	return {
		"kind": kind, "dir": dir, "angle": angle, "angle_given": angle_given,
		"mods": mods.duplicate(), "dist": dist, "amount": amount, "after_prev": after_prev,
		"replace": replace, "target": target, "temp": temp,
	}


## to_dict() 的反向（語言模型服務回傳的 JSON → PaceNote）。
static func from_dict(d: Dictionary) -> PaceNote:
	var p := PaceNote.new()
	p.kind = str(d.get("kind", "corner"))
	p.dir = int(d.get("dir", 0))
	p.angle = int(d.get("angle", 90))
	p.angle_given = bool(d.get("angle_given", true))
	for m in d.get("mods", []):
		p.mods.append(str(m))
	p.dist = float(d.get("dist", -1.0))
	p.amount = float(d.get("amount", 0.0))
	p.temp = bool(d.get("temp", false))
	p.after_prev = bool(d.get("after_prev", false))
	p.replace = bool(d.get("replace", false))
	p.target = maxi(int(d.get("target", 1)), 1)
	return p


## 給 HUD 看的「理解成」。
static func describe_actions(actions: Array) -> String:
	const CMD_ZH := {"brake_hard": "急煞", "stop": "停車", "slow": "減速", "go": "加速",
		"nudge_left": "往左偏", "nudge_right": "往右偏"}
	const FIX_ZH := {"straighten": "打直（停掉正在轉的彎）", "clear": "全部取消、直直開", "back": "回到原本的位置", "cancel": "取消上一條", "flip": "上一條左右對調", "tighter": "上一條角度加大", "looser": "上一條角度減小",
		"earlier": "上一條提早 15 m", "later": "上一條延後 15 m"}
	var parts: Array[String] = []
	for a in actions:
		match a["type"]:
			"note":
				parts.append("路書［%s］" % a["note"].describe())
			"cmd":
				parts.append("立即［%s］" % CMD_ZH[a["cmd"]])
			"fix":
				var fz: String = FIX_ZH[a["fix"]]
				var t := int(a.get("target", 1))
				if t != 1:  # Laya 看了之前的指令，挑了比較早講的那條
					fz = fz.replace("上一條", "倒數第 %d 條" % t) if fz.contains("上一條") else "倒數第 %d 條：%s" % [t, fz]
				parts.append("修正［%s］" % fz)
			"chat":
				parts.append("（沒聽懂，當作閒聊）")
			"ask":
				parts.append("（車手回問：%s）" % a.get("say", ""))
			"answer":
				var p := []
				if a.has("dir"):
					p.append("左" if a["dir"] > 0 else "右")
				if a.has("dist"):
					p.append("馬上" if a["dist"] == 0.0 else "%d m 後" % roundi(a["dist"]))
				parts.append("回答［%s］" % "、".join(p))
	return "、".join(parts)
