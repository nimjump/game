extends CanvasLayer
## CustomizePanel.gd — Server-Authoritative Inventory, Wardrobe with Live Animated
## Character Dress-Up Preview, Unlockable Characters & Juicy Treasure Chest Opening UI.

signal closed
signal cosmetics_changed(equipped: Dictionary)
signal character_changed(char_idx: int)
signal profile_updated(profile: Dictionary)

var BACKEND_URL : String = ApiConfig.base_url()
const UITheme := preload("res://scripts/UITheme.gd")

const _COL_ICON      := Color(0.780, 0.380, 0.120)
const _COL_TEXT_DARK := Color(0.220, 0.130, 0.060)
const _COL_TEXT_MID  := Color(0.480, 0.340, 0.200)
const _COL_GREEN     := Color(0.180, 0.560, 0.240)
const _COL_GOLD      := Color(0.860, 0.580, 0.060)

const TABS : Array[String] = ["chests", "chars", "hat", "glasses", "outfit", "shoes"]
const TAB_LABELS := {
	"chests":  "Chests",
	"chars":   "Heroes",
	"hat":     "Hats",
	"glasses": "Glasses",
	"outfit":  "Outfits",
	"shoes":   "Shoes",
}

const RARITY_COLORS := {
	"common":    Color(0.45, 0.48, 0.54),
	"rare":      Color(0.16, 0.52, 0.85),
	"epic":      Color(0.58, 0.24, 0.82),
	"legendary": Color(0.88, 0.58, 0.06),
}

const _TEX_CHEST_CLOSED := preload("res://assets/items/treasure_chest.png")
const _TEX_CHEST_OPEN   := preload("res://assets/items/treasure_chest_open.png")
const _TEX_NIM          := preload("res://assets/items/nimiq_hexagon_item.png")
const _TEX_STAR         := preload("res://assets/items/powerup_star.png")

var _player_id      : String = ""
var _auth_token     : String = ""
var _main_node      : Node   = null

var _panel_ctrl     : Control
var _scroll         : ScrollContainer
var _view_root      : VBoxContainer
var _anim_tween     : Tween = null
var _pc             : PanelContainer = null
var _content_mc     : MarginContainer = null
var _hdr_mc         : MarginContainer = null
var _showcase_mc    : MarginContainer = null
var _tabs_mc        : MarginContainer = null
var _sep_rect       : Control = null
var _sep2_rect      : Control = null
var _panel_pad      : float = 0.0
var _panel_max_h    : float = 0.0
var _panel_min_h    : float = 0.0
var _height_tween   : Tween = null

var _characters     : Array = []
var _catalog        : Array = []
var _unlocked_chars : Array = [0]
var _selected_char  : int = 0
var _owned          : Array = []
var _shards         : Dictionary = {}
var _equipped       : Dictionary = {}
var _chests         : int = 0
var _nim_balance    : int = 0
var _active_tab     : String = "chars"
var _loaded         : bool = false
var _opening_chest  : bool = false
var _last_reward    : Dictionary = {}
var _reward_just_revealed : bool = false

const _SHARDS_REQ_COS := {"common": 3, "rare": 5, "epic": 8, "legendary": 12}
const _SHARDS_REQ_CHR := {"common": 3, "rare": 6, "epic": 10, "legendary": 14}

# ── Live Dress-Up Preview State ──
var _preview_char       : int = -1
var _preview_cosmetics  : Dictionary = {}
var _preview_label_txt  : String = ""
var _preview_puppet     : Control = null
var _preview_stage_sz   : float = 120.0
var _preview_layers     : Dictionary = {}  # "bunny", "shoes", "outfit", "glasses", "hat" -> TextureRect
var _preview_hero_lbl   : Label = null
var _preview_gear_lbl   : Label = null
var _preview_reset_btn  : Button = null
var _preview_t          : float = 0.0

var _title_lbl      : Label
var _sub_status_lbl : Label
var _tab_buttons    : Dictionary = {}

# Animated chest radial aura for _render_chests_tab
class _ChestBurstAura extends Control:
	var anim_t : float = 0.0
	var burst_strength : float = 0.0
	var is_open : bool = false
	var _draw_accum : float = 0.0

	func _process(delta: float) -> void:
		if not is_visible_in_tree():
			return
		anim_t += delta
		_draw_accum += delta
		if _draw_accum >= 0.04:
			_draw_accum = 0.0
			queue_redraw()

	func _draw() -> void:
		var c := size * 0.5
		var base_r := minf(size.x, size.y) * 0.44
		var ray_col := Color(1.0, 0.86, 0.34, 0.22 + burst_strength * 0.30) if is_open else Color(1.0, 0.78, 0.24, 0.14 + burst_strength * 0.28)
		draw_circle(c, base_r * (0.95 + 0.06 * sin(anim_t * 3.4)), Color(ray_col.r, ray_col.g, ray_col.b, ray_col.a * 0.45))
		var rays := 10
		for i in rays:
			var a := anim_t * (0.7 if not is_open else 0.9) + float(i) * (TAU / float(rays))
			var len_r := base_r * (1.02 + 0.12 * sin(anim_t * 4.5 + float(i)))
			var w := 0.12
			var p1 := c + Vector2(cos(a - w), sin(a - w)) * len_r
			var p2 := c + Vector2(cos(a + w), sin(a + w)) * len_r
			draw_colored_polygon(PackedVector2Array([c, p1, p2]), ray_col)


func setup(player_id: String, main_ref: Node = null) -> void:
	_player_id = player_id
	_main_node = main_ref
	_build_ui()
	hide()


func set_player_id(player_id: String) -> void:
	_player_id = player_id


func set_auth_token(token: String) -> void:
	_auth_token = token


func _is_nimiq_mode() -> bool:
	if is_instance_valid(_main_node) and _main_node.has_method("_is_nimiq_mode"):
		return bool(_main_node.call("_is_nimiq_mode"))
	return _player_id.begins_with("NQ")


func _cur() -> String:
	return "NIM" if _is_nimiq_mode() else "Coins"


func apply_profile(profile: Dictionary) -> void:
	if profile.is_empty():
		return
	var uc = profile.get("unlocked_chars", [0])
	if uc is Array and not uc.is_empty():
		_unlocked_chars = uc
	_selected_char = int(profile.get("selected_char", _selected_char))
	var ow = profile.get("owned_cosmetics", [])
	if ow is Array:
		_owned = ow
	var sh = profile.get("shards", {})
	if sh is Dictionary:
		_shards = sh
	var eq = profile.get("equipped", {})
	if eq is Dictionary:
		_equipped = eq
	_chests = int(profile.get("chests", _chests))
	_nim_balance = int(profile.get("nim_balance", _nim_balance))
	_update_header_badges()
	_refresh_dressup_showcase()


func refresh() -> void:
	_fetch_inventory()


func _play_sfx(name_str: String) -> void:
	if is_instance_valid(_main_node) and _main_node.has_method("play_sfx"):
		_main_node.call("play_sfx", name_str)


func _as_array(v) -> Array:
	return v if v is Array else []


func _process(_delta: float) -> void:
	if not visible:
		return
	if is_instance_valid(_preview_puppet):
		_preview_puppet.position = Vector2.ZERO
		_preview_puppet.scale = Vector2.ONE


func show_panel(initial_tab: String = "") -> void:
	if initial_tab != "" and TABS.has(initial_tab):
		_active_tab = initial_tab
	elif _chests > 0 and _active_tab == "chars" and not _loaded:
		_active_tab = "chests"
	_last_reward = {}
	_reward_just_revealed = false
	_opening_chest = false
	_reset_preview_state()
	if is_instance_valid(_anim_tween):
		_anim_tween.kill()
	show()
	_play_sfx("ui_open")
	UITheme.refresh_mouse_hover(self)
	if is_instance_valid(_panel_ctrl):
		_panel_ctrl.pivot_offset = _panel_ctrl.size * 0.5
		_panel_ctrl.modulate.a = 0.0
		_panel_ctrl.scale = Vector2(0.92, 0.92)
		_anim_tween = create_tween()
		if _anim_tween:
			_anim_tween.set_parallel(true)
			_anim_tween.tween_property(_panel_ctrl, "modulate:a", 1.0, 0.18).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
			_anim_tween.tween_property(_panel_ctrl, "scale", Vector2.ONE, 0.20).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	_refresh_tab_styles()
	_refresh_dressup_showcase()
	_fetch_inventory()


func open_to_chests() -> void:
	show_panel("chests")


func hide_panel() -> void:
	if is_instance_valid(_anim_tween):
		_anim_tween.kill()
	hide()
	if is_instance_valid(_panel_ctrl):
		_panel_ctrl.modulate.a = 1.0
		_panel_ctrl.scale = Vector2.ONE


func _ref() -> float:
	var vp := get_viewport()
	if not vp:
		return GameConstants.VW
	return minf(minf(vp.get_visible_rect().size.x, vp.get_visible_rect().size.y), GameConstants.VW)


func _mpad(h: int, v: int) -> MarginContainer:
	var mc := MarginContainer.new()
	mc.add_theme_constant_override("margin_left",   h)
	mc.add_theme_constant_override("margin_right",  h)
	mc.add_theme_constant_override("margin_top",    v)
	mc.add_theme_constant_override("margin_bottom", v)
	return mc


func _make_card(border_col: Color = Color(0.70, 0.54, 0.36, 0.35), bg_col: Color = Color(1.0, 0.97, 0.90, 0.94)) -> PanelContainer:
	var card := PanelContainer.new()
	var st := StyleBoxFlat.new()
	st.bg_color = bg_col
	st.border_color = border_col
	st.set_border_width_all(2)
	st.set_corner_radius_all(12)
	st.content_margin_left   = 12
	st.content_margin_right  = 12
	st.content_margin_top    = 10
	st.content_margin_bottom = 10
	card.add_theme_stylebox_override("panel", st)
	return card


func _style_action_btn(btn: Button, bg: Color, hover_bg: Color, press_bg: Color, text_col: Color = Color(0.98, 0.95, 0.90)) -> void:
	var sn := StyleBoxFlat.new(); var sh := StyleBoxFlat.new(); var sp := StyleBoxFlat.new(); var sd := StyleBoxFlat.new()
	for s in [sn, sh, sp, sd]:
		s.set_corner_radius_all(10)
		s.border_width_top = 1
		s.border_width_left = 1
		s.border_width_right = 1
	sn.bg_color = bg;       sn.border_color = bg.darkened(0.32);       sn.border_width_bottom = 4
	sh.bg_color = hover_bg; sh.border_color = hover_bg.darkened(0.32); sh.border_width_bottom = 4
	sp.bg_color = press_bg; sp.border_color = press_bg.darkened(0.30); sp.border_width_bottom = 2
	sd.bg_color = Color(0.76, 0.70, 0.62, 0.75); sd.border_color = Color(0.60, 0.54, 0.46, 0.75); sd.border_width_bottom = 3
	btn.add_theme_stylebox_override("normal",   sn)
	btn.add_theme_stylebox_override("hover",    sh)
	btn.add_theme_stylebox_override("pressed",  sp)
	btn.add_theme_stylebox_override("disabled", sd)
	UITheme._apply_pixel_font(btn)
	btn.add_theme_color_override("font_color",          text_col)
	btn.add_theme_color_override("font_hover_color",    Color.WHITE)
	btn.add_theme_color_override("font_pressed_color",  text_col)
	btn.add_theme_color_override("font_disabled_color", Color(0.42, 0.35, 0.28, 0.85))
	btn.flat = false


func _close_btn_style(btn: Button, corner: int) -> void:
	var sn := StyleBoxFlat.new(); var sh := StyleBoxFlat.new(); var sp := StyleBoxFlat.new()
	for s in [sn, sh, sp]:
		s.set_corner_radius_all(corner)
	sn.bg_color = Color(0.780, 0.380, 0.120)
	sh.bg_color = Color(0.820, 0.450, 0.160)
	sp.bg_color = Color(0.640, 0.300, 0.080)
	btn.add_theme_stylebox_override("normal",  sn)
	btn.add_theme_stylebox_override("hover",   sh)
	btn.add_theme_stylebox_override("pressed", sp)
	btn.flat = false


func _build_ui() -> void:
	var vp  := get_viewport()
	var vw  := vp.get_visible_rect().size.x if vp else GameConstants.VW
	var vh  := vp.get_visible_rect().size.y if vp else GameConstants.VH
	var ref := minf(minf(vw, vh), GameConstants.VW)
	var pad := int(ref * 0.025)
	var pw  := ref * 0.93
	var ph  := minf(vh * 0.90, vh - pad * 2.0)

	_panel_ctrl = Control.new()
	_panel_ctrl.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_panel_ctrl)

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.60)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	dim.gui_input.connect(func(e):
		if e is InputEventMouseButton and not e.pressed and e.button_index == MOUSE_BUTTON_LEFT:
			_play_sfx("ui_close")
			hide_panel(); closed.emit()
		elif e is InputEventMouseButton and e.pressed and is_instance_valid(_scroll):
			if e.button_index == MOUSE_BUTTON_WHEEL_UP:
				_scroll.scroll_vertical -= _scroll.get_v_scroll_bar().page * 0.25
			elif e.button_index == MOUSE_BUTTON_WHEEL_DOWN:
				_scroll.scroll_vertical += _scroll.get_v_scroll_bar().page * 0.25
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
	pc_style.shadow_color = Color(0.0, 0.0, 0.0, 0.28)
	pc_style.shadow_size  = 12
	pc.add_theme_stylebox_override("panel", pc_style)
	_panel_ctrl.add_child(pc)
	_pc = pc
	_panel_pad = pad
	_panel_max_h = ph
	_panel_min_h = vh * 0.52

	var outer := VBoxContainer.new()
	outer.add_theme_constant_override("separation", 0)
	pc.add_child(outer)

	# ── Header ──
	var hdr_mc := _mpad(pad, int(pad * 0.50))
	outer.add_child(hdr_mc)
	_hdr_mc = hdr_mc
	var hdr := HBoxContainer.new()
	hdr.alignment = BoxContainer.ALIGNMENT_CENTER
	hdr.add_theme_constant_override("separation", int(ref * 0.012))
	hdr_mc.add_child(hdr)

	var title_box := VBoxContainer.new()
	title_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_box.add_theme_constant_override("separation", 2)
	hdr.add_child(title_box)

	var title_row := HBoxContainer.new()
	title_row.alignment = BoxContainer.ALIGNMENT_CENTER
	title_row.add_theme_constant_override("separation", int(ref * 0.012))
	title_box.add_child(title_row)
	title_row.add_child(UITheme.lucide_icon("sparkles", int(ref * 0.036), _COL_ICON))
	_title_lbl = Label.new()
	_title_lbl.text = "Inventory"
	UITheme.apply_label(_title_lbl, _COL_TEXT_DARK, int(ref * 0.042))
	title_row.add_child(_title_lbl)

	_sub_status_lbl = Label.new()
	_sub_status_lbl.text = "0 Chests  •  0 %s" % _cur()
	_sub_status_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	UITheme.apply_label(_sub_status_lbl, _COL_TEXT_MID, int(ref * 0.022))
	title_box.add_child(_sub_status_lbl)

	var close_sz := int(ref * 0.088)
	var close_btn := Button.new()
	close_btn.custom_minimum_size = Vector2(close_sz, close_sz)
	close_btn.pressed.connect(func():
		_play_sfx("ui_close")
		hide_panel(); closed.emit()
	)
	_close_btn_style(close_btn, 8)
	var close_center := CenterContainer.new()
	close_center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	close_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	close_btn.add_child(close_center)
	var close_icon := TextureRect.new()
	close_icon.texture = preload("res://assets/hud/hudX.png")
	close_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	close_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	close_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	close_icon.custom_minimum_size = Vector2(int(close_sz * 0.70), int(close_sz * 0.70))
	close_center.add_child(close_icon)
	hdr.add_child(close_btn)

	var sep := ColorRect.new()
	sep.color = Color(0.45, 0.34, 0.22, 0.28)
	sep.custom_minimum_size.y = 1
	outer.add_child(sep)
	_sep_rect = sep

	# ── Pinned Live Animated Dress-Up Showcase ──
	_build_showcase_bar(outer, pad, ref)

	# ── 2x3 Tab Grid (never clips on mobile!) ──
	var tabs_mc := _mpad(pad, int(pad * 0.42))
	outer.add_child(tabs_mc)
	_tabs_mc = tabs_mc
	var tabs := GridContainer.new()
	tabs.columns = 3
	tabs.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tabs.add_theme_constant_override("h_separation", int(ref * 0.012))
	tabs.add_theme_constant_override("v_separation", int(ref * 0.010))
	tabs_mc.add_child(tabs)
	for tab_id in TABS:
		var tb := Button.new()
		tb.text = str(TAB_LABELS.get(tab_id, tab_id))
		tb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tb.custom_minimum_size.y = int(ref * 0.062)
		tb.toggle_mode = true
		UITheme._apply_pixel_font(tb)
		tb.add_theme_font_size_override("font_size", int(ref * 0.024))
		tb.pressed.connect(_select_tab.bind(tab_id))
		tabs.add_child(tb)
		_tab_buttons[tab_id] = tb

	var sep2 := ColorRect.new()
	sep2.color = Color(0.45, 0.34, 0.22, 0.28)
	sep2.custom_minimum_size.y = 1
	outer.add_child(sep2)
	_sep2_rect = sep2

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical    = Control.SIZE_EXPAND_FILL
	scroll.size_flags_horizontal  = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.vertical_scroll_mode   = ScrollContainer.SCROLL_MODE_AUTO
	outer.add_child(scroll)
	_scroll = scroll

	var content_mc := _mpad(pad, pad)
	content_mc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(content_mc)
	_content_mc = content_mc

	_view_root = VBoxContainer.new()
	_view_root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_view_root.add_theme_constant_override("separation", int(ref * 0.016))
	content_mc.add_child(_view_root)

	_refresh_tab_styles()
	_refresh_dressup_showcase()


func _build_showcase_bar(outer: VBoxContainer, pad: int, ref: float) -> void:
	_showcase_mc = _mpad(pad, int(pad * 0.45))
	outer.add_child(_showcase_mc)

	var card := _make_card(Color(0.62, 0.44, 0.26, 0.55), Color(0.99, 0.96, 0.89, 0.98))
	_showcase_mc.add_child(card)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", int(ref * 0.024))
	card.add_child(row)

	# Framed Meadow Stage with Live Layered Hero + Cosmetics
	var stage_sz := clampf(ref * 0.23, 98.0, 140.0)
	_preview_stage_sz = stage_sz
	var stage := PanelContainer.new()
	stage.custom_minimum_size = Vector2(stage_sz, stage_sz)
	var st_bg := StyleBoxFlat.new()
	st_bg.bg_color = Color(0.76, 0.91, 0.98, 1.0)
	st_bg.border_color = Color(0.580, 0.380, 0.220, 0.72)
	st_bg.set_border_width_all(2)
	st_bg.set_corner_radius_all(10)
	stage.add_theme_stylebox_override("panel", st_bg)
	row.add_child(stage)

	var stage_inner := Control.new()
	stage_inner.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	stage_inner.clip_contents = true
	stage_inner.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stage.add_child(stage_inner)

	# Soft meadow ground platform strip at bottom of stage
	var ground := ColorRect.new()
	ground.color = Color(0.45, 0.78, 0.36, 0.95)
	ground.anchor_left = 0.0; ground.anchor_right = 1.0
	ground.anchor_top = 0.82; ground.anchor_bottom = 1.0
	ground.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stage_inner.add_child(ground)

	var puppet := Control.new()
	puppet.size = Vector2(stage_sz, stage_sz)
	puppet.pivot_offset = Vector2(stage_sz * 0.5, stage_sz * 0.78)
	puppet.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stage_inner.add_child(puppet)
	_preview_puppet = puppet

	for slot_name in ["outfit_back", "bunny", "outfit", "shoes", "glasses", "hat"]:
		var tr := TextureRect.new()
		tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		tr.texture_filter = Control.TEXTURE_FILTER_LINEAR
		tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
		puppet.add_child(tr)
		_preview_layers[slot_name] = tr

	# Right Info + Live Preview Status
	var info := VBoxContainer.new()
	info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info.alignment = BoxContainer.ALIGNMENT_CENTER
	info.add_theme_constant_override("separation", 4)
	row.add_child(info)

	_preview_hero_lbl = Label.new()
	_preview_hero_lbl.text = "Cocoa • Active Look"
	UITheme.apply_label(_preview_hero_lbl, _COL_TEXT_DARK, int(ref * 0.032))
	info.add_child(_preview_hero_lbl)

	_preview_gear_lbl = Label.new()
	_preview_gear_lbl.text = "Tap any Hero or Cosmetic below to preview live!"
	_preview_gear_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	UITheme.apply_label(_preview_gear_lbl, _COL_TEXT_MID, int(ref * 0.020))
	info.add_child(_preview_gear_lbl)

	_preview_reset_btn = Button.new()
	_preview_reset_btn.text = "RESET PREVIEW"
	_preview_reset_btn.custom_minimum_size = Vector2(int(ref * 0.30), int(ref * 0.056))
	_preview_reset_btn.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_preview_reset_btn.add_theme_font_size_override("font_size", int(ref * 0.020))
	_preview_reset_btn.visible = false
	_style_action_btn(_preview_reset_btn, Color(0.58, 0.46, 0.36), Color(0.66, 0.54, 0.42), Color(0.46, 0.36, 0.28))
	_preview_reset_btn.pressed.connect(func():
		_play_sfx("ui_click")
		_reset_preview_state()
		_refresh_dressup_showcase()
	)
	info.add_child(_preview_reset_btn)


func _reset_preview_state() -> void:
	_preview_char = -1
	_preview_cosmetics.clear()
	_preview_label_txt = ""


func _has_active_preview() -> bool:
	return _preview_char >= 0 or not _preview_cosmetics.is_empty()


func _char_name_for_idx(cidx: int) -> String:
	for ch in _characters:
		if ch is Dictionary and int(ch.get("char_idx", ch.get("idx", -1))) == cidx:
			return str(ch.get("name", "Hero"))
	const FALLBACK := ["Cocoa", "Lilac", "Specs", "Topper", "Rosie"]
	return FALLBACK[clampi(cidx, 0, FALLBACK.size() - 1)]


func _refresh_dressup_showcase() -> void:
	if _preview_layers.is_empty() or not is_instance_valid(_preview_puppet):
		return
	var show_char : int = _preview_char if _preview_char >= 0 else _selected_char
	var bunny_path := "res://assets/players/bunny%d/stand.png" % (show_char + 1)
	var btex : Texture2D = load(bunny_path) if ResourceLoader.exists(bunny_path) else null
	var bunny_tr : TextureRect = _preview_layers.get("bunny")
	var stage_h := _preview_stage_sz
	var puppet_h := stage_h * 0.90
	var ref_scale := puppet_h / 271.0
	var top_y := stage_h * 0.04
	var center_x := stage_h * 0.5

	if is_instance_valid(bunny_tr) and btex != null:
		bunny_tr.texture = btex
		var bw := float(btex.get_width()) * ref_scale
		var bh := float(btex.get_height()) * ref_scale
		bunny_tr.position = Vector2(center_x - bw * 0.5, top_y + puppet_h * 0.50 - bh * 0.5)
		bunny_tr.size = Vector2(bw, bh)
		bunny_tr.visible = true

	# Exact same 150x271 bunny pixel anchors as Player.gd
	var slot_anchor_y := {
		"outfit_back": 224.0 / 271.0,
		"outfit":      226.0 / 271.0,
		"shoes":       258.0 / 271.0,
		"glasses":     175.0 / 271.0,
		"hat":         108.0 / 271.0,
	}
	var worn_names : Array[String] = []
	var back_tr : TextureRect = _preview_layers.get("outfit_back")
	if is_instance_valid(back_tr):
		back_tr.visible = false
		back_tr.texture = null

	for slot in ["shoes", "outfit", "glasses", "hat"]:
		var tr : TextureRect = _preview_layers.get(slot)
		if not is_instance_valid(tr): continue
		var cid : String = str(_preview_cosmetics.get(slot, _equipped.get(slot, "")))
		if cid == "":
			tr.visible = false
			continue
		var cpath := _resolve_cosmetic_path(slot, cid)
		var fpath := _resolve_cosmetic_path("outfit", cid, "_front")
		if slot == "outfit" and fpath != "" and cpath != "":
			# Capes / cloaks render back layer behind bunny and collar/clasp in front
			var b_ctex : Texture2D = load(cpath)
			var f_ctex : Texture2D = load(fpath)
			if is_instance_valid(back_tr) and b_ctex != null:
				var bcw := float(b_ctex.get_width()) * ref_scale
				var bch := float(b_ctex.get_height()) * ref_scale
				back_tr.texture = b_ctex
				back_tr.position = Vector2(center_x - bcw * 0.5, top_y + puppet_h * float(slot_anchor_y["outfit_back"]) - bch * 0.5)
				back_tr.size = Vector2(bcw, bch)
				back_tr.visible = true
			if f_ctex != null:
				var fcw := float(f_ctex.get_width()) * ref_scale
				var fch := float(f_ctex.get_height()) * ref_scale
				tr.texture = f_ctex
				tr.position = Vector2(center_x - fcw * 0.5, top_y + puppet_h * float(slot_anchor_y["outfit"]) - fch * 0.5)
				tr.size = Vector2(fcw, fch)
				tr.visible = true
				worn_names.append(_cosmetic_name_for_id(cid))
			else:
				tr.visible = false
		elif cpath != "":
			var ctex : Texture2D = load(cpath)
			if ctex != null:
				var cw := float(ctex.get_width()) * ref_scale
				var ch := float(ctex.get_height()) * ref_scale
				var fy := (55.0 / 271.0) if cid == "hat_halo" else float(slot_anchor_y[slot])
				tr.texture = ctex
				tr.position = Vector2(center_x - cw * 0.5, top_y + puppet_h * fy - ch * 0.5)
				tr.size = Vector2(cw, ch)
				tr.visible = true
				worn_names.append(_cosmetic_name_for_id(cid))
			else:
				tr.visible = false
		else:
			tr.visible = false

	var hero_name := _char_name_for_idx(show_char)
	var is_prev := _has_active_preview()
	if is_instance_valid(_preview_hero_lbl):
		if is_prev:
			_preview_hero_lbl.text = "PREVIEWING • %s" % hero_name
			_preview_hero_lbl.add_theme_color_override("font_color", _COL_GOLD)
		else:
			_preview_hero_lbl.text = "%s • Active Look" % hero_name
			_preview_hero_lbl.add_theme_color_override("font_color", _COL_TEXT_DARK)
	if is_instance_valid(_preview_gear_lbl):
		if is_prev and _preview_label_txt != "":
			_preview_gear_lbl.text = "%s — tap Equip/Select below or Reset." % _preview_label_txt
		elif worn_names.is_empty():
			_preview_gear_lbl.text = "No cosmetics equipped. Tap any item to preview on %s!" % hero_name
		else:
			_preview_gear_lbl.text = "Wearing: %s" % ", ".join(worn_names)
	if is_instance_valid(_preview_reset_btn):
		_preview_reset_btn.visible = is_prev


func _cosmetic_name_for_id(cid: String) -> String:
	for it in _catalog:
		if it is Dictionary and str(it.get("id", "")) == cid:
			return str(it.get("name", cid))
	return cid


func _update_header_badges() -> void:
	if is_instance_valid(_sub_status_lbl):
		var c_str := "%d Chest" % _chests if _chests == 1 else "%d Chests" % _chests
		_sub_status_lbl.text = "%s  •  %d %s  •  %d/5 Heroes" % [c_str, _nim_balance, _cur(), _unlocked_chars.size()]
	if _tab_buttons.has("chests") and is_instance_valid(_tab_buttons["chests"]):
		var cb : Button = _tab_buttons["chests"]
		cb.text = "Chests (%d)" % _chests if _chests > 0 else "Chests"


func _fit_panel_height() -> void:
	if not is_instance_valid(_pc) or not is_instance_valid(_content_mc):
		return
	await get_tree().process_frame
	if not is_instance_valid(_pc) or not is_instance_valid(_content_mc) or not is_instance_valid(_hdr_mc) or not is_instance_valid(_tabs_mc):
		return
	var content_h : float = _content_mc.get_combined_minimum_size().y
	var showcase_h : float = _showcase_mc.size.y if is_instance_valid(_showcase_mc) else 0.0
	var chrome_h  : float = _hdr_mc.size.y + showcase_h + _tabs_mc.size.y + 4.0 + _panel_pad * 2.0
	var desired_h : float = clampf(content_h + chrome_h, _panel_min_h, _panel_max_h)
	if is_instance_valid(_height_tween):
		_height_tween.kill()
	_height_tween = create_tween()
	_height_tween.set_parallel(true)
	_height_tween.tween_property(_pc, "offset_top",    -desired_h * 0.5, 0.18).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	_height_tween.tween_property(_pc, "offset_bottom",  desired_h * 0.5, 0.18).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)


func _select_tab(tab_id: String) -> void:
	_play_sfx("ui_tab")
	_active_tab = tab_id
	_refresh_tab_styles()
	_render_active_view()


func _refresh_tab_styles() -> void:
	_update_header_badges()
	for tab_id in _tab_buttons.keys():
		var btn : Button = _tab_buttons[tab_id]
		if not is_instance_valid(btn):
			continue
		var active : bool = (tab_id == _active_tab)
		btn.button_pressed = active
		var st := StyleBoxFlat.new()
		st.set_corner_radius_all(8)
		if active:
			st.bg_color = _COL_GOLD if tab_id == "chests" else _COL_ICON
		elif tab_id == "chests" and _chests > 0:
			st.bg_color = Color(0.92, 0.72, 0.24, 0.38)
			st.border_color = _COL_GOLD
			st.set_border_width_all(2)
		else:
			st.bg_color = Color(0.700, 0.520, 0.340, 0.20)
		btn.add_theme_stylebox_override("normal",  st)
		btn.add_theme_stylebox_override("hover",   st)
		btn.add_theme_stylebox_override("pressed", st)
		var tc := Color.WHITE if active else _COL_TEXT_DARK
		btn.add_theme_color_override("font_color", tc)
		btn.add_theme_color_override("font_hover_color", tc)
		btn.add_theme_color_override("font_pressed_color", tc)


func _headers(json_body: bool = false) -> PackedStringArray:
	var h : PackedStringArray = []
	if json_body:
		h.append("Content-Type: application/json")
	if _auth_token != "":
		h.append("Authorization: Bearer " + _auth_token)
	return h


func _fetch_inventory() -> void:
	if not is_instance_valid(_view_root):
		return
	if _auth_token == "":
		_render_active_view()
		return
	var http := HTTPRequest.new()
	http.timeout = 10.0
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
				var d = j.get_data()
				if d is Dictionary:
					_characters = _as_array(d.get("characters", []))
					_catalog    = _as_array(d.get("cosmetics", []))
					var prof = d.get("profile", {})
					if prof is Dictionary and not prof.is_empty():
						apply_profile(prof)
						profile_updated.emit(prof)
					_loaded = true
					cosmetics_changed.emit(_equipped)
		_refresh_tab_styles()
		_refresh_dressup_showcase()
		_render_active_view()
	)
	http.request(ApiConfig.sign_url(BACKEND_URL + "/backend/inventory"), _headers())


func _render_active_view() -> void:
	if not is_instance_valid(_view_root):
		return
	for c in _view_root.get_children():
		c.queue_free()
	var ref := _ref()

	if _auth_token == "":
		var lbl := Label.new()
		lbl.text = "Connecting to server inventory..."
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		UITheme.apply_label(lbl, _COL_TEXT_MID, int(ref * 0.028))
		_view_root.add_child(lbl)
		_fit_panel_height()
		return

	if not _loaded:
		var lbl2 := Label.new()
		lbl2.text = "Loading inventory..."
		lbl2.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		UITheme.apply_label(lbl2, _COL_TEXT_MID, int(ref * 0.028))
		_view_root.add_child(lbl2)
		_fit_panel_height()
		return

	match _active_tab:
		"chests":
			_render_chests_tab(ref)
		"chars":
			_render_characters_tab(ref)
		_:
			_render_cosmetics_tab(_active_tab, ref)
	_fit_panel_height()


func _resolve_cosmetic_path(slot: String, cid: String, suffix: String = "") -> String:
	if cid == "":
		return ""
	var png_p := "res://assets/cosmetics/%s/%s%s.png" % [slot, cid, suffix]
	if ResourceLoader.exists(png_p):
		return png_p
	var svg_p := "res://assets/cosmetics/%s/%s%s.svg" % [slot, cid, suffix]
	if ResourceLoader.exists(svg_p):
		return svg_p
	return ""


func _resolve_reward_texture(rw: Dictionary) -> Texture2D:
	var kind := str(rw.get("kind", "cosmetic"))
	var cid := str(rw.get("id", rw.get("item_id", "")))
	var asset_path := str(rw.get("asset", ""))
	if asset_path != "" and ResourceLoader.exists(asset_path):
		return load(asset_path)
	if kind == "character":
		var cidx := int(rw.get("char_idx", 0))
		var p := "res://assets/players/bunny%d/ready.png" % (cidx + 1)
		if ResourceLoader.exists(p):
			return load(p)
	else:
		var slot := str(rw.get("slot", "hat"))
		var p := _resolve_cosmetic_path(slot, cid)
		if p != "":
			return load(p)
	return _TEX_NIM


func _make_shard_bar(cur: int, req: int, col: Color, ref: float, show_text: bool = true) -> Control:
	var wrap := VBoxContainer.new()
	wrap.add_theme_constant_override("separation", 3)
	wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var track := PanelContainer.new()
	var th := maxi(10, int(ref * 0.022))
	track.custom_minimum_size = Vector2(0, th)
	track.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var tst := StyleBoxFlat.new()
	tst.bg_color = Color(0.28, 0.20, 0.14, 0.25)
	tst.set_corner_radius_all(int(th * 0.5))
	track.add_theme_stylebox_override("panel", tst)
	wrap.add_child(track)

	var frac := clampf(float(cur) / float(maxi(1, req)), 0.0, 1.0)
	var fill_box := Control.new()
	fill_box.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	track.add_child(fill_box)

	var fill := ColorRect.new()
	fill.color = col
	fill.anchor_left = 0.0
	fill.anchor_top = 0.0
	fill.anchor_bottom = 1.0
	fill.anchor_right = frac
	fill.offset_left = 0
	fill.offset_top = 0
	fill.offset_right = 0
	fill.offset_bottom = 0
	fill_box.add_child(fill)

	if show_text:
		var lbl := Label.new()
		lbl.text = "%d / %d Shards" % [mini(cur, req), req]
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		UITheme.apply_label(lbl, col.darkened(0.15), int(ref * 0.020))
		wrap.add_child(lbl)
	return wrap


# ── CHESTS TAB (UNIFIED STAGE: ITEM/SHARDS EMERGE DIRECTLY OUT OF OPEN CHEST!) ─
func _render_chests_tab(ref: float) -> void:
	var has_rw := not _last_reward.is_empty()
	var rarity : String = str(_last_reward.get("rarity", "common")) if has_rw else "common"
	var rcol : Color = RARITY_COLORS.get(rarity, _COL_GOLD) if has_rw else _COL_GOLD
	var border_col : Color = rcol if has_rw else (_COL_GOLD if _chests > 0 else Color(0.70, 0.54, 0.36, 0.40))
	var card := _make_card(border_col, Color(1.0, 0.97, 0.89, 0.98))
	_view_root.add_child(card)
	var vb := VBoxContainer.new()
	vb.alignment = BoxContainer.ALIGNMENT_CENTER
	vb.add_theme_constant_override("separation", int(ref * 0.012))
	card.add_child(vb)

	# Unified Chest Stage — when opened, the dropped item/shard bursts & rises
	# DIRECTLY OUT OF THE OPEN CHEST mouth instead of appearing in a separate card below!
	var chest_center := CenterContainer.new()
	vb.add_child(chest_center)

	var csz := int(ref * (0.24 if has_rw else 0.28))
	var stage_w := int(ref * 0.72)
	var stage_h := int(csz * (1.72 if has_rw else 1.20))
	var chest_stage := Control.new()
	chest_stage.custom_minimum_size = Vector2(stage_w, stage_h)
	chest_stage.mouse_filter = Control.MOUSE_FILTER_IGNORE
	chest_center.add_child(chest_stage)

	var aura := _ChestBurstAura.new()
	aura.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	aura.is_open = has_rw
	aura.burst_strength = 0.95 if _reward_just_revealed else (0.55 if has_rw else (0.42 if _chests > 0 else 0.0))
	aura.mouse_filter = Control.MOUSE_FILTER_IGNORE
	chest_stage.add_child(aura)

	var chest_y := float(stage_h - csz) - (4.0 if has_rw else float(stage_h - csz) * 0.5)
	var chest_icon := TextureRect.new()
	chest_icon.custom_minimum_size = Vector2(csz, csz)
	chest_icon.size = Vector2(csz, csz)
	chest_icon.position = Vector2((float(stage_w) - float(csz)) * 0.5, chest_y)
	chest_icon.texture = _TEX_CHEST_OPEN if has_rw else _TEX_CHEST_CLOSED
	chest_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	chest_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	chest_icon.texture_filter = Control.TEXTURE_FILTER_LINEAR
	chest_icon.pivot_offset = Vector2(float(csz) * 0.5, float(csz) * 0.62)
	chest_stage.add_child(chest_icon)

	var just_revealed := _reward_just_revealed
	_reward_just_revealed = false

	if has_rw:
		var is_dup := bool(_last_reward.get("is_duplicate", false))
		var unlocked_now := bool(_last_reward.get("unlocked_now", false))
		var s_gain := int(_last_reward.get("shards_gained", 0))
		var s_tot := int(_last_reward.get("shards_total", 0))
		var s_req := maxi(1, int(_last_reward.get("shards_required", 3)))
		var nim_ref := int(_last_reward.get("nim_refund", 0))
		var kind := str(_last_reward.get("kind", "cosmetic"))
		var cid := str(_last_reward.get("id", ""))

		# Emerging Loot Node — starts inside the open chest mouth & floats upward out of it!
		var loot_sz := int(ref * 0.19)
		var loot_wrap := Control.new()
		loot_wrap.size = Vector2(loot_sz, loot_sz)
		loot_wrap.pivot_offset = Vector2(loot_sz * 0.5, loot_sz * 0.5)
		loot_wrap.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var target_pos := Vector2((float(stage_w) - float(loot_sz)) * 0.5, 8.0)
		var mouth_pos := Vector2((float(stage_w) - float(loot_sz)) * 0.5, chest_y + float(csz) * 0.18)
		loot_wrap.position = mouth_pos if just_revealed else target_pos
		chest_stage.add_child(loot_wrap)

		# Glowing rarity halo ring behind the emerging item
		var halo_panel := Panel.new()
		halo_panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		var hst := StyleBoxFlat.new()
		hst.bg_color = Color(rcol.r, rcol.g, rcol.b, 0.22)
		hst.border_color = rcol
		hst.set_border_width_all(3)
		hst.set_corner_radius_all(int(loot_sz * 0.5))
		halo_panel.add_theme_stylebox_override("panel", hst)
		loot_wrap.add_child(halo_panel)

		var loot_ico := TextureRect.new()
		loot_ico.texture = _resolve_reward_texture(_last_reward)
		loot_ico.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		loot_ico.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		loot_ico.texture_filter = Control.TEXTURE_FILTER_LINEAR
		loot_ico.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		loot_ico.offset_left = 10
		loot_ico.offset_right = -10
		loot_ico.offset_top = 10
		loot_ico.offset_bottom = -10
		loot_wrap.add_child(loot_ico)

		# Shard count badge floating on top-right of the emerging icon
		var badge := Label.new()
		if is_dup:
			badge.text = "+%d %s" % [nim_ref, _cur()]
		elif unlocked_now:
			badge.text = "UNLOCKED!"
		else:
			badge.text = "+%d SHARDS" % s_gain
		badge.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		var bst := StyleBoxFlat.new()
		bst.bg_color = _COL_GREEN if unlocked_now else rcol
		bst.set_corner_radius_all(9)
		bst.content_margin_left = 8
		bst.content_margin_right = 8
		bst.content_margin_top = 3
		bst.content_margin_bottom = 3
		badge.add_theme_stylebox_override("normal", bst)
		UITheme.apply_label(badge, Color.WHITE, int(ref * 0.021))
		badge.position = Vector2(float(loot_sz) * 0.52, -8.0)
		loot_wrap.add_child(badge)

		if just_revealed:
			chest_icon.scale = Vector2(1.24, 0.80)
			var pop := chest_icon.create_tween()
			if pop:
				pop.tween_property(chest_icon, "scale", Vector2.ONE, 0.36).set_trans(Tween.TRANS_ELASTIC).set_ease(Tween.EASE_OUT)
			loot_wrap.scale = Vector2(0.25, 0.25)
			loot_wrap.modulate.a = 0.0
			var em := loot_wrap.create_tween()
			if em:
				em.set_parallel(true)
				em.tween_property(loot_wrap, "position", target_pos, 0.44).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
				em.tween_property(loot_wrap, "scale", Vector2.ONE, 0.44).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
				em.tween_property(loot_wrap, "modulate:a", 1.0, 0.16)
				em.chain().tween_callback(func():
					if is_instance_valid(loot_wrap):
						var hov := loot_wrap.create_tween()
						if hov:
							hov.set_loops()
							hov.tween_property(loot_wrap, "position:y", target_pos.y - 5.0, 0.9).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
							hov.tween_property(loot_wrap, "position:y", target_pos.y + 1.0, 0.9).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
				)
			_spawn_chest_confetti(chest_stage, Vector2(float(stage_w) * 0.5, chest_y + float(csz) * 0.25))
		else:
			var hov2 := loot_wrap.create_tween()
			if hov2:
				hov2.set_loops()
				hov2.tween_property(loot_wrap, "position:y", target_pos.y - 5.0, 0.9).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
				hov2.tween_property(loot_wrap, "position:y", target_pos.y + 1.0, 0.9).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)

		# Inline reward title + shard progress bar inside the SAME chest card
		var nm_lbl := Label.new()
		nm_lbl.text = "%s  (%s)" % [str(_last_reward.get("name", "Item")), rarity.capitalize()]
		nm_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		UITheme.apply_label(nm_lbl, _COL_TEXT_DARK, int(ref * 0.032))
		vb.add_child(nm_lbl)

		var sub_lbl := Label.new()
		sub_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		sub_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		if is_dup:
			sub_lbl.text = "All items unlocked! Bonus +%d %s added." % [nim_ref, _cur()]
			UITheme.apply_label(sub_lbl, _COL_GOLD, int(ref * 0.023))
		elif unlocked_now:
			var extra := (" (+%d %s overflow!)" % [nim_ref, _cur()]) if nim_ref > 0 else ""
			sub_lbl.text = "SHARDS COMPLETE! Crafted & Unlocked!%s" % extra
			UITheme.apply_label(sub_lbl, _COL_GREEN, int(ref * 0.024))
		else:
			sub_lbl.text = "+%d Shards collected! %d more to unlock." % [s_gain, maxi(0, s_req - s_tot)]
			UITheme.apply_label(sub_lbl, rcol, int(ref * 0.023))
		vb.add_child(sub_lbl)

		if not is_dup:
			var bar_mc := _mpad(int(ref * 0.08), 0)
			bar_mc.add_child(_make_shard_bar(s_tot, s_req, _COL_GREEN if unlocked_now else rcol, ref, true))
			vb.add_child(bar_mc)

		# Inline action row: Equip Now (if unlocked!) + Open Next Chest
		var btn_row := HBoxContainer.new()
		btn_row.alignment = BoxContainer.ALIGNMENT_CENTER
		btn_row.add_theme_constant_override("separation", int(ref * 0.022))
		vb.add_child(btn_row)

		if unlocked_now and not is_dup:
			var eq_btn := Button.new()
			var already_eq := false
			if kind == "character":
				already_eq = (_selected_char == int(_last_reward.get("char_idx", -1)))
			else:
				already_eq = (str(_equipped.get(str(_last_reward.get("slot", "")), "")) == cid and cid != "")
			eq_btn.text = "EQUIPPED" if already_eq else "EQUIP NOW"
			eq_btn.disabled = already_eq
			eq_btn.custom_minimum_size = Vector2(ref * 0.34, ref * 0.078)
			eq_btn.add_theme_font_size_override("font_size", int(ref * 0.025))
			_style_action_btn(eq_btn, _COL_GREEN, Color(0.24, 0.66, 0.30), Color(0.14, 0.45, 0.19))
			if not already_eq:
				if kind == "character":
					eq_btn.pressed.connect(_do_select_char.bind(int(_last_reward.get("char_idx", 0)), eq_btn))
				else:
					eq_btn.pressed.connect(_do_equip.bind(str(_last_reward.get("slot", "hat")), cid, eq_btn))
			btn_row.add_child(eq_btn)

		var next_btn := Button.new()
		next_btn.custom_minimum_size = Vector2(ref * (0.38 if (unlocked_now and not is_dup) else 0.56), ref * 0.078)
		next_btn.add_theme_font_size_override("font_size", int(ref * 0.025))
		if _chests > 0:
			next_btn.text = "OPENING..." if _opening_chest else "OPEN NEXT (%d)" % _chests
			next_btn.disabled = _opening_chest
			_style_action_btn(next_btn, _COL_GOLD, Color(0.95, 0.66, 0.10), Color(0.72, 0.46, 0.04), Color(1.0, 0.99, 0.94))
			next_btn.pressed.connect(_do_open_chest.bind(chest_icon, aura, next_btn))
		else:
			next_btn.text = "PLAY TO EARN MORE"
			next_btn.disabled = true
			_style_action_btn(next_btn, Color(0.65, 0.58, 0.50), Color(0.65, 0.58, 0.50), Color(0.65, 0.58, 0.50))
		btn_row.add_child(next_btn)
		return

	# Idle unopened chest state
	if _chests > 0:
		var idle := chest_icon.create_tween()
		if idle:
			idle.set_loops()
			idle.tween_property(chest_icon, "position:y", chest_y - 4.0, 0.7).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
			idle.tween_property(chest_icon, "position:y", chest_y, 0.7).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)

	var count_lbl := Label.new()
	count_lbl.text = "%d TREASURE CHEST%s READY" % [_chests, "" if _chests == 1 else "S"]
	count_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	UITheme.apply_label(count_lbl, _COL_TEXT_DARK, int(ref * 0.034))
	vb.add_child(count_lbl)

	var desc_lbl := Label.new()
	desc_lbl.text = "Each chest bursts with 2-4 Item & Hero Shards! Fill a shard bar to craft & unlock gear forever."
	desc_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	desc_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	UITheme.apply_label(desc_lbl, _COL_TEXT_MID, int(ref * 0.022))
	vb.add_child(desc_lbl)

	var open_btn := Button.new()
	open_btn.custom_minimum_size = Vector2(ref * 0.62, ref * 0.092)
	open_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	open_btn.add_theme_font_size_override("font_size", int(ref * 0.032))
	if _chests > 0:
		open_btn.text = "OPENING..." if _opening_chest else "OPEN CHEST (%d)" % _chests
		open_btn.disabled = _opening_chest
		_style_action_btn(open_btn, _COL_GOLD, Color(0.95, 0.66, 0.10), Color(0.72, 0.46, 0.04), Color(1.0, 0.99, 0.94))
		open_btn.pressed.connect(_do_open_chest.bind(chest_icon, aura, open_btn))
	else:
		open_btn.text = "NO CHESTS — PLAY TO EARN!"
		open_btn.disabled = true
		_style_action_btn(open_btn, Color(0.65, 0.58, 0.50), Color(0.65, 0.58, 0.50), Color(0.65, 0.58, 0.50))
	vb.add_child(open_btn)


func _set_btn_caption(btn: Button, caption: String) -> void:
	if not is_instance_valid(btn):
		return
	if btn.has_meta("label_node"):
		var ln = btn.get_meta("label_node")
		if is_instance_valid(ln) and ln is Label:
			(ln as Label).text = caption
			return
	btn.text = caption


func _resolve_auth_token() -> String:
	if _auth_token != "":
		return _auth_token
	if is_instance_valid(_main_node):
		var tok := str(_main_node.get("_auth_token"))
		if tok != "":
			_auth_token = tok
			return tok
	return ""


func _spawn_chest_confetti(parent: Control, origin: Vector2) -> void:
	for i in range(14):
		var p := TextureRect.new()
		p.texture = _TEX_STAR if (i % 2 == 0) else _TEX_NIM
		p.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		p.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		var sz := 16.0 + float(i % 3) * 5.0
		p.size = Vector2(sz, sz)
		p.position = origin - p.size * 0.5
		p.mouse_filter = Control.MOUSE_FILTER_IGNORE
		parent.add_child(p)
		var ang := -PI * 0.12 - (PI * 0.76) * (float(i) / 13.0)
		var dist := 68.0 + float((i * 23) % 52)
		var target := origin + Vector2(cos(ang), sin(ang)) * dist - p.size * 0.5
		var tw := p.create_tween()
		if tw:
			tw.set_parallel(true)
			tw.tween_property(p, "position", target, 0.52).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
			tw.tween_property(p, "rotation", TAU * (0.6 if i % 2 == 0 else -0.6), 0.52)
			tw.tween_property(p, "modulate:a", 0.0, 0.52).set_delay(0.16)
			tw.chain().tween_callback(func():
				if is_instance_valid(p): p.queue_free()
			)


func _do_open_chest(chest_icon: TextureRect, aura: _ChestBurstAura, btn: Button) -> void:
	if _opening_chest or _chests <= 0:
		return
	_opening_chest = true
	btn.disabled = true
	btn.text = "OPENING..."
	_play_sfx("chest_shake")

	# 2-stage chest suspense state so open animation always completes smoothly
	var state := {"anim_done": false, "http_done": false, "ok": false, "prof": {}, "rw": {}}

	var finish_reveal := func():
		if not state["anim_done"] or not state["http_done"]:
			return
		_opening_chest = false
		if state["ok"]:
			var prof : Dictionary = state["prof"]
			if not prof.is_empty():
				apply_profile(prof)
				profile_updated.emit(prof)
			var rw : Dictionary = state["rw"]
			if not rw.is_empty():
				_last_reward = rw
				_reward_just_revealed = true
				# Live preview item/hero shards in showcase right away!
				var kind := str(rw.get("kind", "cosmetic"))
				var unlocked_now := bool(rw.get("unlocked_now", false))
				if kind == "character":
					_preview_char = int(rw.get("char_idx", _selected_char))
					_preview_label_txt = ("Unlocked: %s!" if unlocked_now else "Shards: %s") % str(rw.get("name", ""))
				elif str(rw.get("slot", "")) != "" and str(rw.get("id", "")) != "":
					var sl := str(rw.get("slot", ""))
					var cid := str(rw.get("id", ""))
					_preview_cosmetics[sl] = cid
					_preview_label_txt = ("Unlocked: %s!" if unlocked_now else "Shards: %s") % str(rw.get("name", cid))
				_play_sfx("shard_craft" if unlocked_now else "chest_open")
			else:
				_play_sfx("chest_open")
		else:
			var t := Toast.get_instance()
			if t: t.show_toast("Could not open chest — try again.", Toast.Kind.ERROR)
		_refresh_tab_styles()
		_refresh_dressup_showcase()
		_render_active_view()

	# Stage 1: anticipation squash + accelerating rattle (0.52s)
	if is_instance_valid(chest_icon):
		chest_icon.texture = _TEX_CHEST_CLOSED
		if is_instance_valid(aura):
			aura.burst_strength = 0.85
		var tw := create_tween()
		tw.tween_property(chest_icon, "scale", Vector2(1.16, 0.88), 0.10).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
		tw.tween_property(chest_icon, "scale", Vector2(1.06, 1.06), 0.08)
		for i in range(5):
			var deg : float = (10.0 + float(i) * 2.5) * (1.0 if i % 2 == 0 else -1.0)
			tw.tween_property(chest_icon, "rotation_degrees", deg, 0.055)
		tw.tween_property(chest_icon, "rotation_degrees", 0.0, 0.05)
		tw.tween_property(chest_icon, "scale", Vector2(1.24, 1.24), 0.08).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
		tw.tween_callback(func():
			state["anim_done"] = true
			finish_reveal.call()
		)
	else:
		state["anim_done"] = true

	var http := HTTPRequest.new()
	http.timeout = 10.0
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
				var d = j.get_data()
				if d is Dictionary:
					var prof = d.get("profile", {})
					if prof is Dictionary:
						state["prof"] = prof
					var rw = d.get("reward", {})
					if rw is Dictionary:
						state["rw"] = rw
					state["ok"] = true
		state["http_done"] = true
		finish_reveal.call()
	)
	http.request(ApiConfig.sign_url(BACKEND_URL + "/backend/chests/open"), _headers(true), HTTPClient.METHOD_POST, "{}")


# ── HEROES (CHARACTERS) TAB ──────────────────────────────────────────────────
func _render_characters_tab(ref: float) -> void:
	var list := _characters
	if list.is_empty():
		list = [
			{"idx": 0, "name": "Cocoa",  "desc": "Fast + Light",   "rarity": "common"},
			{"idx": 1, "name": "Lilac",  "desc": "Heavy + Strong", "rarity": "rare"},
			{"idx": 2, "name": "Specs",  "desc": "Balanced",       "rarity": "rare"},
			{"idx": 3, "name": "Topper", "desc": "Strong + Slow",  "rarity": "epic"},
			{"idx": 4, "name": "Rosie",  "desc": "Light + Bouncy", "rarity": "legendary"},
		]

	for ch in list:
		if not (ch is Dictionary):
			continue
		var idx      : int    = int(ch.get("char_idx", ch.get("idx", 0)))
		var nm       : String = str(ch.get("name", "Hero"))
		var desc     : String = str(ch.get("description", ch.get("desc", "")))
		var rarity   : String = str(ch.get("rarity", "common"))
		var unlocked : bool   = false
		for u in _unlocked_chars:
			if int(u) == idx:
				unlocked = true
				break
		var selected : bool   = (_selected_char == idx)
		var is_prev_this : bool = (_preview_char == idx)
		var rcol     : Color  = RARITY_COLORS.get(rarity, _COL_TEXT_MID)

		var card := _make_card(_COL_GOLD if is_prev_this else (_COL_GREEN if selected else (rcol if unlocked else Color(0.55, 0.48, 0.42, 0.35))))
		card.gui_input.connect(func(e):
			if e is InputEventMouseButton and not e.pressed and e.button_index == MOUSE_BUTTON_LEFT:
				_play_sfx("ui_click")
				_preview_char = idx
				_preview_label_txt = "Hero: %s" % nm
				_refresh_dressup_showcase()
				_render_active_view()
		)
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", int(ref * 0.020))
		card.add_child(row)

		var portrait := TextureRect.new()
		var psz := int(ref * 0.13)
		portrait.custom_minimum_size = Vector2(psz, psz)
		portrait.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		portrait.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		portrait.texture_filter = Control.TEXTURE_FILTER_LINEAR
		var p := "res://assets/players/bunny%d/ready.png" % (idx + 1)
		if ResourceLoader.exists(p):
			portrait.texture = load(p)
		if not unlocked:
			portrait.modulate = Color(0.24, 0.22, 0.26, 0.78)
		row.add_child(portrait)

		var info := VBoxContainer.new()
		info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		info.alignment = BoxContainer.ALIGNMENT_CENTER
		info.add_theme_constant_override("separation", 3)
		row.add_child(info)

		var name_lbl := Label.new()
		name_lbl.text = nm
		UITheme.apply_label(name_lbl, _COL_TEXT_DARK if unlocked else _COL_TEXT_MID, int(ref * 0.034))
		info.add_child(name_lbl)

		var sub_lbl := Label.new()
		var char_id := str(ch.get("id", "bunny%d" % (idx + 1)))
		var cur_sh := int(_shards.get(char_id, 0))
		var req_sh := int(_SHARDS_REQ_CHR.get(rarity, 6))
		if unlocked:
			sub_lbl.text = "%s • %s" % [rarity.capitalize(), desc]
			UITheme.apply_label(sub_lbl, rcol, int(ref * 0.021))
		else:
			sub_lbl.text = "%s • %d/%d Shards" % [rarity.capitalize(), cur_sh, req_sh]
			UITheme.apply_label(sub_lbl, rcol if cur_sh > 0 else Color(0.58, 0.42, 0.30), int(ref * 0.021))
		sub_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		info.add_child(sub_lbl)
		if not unlocked:
			info.add_child(_make_shard_bar(cur_sh, req_sh, rcol, ref, false))

		var btn := Button.new()
		btn.custom_minimum_size = Vector2(int(ref * 0.25), int(ref * 0.078))
		btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		btn.add_theme_font_size_override("font_size", int(ref * 0.024))
		if selected:
			btn.text = "ACTIVE"
			btn.disabled = true
			_style_action_btn(btn, _COL_GREEN, _COL_GREEN, _COL_GREEN)
		elif unlocked:
			btn.text = "SELECT"
			_style_action_btn(btn, _COL_ICON, Color(0.84, 0.44, 0.16), Color(0.64, 0.30, 0.08))
			btn.pressed.connect(_do_select_char.bind(idx, btn))
		else:
			btn.text = "TRY ON" if not is_prev_this else "TRYING"
			_style_action_btn(btn, _COL_GOLD if is_prev_this else Color(0.60, 0.54, 0.48), Color(0.70, 0.60, 0.50), Color(0.50, 0.44, 0.38))
			btn.pressed.connect(func():
				_play_sfx("ui_click")
				_preview_char = idx
				_preview_label_txt = "Locked Hero: %s" % nm
				_refresh_dressup_showcase()
				_render_active_view()
			)
		row.add_child(btn)
		_view_root.add_child(card)


# ── COSMETIC SLOT TAB ────────────────────────────────────────────────────────
func _render_cosmetics_tab(slot: String, ref: float) -> void:
	var items : Array = []
	for it in _catalog:
		if it is Dictionary and str(it.get("slot", "")) == slot:
			items.append(it)

	if items.is_empty():
		var lbl := Label.new()
		lbl.text = "No cosmetics found in this slot."
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		UITheme.apply_label(lbl, _COL_TEXT_MID, int(ref * 0.026))
		_view_root.add_child(lbl)
		return

	for it in items:
		_view_root.add_child(_build_cosmetic_card(it, slot, ref))


func _build_cosmetic_card(item: Dictionary, slot: String, ref: float) -> Control:
	var item_id  : String = str(item.get("id", ""))
	var name_str : String = str(item.get("name", item_id))
	var rarity   : String = str(item.get("rarity", "common"))
	var owned    : bool   = _owned.has(item_id)
	var equipped : bool   = str(_equipped.get(slot, "")) == item_id
	var is_prev  : bool   = str(_preview_cosmetics.get(slot, "")) == item_id
	var rcol     : Color  = RARITY_COLORS.get(rarity, _COL_TEXT_MID)

	var card := _make_card(_COL_GOLD if is_prev else (_COL_GREEN if equipped else (rcol if owned else Color(0.55, 0.48, 0.42, 0.35))))
	card.gui_input.connect(func(e):
		if e is InputEventMouseButton and not e.pressed and e.button_index == MOUSE_BUTTON_LEFT:
			_play_sfx("ui_click")
			_preview_cosmetics[slot] = item_id
			_preview_label_txt = "%s (%s)" % [name_str, rarity.capitalize()]
			_refresh_dressup_showcase()
			_render_active_view()
	)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", int(ref * 0.018))
	card.add_child(row)

	var swatch := TextureRect.new()
	var isz := int(ref * 0.12)
	swatch.custom_minimum_size = Vector2(isz, isz)
	swatch.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	swatch.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	swatch.texture_filter = Control.TEXTURE_FILTER_LINEAR
	var icon_path := _resolve_cosmetic_path(slot, item_id)
	if icon_path != "":
		swatch.texture = load(icon_path)
	if not owned:
		swatch.modulate = Color(0.38, 0.34, 0.38, 0.85)
	row.add_child(swatch)

	var info := VBoxContainer.new()
	info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info.alignment = BoxContainer.ALIGNMENT_CENTER
	info.add_theme_constant_override("separation", 3)
	row.add_child(info)

	var name_lbl := Label.new()
	name_lbl.text = name_str
	UITheme.apply_label(name_lbl, _COL_TEXT_DARK if owned else _COL_TEXT_MID, int(ref * 0.032))
	info.add_child(name_lbl)

	var status_lbl := Label.new()
	var cur_sh := int(_shards.get(item_id, 0))
	var req_sh := int(_SHARDS_REQ_COS.get(rarity, 5))
	if equipped:
		status_lbl.text = "Equipped • %s" % rarity.capitalize()
		UITheme.apply_label(status_lbl, _COL_GREEN, int(ref * 0.022))
	elif owned:
		status_lbl.text = "Owned • %s" % rarity.capitalize()
		UITheme.apply_label(status_lbl, rcol, int(ref * 0.022))
	else:
		status_lbl.text = "%s • %d/%d Shards" % [rarity.capitalize(), cur_sh, req_sh]
		UITheme.apply_label(status_lbl, rcol if cur_sh > 0 else Color(0.58, 0.42, 0.30), int(ref * 0.022))
	info.add_child(status_lbl)
	if not owned:
		info.add_child(_make_shard_bar(cur_sh, req_sh, rcol, ref, false))

	var action_btn := Button.new()
	action_btn.custom_minimum_size = Vector2(int(ref * 0.25), int(ref * 0.076))
	action_btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	action_btn.add_theme_font_size_override("font_size", int(ref * 0.024))
	if equipped:
		action_btn.text = "UNEQUIP"
		_style_action_btn(action_btn, Color(0.58, 0.46, 0.36), Color(0.66, 0.54, 0.42), Color(0.46, 0.36, 0.28))
		action_btn.pressed.connect(_do_equip.bind(slot, "", action_btn))
	elif owned:
		action_btn.text = "EQUIP"
		_style_action_btn(action_btn, _COL_ICON, Color(0.84, 0.44, 0.16), Color(0.64, 0.30, 0.08))
		action_btn.pressed.connect(_do_equip.bind(slot, item_id, action_btn))
	else:
		action_btn.text = "TRY ON" if not is_prev else "TRYING"
		_style_action_btn(action_btn, _COL_GOLD if is_prev else Color(0.60, 0.54, 0.48), Color(0.70, 0.60, 0.50), Color(0.50, 0.44, 0.38))
		action_btn.pressed.connect(func():
			_play_sfx("ui_click")
			_preview_cosmetics[slot] = item_id
			_preview_label_txt = "%s (%s)" % [name_str, rarity.capitalize()]
			_refresh_dressup_showcase()
			_render_active_view()
		)
	row.add_child(action_btn)

	return card


# ── SERVER ACTIONS ───────────────────────────────────────────────────────────
func _do_select_char(char_idx: int, btn: Button) -> void:
	btn.disabled = true
	var http := HTTPRequest.new()
	http.timeout = 10.0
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
				var d = j.get_data()
				if d is Dictionary:
					_selected_char = int(d.get("selected_char", char_idx))
			_preview_char = -1
			_play_sfx("equip")
			character_changed.emit(_selected_char)
			_refresh_dressup_showcase()
			_render_active_view()
		else:
			btn.disabled = false
			var t := Toast.get_instance()
			if t: t.show_toast("Hero is locked — unlock it from Chests!", Toast.Kind.ERROR)
	)
	var body_str := JSON.stringify({"char_idx": char_idx})
	http.request(ApiConfig.sign_url(BACKEND_URL + "/backend/character/select"), _headers(true), HTTPClient.METHOD_POST, body_str)


func _do_equip(slot: String, item_id: String, btn: Button) -> void:
	btn.disabled = true
	var http := HTTPRequest.new()
	http.timeout = 10.0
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
				var d = j.get_data()
				if d is Dictionary:
					var eq = d.get("equipped", {})
					if eq is Dictionary:
						_equipped = eq
			_preview_cosmetics.erase(slot)
			_play_sfx("equip")
			cosmetics_changed.emit(_equipped)
			_refresh_dressup_showcase()
			_render_active_view()
		else:
			btn.disabled = false
			var t := Toast.get_instance()
			if t: t.show_toast("Could not equip — try again.", Toast.Kind.ERROR)
	)
	var body_str := JSON.stringify({"slot": slot, "item_id": item_id})
	http.request(ApiConfig.sign_url(BACKEND_URL + "/backend/cosmetics/equip"), _headers(true), HTTPClient.METHOD_POST, body_str)
