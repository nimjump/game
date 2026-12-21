extends CanvasLayer
## QuestPanel.gd — Daily quests: countdown, progress, claim button

signal closed
signal connect_requested   # emitted when user taps Connect in the not-signed-in state
signal profile_updated(profile: Dictionary)

var BACKEND_URL : String = ApiConfig.base_url()   # resolved at runtime (same origin on web)
const UITheme     := preload("res://scripts/UITheme.gd")
const _TEX_CHEST  := preload("res://assets/items/treasure_chest.png")
const _TEX_NIM    := preload("res://assets/items/nimiq_hexagon_item.png")

var _player_id      : String  = ""
var _auth_token     : String  = ""
var _auth_attempted : bool    = false
var _has_wallet     : bool    = false   # whether Nimiq Pay is connected


func _cur() -> String:
	var m = get_tree().get_root().get_node_or_null("Main") if get_tree() else null
	if m != null and m.has_method("_is_nimiq_mode"):
		return "NIM" if bool(m.call("_is_nimiq_mode")) else "Coins"
	return "NIM" if _player_id.begins_with("NQ") else "Coins"
var _panel_ctrl  : Control
var _list_root   : VBoxContainer
# Referenced by the dim overlay's gui_input handler to forward mouse-wheel
# scroll into the panel directly — see StatsPanel.gd's matching fix.
var _scroll      : ScrollContainer
var _reset_lbl   : Label
var _timer       : Timer
var _quest_data  : Array = []
var _anim_tween  : Tween = null

# ── Panel auto-fit ───────────────────────────────────────────────────────────
# Same shrink/grow-to-content mechanism as VSPanel.gd (see the member doc
# comment there) — was always the same tall fixed box regardless of whether
# it held a loading spinner, an error line, or a full quest list, leaving a
# big dead gap under short content. These refs + _fit_panel_height() let the
# panel resize itself to fit whatever's currently in _list_root, capped at
# the original max height and floored at a minimum.
var _pc          : PanelContainer
var _content_mc  : MarginContainer
var _hdr_mc      : MarginContainer
var _sep_rect    : ColorRect
var _panel_pad   : float = 0.0
var _panel_max_h : float = 0.0
var _panel_min_h : float = 0.0
var _height_tween : Tween = null
# Unix timestamp of the next UTC+3 midnight, from the backend's /quests
# response ("reset_at") — quests actually reset server-side at UTC+3
# midnight (see handlers/quest.go), NOT at the player's own device midnight.
# 0 until the first successful fetch.
var _reset_at_unix : int = 0


func setup(player_id: String) -> void:
	_player_id = player_id
	_build_ui()
	_start_countdown_timer()
	hide()


func set_auth_token(token: String) -> void:
	# BUG FIX: "Failed to connect to server" toast (network_error
	# ctx=quests_fetch code=401) seen on some first launches only. Root
	# cause: Main.gd's _sync_panels() calls set_player_id() the INSTANT the
	# wallet address is known (_on_nimiq_ready — fires from
	# NimiqBridge.poll(), independently of and often well BEFORE the async
	# session-restore/sign flow actually resolves a token), and
	# set_player_id() used to auto-_refresh() on every pid change
	# regardless of whether _auth_token was populated yet. That fired an
	# authenticated-quests fetch with NO Authorization header at all — a
	# guaranteed 401 — only on the unlucky run where address-detection
	# outraces auth resolving (later launches just happen to resolve auth
	# fast enough not to hit it — same timing race, not deterministic).
	# Fix: pid changes alone no longer trigger a fetch when there's still
	# no token (see set_player_id below); this function instead fires the
	# (now correctly-authed) refresh the moment a real token first shows
	# up, mirroring the old pid-change trigger.
	var had_token := _auth_token != ""
	_auth_token = token
	if not had_token and token != "":
		_refresh()

func set_auth_attempted(v: bool) -> void:
	_auth_attempted = v

func set_has_wallet(v: bool) -> void:
	_has_wallet = v


func set_player_id(player_id: String) -> void:
	if _player_id == player_id:
		return
	_player_id = player_id
	# See set_auth_token()'s comment — only auto-refresh here if we ALREADY
	# have a real token (e.g. player_id changed mid-session, account
	# switch, etc.); the common startup case (token not ready yet) is
	# instead covered by set_auth_token() firing its own refresh once the
	# token actually arrives, instead of racing an unauthenticated fetch.
	if _auth_token != "":
		_refresh()


# ── Panel Open / Close ───────────────────────────────────────────
func show_panel() -> void:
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
		_panel_ctrl.scale      = Vector2(0.92, 0.92)
		_anim_tween = create_tween()
		if _anim_tween:
			_anim_tween.set_parallel(true)
			_anim_tween.tween_property(_panel_ctrl, "modulate:a", 1.0,        0.20).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
			_anim_tween.tween_property(_panel_ctrl, "scale",      Vector2.ONE, 0.20).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	_refresh()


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


# ── Countdown ────────────────────────────────────────────────────
func _start_countdown_timer() -> void:
	_timer = Timer.new()
	_timer.wait_time = 1.0
	_timer.autostart = true
	_timer.timeout.connect(_update_countdown)
	add_child(_timer)


func _update_countdown() -> void:
	if not is_instance_valid(_reset_lbl): return
	# BUG FIX: this used to compute "seconds until MY device's local midnight"
	# via Time.get_datetime_dict_from_system() — but quests actually reset at
	# UTC+3 midnight server-side (handlers/quest.go), not local midnight. Any
	# player not on UTC+3 saw this hit "00:00:00" at the wrong real-world
	# moment (too early or too late depending on their timezone), even though
	# the actual reset/re-fetch always happened correctly server-side. Fixed
	# by counting down to the server-provided _reset_at_unix (an absolute,
	# timezone-agnostic unix timestamp) instead — same pattern StatsPanel.gd
	# already uses for its daily-cap reset label.
	if _reset_at_unix <= 0:
		_reset_lbl.text = "Reset: --:--:--"
		return
	var remaining : int = maxi(_reset_at_unix - int(Time.get_unix_time_from_system()), 0)
	_reset_lbl.text = "Reset: %02d:%02d:%02d" % [remaining / 3600, (remaining % 3600) / 60, remaining % 60]


# ── UI ───────────────────────────────────────────────────────────
func _build_ui() -> void:
	var vp  := get_viewport()
	var vw  := vp.get_visible_rect().size.x if vp else GameConstants.VW
	var vh  := vp.get_visible_rect().size.y if vp else GameConstants.VH
	var ref := minf(minf(vw, vh), GameConstants.VW)
	var pad := int(ref * 0.025)
	var ic  := int(ref * 0.038)   # ikon boyutu
	var pw  := ref * 0.92   # FIX: vw yerine ref — büyük ekranda genişlemeyi önler
	var ph  := minf(vh * 0.88, vh - pad * 2.0)

	_panel_ctrl = Control.new()
	_panel_ctrl.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_panel_ctrl)

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.58)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	dim.gui_input.connect(func(e):
		# Close on RELEASE not press — see LeaderboardPanel.gd's dim handler for
		# the full explanation (press-triggered close lets the release half of
		# the same tap leak through onto whatever's now exposed underneath).
		if e is InputEventMouseButton and not e.pressed and e.button_index == MOUSE_BUTTON_LEFT:
			hide_panel(); closed.emit()
		# BUG FIX ("can't scroll with mouse wheel") — see StatsPanel.gd's
		# matching dim handler comment for the full explanation.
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
	# Warm bej panel arka planı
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
	_panel_min_h = vh * 0.34

	var outer := VBoxContainer.new()
	outer.add_theme_constant_override("separation", 0)
	pc.add_child(outer)

	# ── Header ──
	var hdr_mc := _mpad(pad, int(pad * 0.6))
	outer.add_child(hdr_mc)
	_hdr_mc = hdr_mc
	var hdr := HBoxContainer.new()
	hdr.alignment = BoxContainer.ALIGNMENT_CENTER
	hdr.add_theme_constant_override("separation", int(ref * 0.012))
	hdr_mc.add_child(hdr)

	hdr.add_child(UITheme.lucide_icon("zap", ic, _COL_ICON))

	var title_lbl := Label.new()
	title_lbl.text = "DAILY QUESTS"
	title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_lbl.horizontal_alignment  = HORIZONTAL_ALIGNMENT_CENTER
	UITheme.apply_label(title_lbl, Color(0.220, 0.130, 0.060), int(ref * 0.048))
	hdr.add_child(title_lbl)

	# TOUCH-FIX: close button tap target was only ~0.048*ref (too small on
	# phones). Visual icon size unchanged; tappable area grows via a larger
	# button with the icon centered inside it.
	var close_sz    := int(ref * 0.092)
	var close_ic_sz := int(close_sz * 0.72)  # icon now fills the bigger button instead of floating tiny inside it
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

	# ── Countdown row ──
	var timer_mc := _mpad(int(pad * 0.6), int(pad * 0.25))
	outer.add_child(timer_mc)
	var timer_row := HBoxContainer.new()
	timer_row.alignment = BoxContainer.ALIGNMENT_CENTER
	timer_row.add_theme_constant_override("separation", int(ref * 0.010))
	timer_mc.add_child(timer_row)

	timer_row.add_child(UITheme.lucide_icon("rotate-ccw", int(ref * 0.028), _COL_ICON))

	_reset_lbl = Label.new()
	_reset_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	UITheme.apply_label(_reset_lbl, Color(0.440, 0.300, 0.180), int(ref * 0.026))
	timer_row.add_child(_reset_lbl)
	_update_countdown()

	var sep := ColorRect.new()
	sep.color = Color(0.4, 0.4, 0.4, 0.3)
	sep.custom_minimum_size.y = 1
	outer.add_child(sep)
	_sep_rect = sep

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

	var content_mc := _mpad(pad, pad)
	content_mc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(content_mc)
	_content_mc = content_mc

	_list_root = VBoxContainer.new()
	_list_root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_root.add_theme_constant_override("separation", int(ref * 0.016))
	content_mc.add_child(_list_root)

	_set_loading("Loading quests...")


# ── Backend ───────────────────────────────────────────────────────
func _refresh() -> void:
	if _player_id == "" and _auth_token == "":
		_show_connect_prompt()
		return
	_set_loading("Loading quests & boss bounty...")
	_fetch_quests()


func _fetch_quests() -> void:
	var http := HTTPRequest.new()
	http.timeout = 8.0
	add_child(http)
	# BUG FIX: "Lambda capture at index 0 was freed" — QuestPanel (self) or
	# this http node can be freed mid-flight (panel closed/queue_free'd, or a
	# window-resize rebuild) before the response lands.
	var _alive : WeakRef = weakref(self)
	http.request_completed.connect(ApiConfig.check_clock_skew)
	http.request_completed.connect(func(result, code, _h, body):
		if not is_instance_valid(http): return
		http.queue_free()
		if _alive.get_ref() == null: return
		if result == HTTPRequest.RESULT_SUCCESS and code == 200:
			var j := JSON.new()
			if j.parse(body.get_string_from_utf8()) == OK:
				var resp : Dictionary = j.get_data()
				_quest_data = resp.get("quests", [])
				_reset_at_unix = int(resp.get("reset_at", 0))
				_build_quest_list()
				return
		_show_error("Could not connect to server. Code: %d" % code)
		Toast.network_error("quests_fetch code=%d" % code)
	)
	var headers : PackedStringArray = []
	if _auth_token != "":
		headers.append("Authorization: Bearer " + _auth_token)
	http.request(ApiConfig.sign_url(BACKEND_URL + "/backend/quests?player_id=" + _player_id.uri_encode()), headers)


func _claim_quest(quest_id: String, claim_btn: Button) -> void:
	# Claim ONLY the quest whose button was pressed — one at a time. (This used
	# to batch every claimable quest into a single /quests/claim_all request, so
	# claiming one silently collected them all; each quest is now its own claim.)
	if quest_id == "":
		return

	claim_btn.disabled = true
	claim_btn.text = "Claiming..."

	var http := HTTPRequest.new()
	http.timeout = 10.0
	add_child(http)
	# BUG FIX: "Lambda capture at index 0 was freed" — QuestPanel (self) or
	# this http node can be freed mid-flight (panel closed/queue_free'd, or a
	# window-resize rebuild) before the response lands.
	var _alive : WeakRef = weakref(self)
	http.request_completed.connect(ApiConfig.check_clock_skew)
	http.request_completed.connect(func(result, code, _h, body):
		if not is_instance_valid(http): return
		http.queue_free()
		if _alive.get_ref() == null: return
		if result == HTTPRequest.RESULT_SUCCESS and code == 200:
			var j_ok := JSON.new()
			if j_ok.parse(body.get_string_from_utf8()) == OK and j_ok.get_data() is Dictionary:
				var ok_d : Dictionary = j_ok.get_data()
				if ok_d.has("profile") and ok_d["profile"] is Dictionary:
					profile_updated.emit(ok_d["profile"])
				var rc := int(ok_d.get("reward_chests", 0))
				var rn := int(ok_d.get("reward_nim", 0))
				var inst := Toast.get_instance()
				if inst:
					var c_lbl := "Chest" if rc == 1 else "Chests"
					inst.show_toast("Claimed +%d %s & +%d %s!" % [rc, c_lbl, rn, _cur()], Toast.Kind.SUCCESS)
			_fetch_quests()
		else:
			claim_btn.text = "Claim Reward"
			claim_btn.disabled = false
			if result != HTTPRequest.RESULT_SUCCESS:
				Toast.network_error("quests_claim result=%d" % result)
			else:
				var err_code := ""
				var j := JSON.new()
				if j.parse(body.get_string_from_utf8()) == OK:
					err_code = str(j.get_data().get("error", ""))
				match err_code:
					"ip_account_limit":
						Toast.get_instance().show_toast(
							"Too many accounts have claimed from this connection today.", Toast.Kind.WARN)
					"claim_in_progress":
						Toast.get_instance().show_toast("A claim for this quest is already in progress.", Toast.Kind.WARN)
					"quest_not_completed":
						Toast.get_instance().show_toast("That quest isn't completed yet.", Toast.Kind.WARN)
					"already_claimed":
						# Nothing to do — just refresh so the button flips to claimed.
						_fetch_quests()
					_:
						Toast.get_instance().show_toast(
							"Could not claim: %s" % ("Error (%d)" % code if err_code == "" else err_code), Toast.Kind.ERROR)
	)
	var headers : PackedStringArray = ["Content-Type: application/json"]
	if _auth_token != "":
		headers.append("Authorization: Bearer " + _auth_token)
	http.request(ApiConfig.sign_url(BACKEND_URL + "/backend/quests/claim?quest_id=" + quest_id.uri_encode()), headers, HTTPClient.METHOD_POST, "")


# ── Quest listesi ─────────────────────────────────────────────────
func _build_quest_list() -> void:
	_clear_list()
	var ref := minf(minf(get_viewport().get_visible_rect().size.x, get_viewport().get_visible_rect().size.y), GameConstants.VW)
	if _quest_data.is_empty():
		_show_error("No quests found for today")
		return
	for q in _quest_data:
		_list_root.add_child(_make_quest_card(q, ref))
	var spacer := Control.new()
	spacer.custom_minimum_size.y = int(ref * 0.02)
	_list_root.add_child(spacer)
	UITheme.set_scroll_passthrough(_list_root)
	_fit_panel_height()


## Warm beige palette (matching screenshot)
const _COL_CARD_BG     := Color(0.957, 0.898, 0.800)   # warm bej kart arka planı
const _COL_CARD_BORDER := Color(0.580, 0.380, 0.220)   # kahverengi border
const _COL_TEXT_BROWN  := Color(0.220, 0.130, 0.060)   # koyu kahve yazı
const _COL_TEXT_MID    := Color(0.440, 0.300, 0.180)   # orta kahve (dim)
const _COL_BAR_BG      := Color(0.780, 0.650, 0.500)   # bar arka planı
const _COL_BAR_FILL    := Color(0.220, 0.620, 0.280)   # yeşil progress
# Icon accent — matches LeaderboardPanel/StatsPanel's orange (_C_ORANGE there).
# Icons here were tinted with _COL_TEXT_BROWN/_COL_TEXT_MID (near-black / dark
# muted brown) instead of this accent, which is why they read as "black" next
# to Leaderboard's icons.
const _COL_ICON        := Color(0.780, 0.380, 0.120)

func _quest_visual_spec(q: Dictionary) -> Dictionary:
	var qtype : String = str(q.get("type", "")).to_lower()
	var desc  : String = str(q.get("description", "")).to_lower()
	var title : String = str(q.get("title", "")).to_lower()
	var combined := qtype + " " + title + " " + desc

	# Exact mapping for all 24 backend QuestTypes + keyword fallbacks
	if qtype == "boss_bounty" or bool(q.get("is_boss_bounty", false)):
		return {
			"sprite": str(q.get("boss_sprite", "res://assets/hud/skull_icon.png")),
			"bg": Color(0.240, 0.130, 0.100, 0.94),
			"border": Color(0.860, 0.560, 0.140),
			"kicker": "BOSS BOUNTY",
			"kicker_col": Color(0.760, 0.200, 0.120),
		}
	if qtype == "mosquito" or "mosquito" in combined or "fly" in combined:
		return {
			"sprite": "res://assets/enemies/fly/idle.png",
			"bg": Color(0.230, 0.190, 0.120, 0.94),
			"border": Color(0.840, 0.520, 0.160),
			"kicker": "ENEMY HUNT",
			"kicker_col": Color(0.680, 0.340, 0.080),
		}
	if qtype == "flying" or "flying" in combined:
		return {
			"sprite": "res://assets/enemies/bat/fly.png",
			"bg": Color(0.180, 0.140, 0.280, 0.94),
			"border": Color(0.580, 0.420, 0.840),
			"kicker": "SKY HUNT",
			"kicker_col": Color(0.420, 0.260, 0.660),
		}
	if qtype == "multikill" or "different enemy" in combined:
		return {
			"sprite": "res://assets/enemies/alien_pink/idle.png",
			"bg": Color(0.260, 0.120, 0.210, 0.94),
			"border": Color(0.840, 0.340, 0.540),
			"kicker": "MULTI-SLAYER",
			"kicker_col": Color(0.720, 0.180, 0.380),
		}
	if qtype == "nodmgkill":
		return {
			"sprite": "res://assets/enemies/spikeman/stand.png",
			"bg": Color(0.260, 0.130, 0.130, 0.94),
			"border": Color(0.820, 0.320, 0.220),
			"kicker": "FLAWLESS COMBAT",
			"kicker_col": Color(0.700, 0.200, 0.140),
		}
	if qtype == "kills" or qtype == "killstotal" or "kill" in combined or "stomp" in combined or "enemy" in combined:
		return {
			"sprite": "res://assets/enemies/slime_green/idle.png",
			"bg": Color(0.140, 0.240, 0.160, 0.94),
			"border": Color(0.320, 0.720, 0.340),
			"kicker": "COMBAT QUEST",
			"kicker_col": Color(0.200, 0.540, 0.220),
		}
	if qtype == "goldencarot" or "carrot" in combined:
		return {
			"sprite": "res://assets/items/carrot_gold.png",
			"bg": Color(0.280, 0.190, 0.080, 0.94),
			"border": Color(0.920, 0.660, 0.140),
			"kicker": "RARE LOOT",
			"kicker_col": Color(0.760, 0.440, 0.060),
		}
	if qtype == "nocoins" or "without collecting" in combined:
		return {
			"sprite": "res://assets/items/carrot.png",
			"bg": Color(0.160, 0.240, 0.220, 0.94),
			"border": Color(0.300, 0.680, 0.600),
			"kicker": "DISCIPLINE",
			"kicker_col": Color(0.160, 0.500, 0.460),
		}
	if qtype == "cointotal" or qtype == "coinmatch" or ("collect" in combined and "coin" in combined):
		return {
			"sprite": "res://assets/items/gold_1.png",
			"bg": Color(0.270, 0.200, 0.080, 0.94),
			"border": Color(0.920, 0.700, 0.160),
			"kicker": "TREASURE RUN",
			"kicker_col": Color(0.760, 0.480, 0.060),
		}
	if qtype == "itemhunter" or "item" in combined:
		return {
			"sprite": "res://assets/items/powerup_magnet.png",
			"bg": Color(0.150, 0.190, 0.300, 0.94),
			"border": Color(0.340, 0.580, 0.880),
			"kicker": "COLLECTOR",
			"kicker_col": Color(0.200, 0.420, 0.720),
		}
	if qtype == "powerup" or "powerup" in combined or "power-up" in combined:
		return {
			"sprite": "res://assets/items/powerup_jetpack.png",
			"bg": Color(0.140, 0.210, 0.310, 0.94),
			"border": Color(0.280, 0.640, 0.900),
			"kicker": "POWER BOOST",
			"kicker_col": Color(0.160, 0.460, 0.740),
		}
	if qtype == "nohit" or qtype == "nodmgmatch" or "without taking damage" in combined or "no damage" in combined:
		return {
			"sprite": "res://assets/items/powerup_bubble.png",
			"bg": Color(0.120, 0.240, 0.280, 0.94),
			"border": Color(0.260, 0.760, 0.840),
			"kicker": "UNTOUCHABLE",
			"kicker_col": Color(0.140, 0.520, 0.620),
		}
	if qtype == "speedrun" or "under" in combined or "fast" in combined:
		return {
			"sprite": "res://assets/items/powerup_speed.png",
			"bg": Color(0.130, 0.250, 0.240, 0.94),
			"border": Color(0.240, 0.780, 0.680),
			"kicker": "SPEEDRUN",
			"kicker_col": Color(0.140, 0.540, 0.480),
		}
	if qtype == "pacifist" or "without killing" in combined:
		return {
			"sprite": "res://assets/items/powerup_wings.png",
			"bg": Color(0.160, 0.230, 0.320, 0.94),
			"border": Color(0.440, 0.720, 0.940),
			"kicker": "PACIFIST",
			"kicker_col": Color(0.220, 0.480, 0.740),
		}
	if qtype == "highjumponly" or "only jump" in combined:
		return {
			"sprite": "res://assets/items/powerup_boots.png",
			"bg": Color(0.220, 0.190, 0.120, 0.94),
			"border": Color(0.840, 0.580, 0.200),
			"kicker": "PURE JUMP",
			"kicker_col": Color(0.660, 0.400, 0.100),
		}
	if qtype == "mirrorrun" or "mirror" in combined:
		return {
			"sprite": "res://assets/items/debuff_mirror.png",
			"bg": Color(0.210, 0.140, 0.280, 0.94),
			"border": Color(0.680, 0.400, 0.880),
			"kicker": "MIRROR TRIAL",
			"kicker_col": Color(0.480, 0.240, 0.680),
		}
	if qtype == "altitude":
		return {
			"sprite": "res://assets/items/spring_out.png",
			"bg": Color(0.140, 0.250, 0.200, 0.94),
			"border": Color(0.320, 0.760, 0.480),
			"kicker": "SKY CLIMB",
			"kicker_col": Color(0.180, 0.540, 0.320),
		}
	if qtype == "streak":
		return {
			"sprite": "res://assets/items/powerup_star.png",
			"bg": Color(0.280, 0.170, 0.080, 0.94),
			"border": Color(0.940, 0.580, 0.140),
			"kicker": "HOT STREAK",
			"kicker_col": Color(0.760, 0.380, 0.080),
		}
	if qtype == "games" or qtype == "games5" or qtype == "games10" or "matches" in combined or "play " in combined:
		return {
			"sprite": "res://assets/players/bunny1/jump.png",
			"bg": Color(0.160, 0.250, 0.320, 0.94),
			"border": Color(0.340, 0.680, 0.880),
			"kicker": "DAILY PLAY",
			"kicker_col": Color(0.180, 0.480, 0.700),
		}
	# Default: score / totalscore / general climb
	return {
		"sprite": "res://assets/hud/trophy_icon.png",
		"bg": Color(0.250, 0.180, 0.090, 0.94),
		"border": Color(0.880, 0.620, 0.160),
		"kicker": "SCORE GOAL",
		"kicker_col": Color(0.720, 0.440, 0.080),
	}


func _make_quest_card(q: Dictionary, ref: float) -> Control:
	var completed     : bool   = bool(q.get("completed", false))
	var claimed_at    : int    = int(q.get("claimed_at", 0))
	var progress      : int    = int(q.get("progress", 0))
	var target        : int    = int(q.get("target", 1))
	var reward        : float  = float(q.get("reward_nim", 0.0))
	var reward_chests : int    = int(q.get("reward_chests", 0))
	var title_txt     : String = str(q.get("title", ""))
	var desc          : String = str(q.get("description", ""))
	var quest_id      : String = str(q.get("id", ""))
	var is_bounty     : bool   = bool(q.get("is_boss_bounty", false))
	var boss_biome    : String = str(q.get("boss_biome", ""))
	var pct           : float  = clampf(float(progress) / float(maxi(target, 1)), 0.0, 1.0)
	var is_claimed   := completed and claimed_at != 0
	var is_claimable := completed and claimed_at == 0
	var pad := int(ref * 0.022)
	var vis : Dictionary = _quest_visual_spec(q)
	var sprite_path : String = str(vis.get("sprite", ""))
	var frame_bg    : Color  = vis.get("bg", Color(0.24, 0.16, 0.10, 0.92))
	var frame_bd    : Color  = vis.get("border", _COL_CARD_BORDER)
	var kicker_txt  : String = str(vis.get("kicker", "DAILY QUEST"))
	var kicker_col  : Color  = vis.get("kicker_col", _COL_ICON)

	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var card_style := StyleBoxFlat.new()
	if is_bounty:
		card_style.bg_color     = Color(0.990, 0.915, 0.790)
		card_style.border_color = Color(0.760, 0.220, 0.140)
		card_style.set_border_width_all(2)
		card_style.border_width_bottom = 4
	elif is_claimable:
		card_style.bg_color     = Color(0.985, 0.940, 0.815)
		card_style.border_color = Color(0.840, 0.540, 0.100)
		card_style.set_border_width_all(2)
		card_style.border_width_bottom = 4
	else:
		card_style.bg_color     = Color(0.968, 0.918, 0.830)
		card_style.border_color = _COL_CARD_BORDER
		card_style.set_border_width_all(2)
		card_style.border_width_bottom = 3
	card_style.set_corner_radius_all(12)
	card.add_theme_stylebox_override("panel", card_style)
	if is_claimed:
		card.modulate.a = 0.62

	var card_mc := MarginContainer.new()
	for side in ["margin_left","margin_right","margin_top","margin_bottom"]:
		card_mc.add_theme_constant_override(side, pad)
	card.add_child(card_mc)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", int(ref * 0.011))
	card_mc.add_child(vbox)

	# ── Top row: illustrated portrait frame + category/desc | rewards ──
	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", int(ref * 0.018))
	top.alignment = BoxContainer.ALIGNMENT_CENTER
	vbox.add_child(top)

	# Framed game-art portrait box (matches Boss Bounty richness for EVERY quest!)
	var psz := int(ref * (0.118 if is_bounty else 0.106))
	var frame := PanelContainer.new()
	frame.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var fst := StyleBoxFlat.new()
	fst.bg_color = frame_bg
	fst.border_color = Color(0.240, 0.620, 0.240) if is_claimed else frame_bd
	fst.set_border_width_all(2)
	fst.border_width_bottom = 4
	fst.set_corner_radius_all(10)
	fst.set_content_margin_all(5)
	frame.add_theme_stylebox_override("panel", fst)

	var art_wrap := Control.new()
	art_wrap.custom_minimum_size = Vector2(psz, psz)
	frame.add_child(art_wrap)

	if sprite_path != "" and ResourceLoader.exists(sprite_path):
		var portrait := TextureRect.new()
		portrait.texture = load(sprite_path) as Texture2D
		portrait.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		portrait.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		portrait.texture_filter = Control.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		portrait.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		art_wrap.add_child(portrait)
	else:
		var fallback := UITheme.lucide_icon("target", int(psz * 0.65), Color(1.0, 0.92, 0.76))
		fallback.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
		art_wrap.add_child(fallback)

	if is_claimed:
		var chk_bg := PanelContainer.new()
		var cbst := StyleBoxFlat.new()
		cbst.bg_color = Color(0.180, 0.620, 0.260)
		cbst.border_color = Color(0.98, 0.96, 0.90)
		cbst.set_border_width_all(2)
		cbst.set_corner_radius_all(10)
		cbst.set_content_margin_all(2)
		chk_bg.add_theme_stylebox_override("panel", cbst)
		chk_bg.anchor_left = 1.0; chk_bg.anchor_right = 1.0
		chk_bg.anchor_top  = 1.0; chk_bg.anchor_bottom = 1.0
		var bsz := int(ref * 0.036)
		chk_bg.offset_left = -bsz; chk_bg.offset_top = -bsz
		chk_bg.offset_right = 2; chk_bg.offset_bottom = 2
		chk_bg.add_child(UITheme.lucide_icon("check", int(bsz * 0.72), Color.WHITE))
		art_wrap.add_child(chk_bg)
	top.add_child(frame)

	var text_col := VBoxContainer.new()
	text_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	text_col.size_flags_vertical   = Control.SIZE_SHRINK_CENTER
	text_col.add_theme_constant_override("separation", 3)
	top.add_child(text_col)

	# Quiet category kicker above title/description (consistent rhythm across all quests)
	var kick_row := HBoxContainer.new()
	kick_row.add_theme_constant_override("separation", 5)
	text_col.add_child(kick_row)
	if is_bounty:
		kick_row.add_child(UITheme.lucide_icon("zap", int(ref * 0.022), kicker_col))
	var k_lbl := Label.new()
	if is_bounty:
		k_lbl.text = "TODAY'S BOSS BOUNTY" + (" · " + boss_biome.to_upper() if boss_biome != "" else "")
	else:
		k_lbl.text = kicker_txt
	UITheme.apply_label(k_lbl, _COL_BAR_FILL if is_claimed else kicker_col, int(ref * 0.019))
	kick_row.add_child(k_lbl)

	if title_txt != "":
		var t_lbl := Label.new()
		t_lbl.text = title_txt
		t_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		var t_col := _COL_BAR_FILL if is_claimed else (Color(0.640, 0.150, 0.090) if is_bounty else _COL_TEXT_BROWN)
		UITheme.apply_label(t_lbl, t_col, int(ref * (0.029 if is_bounty else 0.027)))
		text_col.add_child(t_lbl)

	var desc_lbl := Label.new()
	desc_lbl.text = desc
	desc_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	var desc_col := _COL_BAR_FILL if is_claimed else (_COL_TEXT_MID if title_txt != "" else _COL_TEXT_BROWN)
	UITheme.apply_label(desc_lbl, desc_col, int(ref * (0.023 if title_txt != "" else 0.026)))
	text_col.add_child(desc_lbl)

	# Right-aligned rewards box (clean warm inset)
	var reward_panel := PanelContainer.new()
	reward_panel.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var rpst := StyleBoxFlat.new()
	rpst.bg_color = Color(0.915, 0.835, 0.710, 0.85)
	rpst.border_color = Color(0.720, 0.540, 0.340, 0.65)
	rpst.set_border_width_all(1)
	rpst.set_corner_radius_all(8)
	rpst.content_margin_left = 8; rpst.content_margin_right = 8
	rpst.content_margin_top = 6;  rpst.content_margin_bottom = 6
	reward_panel.add_theme_stylebox_override("panel", rpst)
	top.add_child(reward_panel)

	var reward_box := VBoxContainer.new()
	reward_box.alignment = BoxContainer.ALIGNMENT_CENTER
	reward_box.add_theme_constant_override("separation", 4)
	reward_panel.add_child(reward_box)

	if reward_chests > 0:
		var ch_row := HBoxContainer.new()
		ch_row.alignment = BoxContainer.ALIGNMENT_END
		ch_row.add_theme_constant_override("separation", 4)
		reward_box.add_child(ch_row)
		var ch_ic := TextureRect.new()
		ch_ic.texture = _TEX_CHEST
		ch_ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		ch_ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		var csz := int(ref * 0.032)
		ch_ic.custom_minimum_size = Vector2(csz, csz)
		ch_row.add_child(ch_ic)
		var ch_lbl := Label.new()
		ch_lbl.text = "+%d" % reward_chests
		UITheme.apply_label(ch_lbl, Color(0.740, 0.320, 0.060), int(ref * 0.027))
		ch_row.add_child(ch_lbl)

	var nim_row := HBoxContainer.new()
	nim_row.alignment = BoxContainer.ALIGNMENT_END
	nim_row.add_theme_constant_override("separation", 4)
	reward_box.add_child(nim_row)
	var nim_ic := TextureRect.new()
	nim_ic.texture = _TEX_NIM
	nim_ic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	nim_ic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	nim_ic.texture_filter = Control.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	var nsz := int(ref * 0.026)
	nim_ic.custom_minimum_size = Vector2(nsz, nsz)
	nim_row.add_child(nim_ic)
	var reward_lbl := Label.new()
	reward_lbl.text = "+%d" % int(roundf(reward)) if absf(reward - roundf(reward)) < 0.01 else "+%.2f" % reward
	UITheme.apply_label(reward_lbl, _COL_TEXT_BROWN, int(ref * 0.025))
	nim_row.add_child(reward_lbl)

	# ── Bottom content ──
	if is_claimed:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", int(ref * 0.008))
		vbox.add_child(row)
		row.add_child(UITheme.lucide_icon("check", int(ref * 0.024), Color(0.200, 0.580, 0.220)))
		var lbl := Label.new()
		lbl.text = "Reward claimed"
		UITheme.apply_label(lbl, Color(0.200, 0.580, 0.220), int(ref * 0.023))
		row.add_child(lbl)

	elif is_claimable:
		var claim_btn := Button.new()
		claim_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		claim_btn.custom_minimum_size.y = int(ref * 0.072)
		claim_btn.text = "CLAIM +%d CHEST%s & +%d %s" % [reward_chests, "" if reward_chests == 1 else "S", int(roundf(reward)), _cur().to_upper()]
		claim_btn.add_theme_font_size_override("font_size", int(ref * 0.026))
		_warm_btn(claim_btn, 10)
		var g_n := StyleBoxFlat.new(); var g_h := StyleBoxFlat.new(); var g_p := StyleBoxFlat.new()
		for gs in [g_n, g_h, g_p]:
			gs.set_corner_radius_all(10)
			gs.border_width_top = 1; gs.border_width_left = 1; gs.border_width_right = 1
		g_n.bg_color = Color(0.180, 0.620, 0.280); g_n.border_color = Color(0.100, 0.400, 0.160); g_n.border_width_bottom = 4
		g_h.bg_color = Color(0.220, 0.700, 0.340); g_h.border_color = Color(0.120, 0.460, 0.190); g_h.border_width_bottom = 4
		g_p.bg_color = Color(0.140, 0.500, 0.220); g_p.border_color = Color(0.080, 0.340, 0.140); g_p.border_width_bottom = 2
		claim_btn.add_theme_stylebox_override("normal", g_n)
		claim_btn.add_theme_stylebox_override("hover", g_h)
		claim_btn.add_theme_stylebox_override("pressed", g_p)
		claim_btn.add_theme_color_override("font_color", Color.WHITE)
		claim_btn.pressed.connect(func(): _claim_quest(quest_id, claim_btn))
		vbox.add_child(claim_btn)

	else:
		_add_progress_bar(vbox, pct, progress, target, ref, is_bounty)

	return card


func _add_progress_bar(vbox: VBoxContainer, pct: float, progress: int, target: int, ref: float, is_bounty: bool = false) -> void:
	var bar_h := int(ref * 0.022)
	var track := PanelContainer.new()
	track.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	track.custom_minimum_size = Vector2(0, bar_h)
	var tst := StyleBoxFlat.new()
	tst.bg_color = Color(0.820, 0.720, 0.590)
	tst.border_color = Color(0.640, 0.480, 0.320, 0.7)
	tst.set_border_width_all(1)
	tst.set_corner_radius_all(int(bar_h * 0.5))
	track.add_theme_stylebox_override("panel", tst)
	vbox.add_child(track)

	var inner := Control.new()
	inner.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	inner.clip_contents = true
	track.add_child(inner)

	if pct > 0.0:
		var fill := Panel.new()
		fill.anchor_left = 0.0; fill.anchor_right = clampf(pct, 0.04, 1.0)
		fill.anchor_top = 0.0; fill.anchor_bottom = 1.0
		fill.offset_left = 1; fill.offset_right = -1
		fill.offset_top = 1; fill.offset_bottom = -1
		var fst := StyleBoxFlat.new()
		fst.bg_color = Color(0.840, 0.320, 0.160) if is_bounty else Color(0.240, 0.640, 0.280)
		fst.set_corner_radius_all(int(bar_h * 0.5))
		fill.add_theme_stylebox_override("panel", fst)
		inner.add_child(fill)

	var prog_hbox := HBoxContainer.new()
	vbox.add_child(prog_hbox)
	var prog_lbl := Label.new()
	prog_lbl.text = "%d / %d" % [progress, target]
	prog_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	UITheme.apply_label(prog_lbl, _COL_TEXT_MID, int(ref * 0.022))
	prog_hbox.add_child(prog_lbl)
	var pct_lbl := Label.new()
	pct_lbl.text = "%d%%" % int(roundf(pct * 100.0))
	UITheme.apply_label(pct_lbl, _COL_TEXT_BROWN, int(ref * 0.022))
	prog_hbox.add_child(pct_lbl)


# ── Helpers ───────────────────────────────────────────────────────
func _set_loading(msg: String) -> void:
	_clear_list()
	var ref := minf(minf(get_viewport().get_visible_rect().size.x, get_viewport().get_visible_rect().size.y), GameConstants.VW)
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", int(ref * 0.010))
	_list_root.add_child(row)
	row.add_child(UITheme.lucide_icon("clock", int(ref * 0.032), Color(0.480, 0.340, 0.200)))
	var lbl := Label.new()
	lbl.text = msg
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	UITheme.apply_label(lbl, Color(0.480, 0.340, 0.200), int(ref * 0.030))
	row.add_child(lbl)
	_fit_panel_height()


func _show_connect_prompt() -> void:
	_clear_list()
	var ref := minf(minf(get_viewport().get_visible_rect().size.x, get_viewport().get_visible_rect().size.y), GameConstants.VW)
	var vbox := VBoxContainer.new()
	vbox.alignment = BoxContainer.ALIGNMENT_CENTER
	vbox.add_theme_constant_override("separation", int(ref * 0.018))
	vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_root.add_child(vbox)

	# Same "not signed in" scheme as the Statistics panel: a single centered
	# line in mid-brown + the standard warm Connect Wallet button (no icon).
	var lbl := Label.new()
	lbl.text = "Connect your wallet to see daily quests"
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	# Exact same mid-brown as the Statistics panel's connect label (_C_MID).
	UITheme.apply_label(lbl, Color(0.480, 0.340, 0.200), int(ref * 0.030))
	vbox.add_child(lbl)

	var btn := Button.new()
	btn.text = "Connect Wallet"
	btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	btn.custom_minimum_size = Vector2(ref * 0.55, ref * 0.080)
	btn.add_theme_font_size_override("font_size", int(ref * 0.034))
	_warm_btn(btn, 8)
	# Route through the shared, web-aware connect handler (Main._request_wallet_
	# connect) — the old inline path used NimiqJS.request_account(), the mini-
	# app-SDK-only flow that never works in a plain web browser (no window.nimiq
	# there). The signal handler picks Nimiq Pay vs the Hub API web popup
	# correctly, exactly like Stats/VS.
	btn.pressed.connect(func(): emit_signal("connect_requested"))
	vbox.add_child(btn)
	_fit_panel_height()


func _request_account_connect(btn: Button) -> void:
	var result := await NimiqJS.request_account(30.0)
	if result.get("ok", false):
		_player_id = str(result.get("address", ""))
		_refresh()
	else:
		if is_instance_valid(btn):
			btn.disabled = false
			btn.text = "Connect Wallet"


func _show_error(msg: String) -> void:
	_clear_list()
	var ref := minf(minf(get_viewport().get_visible_rect().size.x, get_viewport().get_visible_rect().size.y), GameConstants.VW)
	var vbox := VBoxContainer.new()
	vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vbox.alignment = BoxContainer.ALIGNMENT_CENTER
	vbox.add_theme_constant_override("separation", int(ref * 0.010))
	_list_root.add_child(vbox)
	var icon_row := HBoxContainer.new()
	icon_row.alignment = BoxContainer.ALIGNMENT_CENTER
	vbox.add_child(icon_row)
	icon_row.add_child(UITheme.lucide_icon("alert-triangle", int(ref * 0.038), Color(0.480, 0.340, 0.200)))
	var lbl := Label.new()
	lbl.text = msg
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	UITheme.apply_label(lbl, Color(0.480, 0.340, 0.200), int(ref * 0.026))
	vbox.add_child(lbl)
	_fit_panel_height()


func _clear_list() -> void:
	for c in _list_root.get_children(): c.queue_free()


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
	if not is_instance_valid(_pc) or not is_instance_valid(_content_mc) or not is_instance_valid(_hdr_mc) or not is_instance_valid(_sep_rect):
		return
	var content_h : float = _content_mc.get_combined_minimum_size().y
	var chrome_h  : float = _hdr_mc.size.y + _sep_rect.size.y + _panel_pad * 2.0
	var desired_h : float = clampf(content_h + chrome_h, _panel_min_h, _panel_max_h)
	_animate_panel_height(desired_h)


## Tweens _pc's offset_top/offset_bottom to the given target height instead of
## snapping instantly — shared by every _fit_panel_height() call (loading /
## error / connect-prompt / quest-list all resize through this).
func _animate_panel_height(target_h: float) -> void:
	if not is_instance_valid(_pc):
		return
	if is_instance_valid(_height_tween):
		_height_tween.kill()
	_height_tween = create_tween()
	_height_tween.set_parallel(true)
	_height_tween.tween_property(_pc, "offset_top",    -target_h * 0.5, 0.22).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	_height_tween.tween_property(_pc, "offset_bottom",  target_h * 0.5, 0.22).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)



static func _warm_btn(btn: Button, r: float = 8.0) -> void:
	var ri := int(r)
	var sn := StyleBoxFlat.new(); var sh := StyleBoxFlat.new(); var sp := StyleBoxFlat.new(); var sd := StyleBoxFlat.new()
	for s in [sn, sh, sp, sd]:
		s.corner_radius_top_left = ri; s.corner_radius_top_right = ri
		s.corner_radius_bottom_left = ri; s.corner_radius_bottom_right = ri
	sn.bg_color = Color(0.780, 0.380, 0.120)
	sh.bg_color = Color(0.820, 0.450, 0.160)
	sp.bg_color = Color(0.640, 0.300, 0.080)
	# BUG FIX: no "disabled" stylebox was set — a disabled button (e.g. an
	# already-claimed quest) fell back to Godot's raw default grey panel,
	# clashing with the warm bej/orange theme everywhere else.
	sd.bg_color = Color(0.720, 0.660, 0.580)
	btn.add_theme_stylebox_override("normal",   sn)
	btn.add_theme_stylebox_override("hover",    sh)
	btn.add_theme_stylebox_override("pressed",  sp)
	btn.add_theme_stylebox_override("disabled", sd)
	btn.add_theme_color_override("font_color",         Color(0.957, 0.898, 0.800))
	btn.add_theme_color_override("font_hover_color",   Color(1.0, 1.0, 1.0))
	btn.add_theme_color_override("font_pressed_color", Color(0.957, 0.898, 0.800))
	btn.add_theme_color_override("font_disabled_color", Color(0.480, 0.420, 0.360))


func _mpad(h: int, v: int) -> MarginContainer:
	var mc := MarginContainer.new()
	mc.add_theme_constant_override("margin_left",   h)
	mc.add_theme_constant_override("margin_right",  h)
	mc.add_theme_constant_override("margin_top",    v)
	mc.add_theme_constant_override("margin_bottom", v)
	return mc
