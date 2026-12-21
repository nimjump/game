extends CanvasLayer
## LeaderboardPanel.gd — Daily/weekly leaderboard, top 3 with prizes
## Same UITheme style as settings popup.

signal closed
signal replay_requested(seed: int, replay_log: PackedByteArray, char_idx: int, nickname: String, player_seed: int, address: String, gyro_active: bool, cosmetics: Dictionary)
## Emitted when the player taps a leaderboard row (anywhere except the
## replay button, which keeps its own action) — Main.gd listens for this on
## both LeaderboardPanel and VSPanel and opens the same ProfileCardPanel
## either one connects to, so "click a player -> see their profile card"
## behaves identically everywhere in the app.
signal profile_requested(player_id: String)
signal profile_updated(profile: Dictionary)

var BACKEND_URL : String = ApiConfig.base_url()   # resolved at runtime (same origin on web)
const UITheme     := preload("res://scripts/UITheme.gd")
const _TEX_HUD_X  := preload("res://assets/hud/hudX.png")
const _TEX_CHEST  := preload("res://assets/items/treasure_chest.png")

var _panel_ctrl  : Control       = null
var _list_root   : VBoxContainer = null
# Referenced by the dim overlay's gui_input handler to forward mouse-wheel
# scroll into the panel directly — see the BUG FIX comment there.
var _scroll      : ScrollContainer = null
var _tab_daily   : Button        = null
var _tab_weekly  : Button        = null
var _anim_tween  : Tween         = null

var _cur_period  : String        = "daily"   # "daily" | "weekly"
var _player_id   : String        = ""
var _auth_token  : String        = ""
var _auth_attempted : bool = false
var _has_wallet  : bool = false   # whether Nimiq Pay is connected (address present)


func _cur() -> String:
	var m = get_tree().get_root().get_node_or_null("Main") if get_tree() else null
	if m != null and m.has_method("_is_nimiq_mode"):
		return "NIM" if bool(m.call("_is_nimiq_mode")) else "Coins"
	return "NIM" if _player_id.begins_with("NQ") else "Coins"
var _pending_replay_http : HTTPRequest = null  # for cancellation
var _replay_cancelled    : bool        = false

# ── Panel auto-fit ───────────────────────────────────────────────────────────
# Same shrink/grow-to-content mechanism as VSPanel.gd (see the member doc
# comment there) — the panel used to always reserve the same tall fixed box
# no matter how few rows were in the list (or an error/loading state), leaving
# a big dead gap below short content. These refs + _fit_panel_height() let the
# panel resize itself to fit whatever's currently in _list_root, capped at the
# original max height (still scrolls internally beyond that) and floored at a
# minimum. Chrome height (everything above the scroll area: title, tab bar,
# separator) is measured live since it's more than just a single header block.
var _pc          : PanelContainer = null
var _content_mc  : MarginContainer = null
var _hdr_mc      : MarginContainer = null
var _tab_mc      : MarginContainer = null
var _sep_rect    : Control = null
var _panel_pad   : float = 0.0
var _panel_max_h : float = 0.0
var _panel_min_h : float = 0.0
var _height_tween : Tween = null

# LB-01: avatar texture cache — avoids re-rendering identical fallback avatars
var _avatar_tex_cache : Dictionary = {}   # address+size key → ImageTexture

# Prizes (loaded from backend)
var _daily_prizes  := [100.0, 50.0, 30.0]
var _weekly_prizes := [500.0, 300.0, 100.0]

const MEDAL_COLORS := [
	Color(0.960, 0.600, 0.100),   # 1st — turuncu parlak
	Color(0.820, 0.460, 0.060),   # 2nd — turuncu orta
	Color(0.700, 0.350, 0.040),   # 3rd — turuncu koyu
]
const MEDAL_EMOJIS := ["#1", "#2", "#3"]


func setup() -> void:
	_build_ui()
	hide()


func set_player_id(pid: String) -> void:
	_player_id = pid

func set_auth_token(token: String) -> void:
	_auth_token = token

func set_auth_attempted(v: bool) -> void:
	_auth_attempted = v

func set_has_wallet(v: bool) -> void:
	_has_wallet = v


func show_panel() -> void:
	_replay_cancelled = false
	if is_instance_valid(_anim_tween): _anim_tween.kill()
	show()
	# See UITheme.refresh_mouse_hover() doc comment — fixes wheel scroll not
	# working until the mouse is clicked inside the panel after opening it.
	UITheme.refresh_mouse_hover(self)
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
	_fetch_prizes_then_lb()


func hide_panel() -> void:
	print("[LB] hide_panel called stack=%s" % str(get_stack()))
	# Cancel pending replay HTTP request
	_replay_cancelled = true
	if is_instance_valid(_pending_replay_http):
		var _h := _pending_replay_http
		_pending_replay_http = null
		_h.cancel_request()
		_h.queue_free()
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


const _C_BG     := Color(0.957, 0.898, 0.800)
const _C_CARD   := Color(0.940, 0.878, 0.776)   # same card tone as the Statistics panel
const _C_BORDER := Color(0.580, 0.380, 0.220)
const _C_BROWN  := Color(0.220, 0.130, 0.060)
const _C_MID    := Color(0.480, 0.340, 0.200)
const _C_SEP    := Color(0.580, 0.380, 0.220, 0.4)
const _C_ORANGE := Color(0.780, 0.380, 0.120)

func _build_ui() -> void:
	var vw  := get_viewport().get_visible_rect().size.x
	var vh  := get_viewport().get_visible_rect().size.y
	var ref := minf(minf(vw, vh), GameConstants.VW)

	_panel_ctrl = Control.new()
	_panel_ctrl.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(_panel_ctrl)

	var dim := ColorRect.new()
	dim.color = Color(0.0, 0.0, 0.0, 0.55)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	# Tap outside the panel (on the dim) to close — consistent with every other
	# panel (Stats/Quest/Streak/Customize/VS all do this); this was the one
	# panel missing it.
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	dim.gui_input.connect(func(e):
		# BUG FIX: close on RELEASE, not press. Godot's Button.pressed signal
		# fires on release by default — closing (hide()) the instant the PRESS
		# half of a tap lands here removes this CanvasLayer from the hit-test
		# tree immediately, so the RELEASE half of that same tap "leaks"
		# through onto whatever's now exposed underneath (e.g. a bottom-nav
		# Button at the same screen position), instantly firing IT too —
		# "tap outside to close" was actually "tap outside, then immediately
		# activate whatever's behind it". Closing on release instead means
		# this dim (still visible/hit-testable during the press) consumes
		# BOTH halves of the tap, so nothing behind it ever sees either one.
		if e is InputEventMouseButton and not e.pressed and e.button_index == MOUSE_BUTTON_LEFT:
			hide_panel(); closed.emit()
		# BUG FIX ("can't scroll with mouse wheel") — see StatsPanel.gd's
		# matching dim handler comment for the full explanation. dim is a
		# full-rect MOUSE_FILTER_STOP ColorRect; forward wheel events to the
		# panel's own scrollbar directly instead of relying on them reaching
		# the ScrollContainer on their own.
		elif e is InputEventMouseButton and e.pressed and is_instance_valid(_scroll):
			if e.button_index == MOUSE_BUTTON_WHEEL_UP:
				_scroll.scroll_vertical -= _scroll.get_v_scroll_bar().page * 0.25
			elif e.button_index == MOUSE_BUTTON_WHEEL_DOWN:
				_scroll.scroll_vertical += _scroll.get_v_scroll_bar().page * 0.25
	)
	_panel_ctrl.add_child(dim)

	var pw := ref * 0.92   # FIX: ref instead of vw — prevents it growing too wide on large screens
	var ph := minf(vh * 0.88, vh - int(ref * 0.04) * 2.0)

	var pc := PanelContainer.new()
	pc.anchor_left   = 0.5; pc.anchor_right  = 0.5
	pc.anchor_top    = 0.5; pc.anchor_bottom = 0.5
	pc.offset_left   = -pw * 0.5; pc.offset_right  = pw * 0.5
	pc.offset_top    = -ph * 0.5; pc.offset_bottom = ph * 0.5
	var pc_st := StyleBoxFlat.new()
	pc_st.bg_color     = _C_BG
	pc_st.border_color = _C_BORDER
	pc_st.set_border_width_all(3)
	pc_st.set_corner_radius_all(14)
	pc_st.shadow_color = Color(0.0, 0.0, 0.0, 0.20)
	pc_st.shadow_size  = 8
	pc.add_theme_stylebox_override("panel", pc_st)
	_panel_ctrl.add_child(pc)
	_pc = pc
	_panel_max_h = ph
	_panel_min_h = vh * 0.34

	var pad := int(ref * 0.025)
	var sep := int(ref * 0.010)
	var ic  := int(ref * 0.045)
	# TOUCH-FIX: close button's tap target was only ~0.045*ref — far below the
	# ~44pt minimum recommended for touch. Bumped to a dedicated, larger size
	# (kept separate from `ic`, which other icons still use unchanged).
	var close_sz := int(ref * 0.090)
	var close_ic_sz := int(close_sz * 0.72)  # icon now fills the bigger button instead of floating tiny inside it
	_panel_pad = pad

	var outer := VBoxContainer.new()
	outer.add_theme_constant_override("separation", 0)
	pc.add_child(outer)

	# ── Title ──
	var hdr_mc := _make_margin(pad, pad, pad / 2, pad)
	outer.add_child(hdr_mc)
	_hdr_mc = hdr_mc

	var hdr := HBoxContainer.new()
	hdr.alignment = BoxContainer.ALIGNMENT_CENTER
	hdr_mc.add_child(hdr)

	hdr.add_child(UITheme.lucide_icon("trophy", int(ref * 0.038), _C_ORANGE))

	var title_lbl := Label.new()
	title_lbl.text = "LEADERBOARD"
	title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_lbl.horizontal_alignment  = HORIZONTAL_ALIGNMENT_CENTER
	UITheme.apply_label(title_lbl, _C_BROWN, int(ref * 0.048))
	hdr.add_child(title_lbl)

	var close_btn := Button.new()
	close_btn.custom_minimum_size = Vector2(close_sz, close_sz)
	close_btn.pressed.connect(func(): hide_panel(); closed.emit())
	_warm_btn(close_btn, 8)
	var close_center := CenterContainer.new()
	close_center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	close_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	close_btn.add_child(close_center)
	var close_ic := TextureRect.new()
	close_ic.texture = _TEX_HUD_X
	close_ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	close_ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	close_ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
	close_ic.custom_minimum_size = Vector2(close_ic_sz, close_ic_sz)
	close_center.add_child(close_ic)
	hdr.add_child(close_btn)

	# ── Tab bar: Daily | Weekly ──
	var tab_mc := _make_margin(pad, pad, sep, sep)
	outer.add_child(tab_mc)
	_tab_mc = tab_mc

	var tab_row := HBoxContainer.new()
	tab_row.add_theme_constant_override("separation", int(ref * 0.012))
	tab_mc.add_child(tab_row)

	_tab_daily = _make_tab_btn("Daily", ref)
	_tab_daily.pressed.connect(func(): _switch_period("daily"))
	tab_row.add_child(_tab_daily)

	_tab_weekly = _make_tab_btn("Weekly", ref)
	_tab_weekly.pressed.connect(func(): _switch_period("weekly"))
	tab_row.add_child(_tab_weekly)

	_update_tabs()

	# ── Separator ──
	var sep_line := HSeparator.new()
	sep_line.add_theme_color_override("color", _C_SEP)
	outer.add_child(sep_line)
	_sep_rect = sep_line

	# ── Scroll ──
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical    = Control.SIZE_EXPAND_FILL
	scroll.size_flags_horizontal  = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.vertical_scroll_mode   = ScrollContainer.SCROLL_MODE_AUTO
	scroll.scroll_deadzone        = 0
	scroll.follow_focus           = false
	outer.add_child(scroll)
	_scroll = scroll

	var content_mc := _make_margin(pad)
	content_mc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(content_mc)
	_content_mc = content_mc

	_list_root = VBoxContainer.new()
	_list_root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_root.add_theme_constant_override("separation", sep)
	content_mc.add_child(_list_root)

	_set_loading()


func _make_tab_btn(txt: String, ref: float) -> Button:
	var btn := Button.new()
	btn.text = txt
	btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn.custom_minimum_size   = Vector2(0, int(ref * 0.065))
	_warm_ghost_btn(btn, 8)
	btn.add_theme_font_size_override("font_size", int(ref * 0.030))
	return btn


func _update_tabs() -> void:
	if not is_instance_valid(_tab_daily) or not is_instance_valid(_tab_weekly):
		return
	var active_col   := Color(0.780, 0.380, 0.120)   # turuncu — aktif
	var inactive_col := Color(0.480, 0.340, 0.200)   # orta kahve — pasif
	# Aktif tab: turuncu dolgu; pasif tab: ghost
	if _cur_period == "daily":
		_warm_btn(_tab_daily, 8)
		_tab_daily.add_theme_color_override("font_color", Color(0.957, 0.898, 0.800))
		_warm_ghost_btn(_tab_weekly, 8)
		_tab_weekly.add_theme_color_override("font_color", inactive_col)
	else:
		_warm_btn(_tab_weekly, 8)
		_tab_weekly.add_theme_color_override("font_color", Color(0.957, 0.898, 0.800))
		_warm_ghost_btn(_tab_daily, 8)
		_tab_daily.add_theme_color_override("font_color", inactive_col)


func _switch_period(period: String) -> void:
	if _cur_period == period:
		return
	_cur_period = period
	_update_tabs()
	_fetch_lb()


# ── Data loading ──────────────────────────────────────────────────────────────

## BUG FIX: transient network failures — result != SUCCESS, code 0 (CORS/
## fetch-level failure), or a 502 — used to be treated as final and shown to
## the player immediately. In devtools/tunnel testing this fires constantly
## on the very FIRST request or two right after a Cloudflare Quick Tunnel
## comes up: the tunnel can answer a readiness poll and still 502 the next
## real request a moment later while its edge routing finishes settling —
## a known Quick Tunnel quirk, not a config/CORS bug. One quiet retry after
## a short delay absorbs that without bothering the player; only a SECOND
## consecutive failure is treated as a real problem.
const _RETRYABLE_CODES := [0, 502, 503, 504]

func _fetch_prizes_then_lb(_retry: bool = false) -> void:
	var http := HTTPRequest.new()
	http.timeout = 5.0
	add_child(http)
	# BUG FIX: "Lambda capture at index 0 was freed" — LeaderboardPanel (self)
	# or this http node can be freed mid-flight (panel closed/queue_free'd, or
	# a window-resize rebuild) before the response lands.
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
				var dp = d.get("daily", {})
				var wp = d.get("weekly", {})
				_daily_prizes  = [dp.get("first", 100.0), dp.get("second", 50.0), dp.get("third", 30.0)]
				_weekly_prizes = [wp.get("first", 500.0), wp.get("second", 300.0), wp.get("third", 100.0)]
			_fetch_lb()
			return
		if not _retry and code in _RETRYABLE_CODES:
			await get_tree().create_timer(0.8).timeout
			_fetch_prizes_then_lb(true)
			return
		_fetch_lb()
	)
	http.request(ApiConfig.sign_url(BACKEND_URL + "/backend/leaderboard/prizes"))


func _fetch_lb(_retry: bool = false) -> void:
	_set_loading()
	var http := HTTPRequest.new()
	http.timeout = 6.0
	add_child(http)
	# BUG FIX: "Lambda capture at index 0 was freed" — LeaderboardPanel (self)
	# or this http node can be freed mid-flight (panel closed/queue_free'd, or
	# a window-resize rebuild) before the response lands.
	var _alive : WeakRef = weakref(self)
	http.request_completed.connect(ApiConfig.check_clock_skew)
	http.request_completed.connect(func(result, code, _h, body):
		if not is_instance_valid(http): return
		http.queue_free()
		if _alive.get_ref() == null: return
		if result == HTTPRequest.RESULT_SUCCESS and code == 200:
			var j := JSON.new()
			if j.parse(body.get_string_from_utf8()) == OK:
				_build_list(j.get_data())
				return
		if not _retry and code in _RETRYABLE_CODES:
			await get_tree().create_timer(0.8).timeout
			_fetch_lb(true)
			return
		_show_error("Could not connect to server. Code: %d" % code)
		Toast.network_error("leaderboard code=%d" % code)
	)
	var headers : PackedStringArray = []
	if _auth_token != "":
		headers.append("Authorization: Bearer " + _auth_token)
	http.request(ApiConfig.sign_url(BACKEND_URL + "/backend/leaderboard?period=%s&limit=10" % _cur_period), headers)


## ── Warm beige button helpers ────────────────────────────────────────────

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
## Outlined terracotta at rest, fills solid on hover/press — reads as a
## secondary, in-row action rather than competing with the panel's primary
## filled buttons (close / tabs). Shared visual language with StatsPanel.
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
	# Icon flips from terracotta (outline) to cream (filled) on hover/press.
	btn.add_theme_color_override("icon_normal_color",  _C_ORANGE)
	btn.add_theme_color_override("icon_hover_color",   _C_BG)
	btn.add_theme_color_override("icon_pressed_color", _C_BG)
	btn.add_theme_color_override("font_color",         _C_ORANGE)
	btn.add_theme_color_override("font_hover_color",   _C_BG)
	btn.add_theme_color_override("font_pressed_color", _C_BG)
	btn.tooltip_text = "Watch replay"
	btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND


func _make_margin(l: int, r: int = -1, t: int = -1, b: int = -1) -> MarginContainer:
	if r < 0: r = l
	if t < 0: t = l
	if b < 0: b = l
	var mc := MarginContainer.new()
	mc.add_theme_constant_override("margin_left",   l)
	mc.add_theme_constant_override("margin_right",  r)
	mc.add_theme_constant_override("margin_top",    t)
	mc.add_theme_constant_override("margin_bottom", b)
	return mc


func _set_loading() -> void:
	for c in _list_root.get_children():
		c.queue_free()
	var ref := minf(minf(
		get_viewport().get_visible_rect().size.x,
		get_viewport().get_visible_rect().size.y), GameConstants.VW)
	var lbl := Label.new()
	lbl.text = "Loading leaderboard..."
	UITheme.apply_label(lbl, _C_MID, int(ref * 0.030))
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_list_root.add_child(lbl)
	_fit_panel_height()


# ── List building ────────────────────────────────────────────────────────────

func _build_list(data: Variant) -> void:
	for c in _list_root.get_children():
		c.queue_free()

	var entries : Array = []
	if data is Dictionary:
		entries = data.get("entries", data.get("sessions", []))
	elif data is Array:
		entries = data

	var ref := minf(minf(
		get_viewport().get_visible_rect().size.x,
		get_viewport().get_visible_rect().size.y), GameConstants.VW)

	var league_data : Dictionary = {}
	if data is Dictionary and data.get("league", null) is Dictionary:
		league_data = data.get("league", {})
	if not league_data.is_empty():
		_list_root.add_child(_build_league_card(league_data, ref))

	# Banner: show only if neither player_id nor session token exists
	if _player_id == "" and _auth_token == "" and OS.has_feature("web"):
		var banner := PanelContainer.new()
		banner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var st := StyleBoxFlat.new()
		st.bg_color     = _C_CARD
		st.border_color = _C_BORDER
		st.set_border_width_all(2)
		st.set_corner_radius_all(8)
		banner.add_theme_stylebox_override("panel", st)
		_list_root.add_child(banner)

		var bmc := MarginContainer.new()
		for side in ["margin_left","margin_right","margin_top","margin_bottom"]:
			bmc.add_theme_constant_override(side, int(ref * 0.018))
		banner.add_child(bmc)

		var brow := HBoxContainer.new()
		brow.add_theme_constant_override("separation", int(ref * 0.012))
		bmc.add_child(brow)

		brow.add_child(UITheme.lucide_icon("wallet", int(ref * 0.032), _C_ORANGE))

		var blbl := Label.new()
		blbl.text = "Connect wallet to save your scores"
		blbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		blbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		UITheme.apply_label(blbl, _C_BROWN, int(ref * 0.026))
		brow.add_child(blbl)

		var bbtn := Button.new()
		bbtn.text = "Connect"
		bbtn.add_theme_font_size_override("font_size", int(ref * 0.026))
		bbtn.custom_minimum_size = Vector2(int(ref * 0.22), int(ref * 0.055))
		_warm_btn(bbtn, 8)
		bbtn.pressed.connect(func():
			bbtn.disabled = true
			bbtn.text = "..."
			_request_connect(bbtn, blbl)
		)
		brow.add_child(bbtn)

	if entries.is_empty():
		var empty_lbl := Label.new()
		empty_lbl.text = "No scores yet - play a run to claim the top spot!"
		empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		empty_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		UITheme.apply_label(empty_lbl, _C_MID, int(ref * 0.026))
		_list_root.add_child(empty_lbl)
		UITheme.set_scroll_passthrough(_list_root)
		_fit_panel_height()
		return

	var prizes := _daily_prizes if _cur_period == "daily" else _weekly_prizes
	var pad    := int(ref * 0.010)

	# ── Column headers ──
	var hdr_row := HBoxContainer.new()
	hdr_row.add_theme_constant_override("separation", int(ref * 0.008))
	_list_root.add_child(hdr_row)
	hdr_row.add_child(_make_col_label("#",      ref, 0.10, _C_BROWN, true))
	hdr_row.add_child(_make_col_label("Player", ref, 0.45, _C_BROWN, true))
	var sc_h := _make_col_label("Score", ref, 0.22, _C_BROWN, true)
	sc_h.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	hdr_row.add_child(sc_h)
	var pr_h := _make_col_label("Prize", ref, 0.13, _C_BROWN, true)
	pr_h.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	hdr_row.add_child(pr_h)
	var dt_h := _make_col_label("Date", ref, 0.10, _C_BROWN, true)
	dt_h.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	hdr_row.add_child(dt_h)
	# Reserve the same trailing width the replay-button column takes in each
	# data row below, so Score / Prize / Date line up with the numbers.
	var hdr_spacer := Control.new()
	hdr_spacer.custom_minimum_size = Vector2(int(ref * 0.056), 0)
	hdr_row.add_child(hdr_spacer)

	var sep_hdr := HSeparator.new()
	sep_hdr.add_theme_color_override("color", _C_SEP)
	_list_root.add_child(sep_hdr)

	# ── All rows (uniform style, medals for top 3) ──
	for i in entries.size():
		var e       : Dictionary = entries[i]
		var rank    : int        = e.get("rank", i + 1)
		var address : String     = str(e.get("player_id", e.get("address", "")))
		var _raw_nick : String   = str(e.get("nickname", ""))
		# Shared nickname-or-short-address rule (see UITheme.display_name) so the
		# leaderboard matches VS / settings / everywhere exactly.
		var nick : String = UITheme.display_name(_raw_nick, address)
		var score   : int        = e.get("server_score", e.get("client_score", 0))
		var ts      : int        = e.get("submitted_at", 0)
		var prize   : float      = prizes[i] if i < prizes.size() else 0.0

		# Top-3 get medal color, others get dim text
		var rank_col  : Color  = _C_MID
		var rank_text : String = "#%d" % rank
		if i < 3:
			rank_col  = MEDAL_COLORS[i]
			rank_text = MEDAL_EMOJIS[i]

		var row_pc := PanelContainer.new()
		row_pc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var row_st := StyleBoxFlat.new()
		row_st.bg_color     = _C_CARD
		row_st.border_color = _C_BORDER
		row_st.set_border_width_all(1)
		row_st.set_corner_radius_all(8)
		row_pc.add_theme_stylebox_override("panel", row_st)
		_list_root.add_child(row_pc)

		# ── Tap row → open profile card ──────────────────────────────────
		# Same press/release-distance gesture as VSPanel's card tap (see
		# VSPanel.gd's _build_room_card): only counts as a click if the
		# release stays close to the press point, so a scroll-drag through
		# the list is never mistaken for opening a profile. The replay
		# button (added below, if present) is its own Button and consumes
		# its own clicks first, so this doesn't steal that tap.
		row_pc.mouse_filter = Control.MOUSE_FILTER_STOP
		row_pc.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		var _row_address := address
		var _press_gpos := [Vector2.ZERO]
		var _armed := [false]
		row_pc.gui_input.connect(func(ev: InputEvent):
			if _row_address == "": return
			if ev is InputEventMouseButton and ev.button_index == MOUSE_BUTTON_LEFT:
				if ev.pressed:
					_press_gpos[0] = ev.global_position
					_armed[0] = true
				elif _armed[0]:
					_armed[0] = false
					if ev.global_position.distance_to(_press_gpos[0]) < ref * 0.045:
						pass  # DISABLED: profile_requested.emit(_row_address)
		)

		var row_mc := _make_margin(pad)
		row_pc.add_child(row_mc)

		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", int(ref * 0.008))
		row_mc.add_child(row)

		var rank_lbl := _make_col_label(rank_text, ref, 0.10, rank_col, i < 3)
		row.add_child(rank_lbl)

		var player_cell := HBoxContainer.new()
		player_cell.size_flags_horizontal    = Control.SIZE_EXPAND_FILL
		player_cell.size_flags_vertical      = Control.SIZE_SHRINK_CENTER
		player_cell.size_flags_stretch_ratio = 0.45
		player_cell.add_theme_constant_override("separation", int(ref * 0.010))
		player_cell.alignment = BoxContainer.ALIGNMENT_BEGIN
		row.add_child(player_cell)

		var avatar_size := int(ref * 0.040)
		var avatar := _make_nimiq_avatar(address, avatar_size)
		avatar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		player_cell.add_child(avatar)

		var nick_col : Color = _C_BROWN
		var id_lbl := Label.new()
		id_lbl.text = nick
		id_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		id_lbl.clip_text = true
		id_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		id_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		UITheme.apply_label(id_lbl, nick_col, int(ref * (0.028 if i < 3 else 0.026)))
		player_cell.add_child(id_lbl)

		var has_replay_e : bool   = e.get("has_replay", false)
		var session_id_e : String = str(e.get("session_id", ""))

		var score_lbl := _make_col_label(str(score), ref, 0.22, _C_ORANGE, i < 3)
		score_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		row.add_child(score_lbl)

		var prize_str := (str(snappedf(float(prize), 0.0001))) if prize > 0 else "-"
		var prize_col := Color(0.820, 0.580, 0.100) if prize > 0 else _C_MID  # gold
		var prize_lbl := _make_col_label(prize_str, ref, 0.13, prize_col, prize > 0)
		prize_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		row.add_child(prize_lbl)

		var time_str := ""
		if ts > 0:
			# BUG FIX: Time.get_datetime_dict_from_unix_time() breaks the
			# timestamp down in UTC, but the backend's daily leaderboard
			# periods are UTC+3 (see backend/game/leaderboard.go's utc3).
			# A score submitted at, say, 01:00 UTC+3 is 22:00 the PREVIOUS
			# day in UTC — so entries the backend correctly grouped into
			# the same UTC+3 day were displaying two different dates here,
			# making one leaderboard look like it spanned two days. Shift
			# by +3h before formatting to match the backend's own boundary.
			var dt := Time.get_datetime_dict_from_unix_time(ts + 3 * 3600)
			time_str = "%02d.%02d" % [dt.day, dt.month]
		var time_lbl := _make_col_label(time_str, ref, 0.10, _C_MID, false)
		time_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		row.add_child(time_lbl)

		if has_replay_e and session_id_e != "":
			var rp_btn := Button.new()
			rp_btn.text = ""
			var _rp_ic_path : String = UITheme.get_theme_assets().get("icon_play", "")
			var rp_size := int(ref * 0.056)
			if ResourceLoader.exists(_rp_ic_path):
				rp_btn.icon = load(_rp_ic_path)
				rp_btn.expand_icon = true
				rp_btn.icon_alignment          = HORIZONTAL_ALIGNMENT_CENTER
				rp_btn.vertical_icon_alignment = VERTICAL_ALIGNMENT_CENTER
				rp_btn.add_theme_constant_override("icon_max_width", int(rp_size * 0.5))
			else:
				rp_btn.text = "▶"
				rp_btn.add_theme_font_size_override("font_size", int(ref * 0.020))
			rp_btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			rp_btn.size_flags_horizontal = Control.SIZE_SHRINK_END
			_replay_icon_btn(rp_btn, rp_size)
			rp_btn.pressed.connect(_fetch_and_emit_replay.bind(session_id_e, rp_btn))
			row.add_child(rp_btn)

			# Copy/share a direct link to this entry's replay (ApiConfig.replay_url)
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
				link_btn.add_theme_constant_override("icon_max_width", int(rp_size * 0.5))
			else:
				link_btn.text = "LINK"
				UITheme._apply_pixel_font(link_btn)
				link_btn.add_theme_font_size_override("font_size", int(ref * 0.016))
			link_btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			link_btn.size_flags_horizontal = Control.SIZE_SHRINK_END
			_replay_icon_btn(link_btn, rp_size)
			link_btn.tooltip_text = "Copy replay link"
			# DISABLED: link_btn.pressed.connect(func(): _share_replay_link(session_id_e))
			row.add_child(link_btn)
		else:
			var spacer := Control.new()
			spacer.custom_minimum_size = Vector2(int(ref * 0.056 * 2 + ref * 0.006), 0)
			row.add_child(spacer)

	UITheme.set_scroll_passthrough(_list_root)
	_fit_panel_height()


func _league_tier_palette(tid: String) -> Dictionary:
	match tid.to_lower():
		"bronze":
			return {"label": "BRONZE", "short": "BRZ", "accent": Color(0.740, 0.440, 0.200), "bg": Color(0.955, 0.870, 0.760), "icon": "medal"}
		"silver":
			return {"label": "SILVER", "short": "SLV", "accent": Color(0.460, 0.540, 0.640), "bg": Color(0.915, 0.935, 0.955), "icon": "medal"}
		"gold":
			return {"label": "GOLD", "short": "GLD", "accent": Color(0.840, 0.580, 0.060), "bg": Color(0.990, 0.925, 0.720), "icon": "trophy"}
		"diamond":
			return {"label": "DIAMOND", "short": "DIA", "accent": Color(0.180, 0.600, 0.840), "bg": Color(0.860, 0.950, 0.990), "icon": "sparkles"}
		"champion":
			return {"label": "CHAMP", "short": "CHP", "accent": Color(0.560, 0.260, 0.780), "bg": Color(0.935, 0.870, 0.985), "icon": "star"}
		_:
			return {"label": tid.left(4).to_upper(), "short": tid.left(3).to_upper(), "accent": Color(0.760, 0.480, 0.140), "bg": Color(0.95, 0.89, 0.78), "icon": "trophy"}


func _build_league_card(league: Dictionary, ref: float) -> Control:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var st := StyleBoxFlat.new()
	st.bg_color     = Color(0.985, 0.935, 0.835)
	st.border_color = Color(0.780, 0.500, 0.140)
	st.set_border_width_all(2)
	st.border_width_bottom = 4
	st.set_corner_radius_all(12)
	card.add_theme_stylebox_override("panel", st)

	var pad := int(ref * 0.020)
	var mc := _make_margin(pad, pad, int(pad * 0.82), int(pad * 0.85))
	card.add_child(mc)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", int(ref * 0.012))
	mc.add_child(vbox)

	var cur_tier : String = str(league.get("current_tier", "Unranked"))
	var w_score  : int    = int(league.get("weekly_best_score", 0))
	var next_t   : String = str(league.get("next_tier", "Bronze Hopper"))
	var next_sc  : int    = maxi(1, int(league.get("next_tier_score", 500)))

	# Header: crest badge + tier title + best score pill
	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", int(ref * 0.012))
	top.alignment = BoxContainer.ALIGNMENT_CENTER
	vbox.add_child(top)

	var crest := PanelContainer.new()
	var crst := StyleBoxFlat.new()
	crst.bg_color = Color(0.280, 0.170, 0.080)
	crst.border_color = Color(0.900, 0.640, 0.140)
	crst.set_border_width_all(2)
	crst.set_corner_radius_all(9)
	crst.set_content_margin_all(6)
	crest.add_theme_stylebox_override("panel", crst)
	var trophy_tr := TextureRect.new()
	if ResourceLoader.exists("res://assets/hud/trophy_icon.png"):
		trophy_tr.texture = load("res://assets/hud/trophy_icon.png")
	trophy_tr.custom_minimum_size = Vector2(int(ref * 0.044), int(ref * 0.044))
	trophy_tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	trophy_tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	crest.add_child(trophy_tr)
	top.add_child(crest)

	var title_col := VBoxContainer.new()
	title_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_col.add_theme_constant_override("separation", 1)
	top.add_child(title_col)

	var kick_lbl := Label.new()
	kick_lbl.text = "WEEKLY TROPHY ROAD"
	UITheme.apply_label(kick_lbl, _C_ORANGE, int(ref * 0.018))
	title_col.add_child(kick_lbl)

	var title_lbl := Label.new()
	title_lbl.text = cur_tier
	UITheme.apply_label(title_lbl, _C_BROWN, int(ref * 0.028))
	title_col.add_child(title_lbl)

	var score_col := VBoxContainer.new()
	score_col.alignment = BoxContainer.ALIGNMENT_CENTER
	score_col.add_theme_constant_override("separation", 1)
	top.add_child(score_col)

	var sc_cap := Label.new()
	sc_cap.text = "WEEK BEST"
	sc_cap.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	UITheme.apply_label(sc_cap, _C_MID, int(ref * 0.016))
	score_col.add_child(sc_cap)

	var score_lbl := Label.new()
	score_lbl.text = "%d / %d" % [w_score, next_sc]
	score_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	UITheme.apply_label(score_lbl, _C_ORANGE, int(ref * 0.024))
	score_col.add_child(score_lbl)

	# Rounded glossy progress bar toward next league tier
	var pct := clampf(float(w_score) / float(next_sc), 0.0, 1.0)
	var bar_h := int(ref * 0.020)
	var track := PanelContainer.new()
	track.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	track.custom_minimum_size = Vector2(0, bar_h)
	var tst := StyleBoxFlat.new()
	tst.bg_color = Color(0.810, 0.700, 0.560)
	tst.border_color = Color(0.620, 0.440, 0.260, 0.75)
	tst.set_border_width_all(1)
	tst.set_corner_radius_all(int(bar_h * 0.5))
	track.add_theme_stylebox_override("panel", tst)
	vbox.add_child(track)

	var bar_inner := Control.new()
	bar_inner.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bar_inner.clip_contents = true
	track.add_child(bar_inner)

	if pct > 0.0:
		var fill := Panel.new()
		fill.anchor_left = 0.0; fill.anchor_right = clampf(pct, 0.04, 1.0)
		fill.anchor_top = 0.0; fill.anchor_bottom = 1.0
		fill.offset_left = 1; fill.offset_right = -1
		fill.offset_top = 1; fill.offset_bottom = -1
		var fst := StyleBoxFlat.new()
		fst.bg_color = Color(0.900, 0.580, 0.100)
		fst.set_corner_radius_all(int(bar_h * 0.5))
		fill.add_theme_stylebox_override("panel", fst)
		bar_inner.add_child(fill)

	# 5 Distinct Tier Crest Milestones
	var tiers : Array = league.get("tiers", [])
	var chest_tex : Texture2D = load("res://assets/items/treasure_chest.png") if ResourceLoader.exists("res://assets/items/treasure_chest.png") else null
	if not tiers.is_empty():
		var strip := HBoxContainer.new()
		strip.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		strip.add_theme_constant_override("separation", int(ref * 0.008))
		vbox.add_child(strip)

		var claimable_tier : Dictionary = {}
		for t in tiers:
			if not (t is Dictionary): continue
			var tid : String = str(t.get("id", ""))
			var pal : Dictionary = _league_tier_palette(tid)
			var short_name : String = str(pal.get("short", tid.left(3).to_upper()))
			var accent : Color = pal.get("accent", _C_ORANGE)
			var tint_bg : Color = pal.get("bg", Color(0.94, 0.88, 0.78))
			var icon_nm : String = str(pal.get("icon", "medal"))
			var unlocked : bool = bool(t.get("unlocked", false))
			var claimed  : bool = bool(t.get("claimed", false))
			var claimable : bool = bool(t.get("claimable", false))
			var chests : int = int(t.get("chests", 1))
			var min_sc : int = int(t.get("min_score", 0))
			if claimable and claimable_tier.is_empty():
				claimable_tier = t

			var tile := PanelContainer.new()
			tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			var pst := StyleBoxFlat.new()
			pst.set_corner_radius_all(9)
			pst.content_margin_left = 4; pst.content_margin_right = 4
			pst.content_margin_top = 6;  pst.content_margin_bottom = 6
			if claimed:
				pst.bg_color = Color(0.840, 0.935, 0.820)
				pst.border_color = Color(0.240, 0.620, 0.280)
				pst.set_border_width_all(2)
				pst.border_width_bottom = 3
			elif claimable:
				pst.bg_color = Color(1.000, 0.915, 0.660)
				pst.border_color = Color(0.840, 0.440, 0.060)
				pst.set_border_width_all(2)
				pst.border_width_bottom = 4
			elif unlocked:
				pst.bg_color = tint_bg
				pst.border_color = accent
				pst.set_border_width_all(1)
				pst.border_width_bottom = 3
			else:
				pst.bg_color = Color(0.905, 0.855, 0.780, 0.78)
				pst.border_color = Color(0.720, 0.630, 0.520, 0.55)
				pst.set_border_width_all(1)
			tile.add_theme_stylebox_override("panel", pst)
			strip.add_child(tile)

			var pcol := VBoxContainer.new()
			pcol.alignment = BoxContainer.ALIGNMENT_CENTER
			pcol.add_theme_constant_override("separation", 3)
			tile.add_child(pcol)

			# Tier medal icon
			var ic_wrap := CenterContainer.new()
			var ic_col := Color(0.200, 0.580, 0.240) if claimed else (accent if (unlocked or claimable) else Color(0.56, 0.48, 0.40, 0.7))
			ic_wrap.add_child(UITheme.lucide_icon("check-circle" if claimed else icon_nm, int(ref * 0.026), ic_col))
			pcol.add_child(ic_wrap)

			var nl := Label.new()
			nl.text = short_name
			nl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			UITheme.apply_label(nl, _C_BROWN if (unlocked or claimable or claimed) else _C_MID, int(ref * 0.018))
			pcol.add_child(nl)

			# Reward row: crisp chest sprite + count (or DONE)
			if claimed:
				var ok_l := Label.new()
				ok_l.text = "DONE"
				ok_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
				UITheme.apply_label(ok_l, Color(0.180, 0.560, 0.220), int(ref * 0.016))
				pcol.add_child(ok_l)
			else:
				var rw_row := HBoxContainer.new()
				rw_row.alignment = BoxContainer.ALIGNMENT_CENTER
				rw_row.add_theme_constant_override("separation", 2)
				pcol.add_child(rw_row)
				if chest_tex:
					var ci := TextureRect.new()
					ci.texture = chest_tex
					ci.custom_minimum_size = Vector2(int(ref * 0.022), int(ref * 0.022))
					ci.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
					ci.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
					if not unlocked and not claimable:
						ci.modulate.a = 0.65
					rw_row.add_child(ci)
				var rl := Label.new()
				rl.text = "x%d" % chests
				UITheme.apply_label(rl, Color(0.760, 0.320, 0.040) if claimable else _C_MID, int(ref * 0.017))
				rw_row.add_child(rl)

			# Score threshold footer (e.g. 500, 1.5k, 3k)
			if min_sc > 0:
				var sc_t := Label.new()
				if min_sc >= 1000:
					sc_t.text = ("%dk" % (min_sc / 1000)) if (min_sc % 1000 == 0) else ("%.1fk" % (float(min_sc) / 1000.0))
				else:
					sc_t.text = str(min_sc)
				sc_t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
				UITheme.apply_label(sc_t, Color(0.56, 0.44, 0.30, 0.85), int(ref * 0.014))
				pcol.add_child(sc_t)

		if not claimable_tier.is_empty():
			var ct_id := str(claimable_tier.get("id", ""))
			var ct_name := str(claimable_tier.get("name", "League"))
			var ct_chests := int(claimable_tier.get("chests", 1))
			var ct_nim := int(claimable_tier.get("nim", 20))
			var cbtn := Button.new()
			cbtn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			cbtn.custom_minimum_size.y = int(ref * 0.070)
			cbtn.text = "CLAIM %s: +%d CHEST%s & +%d %s" % [ct_name.to_upper(), ct_chests, "" if ct_chests == 1 else "S", ct_nim, _cur().to_upper()]
			cbtn.add_theme_font_size_override("font_size", int(ref * 0.023))
			_warm_btn(cbtn, 10)
			var g_n := StyleBoxFlat.new(); var g_h := StyleBoxFlat.new(); var g_p := StyleBoxFlat.new()
			for gs in [g_n, g_h, g_p]:
				gs.set_corner_radius_all(10)
				gs.border_width_top = 1; gs.border_width_left = 1; gs.border_width_right = 1
			g_n.bg_color = Color(0.840, 0.440, 0.080); g_n.border_color = Color(0.540, 0.240, 0.040); g_n.border_width_bottom = 4
			g_h.bg_color = Color(0.920, 0.520, 0.140); g_h.border_color = Color(0.620, 0.300, 0.060); g_h.border_width_bottom = 4
			g_p.bg_color = Color(0.700, 0.340, 0.060); g_p.border_color = Color(0.460, 0.200, 0.040); g_p.border_width_bottom = 2
			cbtn.add_theme_stylebox_override("normal", g_n)
			cbtn.add_theme_stylebox_override("hover", g_h)
			cbtn.add_theme_stylebox_override("pressed", g_p)
			cbtn.add_theme_color_override("font_color", Color.WHITE)
			cbtn.pressed.connect(func(): _claim_league_tier(ct_id, cbtn))
			vbox.add_child(cbtn)
		else:
			var sub := Label.new()
			sub.text = "Score %d+ this week to unlock %s!" % [next_sc, next_t] if w_score < next_sc else "All weekly league rewards unlocked!"
			sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			UITheme.apply_label(sub, _C_MID, int(ref * 0.020))
			vbox.add_child(sub)

	return card


func _claim_league_tier(tier_id: String, btn: Button) -> void:
	if tier_id == "" or _auth_token == "":
		return
	btn.disabled = true
	btn.text = "Claiming..."
	var http := HTTPRequest.new()
	http.timeout = 8.0
	add_child(http)
	var _alive : WeakRef = weakref(self)
	http.request_completed.connect(ApiConfig.check_clock_skew)
	http.request_completed.connect(func(result, code, _h, body):
		if not is_instance_valid(http): return
		http.queue_free()
		if _alive.get_ref() == null: return
		if result == HTTPRequest.RESULT_SUCCESS and code == 200:
			var j := JSON.new()
			if j.parse(body.get_string_from_utf8()) == OK and j.get_data() is Dictionary:
				var d : Dictionary = j.get_data()
				if d.has("profile") and d["profile"] is Dictionary:
					profile_updated.emit(d["profile"])
				var rc := int(d.get("reward_chests", 0))
				var rn := int(d.get("reward_nim", 0))
				var inst := Toast.get_instance()
				if inst:
					inst.show_toast("League reward! +%d Chest%s & +%d %s" % [rc, "" if rc == 1 else "s", rn, _cur()], Toast.Kind.SUCCESS)
			_fetch_lb()
		else:
			if is_instance_valid(btn):
				btn.disabled = false
				btn.text = "Retry Claim"
	)
	var headers : PackedStringArray = ["Authorization: Bearer " + _auth_token]
	http.request(ApiConfig.sign_url(BACKEND_URL + "/backend/league/claim?tier_id=" + tier_id.uri_encode()), headers, HTTPClient.METHOD_POST, "")


func _make_col_label(txt: String, ref: float, w_ratio: float, col: Color, bold: bool) -> Label:
	var lbl := Label.new()
	lbl.text = txt
	var sz := int(ref * (0.030 if bold else 0.026))
	UITheme.apply_label(lbl, col, sz)
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl.size_flags_stretch_ratio = w_ratio
	lbl.clip_text = true
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	# BUG FIX: HBoxContainer doesn't stretch children to its own height by
	# default — each Label kept its natural (short) text-line height and sat
	# top-aligned inside the taller row (row height is set by the avatar/play
	# button), so `vertical_alignment = CENTER` above had no extra room to
	# center within and the text visually hugged the top of each pill. Only
	# the play button (rp_btn below) had SIZE_SHRINK_CENTER set, which is why
	# it alone looked centered. Same flag here fixes every text column.
	lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return lbl


func _make_nimiq_avatar(address: String, size: int) -> TextureRect:
	var tr := TextureRect.new()
	tr.custom_minimum_size = Vector2(size, size)
	tr.expand_mode    = TextureRect.EXPAND_IGNORE_SIZE
	tr.stretch_mode   = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	tr.texture_filter = Control.TEXTURE_FILTER_LINEAR
	# Always draw fallback avatar (visible immediately)
	tr.texture = _make_fallback_avatar(address, size)
	# If on web, load real Nimiq avatar on top
	if OS.has_feature("web") and address != "" and address != "null" and address != "undefined":
		_load_nimiq_avatar_async(tr, address, size)
	return tr


## Generates a round avatar with deterministic color + initial letter from address hash.
## Used as fallback outside web and until loading completes on web.
func _make_fallback_avatar(address: String, size: int) -> ImageTexture:
	var cache_key := address + "@" + str(size)
	if _avatar_tex_cache.has(cache_key): return _avatar_tex_cache[cache_key]
	# Color palette — vivid colors close to Nimiq tones
	const PALETTE := [
		Color(0.13, 0.60, 0.90),  # mavi
		Color(0.40, 0.78, 0.22),  # green
		Color(0.96, 0.65, 0.14),  # turuncu
		Color(0.82, 0.28, 0.28),  # red
		Color(0.60, 0.35, 0.85),  # mor
		Color(0.20, 0.72, 0.65),  # teal
		Color(0.95, 0.38, 0.60),  # pembe
		Color(0.45, 0.55, 0.70),  # gri-mavi
	]

	# Pick deterministic color from address
	var hash_val := 0
	for i in mini(address.length(), 12):
		hash_val = (hash_val * 31 + address.unicode_at(i)) & 0xFFFF
	var bg_col : Color = PALETTE[hash_val % PALETTE.size()]

	# Initial letter
	var letter := "?"
	for i in address.length():
		var c := address.unicode_at(i)
		if (c >= 65 and c <= 90) or (c >= 48 and c <= 57):  # A-Z or 0-9
			letter = address[i]
			break

	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	var cx := size * 0.5
	var cy := size * 0.5
	var r  := size * 0.5

	# Draw filled circle
	for y in size:
		for x in size:
			var dx := x - cx + 0.5
			var dy := y - cy + 0.5
			if dx * dx + dy * dy <= r * r:
				img.set_pixel(x, y, bg_col)

	var ps := maxi(1, size / 10)   # pixel size per glyph dot
	_draw_letter(img, letter, 0, 0, ps, Color.WHITE)

	var tex := ImageTexture.create_from_image(img)
	_avatar_tex_cache[address + "@" + str(size)] = tex
	return tex


## Draws a single character onto an image (simple bitmap font, uppercase + digits).
func _draw_letter(img: Image, ch: String, _ox: int, _oy: int, ps: int, ink: Color) -> void:
	# Each character is a 3-column × 5-row bitmask
	const GLYPHS := {
		"0": [0b111,0b101,0b101,0b101,0b111],
		"1": [0b010,0b110,0b010,0b010,0b111],
		"2": [0b111,0b001,0b111,0b100,0b111],
		"3": [0b111,0b001,0b111,0b001,0b111],
		"4": [0b101,0b101,0b111,0b001,0b001],
		"5": [0b111,0b100,0b111,0b001,0b111],
		"6": [0b111,0b100,0b111,0b101,0b111],
		"7": [0b111,0b001,0b001,0b001,0b001],
		"8": [0b111,0b101,0b111,0b101,0b111],
		"9": [0b111,0b101,0b111,0b001,0b111],
		"A": [0b010,0b101,0b111,0b101,0b101],
		"B": [0b110,0b101,0b110,0b101,0b110],
		"C": [0b111,0b100,0b100,0b100,0b111],
		"D": [0b110,0b101,0b101,0b101,0b110],
		"E": [0b111,0b100,0b110,0b100,0b111],
		"F": [0b111,0b100,0b110,0b100,0b100],
		"G": [0b111,0b100,0b101,0b101,0b111],
		"H": [0b101,0b101,0b111,0b101,0b101],
		"I": [0b111,0b010,0b010,0b010,0b111],
		"J": [0b001,0b001,0b001,0b101,0b111],
		"K": [0b101,0b101,0b110,0b101,0b101],
		"L": [0b100,0b100,0b100,0b100,0b111],
		"M": [0b101,0b111,0b101,0b101,0b101],
		"N": [0b101,0b111,0b111,0b101,0b101],
		"O": [0b111,0b101,0b101,0b101,0b111],
		"P": [0b110,0b101,0b110,0b100,0b100],
		"Q": [0b111,0b101,0b101,0b111,0b001],
		"R": [0b110,0b101,0b110,0b101,0b101],
		"S": [0b111,0b100,0b111,0b001,0b111],
		"T": [0b111,0b010,0b010,0b010,0b010],
		"U": [0b101,0b101,0b101,0b101,0b111],
		"V": [0b101,0b101,0b101,0b010,0b010],
		"W": [0b101,0b101,0b101,0b111,0b101],
		"X": [0b101,0b101,0b010,0b101,0b101],
		"Y": [0b101,0b101,0b010,0b010,0b010],
		"Z": [0b111,0b001,0b010,0b100,0b111],
		"?": [0b111,0b001,0b011,0b000,0b010],
	}
	var rows : Array = GLYPHS.get(ch, GLYPHS["?"])
	var w := img.get_width()
	var h := img.get_height()
	# Center: 3 columns × ps pixel width, 5 rows × ps pixel height
	var gw := 3 * ps
	var gh := 5 * ps
	var sx := (w - gw) / 2
	var sy := (h - gh) / 2
	for row in 5:
		var mask : int = rows[row]
		for bit in 3:
			if mask & (0b100 >> bit):
				for py in ps:
					for px in ps:
						var ix := sx + bit * ps + px
						var iy := sy + row * ps + py
						if ix >= 0 and ix < w and iy >= 0 and iy < h:
							img.set_pixel(ix, iy, ink)


func _load_nimiq_avatar_async(target: Control, address: String, size: int) -> void:
	if not OS.has_feature("web"): return
	var key := "avatar_" + address.left(8).validate_node_name()

	# Wait if Identicons CDN not yet loaded (max 3 seconds)
	for _w in 30:
		var ready = JavaScriptBridge.eval("window._nimiqIconsReady === true", true)
		if ready: break
		await get_tree().create_timer(0.1).timeout
		if not is_instance_valid(target): return

	# SECURITY: address/key are JSON.stringify()'d before splicing into the JS
	# literal (matches the pattern already used in NimiqJS.gd's start_payment/
	# start_hub_sign) instead of naive '...'+var+'...' concatenation — address
	# is normally format-constrained (a proven Nimiq address from a signed
	# login), but this closes the injection path regardless of that constraint
	# holding everywhere it's called from.
	var js_addr := JSON.stringify(address)
	var js_key := JSON.stringify(key)
	var js_code := (
		"(function(){"
		+ "if(!window._nimiqPending) window._nimiqPending = {};"
		+ "window._nimiqPending[" + js_key + "] = null;"
		+ "if(typeof window.getNimiqAvatar !== 'function'){"
		+ "  console.warn('[Avatar] not ready');"
		+ "  window._nimiqPending[" + js_key + "] = ''; return;"
		+ "}"
		+ "window.getNimiqAvatar(" + js_addr + ")"
		+ "  .then(function(svgData){"
		+ "    if(!svgData){ window._nimiqPending[" + js_key + "] = ''; return; }"
		+ "    console.log('[Avatar] got svg len=' + svgData.length);"
		+ "    var img = new Image();"
		+ "    img.onload = function(){"
		+ "      try {"
		+ "        var c = document.createElement('canvas');"
		+ "        c.width = " + str(size) + "; c.height = " + str(size) + ";"
		+ "        c.getContext('2d').drawImage(img, 0, 0, " + str(size) + ", " + str(size) + ");"
		+ "        window._nimiqPending[" + js_key + "] = c.toDataURL('image/png');"
		+ "        console.log('[Avatar] png ready');"
		+ "      } catch(e){ window._nimiqPending[" + js_key + "] = ''; }"
		+ "    };"
		+ "    img.onerror = function(){ window._nimiqPending[" + js_key + "] = ''; };"
		+ "    img.src = svgData;"
		+ "  })"
		+ "  .catch(function(e){ console.warn('[Avatar] err:',e); window._nimiqPending[" + js_key + "] = ''; });"
		+ "})();"
	)
	JavaScriptBridge.eval(js_code, true)
	for _i in 50:
		await get_tree().create_timer(0.1).timeout
		if not is_instance_valid(target): return
		var raw = JavaScriptBridge.eval("window._nimiqPending[%s]" % js_key, true)
		if raw == null: continue
		var result := str(raw)
		if result == "" or result == "null" or result == "undefined":
			return
		_apply_png_base64(target as TextureRect, result)
		return


func _apply_png_base64(target: TextureRect, data_url: String) -> void:
	if DisplayServer.get_name() == "headless": return
	if not is_instance_valid(target): return
	if not data_url.begins_with("data:image/png;base64,"): return
	var b64   := data_url.substr(len("data:image/png;base64,")).strip_edges()
	var bytes := Marshalls.base64_to_raw(b64)
	if bytes.is_empty(): return
	var img := Image.new()
	if img.load_png_from_buffer(bytes) != OK: return
	if is_instance_valid(target):
		target.texture = ImageTexture.create_from_image(img)


## Copies/shares a leaderboard entry's replay link (ApiConfig.replay_url) so
## the viewer can send it on directly — same Web Share API / clipboard-
## fallback path VSPanel's invite link and Main.gd's Share Score button
## already use.
func _share_replay_link(session_id: String) -> void:
	if session_id == "":
		return
	var url := ApiConfig.replay_url(session_id)
	ApiConfig.share_link("Watch this replay:", url)


func _fetch_and_emit_replay(session_id_e: String, btn: Button) -> void:
	if not is_instance_valid(btn): return
	btn.disabled = true
	btn.text = "..."
	btn.icon = null
	var http := HTTPRequest.new()
	http.timeout = 8.0
	add_child(http)
	_replay_cancelled    = false
	_pending_replay_http = http
	# BUG FIX: "Lambda capture at index 0 was freed" — LeaderboardPanel (self)
	# or this http node can be freed mid-flight (panel closed/queue_free'd, or
	# a window-resize rebuild) before the response lands. The existing
	# is_inside_tree() check below does NOT protect against self itself being
	# freed (calling it on a freed self is exactly what crashes), so guard
	# with a WeakRef first.
	var _alive : WeakRef = weakref(self)
	http.request_completed.connect(ApiConfig.check_clock_skew)
	http.request_completed.connect(func(result, code, _h, body):
		if not is_instance_valid(http): return
		http.queue_free()
		if _alive.get_ref() == null: return
		_pending_replay_http = null
		if _replay_cancelled: return
		if not is_inside_tree(): return
		if not is_instance_valid(btn): return
		btn.disabled = false
		var _rp_ic_path2 : String = UITheme.get_theme_assets().get("icon_play", "")
		if ResourceLoader.exists(_rp_ic_path2):
			btn.text = ""
			btn.icon = load(_rp_ic_path2)
		else:
			btn.text = "▶"
		if result != HTTPRequest.RESULT_SUCCESS or code != 200:
			Toast.network_error("replay_fetch code=%d" % code)
			return
		var j := JSON.new()
		if j.parse(body.get_string_from_utf8()) != OK: return
		var d : Dictionary = j.get_data()
		var seed_str : String = str(d.get("seed", "0"))
		var seed     : int    = int(seed_str)
		var log_b64  : String = str(d.get("replay_log", ""))
		var char_idx : int    = int(d.get("char", 0))
		var gyro_active : bool = bool(d.get("gyro_active", false))
		var nickname : String = str(d.get("nickname", ""))
		var player_seed : int = int(str(d.get("player_seed", "0")))
		var address  : String = str(d.get("player_id", ""))
		if log_b64 == "" or seed == 0: return
		var log_bytes := Marshalls.base64_to_raw(log_b64)
		if log_bytes.is_empty(): return
		# FIX: hide_panel() + closed.emit() were called BEFORE replay_requested.emit(),
		# which made the signal dispatch run with _leaderboard_panel.visible == false.
		# Main._on_leaderboard_replay_requested guards `if not _leaderboard_panel.visible: return`
		# so the replay never started. Solution: emit first, then close deferred.
		replay_requested.emit(seed, log_bytes, char_idx, nickname, player_seed, address, gyro_active)
		# Deferred so the visibility guard has already been evaluated by the time
		# hide runs. closed.emit() is kept separate — hide_panel() does not emit it.
		hide_panel.call_deferred()
		closed.emit.call_deferred()
	)
	http.request(ApiConfig.sign_url(BACKEND_URL + "/backend/replay/" + session_id_e))


func _request_connect(btn: Button, _lbl: Label) -> void:
	var result := await NimiqJS.request_account(30.0)
	if result.get("ok", false):
		_player_id = str(result.get("address", ""))
		_fetch_lb()
	else:
		if is_instance_valid(btn):
			btn.disabled = false
			btn.text = "Connect"


func _show_error(msg: String) -> void:
	for c in _list_root.get_children():
		c.queue_free()
	var ref := minf(minf(
		get_viewport().get_visible_rect().size.x,
		get_viewport().get_visible_rect().size.y), GameConstants.VW)
	var lbl := Label.new()
	lbl.text = "! " + msg
	UITheme.apply_label(lbl, Color(0.75, 0.15, 0.10), int(ref * 0.026))
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_list_root.add_child(lbl)
	_fit_panel_height()


## Shrinks/grows the panel to fit whatever's currently in _list_root instead
## of always reserving the same tall fixed box — see the _pc/_panel_pad/etc.
## member doc comment above for why. Call this once after populating _list_root
## with new content. Async: waits a frame so the freshly-added children have
## real minimum sizes before measuring — fire-and-forget from callers
## (`_fit_panel_height()` with no `await`).
func _fit_panel_height() -> void:
	if not is_instance_valid(_pc) or not is_instance_valid(_content_mc):
		return
	await get_tree().process_frame
	# The panel may have been closed/torn down while we were waiting a frame.
	if not is_instance_valid(_pc) or not is_instance_valid(_content_mc) or not is_instance_valid(_hdr_mc) or not is_instance_valid(_tab_mc) or not is_instance_valid(_sep_rect):
		return
	var content_h : float = _content_mc.get_combined_minimum_size().y
	var chrome_h  : float = _hdr_mc.size.y + _tab_mc.size.y + _sep_rect.size.y + _panel_pad * 2.0
	var desired_h : float = clampf(content_h + chrome_h, _panel_min_h, _panel_max_h)
	_animate_panel_height(desired_h)


## Tweens _pc's offset_top/offset_bottom to the given target height instead of
## snapping instantly — shared by every _fit_panel_height() call (loading /
## error / list-build all resize through this).
func _animate_panel_height(target_h: float) -> void:
	if not is_instance_valid(_pc):
		return
	if is_instance_valid(_height_tween):
		_height_tween.kill()
	_height_tween = create_tween()
	_height_tween.set_parallel(true)
	_height_tween.tween_property(_pc, "offset_top",    -target_h * 0.5, 0.22).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	_height_tween.tween_property(_pc, "offset_bottom",  target_h * 0.5, 0.22).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
