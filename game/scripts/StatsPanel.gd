extends CanvasLayer
## StatsPanel.gd — Player statistics + last 10 games

signal closed
signal replay_requested(seed: int, replay_log: PackedByteArray, char_idx: int, nickname: String, player_seed: int, gyro_active: bool)
signal connect_requested   # emitted when user taps Connect inside stats panel

const UITheme := preload("res://scripts/UITheme.gd")
var BACKEND_URL : String = ApiConfig.base_url()

# Warm bej palette (referans UI'dan)
const _C_BG       := Color(0.957, 0.898, 0.800)   # panel background
const _C_CARD     := Color(0.940, 0.878, 0.776)   # card background
const _C_BORDER   := Color(0.700, 0.520, 0.340)   # kart border
const _C_BROWN    := Color(0.220, 0.130, 0.060)   # dark brown text
const _C_MID      := Color(0.480, 0.340, 0.200)   # orta kahve (dim)
const _C_ORANGE   := Color(0.780, 0.380, 0.120)   # turuncu aksan
const _C_GOLD     := Color(0.820, 0.580, 0.100)   # gold
const _C_GREEN    := Color(0.240, 0.620, 0.220)   # green (completed)
const _C_SEP      := Color(0.700, 0.560, 0.400, 0.5)  # separator

var _gm         : Node    = null
var _panel_ctrl : Control = null
var _anim_tween : Tween   = null
var _http       : HTTPRequest = null
var _player_id  : String = ""
var _auth_token : String = ""


func _is_nimiq_mode() -> bool:
	var m = get_tree().get_root().get_node_or_null("Main") if get_tree() else null
	if m != null and m.has_method("_is_nimiq_mode"):
		return bool(m.call("_is_nimiq_mode"))
	return _player_id.begins_with("NQ")


func _cur() -> String:
	return "NIM" if _is_nimiq_mode() else "Coins"

var _stat_labels  : Dictionary = {}
var _recent_root  : VBoxContainer = null
var _reward_root  : VBoxContainer = null
var _outer_vbox   : VBoxContainer = null
var _no_auth_box  : VBoxContainer = null   # shown when not connected
var _http_rewards : HTTPRequest = null
var _best_replay_session_id : String = ""

# ── Panel auto-fit ───────────────────────────────────────────────────────────
# Same shrink/grow-to-content mechanism as VSPanel.gd (see the member doc
# comment there) — the not-connected state (single line + button) used to sit
# inside the same tall fixed box as the full stats page, leaving a big dead
# gap below it. These refs + _fit_panel_height() let the panel resize itself
# to fit whatever's currently in _outer_vbox, capped at the original max
# height (still scrolls internally beyond that, e.g. a long recent-games/
# rewards list) and floored at a minimum.
var _pc          : PanelContainer = null
var _content_mc  : MarginContainer = null
var _hdr_mc      : MarginContainer = null
var _sep_rect    : Control = null
var _panel_pad   : float = 0.0
var _panel_max_h : float = 0.0
var _panel_min_h : float = 0.0
var _height_tween : Tween = null
# Referenced by the dim overlay's gui_input handler (see BUG FIX comment
# there) to forward mouse-wheel scroll into the panel directly.
var _scroll      : ScrollContainer = null


func setup(gm: Node) -> void:
	_gm = gm
	_http = HTTPRequest.new()
	add_child(_http)
	_http.request_completed.connect(ApiConfig.check_clock_skew)
	_http.request_completed.connect(_on_stats_response)
	hide()


func set_player_id(pid: String) -> void:
	_player_id = pid
	if is_visible() and _auth_token != "":
		_refresh()


func set_auth_token(token: String) -> void:
	_auth_token = token
	if is_visible() and token != "":
		_refresh()

func set_auth_attempted(_v: bool) -> void:
	pass


func record_game(_score: int) -> void:
	pass


# ---------------------------------------------------------------------------
# UI BUILD
# ---------------------------------------------------------------------------

func _build_ui() -> void:
	var vp  := get_viewport()
	var vw  := vp.get_visible_rect().size.x if vp else GameConstants.VW
	var vh  := vp.get_visible_rect().size.y if vp else GameConstants.VH
	var ref := minf(minf(vw, vh), GameConstants.VW)
	var pad := int(ref * 0.028)
	var sep := int(ref * 0.012)
	var pw  := ref * 0.92
	var ph  := minf(vh * 0.88, vh - pad * 2.0)

	# Dim
	var dim_ctrl := Control.new()
	dim_ctrl.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim_ctrl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(dim_ctrl)

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.55)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	dim.gui_input.connect(func(e):
		# Close on RELEASE not press — see LeaderboardPanel.gd's dim handler for
		# the full explanation (press-triggered close lets the release half of
		# the same tap leak through onto whatever's now exposed underneath).
		if e is InputEventMouseButton and not e.pressed and e.button_index == MOUSE_BUTTON_LEFT:
			hide_panel(); closed.emit()
		# BUG FIX ("can't scroll on Statistics page with the mouse wheel"):
		# dim is a full-rect MOUSE_FILTER_STOP ColorRect, and in some runtime
		# conditions a wheel event over the panel was being consumed here
		# (STOP swallows anything not explicitly handled and re-emitted)
		# instead of ever reaching the ScrollContainer underneath — the wheel
		# did nothing, and since this handler already correctly ignores
		# non-LEFT-release events, the panel didn't close either, just silent.
		# Fix: explicitly forward WHEEL_UP/WHEEL_DOWN to the panel's own
		# scrollbar so scrolling works regardless of why the event stopped
		# short of the ScrollContainer natively.
		elif e is InputEventMouseButton and e.pressed and is_instance_valid(_scroll):
			if e.button_index == MOUSE_BUTTON_WHEEL_UP:
				_scroll.scroll_vertical -= _scroll.get_v_scroll_bar().page * 0.25
			elif e.button_index == MOUSE_BUTTON_WHEEL_DOWN:
				_scroll.scroll_vertical += _scroll.get_v_scroll_bar().page * 0.25
	)
	dim_ctrl.add_child(dim)

	_panel_ctrl = Control.new()
	_panel_ctrl.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# IGNORE so taps on the empty area around the panel fall THROUGH to the dim
	# below (which closes the panel). Its child panel `pc` keeps its own STOP, so
	# the panel itself still captures input — only the surrounding gap passes.
	_panel_ctrl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dim_ctrl.add_child(_panel_ctrl)

	var pc := PanelContainer.new()
	pc.anchor_left   = 0.5; pc.anchor_right  = 0.5
	pc.anchor_top    = 0.5; pc.anchor_bottom = 0.5
	pc.offset_left   = -pw * 0.5; pc.offset_right  =  pw * 0.5
	pc.offset_top    = -ph * 0.5; pc.offset_bottom =  ph * 0.5
	var pc_st := StyleBoxFlat.new()
	pc_st.bg_color     = _C_BG
	pc_st.border_color = _C_BORDER
	pc_st.set_border_width_all(3)
	pc_st.set_corner_radius_all(14)
	pc_st.shadow_color = Color(0.0, 0.0, 0.0, 0.25)
	pc_st.shadow_size  = 10
	pc.add_theme_stylebox_override("panel", pc_st)
	_panel_ctrl.add_child(pc)
	_pc = pc
	_panel_pad = pad
	_panel_max_h = ph
	_panel_min_h = vh * 0.34

	var outer := VBoxContainer.new()
	outer.add_theme_constant_override("separation", 0)
	pc.add_child(outer)

	# ── Header ──────────────────────────────────────────
	var hdr_mc := _mpad(pad)
	outer.add_child(hdr_mc)
	_hdr_mc = hdr_mc
	var hdr := HBoxContainer.new()
	hdr.alignment = BoxContainer.ALIGNMENT_CENTER
	hdr_mc.add_child(hdr)

	hdr.add_child(UITheme.lucide_icon("bar-chart-2", int(ref * 0.038), _C_ORANGE))

	var title := Label.new()
	title.text = "STATISTICS"
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.horizontal_alignment  = HORIZONTAL_ALIGNMENT_CENTER
	UITheme.apply_label(title, _C_BROWN, int(ref * 0.050))
	hdr.add_child(title)

	# TOUCH-FIX: close button tap target was only ~0.045*ref (too small to
	# reliably tap on a phone). Visual icon stays the same size; only the
	# tappable button area grows, centered via CenterContainer.
	var close_sz    := int(ref * 0.090)
	# FIX: icon now scales with the button — used to be a fixed, too-small ref*0.045
	var close_ic_sz := int(close_sz * 0.72)
	var close_btn := Button.new()
	close_btn.custom_minimum_size = Vector2(close_sz, close_sz)
	close_btn.pressed.connect(func(): hide_panel(); closed.emit())
	_warm_btn(close_btn, 8)
	var close_center := CenterContainer.new()
	close_center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	close_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	close_btn.add_child(close_center)
	var close_ic := TextureRect.new()
	close_ic.texture = preload("res://assets/hud/hudX.png")
	close_ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	close_ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	close_ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
	close_ic.custom_minimum_size = Vector2(close_ic_sz, close_ic_sz)
	close_center.add_child(close_ic)
	hdr.add_child(close_btn)

	var sep_line0 := HSeparator.new()
	sep_line0.add_theme_color_override("color", _C_SEP)
	outer.add_child(sep_line0)
	_sep_rect = sep_line0

	# ── Scroll ──────────────────────────────────────────
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical    = Control.SIZE_EXPAND_FILL
	scroll.size_flags_horizontal  = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.vertical_scroll_mode   = ScrollContainer.SCROLL_MODE_AUTO
	scroll.scroll_deadzone        = 0
	scroll.follow_focus           = false
	outer.add_child(scroll)
	_scroll = scroll

	var content_mc := _mpad(pad)
	content_mc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(content_mc)
	_content_mc = content_mc

	_outer_vbox = VBoxContainer.new()
	_outer_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_outer_vbox.add_theme_constant_override("separation", sep)
	content_mc.add_child(_outer_vbox)

	# ── Not-connected state ─────────────────────────────
	_no_auth_box = VBoxContainer.new()
	_no_auth_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_no_auth_box.add_theme_constant_override("separation", int(ref * 0.020))
	_no_auth_box.visible = false
	_outer_vbox.add_child(_no_auth_box)

	var na_lbl := Label.new()
	na_lbl.text = "Connect your wallet to see your stats"
	na_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	na_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	UITheme.apply_label(na_lbl, _C_MID, int(ref * 0.030))
	_no_auth_box.add_child(na_lbl)

	var conn_btn := Button.new()
	conn_btn.text = "Connect Wallet"
	conn_btn.custom_minimum_size = Vector2(ref * 0.55, ref * 0.080)
	conn_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	conn_btn.add_theme_font_size_override("font_size", int(ref * 0.034))
	_warm_btn(conn_btn, 8)
	conn_btn.pressed.connect(func():
		emit_signal("connect_requested")
		hide_panel(); closed.emit()
	)
	_no_auth_box.add_child(conn_btn)

	# ── Stat cards ──────────────────────────────────────
	var fs_v := int(ref * 0.046)
	var ic_s := int(ref * 0.036)

	# Best score — large card, full width
	var best_card := PanelContainer.new()
	best_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var best_st := StyleBoxFlat.new()
	best_st.bg_color = _C_CARD
	best_st.border_color = _C_BORDER
	best_st.set_border_width_all(2)
	best_st.set_corner_radius_all(10)
	best_card.add_theme_stylebox_override("panel", best_st)
	_outer_vbox.add_child(best_card)

	var best_mc := _mpad(int(ref * 0.018))
	best_card.add_child(best_mc)
	var best_row := HBoxContainer.new()
	best_row.alignment = BoxContainer.ALIGNMENT_CENTER
	best_row.add_theme_constant_override("separation", int(ref * 0.012))
	best_mc.add_child(best_row)
	best_row.add_child(UITheme.lucide_icon("medal", int(ref * 0.048), _C_GOLD))
	var best_vbox := VBoxContainer.new()
	best_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	best_row.add_child(best_vbox)
	var best_title := Label.new()
	best_title.text = "Best Score"
	UITheme.apply_label(best_title, _C_MID, int(ref * 0.024))
	best_vbox.add_child(best_title)
	var best_val := Label.new()
	best_val.text = "0"
	UITheme.apply_label(best_val, _C_BROWN, int(ref * 0.058))
	best_vbox.add_child(best_val)
	_stat_labels["best"] = best_val

	var share_btn := Button.new()
	share_btn.text = "Share"
	share_btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	share_btn.custom_minimum_size = Vector2(int(ref * 0.22), int(ref * 0.068))
	share_btn.add_theme_font_size_override("font_size", int(ref * 0.030))
	var share_st := StyleBoxFlat.new()
	share_st.bg_color = _C_ORANGE
	share_st.set_corner_radius_all(12)
	share_st.content_margin_left   = int(ref * 0.030)
	share_st.content_margin_right  = int(ref * 0.030)
	share_st.content_margin_top    = int(ref * 0.010)
	share_st.content_margin_bottom = int(ref * 0.010)
	var share_st_hover := share_st.duplicate() as StyleBoxFlat
	share_st_hover.bg_color = Color(_C_ORANGE.r + 0.08, _C_ORANGE.g + 0.04, _C_ORANGE.b, 1.0)
	var share_st_pressed := share_st.duplicate() as StyleBoxFlat
	share_st_pressed.bg_color = Color(_C_ORANGE.r - 0.08, _C_ORANGE.g - 0.04, _C_ORANGE.b, 1.0)
	share_btn.add_theme_stylebox_override("normal",  share_st)
	share_btn.add_theme_stylebox_override("hover",   share_st_hover)
	share_btn.add_theme_stylebox_override("pressed", share_st_pressed)
	share_btn.add_theme_color_override("font_color",          Color.WHITE)
	share_btn.add_theme_color_override("font_hover_color",    Color.WHITE)
	share_btn.add_theme_color_override("font_pressed_color",  Color.WHITE)
	share_btn.pressed.connect(func():
		var sc := int(_stat_labels["best"].text) if _stat_labels["best"].text.is_valid_int() else 0
		var share_url := ApiConfig.replay_url(_best_replay_session_id) if _best_replay_session_id != "" else ApiConfig.game_url()
		var msg := "My score %d — can you beat me? Watch my replay: %s" % [sc, share_url] if _best_replay_session_id != "" else "My score %d — can you beat me? %s" % [sc, share_url]
		ApiConfig.share_score(sc, msg, share_url)
	)
	best_row.add_child(share_btn)

	# ── Level card ────────────────────────────────────────
	# Data comes straight from /backend/stats (level/xp/xp_into_level/
	# xp_for_next_level/daily_cap_multiplier — see backend's stats.go patch)
	# so this needs no extra request beyond the one _refresh() already makes.
	var lvl_card := PanelContainer.new()
	lvl_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lvl_card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lvl_card.visible = false
	var lvl_st := StyleBoxFlat.new()
	lvl_st.bg_color = _C_CARD
	lvl_st.border_color = _C_BORDER
	lvl_st.set_border_width_all(2)
	lvl_st.set_corner_radius_all(10)
	lvl_card.add_theme_stylebox_override("panel", lvl_st)
	_outer_vbox.add_child(lvl_card)

	var lvl_mc := _mpad(int(ref * 0.016))
	lvl_card.add_child(lvl_mc)
	var lvl_vbox := VBoxContainer.new()
	lvl_vbox.add_theme_constant_override("separation", int(ref * 0.006))
	lvl_mc.add_child(lvl_vbox)

	var lvl_title_row := HBoxContainer.new()
	lvl_title_row.add_theme_constant_override("separation", int(ref * 0.008))
	lvl_vbox.add_child(lvl_title_row)
	lvl_title_row.add_child(UITheme.lucide_icon("star", int(ref * 0.030), _C_GOLD))
	var lvl_title := Label.new()
	lvl_title.text = "Level"
	lvl_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	UITheme.apply_label(lvl_title, _C_MID, int(ref * 0.024))
	lvl_title_row.add_child(lvl_title)
	var lvl_val_lbl := Label.new()
	lvl_val_lbl.text = "Lv. 1"
	UITheme.apply_label(lvl_val_lbl, _C_BROWN, int(ref * 0.030))
	lvl_title_row.add_child(lvl_val_lbl)
	_stat_labels["level_val"] = lvl_val_lbl

	var lvl_xp_lbl := Label.new()
	lvl_xp_lbl.text = "0 XP to next level"
	UITheme.apply_label(lvl_xp_lbl, _C_MID, int(ref * 0.020))
	lvl_vbox.add_child(lvl_xp_lbl)
	_stat_labels["level_xp_lbl"] = lvl_xp_lbl

	_stat_labels["level_vbox"] = lvl_vbox
	_add_level_bar(lvl_vbox, 0.0, ref)

	# ── Daily NIM Cap card ──────────────────────────────
	var cap_card := PanelContainer.new()
	cap_card.name = "CapCard"
	cap_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var cap_st := StyleBoxFlat.new()
	cap_st.bg_color = _C_CARD
	cap_st.border_color = _C_BORDER
	cap_st.set_border_width_all(2)
	cap_st.set_corner_radius_all(10)
	cap_card.add_theme_stylebox_override("panel", cap_st)
	_outer_vbox.add_child(cap_card)

	var cap_mc := _mpad(int(ref * 0.016))
	cap_card.add_child(cap_mc)

	var cap_vbox := VBoxContainer.new()
	cap_vbox.add_theme_constant_override("separation", int(ref * 0.006))
	cap_mc.add_child(cap_vbox)

	var cap_title_row := HBoxContainer.new()
	cap_title_row.add_theme_constant_override("separation", int(ref * 0.008))
	cap_vbox.add_child(cap_title_row)

	var nim_icon := TextureRect.new()
	nim_icon.texture = load("res://assets/items/nimiq_hexagon_item.png") as Texture2D
	nim_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	nim_icon.expand_mode  = TextureRect.EXPAND_IGNORE_SIZE
	nim_icon.texture_filter = Control.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	nim_icon.custom_minimum_size = Vector2(ic_s, ic_s)
	nim_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	cap_title_row.add_child(nim_icon)

	var cap_title := Label.new()
	cap_title.text = "Daily %s Earned" % _cur()
	cap_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	UITheme.apply_label(cap_title, _C_MID, int(ref * 0.024))
	cap_title.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	cap_title_row.add_child(cap_title)
	_stat_labels["cap_title"] = cap_title

	var cap_reset_lbl := Label.new()
	cap_reset_lbl.text = "Resets at midnight"
	UITheme.apply_label(cap_reset_lbl, _C_MID, int(ref * 0.020))
	cap_reset_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	cap_reset_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	cap_title_row.add_child(cap_reset_lbl)
	_stat_labels["cap_reset"] = cap_reset_lbl

	# Bar placeholder — filled in by _add_cap_bar
	_stat_labels["cap_vbox"]    = cap_vbox
	_stat_labels["cap_val_lbl"] = null  # created by _add_cap_bar
	_stat_labels["cap_pct_lbl"] = null
	_add_cap_bar(cap_vbox, 0.0, 0, 100, ref, false)

	# 2x2 grid — stats with hud icons. "platforms" swapped out for the login
	# streak (more interesting to players day-to-day) — also fixes the
	# awkward 5th-item orphan row this grid used to have (2 columns, 5
	# items = a lonely streak card by itself on its own row before).
	var stats_defs := [
		{"key": "games",     "icon": "gamepad-2", "label": "Games Played", "col": _C_ORANGE},
		{"key": "playtime",  "icon": "clock",     "label": "Play Time",    "col": _C_ORANGE},
		{"key": "kills",     "icon": "zap",       "label": "Kills",        "col": _C_ORANGE},
		{"key": "streak",    "icon": "calendar",  "label": "Login Streak", "col": _C_ORANGE},
	]

	var grid := GridContainer.new()
	grid.columns = 2
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", int(ref * 0.012))
	grid.add_theme_constant_override("v_separation", int(ref * 0.010))
	_outer_vbox.add_child(grid)

	for s in stats_defs:
		var card := PanelContainer.new()
		card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		# Safety net: label no longer wraps/clips itself (single line, natural
		# width) — clip_contents makes the card border crop it cleanly instead
		# of spilling into the next card, on the off chance a label+bigger-icon
		# combo is wider than the card on a narrow screen.
		card.clip_contents = true
		var card_st := StyleBoxFlat.new()
		card_st.bg_color = _C_CARD
		card_st.border_color = _C_BORDER
		card_st.set_border_width_all(2)
		card_st.set_corner_radius_all(10)
		card.add_theme_stylebox_override("panel", card_st)
		grid.add_child(card)

		var card_mc := _mpad(int(ref * 0.014))
		card.add_child(card_mc)

		var cv := VBoxContainer.new()
		cv.add_theme_constant_override("separation", int(ref * 0.004))
		card_mc.add_child(cv)

		var icon_row := HBoxContainer.new()
		icon_row.add_theme_constant_override("separation", int(ref * 0.008))
		# Was SHRINK_BEGIN (pinned to the card's top-left) — but the number
		# below it (val_lbl) is centered across the full card width, so the
		# "Games Played" label sat off to the side instead of centered above
		# its number. SHRINK_CENTER keeps the row hugging its own content
		# width (icon+label stay together, no stretching) but centers that
		# whole block horizontally, matching the centered number below it.
		icon_row.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		cv.add_child(icon_row)

		# Lucide icon — drawn via UITheme, color guaranteed. A bit bigger than
		# before (1.045 → 1.35x) per request, still keyed off `ref` so it
		# scales the same way across screen sizes.
		var icon_rect := UITheme.lucide_icon(s["icon"], int(ic_s * 1.35), _C_ORANGE)
		icon_row.add_child(icon_rect)

		var lbl := Label.new()
		lbl.text = s["label"]
		lbl.clip_text = false
		lbl.autowrap_mode = TextServer.AUTOWRAP_OFF   # single line, no wrap — was the vertical-text bug
		# 0.026 matches the standard secondary/caption label size used across
		# QuestPanel/LeaderboardPanel (most common size in the codebase) —
		# 0.017 was inconsistent with the rest of the UI and unreadably small.
		UITheme.apply_label(lbl, _C_MID, int(ref * 0.026))
		icon_row.add_child(lbl)

		var val_lbl := Label.new()
		val_lbl.text = "0"
		val_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		val_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		UITheme.apply_label(val_lbl, _C_ORANGE, fs_v)
		cv.add_child(val_lbl)
		_stat_labels[s["key"]] = val_lbl

	# ── Recent Games ────────────────────────────────────
	var sep_line := HSeparator.new()
	sep_line.add_theme_color_override("color", _C_SEP)
	_outer_vbox.add_child(sep_line)

	var recent_hdr := Label.new()
	recent_hdr.text = "Recent Games"
	UITheme.apply_label(recent_hdr, _C_BROWN, int(ref * 0.034))
	_outer_vbox.add_child(recent_hdr)

	var col_hdr := HBoxContainer.new()
	col_hdr.add_theme_constant_override("separation", int(ref * 0.006))
	_outer_vbox.add_child(col_hdr)
	col_hdr.add_child(_col_lbl("Date",     ref, 0.28, _C_MID, true))
	col_hdr.add_child(_col_lbl("Score",    ref, 0.28, _C_MID, true, HORIZONTAL_ALIGNMENT_RIGHT))
	col_hdr.add_child(_col_lbl("Duration", ref, 0.22, _C_MID, true, HORIZONTAL_ALIGNMENT_RIGHT))
	col_hdr.add_child(_col_lbl("Status",   ref, 0.22, _C_MID, true, HORIZONTAL_ALIGNMENT_RIGHT))

	var sep2 := HSeparator.new()
	sep2.add_theme_color_override("color", _C_SEP)
	_outer_vbox.add_child(sep2)

	_recent_root = VBoxContainer.new()
	_recent_root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_recent_root.add_theme_constant_override("separation", int(ref * 0.006))
	_outer_vbox.add_child(_recent_root)

	var loading := Label.new()
	loading.text = "Loading..."
	UITheme.apply_label(loading, _C_MID, int(ref * 0.026))
	loading.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_recent_root.add_child(loading)

	# ── Last Transactions ────────────────────────────────
	var sep_tx := HSeparator.new()
	sep_tx.add_theme_color_override("color", _C_SEP)
	_outer_vbox.add_child(sep_tx)

	var tx_hdr := Label.new()
	tx_hdr.text = "Last Transactions"
	UITheme.apply_label(tx_hdr, _C_BROWN, int(ref * 0.034))
	_outer_vbox.add_child(tx_hdr)

	_reward_root = VBoxContainer.new()
	_reward_root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_reward_root.add_theme_constant_override("separation", int(ref * 0.006))
	_outer_vbox.add_child(_reward_root)

	var tx_loading := Label.new()
	tx_loading.text = "Loading..."
	UITheme.apply_label(tx_loading, _C_MID, int(ref * 0.026))
	tx_loading.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_reward_root.add_child(tx_loading)

	UITheme.set_scroll_passthrough(_outer_vbox)


## Gold XP progress bar — same rounded-corner/resize-safe construction as
## _add_cap_bar below, just a fixed gold fill color and no "is_full" state
## (max level is handled by the caller passing pct=1.0 and the xp label
## text saying "Max level" instead of "X XP to next level").
func _add_level_bar(vbox: VBoxContainer, pct: float, ref: float) -> void:
	var fill_col := Color(0.820, 0.580, 0.100)  # gold — matches _C_GOLD used elsewhere in this file
	var bar_h    := int(ref * 0.022)
	const CORNER := 3

	var bar_outer := Control.new()
	bar_outer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar_outer.custom_minimum_size   = Vector2(0, bar_h)
	bar_outer.clip_contents         = true
	vbox.add_child(bar_outer)

	var bg := ColorRect.new()
	bg.color = Color(0.780, 0.650, 0.500)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bar_outer.add_child(bg)

	var fill := ColorRect.new()
	fill.color    = fill_col
	fill.position = Vector2(CORNER, CORNER)
	fill.size     = Vector2(0, bar_h - CORNER * 2)
	bar_outer.add_child(fill)

	var c_tl := ColorRect.new(); c_tl.color = _C_CARD
	var c_tr := ColorRect.new(); c_tr.color = _C_CARD
	var c_bl := ColorRect.new(); c_bl.color = _C_CARD
	var c_br := ColorRect.new(); c_br.color = _C_CARD
	for c in [c_tl, c_tr, c_bl, c_br]:
		c.size = Vector2(CORNER, CORNER)
		bar_outer.add_child(c)

	var _apply := func():
		var w := bar_outer.size.x
		if w <= 0: return
		fill.size.x  = maxf((w - CORNER * 2) * pct, 0.0)
		c_tl.position = Vector2(0,          0)
		c_bl.position = Vector2(0,          bar_h - CORNER)
		c_tr.position = Vector2(w - CORNER, 0)
		c_br.position = Vector2(w - CORNER, bar_h - CORNER)

	bar_outer.resized.connect(_apply)
	bar_outer.draw.connect(func():
		if bar_outer.size.x > 0: _apply.call()
	)
	bar_outer.queue_redraw()


func _add_cap_bar(vbox: VBoxContainer, pct: float, earned: int, cap_max: int, ref: float, is_full: bool) -> void:
	var fill_col := Color(0.820, 0.180, 0.120) if is_full else Color(0.318, 0.576, 0.224)
	var bar_h    := int(ref * 0.022)
	const CORNER := 3

	var bar_outer := Control.new()
	bar_outer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar_outer.custom_minimum_size   = Vector2(0, bar_h)
	bar_outer.clip_contents         = true
	vbox.add_child(bar_outer)

	var bg := ColorRect.new()
	bg.color = Color(0.780, 0.650, 0.500)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bar_outer.add_child(bg)

	var fill := ColorRect.new()
	fill.color    = fill_col
	fill.position = Vector2(CORNER, CORNER)
	fill.size     = Vector2(0, bar_h - CORNER * 2)
	bar_outer.add_child(fill)

	var c_tl := ColorRect.new(); c_tl.color = _C_CARD
	var c_tr := ColorRect.new(); c_tr.color = _C_CARD
	var c_bl := ColorRect.new(); c_bl.color = _C_CARD
	var c_br := ColorRect.new(); c_br.color = _C_CARD
	for c in [c_tl, c_tr, c_bl, c_br]:
		c.size = Vector2(CORNER, CORNER)
		bar_outer.add_child(c)

	var _apply := func():
		var w := bar_outer.size.x
		if w <= 0: return
		fill.size.x  = maxf((w - CORNER * 2) * pct, 0.0)
		c_tl.position = Vector2(0,          0)
		c_bl.position = Vector2(0,          bar_h - CORNER)
		c_tr.position = Vector2(w - CORNER, 0)
		c_br.position = Vector2(w - CORNER, bar_h - CORNER)

	bar_outer.resized.connect(_apply)
	bar_outer.draw.connect(func():
		if bar_outer.size.x > 0: _apply.call()
	)
	bar_outer.queue_redraw()

	var prog_hbox := HBoxContainer.new()
	vbox.add_child(prog_hbox)

	if _stat_labels.has("cap_title") and is_instance_valid(_stat_labels["cap_title"]):
		(_stat_labels["cap_title"] as Label).text = "Daily %s Earned" % _cur()
	var prog_lbl := Label.new()
	prog_lbl.text = "%d of %d %s" % [earned, cap_max, _cur()]
	prog_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	UITheme.apply_label(prog_lbl, _C_MID, int(ref * 0.024))
	prog_hbox.add_child(prog_lbl)

	var pct_lbl := Label.new()
	pct_lbl.text = "%d %s" % [int(pct * cap_max), _cur()] if not is_full else "FULL"
	UITheme.apply_label(pct_lbl, Color(0.820, 0.180, 0.120) if is_full else _C_BROWN, int(ref * 0.024))
	prog_hbox.add_child(pct_lbl)


static func _warm_btn(btn: Button, r: float = 8.0) -> void:
	var ri := int(r)
	var sn := StyleBoxFlat.new(); var sh := StyleBoxFlat.new(); var sp := StyleBoxFlat.new(); var sd := StyleBoxFlat.new()
	for s in [sn, sh, sp, sd]:
		s.corner_radius_top_left = ri; s.corner_radius_top_right = ri
		s.corner_radius_bottom_left = ri; s.corner_radius_bottom_right = ri
	sn.bg_color = Color(0.780, 0.380, 0.120)
	sh.bg_color = Color(0.820, 0.450, 0.160)
	sp.bg_color = Color(0.640, 0.300, 0.080)
	# BUG FIX: no "disabled" stylebox was set — a disabled button fell back
	# to Godot's raw default grey panel, clashing with the warm theme.
	sd.bg_color = Color(0.720, 0.660, 0.580)
	btn.add_theme_stylebox_override("normal",   sn)
	btn.add_theme_stylebox_override("hover",    sh)
	btn.add_theme_stylebox_override("pressed",  sp)
	btn.add_theme_stylebox_override("disabled", sd)
	btn.add_theme_color_override("font_color",         Color(0.957, 0.898, 0.800))
	btn.add_theme_color_override("font_hover_color",   Color(1.0, 1.0, 1.0))
	btn.add_theme_color_override("font_pressed_color", Color(0.957, 0.898, 0.800))
	btn.add_theme_color_override("font_disabled_color", Color(0.480, 0.420, 0.360))


static func _warm_ghost_btn(btn: Button, r: float = 8.0) -> void:
	var ri := int(r)
	var sn := StyleBoxFlat.new(); var sh := StyleBoxFlat.new(); var sp := StyleBoxFlat.new()
	for s in [sn, sh, sp]:
		s.corner_radius_top_left = ri; s.corner_radius_top_right = ri
		s.corner_radius_bottom_left = ri; s.corner_radius_bottom_right = ri
	sn.bg_color = Color(0, 0, 0, 0)
	sn.border_color = Color(0.700, 0.520, 0.340); sn.set_border_width_all(1)
	sh.bg_color = Color(0.700, 0.520, 0.340, 0.18)
	sh.border_color = Color(0.780, 0.380, 0.120); sh.set_border_width_all(1)
	sp.bg_color = Color(0.700, 0.520, 0.340, 0.28)
	sp.border_color = Color(0.780, 0.380, 0.120); sp.set_border_width_all(1)
	btn.add_theme_stylebox_override("normal",  sn)
	btn.add_theme_stylebox_override("hover",   sh)
	btn.add_theme_stylebox_override("pressed", sp)
	btn.add_theme_color_override("font_color",         Color(0.220, 0.130, 0.060))
	btn.add_theme_color_override("font_hover_color",   Color(0.780, 0.380, 0.120))
	btn.add_theme_color_override("font_pressed_color", Color(0.640, 0.300, 0.080))


## Small circular icon button for inline row actions (e.g. "watch replay").
## Outlined terracotta at rest, fills solid on hover/press — mirrors the
## replay button in LeaderboardPanel so the same action looks the same
## everywhere it appears, instead of a plain-modulated ghost button.
static func _replay_icon_btn(btn: Button, size: int) -> void:
	btn.custom_minimum_size = Vector2(size, size)
	var ri := size / 2
	var sn := StyleBoxFlat.new(); var sh := StyleBoxFlat.new(); var sp := StyleBoxFlat.new()
	for s in [sn, sh, sp]:
		s.set_corner_radius_all(ri)
	sn.bg_color = Color(0, 0, 0, 0)
	sn.border_color = _C_ORANGE; sn.set_border_width_all(2)
	sh.bg_color = _C_ORANGE
	sh.border_color = _C_ORANGE; sh.set_border_width_all(2)
	sp.bg_color = Color(0.640, 0.300, 0.080)
	sp.border_color = Color(0.640, 0.300, 0.080); sp.set_border_width_all(2)
	btn.add_theme_stylebox_override("normal",  sn)
	btn.add_theme_stylebox_override("hover",   sh)
	btn.add_theme_stylebox_override("pressed", sp)
	btn.add_theme_stylebox_override("focus",   sn)
	btn.add_theme_color_override("icon_normal_color",  _C_ORANGE)
	btn.add_theme_color_override("icon_hover_color",   _C_BG)
	btn.add_theme_color_override("icon_pressed_color", _C_BG)
	btn.add_theme_color_override("font_color",         _C_ORANGE)
	btn.add_theme_color_override("font_hover_color",   _C_BG)
	btn.add_theme_color_override("font_pressed_color", _C_BG)
	btn.tooltip_text = "Watch replay"
	btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND


## Shrinks/grows the panel to fit whatever's currently in _outer_vbox instead
## of always reserving the same tall fixed box — see the _pc/_panel_pad/etc.
## member doc comment above for why. Call this once after populating
## _outer_vbox's content changes (not-auth toggle, recent games, rewards).
## Async: waits a frame so the freshly-added children have real minimum sizes
## before measuring — fire-and-forget from callers (`_fit_panel_height()`
## with no `await`).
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


func _mpad(m: int) -> MarginContainer:
	var mc := MarginContainer.new()
	mc.add_theme_constant_override("margin_left",   m)
	mc.add_theme_constant_override("margin_right",  m)
	mc.add_theme_constant_override("margin_top",    m)
	mc.add_theme_constant_override("margin_bottom", m)
	return mc


func _col_lbl(txt: String, ref: float, ratio: float, col: Color, bold: bool,
			  align: int = HORIZONTAL_ALIGNMENT_LEFT) -> Label:
	var lbl := Label.new()
	lbl.text = txt
	UITheme.apply_label(lbl, col, int(ref * (0.026 if bold else 0.024)))
	lbl.size_flags_horizontal    = Control.SIZE_EXPAND_FILL
	lbl.size_flags_stretch_ratio = ratio
	lbl.horizontal_alignment     = align
	lbl.clip_text = true
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return lbl


# ---------------------------------------------------------------------------
# DATA
# ---------------------------------------------------------------------------

func _refresh() -> void:
	print("[STATS] _refresh called — player_id=%s auth=%s" % [_player_id, ("set" if _auth_token != "" else "empty")])
	if _auth_token == "":
		# Not connected — show connect box, hide stat cards
		if is_instance_valid(_no_auth_box):
			_no_auth_box.visible = true
		for k in _stat_labels:
			var n = _stat_labels[k]
			if n is Label:
				n.text = "0"
		if is_instance_valid(_recent_root):
			for c in _recent_root.get_children():
				c.queue_free()
		_fit_panel_height()
		return

	# Connected — hide connect box
	if is_instance_valid(_no_auth_box):
		_no_auth_box.visible = false
	_fit_panel_height()

	for k in _stat_labels:
		var n = _stat_labels[k]
		if n is Label:
			n.text = "?"

	var url := BACKEND_URL + "/backend/stats"
	if _player_id != "" and _player_id != "Guest":
		url += "?player_id=" + _player_id.uri_encode()

	if is_instance_valid(_http) and _http.get_http_client_status() == HTTPClient.STATUS_DISCONNECTED:
		var headers : PackedStringArray = []
		headers.append("Authorization: Bearer " + _auth_token)
		_http.request(ApiConfig.sign_url(url), headers)

	# Fetch reward history
	if _player_id != "" and _player_id != "Guest":
		if not is_instance_valid(_http_rewards):
			_http_rewards = HTTPRequest.new()
			add_child(_http_rewards)
			_http_rewards.request_completed.connect(ApiConfig.check_clock_skew)
			_http_rewards.request_completed.connect(_on_rewards_response)
		if _http_rewards.get_http_client_status() == HTTPClient.STATUS_DISCONNECTED:
			var rurl := BACKEND_URL + "/backend/rewards/history?player_id=" + _player_id.uri_encode()
			_http_rewards.request(ApiConfig.sign_url(rurl), PackedStringArray(["Authorization: Bearer " + _auth_token]))


func _on_stats_response(_result: int, response_code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	# BUG FIX: "Lambda capture at index 0 was freed" — this fires as a
	# connected named-method callback rather than a lambda, but StatsPanel
	# (self) and/or _http can still be freed mid-flight (panel closed/
	# queue_free'd, or a window-resize rebuild) before the response lands.
	if not is_instance_valid(_http): return
	print("[STATS] response code=%d" % response_code)
	if response_code != 200:
		for k in _stat_labels:
			var n = _stat_labels[k]
			if n is Label:
				n.text = "?"
		Toast.network_error("stats code=%d" % response_code)
		return

	var json := JSON.new()
	if json.parse(body.get_string_from_utf8()) != OK:
		return
	var data = json.get_data()
	if typeof(data) != TYPE_DICTIONARY:
		return

	var game_url_val := str(data.get("game_url", ""))
	if game_url_val != "":
		ApiConfig.set_game_url(game_url_val)

	_best_replay_session_id = str(data.get("best_session_id", ""))

	if _stat_labels.has("best"):
		_stat_labels["best"].text = str(int(data.get("best_score", 0)))
	if _stat_labels.has("games"):
		_stat_labels["games"].text = str(int(data.get("total_games", 0)))
	if _stat_labels.has("kills"):
		_stat_labels["kills"].text = str(int(data.get("total_kills", 0)))
	if _stat_labels.has("streak"):
		_stat_labels["streak"].text = str(int(data.get("streak", 0)))
	# Total play time: ticks → m/s
	var total_ticks : int = int(data.get("total_ticks", 0))
	if _stat_labels.has("playtime"):
		if total_ticks > 0:
			var ts2 := total_ticks / 60
			_stat_labels["playtime"].text = "%dm %02ds" % [ts2 / 60, ts2 % 60] if ts2 >= 60 else "%ds" % ts2
		else:
			_stat_labels["playtime"].text = "0"

	# ── Daily cap ────────────────────────────────────────
	var cap_data = data.get("daily_cap", null)
	if cap_data is Dictionary:
		var earned  : float = float(cap_data.get("daily_earned",     0.0))
		var cap_max : float = float(cap_data.get("daily_cap",        100.0))
		var is_full : bool  = bool(cap_data.get("daily_cap_full",    false))
		var reset_at: int   = int(cap_data.get("daily_cap_reset_at", 0))
		var pct     : float = clampf(earned / maxf(cap_max, 1.0), 0.0, 1.0)

		if _stat_labels.has("cap_reset") and reset_at > 0:
			var now_ts    : int = int(Time.get_unix_time_from_system())  # determinism-ok: UI "resets in Xh" label only
			var secs_left : int = reset_at - now_ts
			if secs_left > 3600:
				_stat_labels["cap_reset"].text = "Resets in %dh" % (secs_left / 3600)
			elif secs_left > 60:
				_stat_labels["cap_reset"].text = "Resets in %dm" % (secs_left / 60)
			else:
				_stat_labels["cap_reset"].text = "Resets soon"

		# Redraw the bar
		if _stat_labels.has("cap_vbox") and is_instance_valid(_stat_labels["cap_vbox"]):
			var cvbox : VBoxContainer = _stat_labels["cap_vbox"]
			# Clear previous bar rows (except the title row — that's index 0)
			for i in range(cvbox.get_child_count() - 1, 0, -1):
				cvbox.get_child(i).queue_free()
			var ref2 : float = minf(minf(get_viewport().get_visible_rect().size.x,
				get_viewport().get_visible_rect().size.y), GameConstants.VW)
			_add_cap_bar(cvbox, pct, int(earned), int(cap_max), ref2, is_full)

	# ── Level / XP ──────────────────────────────────────
	var level    : int = int(data.get("level", 1))
	var xp_into  : int = int(data.get("xp_into_level", 0))
	var xp_next  : int = int(data.get("xp_for_next_level", 0))
	if _stat_labels.has("level_val"):
		_stat_labels["level_val"].text = "Lv. %d" % level
	if _stat_labels.has("level_xp_lbl"):
		_stat_labels["level_xp_lbl"].text = ("%d XP to next level" % (xp_next - xp_into)) if xp_next > 0 else "Max level"
	if _stat_labels.has("level_vbox") and is_instance_valid(_stat_labels["level_vbox"]):
		var lvbox : VBoxContainer = _stat_labels["level_vbox"]
		# Bar is child index 2 (title row=0, xp label=1, bar=2) — drop and
		# redraw it same as _add_cap_bar's redraw block above.
		if lvbox.get_child_count() > 2:
			lvbox.get_child(2).queue_free()
		var lvl_pct : float = 1.0 if xp_next <= 0 else clampf(float(xp_into) / float(xp_next), 0.0, 1.0)
		var ref3 : float = minf(minf(get_viewport().get_visible_rect().size.x,
			get_viewport().get_visible_rect().size.y), GameConstants.VW)
		_add_level_bar(lvbox, lvl_pct, ref3)

	var recent_games = data.get("recent_games", [])
	if typeof(recent_games) != TYPE_ARRAY:
		recent_games = []
	_build_recent(recent_games)


func _on_rewards_response(_result: int, response_code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	# BUG FIX: "Lambda capture at index 0 was freed" — named-method callback,
	# but StatsPanel (self) and/or _http_rewards can still be freed mid-flight
	# (panel closed/queue_free'd, or a window-resize rebuild) before the
	# response lands.
	if not is_instance_valid(_http_rewards): return
	if not is_instance_valid(_reward_root):
		return
	for c in _reward_root.get_children():
		c.queue_free()
	if response_code != 200:
		var err_lbl := Label.new()
		err_lbl.text = "Failed to load transactions."
		UITheme.apply_label(err_lbl, _C_MID, int(minf(minf(get_viewport().get_visible_rect().size.x, get_viewport().get_visible_rect().size.y), GameConstants.VW) * 0.026))
		err_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_reward_root.add_child(err_lbl)
		UITheme.set_scroll_passthrough(_outer_vbox)
		return
	var json := JSON.new()
	if json.parse(body.get_string_from_utf8()) != OK:
		return
	var data : Dictionary = json.get_data() if json.get_data() is Dictionary else {}
	_build_rewards(data.get("rewards", []))


func _build_rewards(rewards: Array) -> void:
	if not is_instance_valid(_reward_root):
		return
	for c in _reward_root.get_children():
		c.queue_free()

	var ref := minf(minf(
		get_viewport().get_visible_rect().size.x,
		get_viewport().get_visible_rect().size.y), GameConstants.VW)

	if rewards.is_empty():
		var lbl := Label.new()
		lbl.text = "No transactions yet."
		UITheme.apply_label(lbl, _C_MID, int(ref * 0.026))
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_reward_root.add_child(lbl)
		UITheme.set_scroll_passthrough(_outer_vbox)
		_fit_panel_height()
		return

	for rw in rewards:
		var status : String = rw.get("status", "")
		var amount : float  = float(rw.get("amount_nim", 0.0))
		var reason : String = rw.get("reason", "")
		var tx_hash: String = rw.get("tx_hash", "")
		var ts     : int    = int(rw.get("sent_at", rw.get("created_at", 0)))

		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", int(ref * 0.008))
		_reward_root.add_child(row)

		# Status icon
		var dot_icon := "check-circle"
		var dot_col  := _C_GREEN
		match status:
			"sent":
				dot_icon = "check-circle"
				dot_col  = _C_GREEN
			"pending":
				dot_icon = "clock"
				dot_col  = Color(0.820, 0.680, 0.100)
			"failed":
				dot_icon = "x-circle"
				dot_col  = Color(0.820, 0.180, 0.120)
			"no_wallet":
				dot_icon = "wallet"
				dot_col  = _C_MID
		row.add_child(UITheme.lucide_icon(dot_icon, int(ref * 0.028), dot_col))

		# Date
		var date_lbl := Label.new()
		# BUG FIX: was UTC-based, but the backend's daily period boundary is
		# UTC+3 (see LeaderboardPanel.gd's matching fix) — shift by +3h so
		# match dates/hours shown here agree with which day the backend
		# actually counted the score under.
		var dt := Time.get_datetime_dict_from_unix_time(ts + 3 * 3600)
		date_lbl.text = "%02d.%02d %02d.%02d" % [dt.month, dt.day, dt.hour, dt.minute]
		UITheme.apply_label(date_lbl, _C_MID, int(ref * 0.024))
		date_lbl.custom_minimum_size.x = ref * 0.28
		date_lbl.clip_text = true
		row.add_child(date_lbl)

		# Amount
		var amt_lbl := Label.new()
		amt_lbl.text = ("%.5f NIM" % amount) if _is_nimiq_mode() else ("%d Coins" % int(roundf(amount)))
		UITheme.apply_label(amt_lbl, _C_ORANGE, int(ref * 0.026))
		amt_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(amt_lbl)

		# TX link or status
		if tx_hash != "":
			var tx_btn := Button.new()
			tx_btn.text = "TX"
			tx_btn.custom_minimum_size = Vector2(int(ref * 0.12), 0)
			_warm_btn(tx_btn, 6)
			tx_btn.add_theme_font_size_override("font_size", int(ref * 0.022))
			var h := tx_hash
			tx_btn.pressed.connect(func():
				UITheme.confirm_external_link(self, "https://nimiq.watch/#" + h, ref)
			)
			row.add_child(tx_btn)
		else:
			var st_lbl := Label.new()
			st_lbl.text = status
			UITheme.apply_label(st_lbl, dot_col, int(ref * 0.022))
			st_lbl.custom_minimum_size.x = ref * 0.12
			st_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			row.add_child(st_lbl)

		var sep_r := HSeparator.new()
		sep_r.add_theme_color_override("color", _C_SEP)
		_reward_root.add_child(sep_r)

	UITheme.set_scroll_passthrough(_outer_vbox)
	_fit_panel_height()


func _build_recent(games: Array) -> void:
	if not is_instance_valid(_recent_root):
		return
	for c in _recent_root.get_children():
		c.queue_free()

	var ref := minf(minf(
		get_viewport().get_visible_rect().size.x,
		get_viewport().get_visible_rect().size.y), GameConstants.VW)

	if games.is_empty():
		var lbl := Label.new()
		lbl.text = "No games played yet."
		UITheme.apply_label(lbl, _C_MID, int(ref * 0.026))
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_recent_root.add_child(lbl)
		UITheme.set_scroll_passthrough(_outer_vbox)
		_fit_panel_height()
		return

	for i in games.size():
		var g          : Dictionary = games[i]
		var score      : int        = int(g.get("server_score", 0))
		var ticks      : int        = int(g.get("ticks", 0))
		var ts         : int        = int(g.get("submitted_at", 0))
		var flagged    : bool       = bool(g.get("flagged", false))
		var session_id : String     = g.get("session_id", "")

		var row_pc := PanelContainer.new()
		row_pc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var row_st := StyleBoxFlat.new()
		row_st.bg_color = _C_CARD
		row_st.border_color = _C_BORDER
		row_st.set_border_width_all(1)
		row_st.set_corner_radius_all(8)
		row_pc.add_theme_stylebox_override("panel", row_st)
		_recent_root.add_child(row_pc)

		var row_mc := _mpad(int(ref * 0.010))
		row_pc.add_child(row_mc)

		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", int(ref * 0.006))
		row_mc.add_child(row)

		var date_str := "--"
		if ts > 0:
			# BUG FIX: same UTC vs UTC+3 mismatch as the row above / LeaderboardPanel.gd.
			var dt := Time.get_datetime_dict_from_unix_time(ts + 3 * 3600)
			date_str = "%02d.%02d %02d.%02d" % [dt.day, dt.month, dt.hour, dt.minute]
		row.add_child(_col_lbl(date_str, ref, 0.28, _C_MID, false))

		var score_col := Color(0.820, 0.180, 0.120) if flagged else _C_BROWN
		var score_lbl := _col_lbl(("F " if flagged else "") + str(score), ref, 0.28, score_col, score == 0 or not flagged, HORIZONTAL_ALIGNMENT_RIGHT)
		if score > 0 and not flagged:
			UITheme.apply_label(score_lbl, _C_BROWN, int(ref * 0.026))
		row.add_child(score_lbl)

		var dur_str := "--"
		if ticks > 0:
			dur_str = "%ds" % (ticks / 60)
		row.add_child(_col_lbl(dur_str, ref, 0.22, _C_MID, false, HORIZONTAL_ALIGNMENT_RIGHT))

		var status_txt := "OK"
		var status_col := _C_GREEN
		if flagged:
			status_txt = "FLAG"
			status_col = Color(0.820, 0.180, 0.120)
		row.add_child(_col_lbl(status_txt, ref, 0.22, status_col, false, HORIZONTAL_ALIGNMENT_RIGHT))

		if session_id != "" and not flagged:
			var watch_btn := Button.new()
			watch_btn.text = ""
			var _wic_path : String = UITheme.get_theme_assets().get("icon_play", "")
			var w_size := int(ref * 0.056)
			if ResourceLoader.exists(_wic_path):
				watch_btn.icon = load(_wic_path)
				watch_btn.expand_icon = true
				watch_btn.icon_alignment          = HORIZONTAL_ALIGNMENT_CENTER
				watch_btn.vertical_icon_alignment = VERTICAL_ALIGNMENT_CENTER
				watch_btn.add_theme_constant_override("icon_max_width", int(w_size * 0.5))
			else:
				watch_btn.text = "▶"
				watch_btn.add_theme_font_size_override("font_size", int(ref * 0.020))
			watch_btn.size_flags_horizontal = Control.SIZE_SHRINK_END
			_replay_icon_btn(watch_btn, w_size)
			row.add_child(watch_btn)
			var sid_cap := session_id
			watch_btn.pressed.connect(func(): _fetch_and_watch(sid_cap, watch_btn))

			# Copy/share a direct link to this run's replay (ApiConfig.replay_url)
			# so the viewer can send it on, same Web Share/clipboard path as
			# Main.gd's Share Score button and VSPanel's invite link.
			var link_btn := Button.new()
			link_btn.visible = false
			link_btn.text = ""
			# BUG FIX: "link-2.png" isn't actually present in the exported
			# lucide icon set, so this always fell through to the emoji
			# fallback below — and unlike the desktop editor (which
			# substitutes a system emoji font for missing glyphs), the
			# web/HTML5 export has no emoji glyph support at all, so "🔗"
			# rendered as a broken/missing glyph there specifically (this is
			# why it looked fine everywhere except web). Try a couple of
			# plausible lucide filenames, and if none exist, fall back to a
			# plain "LINK" text label instead of an emoji — that always
			# renders through the same font-fallback chain
			# UITheme._apply_pixel_font sets up for every other label.
			var _link_candidates : Array[String] = ["link-2", "link", "external-link"]
			var _link_ic := ""
			for _cand in _link_candidates:
				var _p : String = UITheme.LUCIDE_PATH + _cand + ".png"
				if ResourceLoader.exists(_p):
					_link_ic = _p
					break
			if _link_ic != "":
				link_btn.icon = load(_link_ic)
				link_btn.expand_icon = true
				link_btn.icon_alignment          = HORIZONTAL_ALIGNMENT_CENTER
				link_btn.vertical_icon_alignment = VERTICAL_ALIGNMENT_CENTER
				link_btn.add_theme_constant_override("icon_max_width", int(w_size * 0.5))
			else:
				link_btn.text = "LINK"
				UITheme._apply_pixel_font(link_btn)
				link_btn.add_theme_font_size_override("font_size", int(ref * 0.016))
			link_btn.size_flags_horizontal = Control.SIZE_SHRINK_END
			_replay_icon_btn(link_btn, w_size)
			link_btn.tooltip_text = "Copy replay link"
			row.add_child(link_btn)
			# DISABLED: link_btn.pressed.connect(func(): _share_replay_link(sid_cap))
		else:
			var spacer := Control.new()
			spacer.custom_minimum_size = Vector2(int(ref * 0.056 * 2 + ref * 0.006), 0)
			spacer.size_flags_horizontal = Control.SIZE_SHRINK_END
			row.add_child(spacer)

	UITheme.set_scroll_passthrough(_outer_vbox)
	_fit_panel_height()


# ---------------------------------------------------------------------------
# REPLAY FETCH
# ---------------------------------------------------------------------------

## Copies/shares a run's replay link (ApiConfig.replay_url) so the viewer
## can send it on directly — same Web Share API / clipboard-fallback path
## VSPanel's invite link and Main.gd's Share Score button already use.
func _share_replay_link(session_id: String) -> void:
	if session_id == "":
		return
	var url := ApiConfig.replay_url(session_id)
	ApiConfig.share_link("Watch this replay:", url)


func _fetch_and_watch(session_id: String, btn: Button) -> void:
	if _auth_token == "":
		return
	btn.disabled = true
	btn.icon = null
	btn.text = ".."

	var http := HTTPRequest.new()
	http.timeout = 10.0
	add_child(http)

	# BUG FIX: "Lambda capture at index 0 was freed" — StatsPanel (self) or
	# this http node can be freed mid-flight (panel closed/queue_free'd, or a
	# window-resize rebuild) before the response lands.
	var _alive : WeakRef = weakref(self)
	http.request_completed.connect(ApiConfig.check_clock_skew)
	http.request_completed.connect(func(result, code, _h, body):
		if not is_instance_valid(http): return
		http.queue_free()
		if _alive.get_ref() == null: return
		if not is_instance_valid(btn):
			return
		btn.disabled = false
		btn.text = ""
		var _wip : String = UITheme.get_theme_assets().get("icon_play", "")
		if ResourceLoader.exists(_wip): btn.icon = load(_wip); btn.expand_icon = true
		else: btn.text = "PLAY"

		if result != HTTPRequest.RESULT_SUCCESS or code != 200:
			Toast.network_error("stats_replay code=%d" % code)
			return

		var j := JSON.new()
		if j.parse(body.get_string_from_utf8()) != OK:
			return
		var data = j.get_data()
		if typeof(data) != TYPE_DICTIONARY:
			return

		var seed_str : String = str(data.get("seed", "0"))
		var seed     : int    = int(seed_str)
		var log_b64  : String = data.get("replay_log", "")
		var char_idx : int    = int(data.get("char", 0))
		var gyro_active : bool = bool(data.get("gyro_active", false))
		var nickname : String = data.get("nickname", "")
		var player_seed : int = int(str(data.get("player_seed", "0")))

		if log_b64 == "":
			return

		var log_bytes := Marshalls.base64_to_raw(log_b64)
		if log_bytes.is_empty():
			return

		var cos_v = data.get("cosmetics", {})
		var cos_d : Dictionary = cos_v if cos_v is Dictionary else {}
		emit_signal("replay_requested", seed, log_bytes, char_idx, nickname, player_seed, gyro_active, cos_d)
		hide_panel.call_deferred()
	)

	var url     := BACKEND_URL + "/backend/replay/" + session_id.uri_encode()
	var headers := PackedStringArray(["Authorization: Bearer " + _auth_token])
	http.request(ApiConfig.sign_url(url), headers)


# ---------------------------------------------------------------------------
# SHOW / HIDE
# ---------------------------------------------------------------------------

func show_panel() -> void:
	# Keep hidden controls out of the initial mobile frame.
	if not is_instance_valid(_panel_ctrl):
		_build_ui()
	if is_instance_valid(_anim_tween): _anim_tween.kill()
	show()
	# See UITheme.refresh_mouse_hover() doc comment — fixes wheel scroll not
	# working until the mouse is clicked inside the panel after opening it.
	UITheme.refresh_mouse_hover(self)
	_refresh()
	if is_instance_valid(_panel_ctrl):
		# BUG FIX ("panel pops in from the top-left corner") — see VSPanel.gd's
		# show_panel() doc comment for the full explanation. Same fix here.
		_panel_ctrl.pivot_offset = _panel_ctrl.size * 0.5
		_panel_ctrl.modulate.a = 0.0
		_panel_ctrl.scale      = Vector2(0.90, 0.90)
		_anim_tween = create_tween()
		if _anim_tween:
			_anim_tween.set_parallel(true)
			_anim_tween.tween_property(_panel_ctrl, "modulate:a", 1.0,        0.20).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
			_anim_tween.tween_property(_panel_ctrl, "scale",      Vector2.ONE, 0.20).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)


func hide_panel() -> void:
	if is_instance_valid(_anim_tween): _anim_tween.kill()
	# BUG FIX: hide() used to only run inside a tween.chain().tween_callback()
	# fired after the fade-out finished. If hide_panel() got called again
	# before that fired, .kill() above stops the tween WITHOUT running its
	# chained callback, so hide() never ran — this CanvasLayer (with its
	# full-rect, input-blocking dim layer) stayed stuck on top of the lobby.
	# Fix: hide immediately/synchronously, treat the fade as pure decoration.
	hide()
	if is_instance_valid(_panel_ctrl):
		_panel_ctrl.modulate.a = 1.0
		_panel_ctrl.scale      = Vector2.ONE
