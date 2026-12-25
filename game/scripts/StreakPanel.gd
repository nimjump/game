extends CanvasLayer
## StreakPanel.gd — openable "Daily Streak" popup: current streak count,
## claimable NIM reward, Claim button. Opened by tapping the lobby streak
## badge (see Main.gd's _on_streak_badge_input) instead of claiming
## instantly on tap — same "open a panel, see the details, press the
## button" pattern as QuestPanel/LeaderboardPanel/StatsPanel.
##
## Talks directly to backend/handlers/streak.go (GET /backend/streak/status,
## POST /backend/streak/claim) — same self-contained HTTP-per-panel style
## QuestPanel.gd already uses, not routed through NimiqBridge.

signal closed
signal profile_updated(profile: Dictionary)

var BACKEND_URL : String = ApiConfig.base_url()   # resolved at runtime (same origin on web)
const UITheme := preload("res://scripts/UITheme.gd")
const _TEX_CHEST := preload("res://assets/items/treasure_chest.png")
const _TEX_NIM   := preload("res://assets/items/nimiq_hexagon_item.png")

const _COL_ICON := Color(0.780, 0.380, 0.120)

var _auth_token : String = ""
var _panel_ctrl : Control
var _anim_tween : Tween = null


func _cur() -> String:
	var m = get_tree().get_root().get_node_or_null("Main") if get_tree() else null
	if m != null and m.has_method("_is_nimiq_mode"):
		return "NIM" if bool(m.call("_is_nimiq_mode")) else "Coins"
	return "Coins"

var _pc          : PanelContainer = null
var _content_mc  : MarginContainer = null
var _hdr_mc      : MarginContainer = null
var _sep_rect    : Control = null
var _panel_pad   : float = 0.0
var _panel_max_h : float = 0.0
var _panel_min_h : float = 0.0
var _height_tween : Tween = null

var _day_lbl        : Label
var _day_sub_lbl    : Label
var _amount_lbl     : Label
var _tomorrow_lbl   : Label
var _countdown_lbl  : Label
var _status_lbl     : Label
var _claim_btn      : Button
var _claiming       := false
var _calendar_vbox  : VBoxContainer
var _ref_px         := 0.0
var _countdown_accum := 0.0

var _streak_day        := 1
var _cycle_day         := 1
var _claimable_chests  := 1
var _claimable_nim     := 1.0
var _next_day_chests   := 1
var _next_day_nim      := 2.0
var _already_claimed   := false
var _reset_at_unix     := 0
var _calendar_data     : Array = [
	{"day": 1, "chests": 1, "nim": 1,  "label": "Day 1", "mega": false},
	{"day": 2, "chests": 1, "nim": 2,  "label": "Day 2", "mega": false},
	{"day": 3, "chests": 1, "nim": 3,  "label": "Day 3", "mega": false},
	{"day": 4, "chests": 2, "nim": 4,  "label": "Day 4", "mega": false},
	{"day": 5, "chests": 2, "nim": 5,  "label": "Day 5", "mega": false},
	{"day": 6, "chests": 2, "nim": 6,  "label": "Day 6", "mega": false},
	{"day": 7, "chests": 4, "nim": 7, "label": "MEGA 7", "mega": true},
]


func setup() -> void:
	hide()


func set_auth_token(token: String) -> void:
	_auth_token = token


# ── Panel Open / Close ───────────────────────────────────────────
func show_panel() -> void:
	# Keep hidden controls out of the initial mobile frame.
	if not is_instance_valid(_panel_ctrl):
		_build_ui()
	if is_instance_valid(_anim_tween): _anim_tween.kill()
	show()
	if is_instance_valid(_panel_ctrl):
		_panel_ctrl.pivot_offset = _panel_ctrl.size * 0.5
		_panel_ctrl.modulate.a = 0.0
		_panel_ctrl.scale      = Vector2(0.92, 0.92)
		_anim_tween = create_tween()
		if _anim_tween:
			_anim_tween.set_parallel(true)
			_anim_tween.tween_property(_panel_ctrl, "modulate:a", 1.0,        0.20).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
			_anim_tween.tween_property(_panel_ctrl, "scale",      Vector2.ONE, 0.20).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	_refresh()


func hide_panel() -> void:
	if is_instance_valid(_anim_tween): _anim_tween.kill()
	hide()
	if is_instance_valid(_panel_ctrl):
		_panel_ctrl.modulate.a = 1.0
		_panel_ctrl.scale      = Vector2.ONE


# ── UI ───────────────────────────────────────────────────────────
func _build_ui() -> void:
	var vp  := get_viewport()
	var vw  := vp.get_visible_rect().size.x if vp else GameConstants.VW
	var vh  := vp.get_visible_rect().size.y if vp else GameConstants.VH
	var ref := minf(minf(vw, vh), GameConstants.VW)
	_ref_px = ref
	var pad := int(ref * 0.025)
	var ic  := int(ref * 0.046)
	var pw  := ref * 0.92
	var ph  := minf(vh * 0.88, vh - pad * 2.0)

	_panel_ctrl = Control.new()
	_panel_ctrl.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_panel_ctrl)

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.58)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	dim.gui_input.connect(func(e):
		if e is InputEventMouseButton and not e.pressed and e.button_index == MOUSE_BUTTON_LEFT:
			hide_panel(); closed.emit()
	)
	_panel_ctrl.add_child(dim)

	var pc := PanelContainer.new()
	pc.anchor_left   = 0.5; pc.anchor_right  = 0.5
	pc.anchor_top    = 0.5; pc.anchor_bottom = 0.5
	pc.offset_left   = -pw * 0.5; pc.offset_right  =  pw * 0.5
	pc.offset_top    = -ph * 0.5; pc.offset_bottom =  ph * 0.5
	var pc_style := StyleBoxFlat.new()
	pc_style.bg_color     = Color(0.957, 0.898, 0.800)
	pc_style.border_color = Color(0.580, 0.380, 0.220)
	pc_style.set_border_width_all(3)
	pc_style.set_corner_radius_all(14)
	pc_style.shadow_color = Color(0.0, 0.0, 0.0, 0.25)
	pc_style.shadow_size  = 10
	pc.add_theme_stylebox_override("panel", pc_style)
	_panel_ctrl.add_child(pc)
	_pc = pc
	_panel_pad = pad
	_panel_max_h = ph
	_panel_min_h = vh * 0.42

	var outer := VBoxContainer.new()
	outer.add_theme_constant_override("separation", int(ref * 0.012))
	pc.add_child(outer)

	# ── Header ──
	var hdr_mc := _mpad(pad, int(pad * 0.6))
	outer.add_child(hdr_mc)
	_hdr_mc = hdr_mc
	var hdr := HBoxContainer.new()
	hdr.alignment = BoxContainer.ALIGNMENT_CENTER
	hdr.add_theme_constant_override("separation", int(ref * 0.014))
	hdr_mc.add_child(hdr)

	hdr.add_child(_make_chest_icon(ic))

	var title_lbl := Label.new()
	title_lbl.text = "LOGIN CHESTS"
	title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_lbl.horizontal_alignment  = HORIZONTAL_ALIGNMENT_CENTER
	UITheme.apply_label(title_lbl, Color(0.220, 0.130, 0.060), int(ref * 0.046))
	hdr.add_child(title_lbl)

	var close_sz    := int(ref * 0.090)
	var close_ic_sz := int(close_sz * 0.72)
	var close_btn := Button.new()
	close_btn.custom_minimum_size = Vector2(close_sz, close_sz)
	close_btn.pressed.connect(func(): hide_panel(); closed.emit())
	_warm_btn(close_btn, 8)
	var close_center := CenterContainer.new()
	close_center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	close_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	close_btn.add_child(close_center)
	var close_icon := TextureRect.new()
	close_icon.texture = preload("res://assets/hud/hudX.png")
	close_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	close_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	close_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	close_icon.custom_minimum_size = Vector2(close_ic_sz, close_ic_sz)
	close_center.add_child(close_icon)
	hdr.add_child(close_btn)

	var sep := ColorRect.new()
	sep.color = Color(0.4, 0.4, 0.4, 0.3)
	sep.custom_minimum_size.y = 1
	outer.add_child(sep)
	_sep_rect = sep

	# ── Body ──
	var body_mc := _mpad(pad, int(pad * 0.5))
	outer.add_child(body_mc)
	_content_mc = body_mc
	var body := VBoxContainer.new()
	body.alignment = BoxContainer.ALIGNMENT_CENTER
	body.add_theme_constant_override("separation", int(ref * 0.016))
	body_mc.add_child(body)

	# Hero card
	var hero_card := PanelContainer.new()
	var hero_style := StyleBoxFlat.new()
	hero_style.bg_color = Color(0.915, 0.815, 0.665, 0.72)
	hero_style.border_color = Color(0.760, 0.480, 0.200, 0.55)
	hero_style.set_border_width_all(2)
	hero_style.set_corner_radius_all(int(ref * 0.022))
	hero_style.content_margin_left   = int(ref * 0.024)
	hero_style.content_margin_right  = int(ref * 0.024)
	hero_style.content_margin_top    = int(ref * 0.014)
	hero_style.content_margin_bottom = int(ref * 0.014)
	hero_card.add_theme_stylebox_override("panel", hero_style)
	body.add_child(hero_card)

	var hero_col := VBoxContainer.new()
	hero_col.alignment = BoxContainer.ALIGNMENT_CENTER
	hero_col.add_theme_constant_override("separation", int(ref * 0.004))
	hero_card.add_child(hero_col)

	var hero_row := HBoxContainer.new()
	hero_row.alignment = BoxContainer.ALIGNMENT_CENTER
	hero_row.add_theme_constant_override("separation", int(ref * 0.014))
	hero_col.add_child(hero_row)

	hero_row.add_child(UITheme.lucide_icon("zap", int(ref * 0.048), Color(0.860, 0.420, 0.100)))

	_day_lbl = Label.new()
	_day_lbl.text = "Day 1 Streak"
	_day_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	UITheme.apply_label(_day_lbl, Color(0.220, 0.130, 0.060), int(ref * 0.048))
	hero_row.add_child(_day_lbl)

	_day_sub_lbl = Label.new()
	_day_sub_lbl.text = "7-Day Chest Calendar — Day 7 MEGA Chest!"
	_day_sub_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	UITheme.apply_label(_day_sub_lbl, Color(0.460, 0.300, 0.160), int(ref * 0.025))
	hero_col.add_child(_day_sub_lbl)

	# Claimable highlight
	_amount_lbl = Label.new()
	_amount_lbl.text = ""
	_amount_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	UITheme.apply_label(_amount_lbl, Color(0.180, 0.560, 0.180), int(ref * 0.036))
	body.add_child(_amount_lbl)

	# ── 7-Day Chest Calendar (2 clean rows: Days 1-4, Days 5-7 Mega) ──
	_calendar_vbox = VBoxContainer.new()
	_calendar_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_calendar_vbox.add_theme_constant_override("separation", int(ref * 0.014))
	body.add_child(_calendar_vbox)

	# Tomorrow preview + countdown
	_tomorrow_lbl = Label.new()
	_tomorrow_lbl.text = ""
	_tomorrow_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	UITheme.apply_label(_tomorrow_lbl, Color(0.480, 0.340, 0.200), int(ref * 0.026))
	body.add_child(_tomorrow_lbl)

	_countdown_lbl = Label.new()
	_countdown_lbl.text = ""
	_countdown_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	UITheme.apply_label(_countdown_lbl, Color(0.500, 0.360, 0.220), int(ref * 0.024))
	body.add_child(_countdown_lbl)

	_status_lbl = Label.new()
	_status_lbl.text = "Claim your free daily chest and %s!" % _cur()
	_status_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	UITheme.apply_label(_status_lbl, Color(0.440, 0.300, 0.180), int(ref * 0.024))
	body.add_child(_status_lbl)

	# Claim button
	_claim_btn = Button.new()
	_claim_btn.text = "CLAIM DAILY CHEST"
	_claim_btn.custom_minimum_size = Vector2(0, int(ref * 0.105))
	_claim_btn.add_theme_font_size_override("font_size", int(ref * 0.032))
	_claim_btn.disabled = true
	_warm_btn(_claim_btn, 11)
	var sc_n := StyleBoxFlat.new(); var sc_h := StyleBoxFlat.new(); var sc_p := StyleBoxFlat.new()
	for s in [sc_n, sc_h, sc_p]:
		s.set_corner_radius_all(11)
		s.border_width_top = 1; s.border_width_left = 1; s.border_width_right = 1
	sc_n.bg_color = Color(0.18, 0.62, 0.28); sc_n.border_color = Color(0.10, 0.40, 0.16); sc_n.border_width_bottom = 5
	sc_h.bg_color = Color(0.22, 0.70, 0.34); sc_h.border_color = Color(0.12, 0.46, 0.19); sc_h.border_width_bottom = 5
	sc_p.bg_color = Color(0.14, 0.50, 0.22); sc_p.border_color = Color(0.08, 0.34, 0.14); sc_p.border_width_bottom = 2
	_claim_btn.add_theme_stylebox_override("normal", sc_n)
	_claim_btn.add_theme_stylebox_override("hover", sc_h)
	_claim_btn.add_theme_stylebox_override("pressed", sc_p)
	_claim_btn.add_theme_color_override("font_color", Color.WHITE)
	_claim_btn.pressed.connect(_on_claim_pressed)
	body.add_child(_claim_btn)


# ── Backend ───────────────────────────────────────────────────────
func _refresh() -> void:
	if _auth_token == "":
		_status_lbl.text = "Starting session..."
		_claim_btn.disabled = true
		_refresh_calendar()
		_fit_panel_height()
		return
	_status_lbl.text = "Loading..."
	_claim_btn.disabled = true

	var http := HTTPRequest.new()
	http.timeout = 6.0
	add_child(http)
	var _alive : WeakRef = weakref(self)
	http.request_completed.connect(ApiConfig.check_clock_skew)
	http.request_completed.connect(func(result, code, _h, body):
		if not is_instance_valid(http): return
		http.queue_free()
		if _alive.get_ref() == null: return
		if result == HTTPRequest.RESULT_SUCCESS and code == 200:
			var j := JSON.new()
			if j.parse(body.get_string_from_utf8()) == OK:
				var d : Dictionary = j.get_data()
				_streak_day       = maxi(1, int(d.get("streak_day", 1)))
				_cycle_day        = clampi(int(d.get("cycle_day", ((_streak_day - 1) % 7) + 1)), 1, 7)
				_claimable_chests = int(d.get("claimable_chests", 0))
				_claimable_nim    = float(d.get("claimable_nim", 0.0))
				_next_day_chests  = int(d.get("next_day_chests", 1))
				_next_day_nim     = float(d.get("next_day_nim", 2.0))
				_already_claimed  = bool(d.get("already_claimed", false))
				_reset_at_unix    = int(d.get("reset_at", 0))
				var cal_arr = d.get("calendar", [])
				if cal_arr is Array and cal_arr.size() == 7:
					_calendar_data = cal_arr
				_render_state()
				return
		_status_lbl.text = "Could not load daily login chests."
		Toast.network_error("streak_status code=%d" % code)
		_fit_panel_height()
	)
	var headers : PackedStringArray = ["Authorization: Bearer " + _auth_token]
	http.request(ApiConfig.sign_url(BACKEND_URL + "/backend/streak/status"), headers)


func _chest_word(n: int) -> String:
	return "Chest" if n == 1 else "Chests"


func _render_state() -> void:
	_day_lbl.text = "Day %d Streak" % _streak_day
	_update_countdown()
	_tomorrow_lbl.text = "Tomorrow: +%d %s & +%d %s" % [_next_day_chests, _chest_word(_next_day_chests), int(_next_day_nim), _cur()]

	if _already_claimed:
		_amount_lbl.text = "Today's Login Chest Claimed!"
		_amount_lbl.add_theme_color_override("font_color", Color(0.180, 0.560, 0.220))
		_status_lbl.text = "Open your chests in Inventory — come back tomorrow!"
		_claim_btn.disabled = true
		_claim_btn.text = "Claimed Today"
	elif _claimable_chests > 0 or _claimable_nim > 0.0:
		var c_str := "+%d %s & +%d %s" % [_claimable_chests, _chest_word(_claimable_chests), int(_claimable_nim), _cur()]
		_amount_lbl.text = "Ready: " + c_str
		_amount_lbl.add_theme_color_override("font_color", Color(0.760, 0.340, 0.080))
		_status_lbl.text = "Tap below to claim your Day %d login reward!" % _cycle_day
		_claim_btn.disabled = false
		_claim_btn.text = "Claim " + c_str
	else:
		_amount_lbl.text = ""
		_status_lbl.text = "Come back daily to unlock the Day 7 MEGA Chest!"
		_claim_btn.disabled = true
		_claim_btn.text = "Claim"

	_refresh_calendar()
	_fit_panel_height()


func _process(delta: float) -> void:
	if not visible or not is_instance_valid(_countdown_lbl):
		return
	_countdown_accum += delta
	if _countdown_accum < 1.0:
		return
	_countdown_accum = 0.0
	_update_countdown()


func _update_countdown() -> void:
	if not is_instance_valid(_countdown_lbl):
		return
	var secs_left : int
	if _reset_at_unix > 0:
		secs_left = maxi(_reset_at_unix - int(Time.get_unix_time_from_system()), 0)
	else:
		var utc3_now := int(Time.get_unix_time_from_system()) + 3 * 3600
		secs_left = 86400 - (utc3_now % 86400)
	var h := secs_left / 3600
	var m := (secs_left % 3600) / 60
	var s := secs_left % 60
	_countdown_lbl.text = "Next reward in %02d:%02d:%02d" % [h, m, s]


func _make_chest_icon(size: int) -> TextureRect:
	var tr := TextureRect.new()
	tr.texture = _TEX_CHEST
	tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	tr.expand_mode  = TextureRect.EXPAND_IGNORE_SIZE
	tr.custom_minimum_size = Vector2(size, size)
	tr.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return tr


func _make_nim_icon(size: int) -> TextureRect:
	var tr := TextureRect.new()
	tr.texture = _TEX_NIM
	tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	tr.expand_mode  = TextureRect.EXPAND_IGNORE_SIZE
	tr.texture_filter = Control.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	tr.custom_minimum_size = Vector2(size, size)
	tr.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return tr


func _refresh_calendar() -> void:
	if not is_instance_valid(_calendar_vbox):
		return
	for c in _calendar_vbox.get_children():
		c.queue_free()

	var ref := _ref_px if _ref_px > 0.0 else GameConstants.VW
	var row1 := HBoxContainer.new()
	row1.alignment = BoxContainer.ALIGNMENT_CENTER
	row1.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row1.add_theme_constant_override("separation", int(ref * 0.012))
	_calendar_vbox.add_child(row1)

	var row2 := HBoxContainer.new()
	row2.alignment = BoxContainer.ALIGNMENT_CENTER
	row2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row2.add_theme_constant_override("separation", int(ref * 0.012))
	_calendar_vbox.add_child(row2)

	for i in mini(7, _calendar_data.size()):
		var entry : Dictionary = _calendar_data[i]
		var card := _build_day_card(entry, ref)
		if i < 4:
			row1.add_child(card)
		else:
			row2.add_child(card)


func _build_day_card(entry: Dictionary, ref: float) -> Control:
	var day       : int  = int(entry.get("day", 1))
	var chests    : int  = int(entry.get("chests", 1))
	var nim       : int  = int(entry.get("nim", 1))
	var is_mega   : bool = bool(entry.get("mega", day == 7))
	var is_today  : bool = (day == _cycle_day)
	var is_past   : bool = (day < _cycle_day)
	var is_done   : bool = is_past or (is_today and _already_claimed)

	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.size_flags_stretch_ratio = 1.45 if is_mega else 1.0
	card.custom_minimum_size = Vector2(0, int(ref * 0.145))

	var st := StyleBoxFlat.new()
	st.set_corner_radius_all(int(ref * 0.018))
	st.content_margin_left   = int(ref * 0.008)
	st.content_margin_right  = int(ref * 0.008)
	st.content_margin_top    = int(ref * 0.010)
	st.content_margin_bottom = int(ref * 0.010)
	if is_today:
		st.bg_color     = Color(0.790, 0.900, 0.740, 0.95) if is_done else Color(0.985, 0.830, 0.450, 0.98)
		st.border_color = Color(0.200, 0.560, 0.220) if is_done else Color(0.800, 0.340, 0.080)
		st.set_border_width_all(3)
	elif is_done:
		st.bg_color     = Color(0.855, 0.910, 0.835, 0.82)
		st.border_color = Color(0.420, 0.620, 0.400, 0.65)
		st.set_border_width_all(1)
	elif is_mega:
		st.bg_color     = Color(0.980, 0.895, 0.660, 0.90)
		st.border_color = Color(0.840, 0.540, 0.100, 0.90)
		st.set_border_width_all(2)
	else:
		st.bg_color     = Color(0.915, 0.865, 0.775, 0.72)
		st.border_color = Color(0.680, 0.540, 0.380, 0.45)
		st.set_border_width_all(1)
	card.add_theme_stylebox_override("panel", st)

	var col := VBoxContainer.new()
	col.alignment = BoxContainer.ALIGNMENT_CENTER
	col.add_theme_constant_override("separation", int(ref * 0.005))
	card.add_child(col)

	var day_lbl := Label.new()
	if is_mega:
		day_lbl.text = "MEGA D7" if not is_today else "TODAY D7!"
	else:
		day_lbl.text = "TODAY" if is_today else ("Day %d" % day)
	day_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var title_col := Color(0.680, 0.260, 0.060) if (is_mega or is_today) else Color(0.260, 0.160, 0.080)
	UITheme.apply_label(day_lbl, title_col, int(ref * 0.022))
	col.add_child(day_lbl)

	var icon_center := CenterContainer.new()
	col.add_child(icon_center)
	if is_done:
		icon_center.add_child(UITheme.lucide_icon("check", int(ref * 0.040), Color(0.180, 0.560, 0.200)))
	else:
		icon_center.add_child(_make_chest_icon(int(ref * (0.056 if is_mega else 0.044))))

	var ch_lbl := Label.new()
	ch_lbl.text = "+%d %s" % [chests, _chest_word(chests)]
	ch_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var ch_col := Color(0.180, 0.540, 0.200) if is_done else Color(0.240, 0.130, 0.050)
	UITheme.apply_label(ch_lbl, ch_col, int(ref * 0.021))
	col.add_child(ch_lbl)

	var nim_row := HBoxContainer.new()
	nim_row.alignment = BoxContainer.ALIGNMENT_CENTER
	nim_row.add_theme_constant_override("separation", 3)
	col.add_child(nim_row)
	nim_row.add_child(_make_nim_icon(int(ref * 0.024)))
	var nim_lbl := Label.new()
	nim_lbl.text = "+%d" % nim
	UITheme.apply_label(nim_lbl, Color(0.480, 0.300, 0.120), int(ref * 0.019))
	nim_row.add_child(nim_lbl)

	return card


func _on_claim_pressed() -> void:
	if _claiming or _auth_token == "":
		return
	_claiming = true
	_claim_btn.disabled = true
	_claim_btn.text = "Claiming..."

	var http := HTTPRequest.new()
	http.timeout = 8.0
	add_child(http)
	var _alive : WeakRef = weakref(self)
	http.request_completed.connect(ApiConfig.check_clock_skew)
	http.request_completed.connect(func(result, code, _h, body):
		if not is_instance_valid(http): return
		http.queue_free()
		if _alive.get_ref() == null: return
		_claiming = false
		if result != HTTPRequest.RESULT_SUCCESS:
			Toast.network_error("streak_claim result=%d" % result)
			_render_state()
			return
		var j := JSON.new()
		var d : Dictionary = {}
		if j.parse(body.get_string_from_utf8()) == OK:
			d = j.get_data()
		if code == 200 and bool(d.get("ok", false)):
			var r_chests : int   = int(d.get("reward_chests", 1))
			var r_nim    : float = float(d.get("reward_nim", 0.0))
			_already_claimed  = true
			_claimable_chests = 0
			_claimable_nim    = 0.0
			_streak_day       = maxi(1, int(d.get("streak_day", _streak_day)))
			_cycle_day        = clampi(int(d.get("cycle_day", _cycle_day)), 1, 7)
			if d.has("profile") and d["profile"] is Dictionary:
				profile_updated.emit(d["profile"])
			_render_state()
			var msg := "Claimed +%d %s & +%d %s!" % [r_chests, _chest_word(r_chests), int(r_nim), _cur()]
			var payout := str(d.get("payout_status", "game_only"))
			if payout == "queued":
				msg = "+%d %s · %s NIM queued" % [r_chests, _chest_word(r_chests), str(d.get("queued_nim", 0.0))]
			elif payout != "game_only":
				msg = "+%d %s · NIM not queued" % [r_chests, _chest_word(r_chests)]
			_status_lbl.text = msg
			var inst := Toast.get_instance()
			if inst: inst.show_toast(msg, Toast.Kind.SUCCESS)
			return
		var err_code : String = str(d.get("error", ""))
		if err_code == "already_claimed":
			_already_claimed = true
		_render_state()
		match err_code:
			"already_claimed":
				pass
			_:
				_status_lbl.text = "Could not claim right now. Code: %d" % code
	)
	var headers : PackedStringArray = ["Authorization: Bearer " + _auth_token]
	http.request(ApiConfig.sign_url(BACKEND_URL + "/backend/streak/claim"), headers, HTTPClient.METHOD_POST, "")


# ── Style helpers ────────────────────────────────────────────────
static func _warm_btn(btn: Button, r: float = 8.0) -> void:
	var ri := int(r)
	var sn := StyleBoxFlat.new(); var sh := StyleBoxFlat.new(); var sp := StyleBoxFlat.new(); var sd := StyleBoxFlat.new()
	for s in [sn, sh, sp, sd]:
		s.corner_radius_top_left = ri; s.corner_radius_top_right = ri
		s.corner_radius_bottom_left = ri; s.corner_radius_bottom_right = ri
	sn.bg_color = Color(0.780, 0.380, 0.120)
	sh.bg_color = Color(0.820, 0.450, 0.160)
	sp.bg_color = Color(0.640, 0.300, 0.080)
	# BUG FIX: no "disabled" stylebox was ever set here — only normal/hover/
	# pressed — so a disabled Button (the Claim button before there's anything
	# to claim) fell all the way back to Godot's raw ENGINE-DEFAULT disabled
	# panel, a flat grey box that doesn't match this warm beige/orange theme
	# at all — it reads as a rendering bug next to everything else.
	# Same shape as the other three states, just muted so it still reads as
	# "not tappable" without looking like a rendering bug.
	sd.bg_color = Color(0.720, 0.660, 0.580)
	btn.add_theme_stylebox_override("normal",   sn)
	btn.add_theme_stylebox_override("hover",    sh)
	btn.add_theme_stylebox_override("pressed",  sp)
	btn.add_theme_stylebox_override("disabled", sd)
	btn.add_theme_color_override("font_color",         Color(0.957, 0.898, 0.800))
	btn.add_theme_color_override("font_hover_color",   Color(1.0, 1.0, 1.0))
	btn.add_theme_color_override("font_pressed_color", Color(0.957, 0.898, 0.800))
	btn.add_theme_color_override("font_disabled_color", Color(0.480, 0.420, 0.360))


## Shrinks/grows the panel to fit whatever's currently in the body (see the
## _pc/_content_mc/etc. member doc comment above for why) instead of always
## reserving the same tall fixed box. Call this once after _render_state()
## updates the labels (in particular _status_lbl, whose wrapped line count is
## the one thing that actually varies here). Async: waits a frame so the
## freshly-updated content has real minimum sizes before measuring —
## fire-and-forget from callers (`_fit_panel_height()` with no `await`).
func _fit_panel_height() -> void:
	if not is_instance_valid(_pc) or not is_instance_valid(_content_mc):
		return
	await get_tree().process_frame
	# The panel may have been closed/torn down while we were waiting a frame.
	if not is_instance_valid(_pc) or not is_instance_valid(_content_mc) or not is_instance_valid(_hdr_mc) or not is_instance_valid(_sep_rect):
		return
	var content_h : float = _content_mc.get_combined_minimum_size().y
	var chrome_h  : float = _hdr_mc.size.y + _sep_rect.size.y + _panel_pad * 2.0
	var desired_h : float = clampf(content_h + chrome_h, _panel_min_h, _panel_max_h)
	_animate_panel_height(desired_h)


## Tweens _pc's offset_top/offset_bottom to the given target height instead of
## snapping instantly — shared by every _fit_panel_height() call.
func _animate_panel_height(target_h: float) -> void:
	if not is_instance_valid(_pc):
		return
	if is_instance_valid(_height_tween):
		_height_tween.kill()
	_height_tween = create_tween()
	_height_tween.set_parallel(true)
	_height_tween.tween_property(_pc, "offset_top",    -target_h * 0.5, 0.22).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	_height_tween.tween_property(_pc, "offset_bottom",  target_h * 0.5, 0.22).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)


func _mpad(h: int, v: int) -> MarginContainer:
	var mc := MarginContainer.new()
	mc.add_theme_constant_override("margin_left",   h)
	mc.add_theme_constant_override("margin_right",  h)
	mc.add_theme_constant_override("margin_top",    v)
	mc.add_theme_constant_override("margin_bottom", v)
	return mc
