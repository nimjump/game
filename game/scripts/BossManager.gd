extends Node2D
class_name BossManager

# ═══════════════════════════════════════════════════════════════════
#  BossManager.gd — Native NimJump Random Portal Boss System
#  - 100% English UI & dialogue, 100% native NimJump UITheme panels
#  - 6 Brand-New Kenney CC0 Bosses + 6 Kenney CC0 Minions
#  - Unified inside GameManager's 60Hz deterministic tick + RLE replay
#  - Strict Portal Rules: Min Score 500, 0.45% Rare Spawn Rate
#  - Tap/Click/Space Upward Shooting + 2-Phase Shielded Minion Waves
#  - Dynamic Moving Platforms & Distinct Per-Boss Arena Layouts
#  - Physical 20 NIM Coin + Safe Bonus Item Loot Drop -> Winged Sky Ascent Exit -> +500 Score
# ═══════════════════════════════════════════════════════════════════

const UITheme := preload("res://scripts/UITheme.gd")

# ── Boss Portal Spawn Rules (Strict Determinism & Rarity) ─────────
# Compared to standard items (Coin ~8.0%->4.3%, Carrot ~5.0%->2.5%,
# Golden Carrot ~2.0%->1.0%, Wings/Jetpack/Bubble ~1.34% each):
# Boss Portal is ~3x rarer than Wings/Jetpack and ~18x rarer than Coins,
# and NEVER spawns below score 500 in normal play.
const BOSS_PORTAL_PROB           := 0.0045  # 0.45% per eligible platform above score 500
const BOSS_PORTAL_MIN_SCORE      := 500     # Strict hard floor: never below 500
const BOSS_PORTAL_COOLDOWN_SCORE := 600     # Minimum score gap between consecutive boss fights
const BOSS_WIN_SCORE_BONUS       := 500     # Deterministic score bonus on victory return
const BOSS_LOOT_COIN_COUNT       := 20      # 20 physical NIM coins dropped onto arena platforms
const BOSS_MAX_HP                := 20      # Substantive multi-phase boss fight (shot = 1, stomp = 2)
const PLAYER_SHOT_COOLDOWN       := 0.22    # Crisp upward energy bolt cadence
const PLAYER_SHOT_SPEED          := 980.0
const ASCENT_DUR                 := 2.35    # Cinematic winged sky ascent into arena
const DLG_LINE_DUR               := 2.55    # Well-paced 3-line dramatic banter
const SHATTER_DUR                := 0.95    # Dramatic wings shatter & arena pop-in
const LOOT_MAX_DUR               := 11.50   # Generous coin & bonus perk scramble timer
const EXIT_ASCENT_DUR            := 2.20    # Triumphant winged sky ascent return
const DEFEAT_HITSTOP_DUR         := 0.18    # Brief frozen impact beat on lethal boss hit
const DEFEAT_IMPACT_DUR          := 1.25    # Knockback stagger & KO flash before dialogue opens
const DEFEAT_DRIFT_DUR           := 0.85    # Smooth ease-in-out glide into hover spot
const DEFEAT_LINE_DUR            := 2.30    # Mercy defeat dialogue pacing per line
const DEFEAT_ASCENT_DUR          := 1.75    # Winged escape back to normal world

enum State {
	INACTIVE,
	FADE_IN_PORTAL,
	WING_ASCENT,
	DIALOGUE,
	WINGS_SHATTER,
	COMBAT,
	VICTORY_LOOT,
	VICTORY_ASCENT,
	FADE_RETURN,
	DEFEAT_DIALOGUE,
	DEFEAT_ASCENT,
}

enum BossId {
	STORM_OVERLORD    = 0,
	MAGMA_TITAN       = 1,
	VOID_DREADNOUGHT  = 2,
	FROST_LEVIATHAN   = 3,
	VENOM_HYDRA       = 4,
	CITADEL_AUTOMATON = 5,
}

# ── High-Quality Swirling Boss Portal Renderer ─────────────────────
class _BossPortalVisual extends Node2D:
	var anim_t : float = 0.0

	func _draw() -> void:
		var pulse := 1.0 + 0.07 * sin(anim_t * 5.2)
		var rx := 27.0 * pulse
		var ry := 33.0 * pulse

		for i in range(6, 0, -1):
			var f := float(i) / 6.0
			var a := (1.0 - f) * 0.16
			var col := Color(1.0, 0.56, 0.14, a).lerp(Color(0.62, 0.24, 0.96, a * 0.85), f * 0.65)
			_draw_ellipse(Vector2.ZERO, rx * (1.0 + f * 0.85), ry * (1.0 + f * 0.85), col)

		for m in 8:
			var ang := anim_t * 2.1 + float(m) * (TAU / 8.0)
			if sin(ang) < 0.0:
				_draw_orbit_mote(ang, rx, ry, m)

		_draw_ellipse(Vector2.ZERO, rx * 0.96, ry * 0.96, Color(0.24, 0.09, 0.42, 0.92))
		_draw_ellipse(Vector2.ZERO, rx * 0.78, ry * 0.78, Color(0.42, 0.14, 0.62, 0.90))
		_draw_ellipse(Vector2.ZERO, rx * 0.56, ry * 0.56, Color(0.95, 0.56, 0.18, 0.82))
		_draw_ellipse(Vector2.ZERO, rx * 0.34, ry * 0.34, Color(1.0, 0.92, 0.58, 0.94))
		_draw_ellipse(Vector2.ZERO, rx * 0.16, ry * 0.16, Color(1.0, 0.99, 0.90, 0.98))

		for k in 3:
			var a0 := anim_t * 2.6 + float(k) * (TAU / 3.0)
			_draw_ellipse_arc(rx * 1.06, ry * 1.06, a0, a0 + 1.18, Color(1.0, 0.72, 0.20, 0.92), 3.2)
			var a1 := -anim_t * 3.8 + float(k) * (TAU / 3.0) + 0.55
			_draw_ellipse_arc(rx * 0.74, ry * 0.74, a1, a1 + 1.05, Color(1.0, 0.94, 0.56, 0.92), 2.4)
			var a2 := anim_t * 5.2 + float(k) * (TAU / 3.0) + 1.10
			_draw_ellipse_arc(rx * 0.44, ry * 0.44, a2, a2 + 0.95, Color(1.0, 0.98, 0.86, 0.88), 1.8)

		_draw_ellipse_outline(rx * 0.95, ry * 0.95, Color(1.0, 0.84, 0.34, 0.85), 2.0)
		var star_r := 11.0 + 3.0 * sin(anim_t * 7.4)
		var star_rot := anim_t * 1.4
		for s in 4:
			var sa := star_rot + float(s) * (PI * 0.5)
			var tip := Vector2(cos(sa), sin(sa)) * star_r
			draw_line(Vector2.ZERO, tip, Color(1.0, 0.98, 0.85, 0.82), 1.8, true)

		for m in 8:
			var ang := anim_t * 2.1 + float(m) * (TAU / 8.0)
			if sin(ang) >= 0.0:
				_draw_orbit_mote(ang, rx, ry, m)

	func _draw_orbit_mote(ang: float, rx: float, ry: float, idx: int) -> void:
		var tilt := 0.36 if (idx % 2 == 0) else -0.36
		var ox := cos(ang) * (rx * 1.42)
		var oy := sin(ang) * (ry * 0.48)
		var p := Vector2(ox * cos(tilt) - oy * sin(tilt), ox * sin(tilt) + oy * cos(tilt))
		var depth := 0.5 + 0.5 * sin(ang)
		var rad := lerpf(1.6, 3.4, depth)
		var col := Color(1.0, 0.88, 0.42, lerpf(0.38, 0.96, depth)) if (idx % 2 == 0) else Color(0.84, 0.58, 1.0, lerpf(0.35, 0.92, depth))
		draw_circle(p, rad * 1.7, Color(col.r, col.g, col.b, col.a * 0.28))
		draw_circle(p, rad, col)

	func _draw_ellipse(center: Vector2, rx: float, ry: float, col: Color, segs: int = 20) -> void:
		var pts := PackedVector2Array()
		pts.resize(segs)
		for i in segs:
			var a := (TAU * float(i)) / float(segs)
			pts[i] = center + Vector2(cos(a) * rx, sin(a) * ry)
		draw_colored_polygon(pts, col)

	func _draw_ellipse_outline(rx: float, ry: float, col: Color, width: float, segs: int = 24) -> void:
		var pts := PackedVector2Array()
		pts.resize(segs + 1)
		for i in segs + 1:
			var a := (TAU * float(i)) / float(segs)
			pts[i] = Vector2(cos(a) * rx, sin(a) * ry)
		draw_polyline(pts, col, width, true)

	func _draw_ellipse_arc(rx: float, ry: float, a_from: float, a_to: float, col: Color, width: float, segs: int = 16) -> void:
		var pts := PackedVector2Array()
		pts.resize(segs + 1)
		for i in segs + 1:
			var a := lerpf(a_from, a_to, float(i) / float(segs))
			pts[i] = Vector2(cos(a) * rx, sin(a) * ry)
		draw_polyline(pts, col, width, true)


# ── Boss Energy Shield Renderer (Active During Minion Waves) ──────
class _BossShieldVisual extends Node2D:
	var anim_t : float = 0.0
	var radius : float = 82.0
	var hit_flash : float = 0.0

	func _draw() -> void:
		var r := radius * (1.0 + 0.035 * sin(anim_t * 7.0) + hit_flash * 0.08)
		var base_col := Color(0.24, 0.88, 1.0, 0.20 + hit_flash * 0.30)
		draw_circle(Vector2.ZERO, r, base_col)
		# Crisp glowing outer ring + rotating shield arcs
		var rim_col := Color(0.45, 0.96, 1.0, 0.90) if hit_flash <= 0.05 else Color(1.0, 1.0, 1.0, 0.98)
		draw_arc(Vector2.ZERO, r, 0.0, TAU, 36, rim_col, 3.6, true)
		draw_arc(Vector2.ZERO, r * 0.88, anim_t * 2.4, anim_t * 2.4 + 1.5, 18, Color(1.0, 0.96, 0.65, 0.85), 2.5, true)
		draw_arc(Vector2.ZERO, r * 0.88, anim_t * 2.4 + PI, anim_t * 2.4 + PI + 1.5, 18, Color(1.0, 0.96, 0.65, 0.85), 2.5, true)
		draw_arc(Vector2.ZERO, r * 1.09, -anim_t * 3.1, -anim_t * 3.1 + 1.1, 16, Color(0.55, 0.92, 1.0, 0.55), 2.0, true)
		draw_arc(Vector2.ZERO, r * 1.09, -anim_t * 3.1 + PI, -anim_t * 3.1 + PI + 1.1, 16, Color(0.55, 0.92, 1.0, 0.55), 2.0, true)


# ── Compact World-Space Floating Boss HP + Shield Callout ─────────
class _BossFloatingHUD extends Node2D:
	var hp           : int = 20
	var max_hp       : int = 20
	var boss_name    : String = "BOSS"
	var shield_on    : bool = false
	var minion_count : int = 0
	var anim_t       : float = 0.0
	var rage_mode    : bool = false

	func _draw() -> void:
		if not visible: return
		var w : float = 118.0
		var h : float = 12.0
		var hw : float = w * 0.5
		var font := ThemeDB.fallback_font
		var ratio := clampf(float(hp) / float(maxi(1, max_hp)), 0.0, 1.0)

		# Shielded warning tag — shown ONLY when minions are protecting the boss!
		if shield_on:
			var pulse := 0.72 + 0.28 * sin(anim_t * 8.0)
			var tag_txt := "SHIELDED! KILL MINIONS (%d)" % maxi(1, minion_count)
			var tw_bg := 178.0
			draw_rect(Rect2(-tw_bg * 0.5, -36.0, tw_bg, 18.0), Color(0.06, 0.14, 0.24, 0.90), true)
			draw_rect(Rect2(-tw_bg * 0.5, -36.0, tw_bg, 18.0), Color(0.32, 0.92, 1.0, pulse), false, 1.8)
			if font:
				draw_string(font, Vector2(-tw_bg * 0.5 + 4.0, -23.0), tag_txt, HORIZONTAL_ALIGNMENT_CENTER, int(tw_bg - 8.0), 10, Color(0.75, 0.98, 1.0, 1.0))

		# Outer wood-style frame + cream track
		draw_rect(Rect2(-hw - 3.0, -13.0, w + 6.0, h + 6.0), Color(0.24, 0.14, 0.06, 0.92), true)
		draw_rect(Rect2(-hw - 1.0, -11.0, w + 2.0, h + 2.0), Color(0.95, 0.89, 0.76, 0.96), true)
		draw_rect(Rect2(-hw, -10.0, w, h), Color(0.36, 0.25, 0.16, 0.92), true)

		# HP fill bar (Cyan-locked when shielded, crimson/fiery gold when Phase 2)
		var fill_w := w * ratio
		if fill_w > 0.5:
			var fill_col : Color
			if shield_on:
				fill_col = Color(0.26, 0.80, 0.98, 0.95)
			elif rage_mode:
				fill_col = Color(1.0, 0.36 + 0.18 * sin(anim_t * 10.0), 0.14, 1.0)
			else:
				fill_col = Color(0.94, 0.26, 0.18, 1.0)
			draw_rect(Rect2(-hw, -10.0, fill_w, h), fill_col, true)
			draw_rect(Rect2(-hw, -10.0, fill_w, 3.0), Color(1.0, 1.0, 1.0, 0.28), true)

		# Crisp numeric HP readout centered on bar
		if font:
			var hp_str := "%d/%d" % [hp, max_hp]
			draw_string_outline(font, Vector2(-hw, -1.0), hp_str, HORIZONTAL_ALIGNMENT_CENTER, int(w), 10, 2, Color(0.15, 0.07, 0.03, 0.95))
			draw_string(font, Vector2(-hw, -1.0), hp_str, HORIZONTAL_ALIGNMENT_CENTER, int(w), 10, Color(1.0, 0.98, 0.92, 1.0))


# ── Minion-to-Boss Energy Tether Overlay + Target Reticles ───────
class _ArenaTetherOverlay extends Node2D:
	var boss_pos    : Vector2 = Vector2.ZERO
	var minion_pos  : Array[Vector2] = []
	var anim_t      : float = 0.0
	var active      : bool = false

	func _draw() -> void:
		if not active or minion_pos.is_empty(): return
		for mi in minion_pos.size():
			var mp : Vector2 = minion_pos[mi]
			var pulse := 0.55 + 0.45 * sin(anim_t * 7.5 + float(mi) * 1.4)
			# Soft outer glow beam + sharp inner core
			draw_line(boss_pos, mp, Color(0.22, 0.85, 1.0, 0.26 * pulse), 8.0, true)
			draw_line(boss_pos, mp, Color(0.70, 0.98, 1.0, 0.85 * pulse), 2.6, true)
			# Traveling energy pulse orb along beam (minion -> boss)
			var u := fmod(anim_t * 1.45 + float(mi) * 0.37, 1.0)
			var orb_p := mp.lerp(boss_pos, u)
			draw_circle(orb_p, 4.5, Color(0.75, 0.98, 1.0, 0.92))

			# Target reticle ring around each Minion so player knows to shoot/stomp it
			var rr := 31.0 + sin(anim_t * 6.5 + float(mi)) * 2.5
			var rot := anim_t * 2.1 + float(mi)
			draw_arc(mp, rr, rot, rot + 1.15, 14, Color(0.32, 0.94, 1.0, 0.88), 2.4, true)
			draw_arc(mp, rr, rot + PI, rot + PI + 1.15, 14, Color(0.32, 0.94, 1.0, 0.88), 2.4, true)
			draw_arc(mp, rr * 0.86, -rot * 1.3, -rot * 1.3 + 0.9, 10, Color(1.0, 0.88, 0.35, 0.78), 1.8, true)


var _gm       : Node2D = null
var _player   : CharacterBody2D = null
var _camera   : Camera2D = null
var _main     : Node = null
var _vw       : float = GameConstants.VW
var _vh       : float = GameConstants.VH
var _visual   : bool  = true

# Separate RNGs: _rng is strictly deterministic gameplay; _fx_rng is strictly cosmetic!
var _rng      : RandomNumberGenerator = RandomNumberGenerator.new()
var _fx_rng   : RandomNumberGenerator = RandomNumberGenerator.new()

var state : State = State.INACTIVE
var _state_timer : float = 0.0

# ── Portal tracking (normal world — gameplay state decoupled from visuals) ──
var _portal_active     : bool = false
var _portal_node       : Node2D = null
var _portal_visual     : _BossPortalVisual = null
var _portal_core       : Sprite2D = null
var _portal_pos        : Vector2 = Vector2.ZERO
var _portal_time       : float = 0.0
var _next_portal_score : int = BOSS_PORTAL_MIN_SCORE
var _last_boss_id      : int = -1
var _bosses_defeated      : int   = 0
var _portal_plat_count    : int   = 0
var _boss_kill_reward_nim : float = 5.0
var _loot_coin_target     : int   = 5

# Optional automated test hook (?boss_portal=1 / ?boss_id=0..5 — zero UI added)
var _url_fast_portal   : bool = false
var _url_forced_boss   : int  = -1

# ── Active Boss Fight State ────────────────────────────────────────
var _boss_id                : int = 0
var _boss_hp                : int = BOSS_MAX_HP
var _boss_max_hp            : int = BOSS_MAX_HP
var _boss_invuln            : float = 0.0
var _boss_hurt_flash        : float = 0.0
var _boss_visible           : bool = true
var _boss_root              : Node2D = null
var _boss_sprite            : Sprite2D = null
var _boss_aura              : Sprite2D = null
var _boss_shield_vis        : _BossShieldVisual = null
var _boss_floating_hud      : _BossFloatingHUD = null
var _tether_overlay         : _ArenaTetherOverlay = null
var _boss_pos               : Vector2 = Vector2.ZERO
var _boss_home_pos          : Vector2 = Vector2.ZERO
var _boss_base_scale        : Vector2 = Vector2.ONE
var _boss_anim_t            : float = 0.0
var _boss_contact_danger    : bool = false
var _boss_shield_active     : bool = false
var _boss_shield_hit_flash  : float = 0.0
var _shield_wave_stage      : int = 0
var _boss_enraged_triggered : bool = false
var _hitstop_ticks          : int = 0
var _boss_prev_x            : float = 0.0

# Arena coordinates & deterministic animation timers (no tweens!)
var _arena_y         : float = 0.0
var _return_world_y  : float = 0.0
var _saved_biome     : String = "grass"
var _plat_pop_t      : float = 1.0
var _arena_move_t    : float = 0.0

# Ascent, dynamic moving platforms, springs
var _fx_root         : Node2D = null
var _ascent_clouds   : Array[Dictionary] = []
var _arena_platforms : Array[Node2D] = []
var _plat_motions    : Array[Dictionary] = []
var _arena_springs   : Array[Dictionary] = []

# Attack state machine (5 distinct patterns per boss + 2-Phase Shielded Minion Waves)
var _atk_index       : int = -1
var _atk_last        : int = -1
var _atk_queue       : Array[int] = []
var _atk_phase       : int = 0
var _atk_timer       : float = 0.0
var _atk_sub_timer   : float = 0.0
var _atk_cooldown    : float = 0.95
var _atk_data        : Dictionary = {}
var _wind_force_x    : float = 0.0
var _low_grav_timer  : float = 0.0
var _current_atk_txt : String = ""

# Player upward shooting, hazards, telegraphs, minions, loot drops, particles
var _shot_cooldown       : float = 0.0
var _player_shots        : Array[Dictionary] = []
var _hazards             : Array[Dictionary] = []
var _telegraphs          : Array[Dictionary] = []
var _minions             : Array[Dictionary] = []
var _loot_items          : Array[Dictionary] = []
var _loot_coins_got      : int = 0
var _loot_finish_timer   : float = -1.0
var _loot_toast_txt      : String = ""
var _loot_toast_timer    : float = 0.0
var _pending_boss_rewards: Array[String] = []
var _saved_speed_boost_t : float = 0.0
var _saved_jump_boost_t  : float = 0.0
var _saved_flight_type   : String = ""
var _saved_flight_timer  : float = 0.0
var _particles           : Array[Dictionary] = []
var _defeat_hit_pos      : Vector2 = Vector2.ZERO
var _defeat_knock_vel    : Vector2 = Vector2.ZERO
var _defeat_drift_start  : Vector2 = Vector2.ZERO
var _defeat_dlg_started  : bool = false

# ── Native NimJump UITheme CanvasLayer (Responsive on resize) ─────
var _ui_layer         : CanvasLayer = null
var _fade_rect        : ColorRect = null
var _hud_root         : Control = null

var _boss_bar_panel   : PanelContainer = null
var _boss_bar_mc      : MarginContainer = null
var _boss_bar_vb      : VBoxContainer = null
var _boss_bar_icon    : TextureRect = null
var _boss_name_lbl    : Label = null
var _boss_atk_lbl     : Label = null
var _boss_hp_wrap     : Control = null
var _boss_hp_track    : NinePatchRect = null
var _boss_hp_fill     : NinePatchRect = null
var _boss_hp_text     : Label = null

var _dlg_panel        : PanelContainer = null
var _dlg_mc           : MarginContainer = null
var _dlg_hb           : HBoxContainer = null
var _dlg_portrait_box : PanelContainer = null
var _dlg_portrait_mc  : MarginContainer = null
var _dlg_portrait     : TextureRect = null
var _dlg_vb           : VBoxContainer = null
var _dlg_speaker_lbl  : Label = null
var _dlg_body_lbl     : Label = null
var _dlg_step_lbl     : Label = null
var _dlg_lines        : Array[Dictionary] = []
var _dlg_idx          : int = 0
var _dlg_line_timer   : float = 0.0
var _dlg_chars_shown  : float = 0.0

var _banner_panel     : PanelContainer = null
var _banner_mc        : MarginContainer = null
var _banner_vb        : VBoxContainer = null
var _banner_icon      : TextureRect = null
var _banner_lbl       : Label = null
var _banner_sub_lbl   : Label = null

# Cached textures
var _tex_cache        : Dictionary = {}

# ── 6 Brand-New Kenney CC0 Boss Configs (100% English) ────────────
const BOSS_CONFIGS := {
	0: {
		"name": "STORM OVERLORD",
		"title": "Sky Sovereign",
		"sprite": "res://assets/bosses/boss0_1.png",
		"sprite2": "res://assets/bosses/boss0_2.png",
		"minion1": "res://assets/bosses/minion0_1.png",
		"minion2": "res://assets/bosses/minion0_2.png",
		"target_w": 134.0,
		"biome": "sky",
		"accent": Color(0.14, 0.50, 0.84),
		"attacks": [
			"LIGHTNING VOLLEY",
			"THUNDER STRIKE",
			"STORM DIVE",
			"CLOUD SPIRAL",
			"STORM SWARM",
		],
		"dialogue": [
			{"speaker": "STORM OVERLORD", "text": "You rode the tempest all the way to my cloud citadel? Bold little jumper."},
			{"speaker": "BUNNY", "text": "Keep your thunder! I came up here for the 20 NIM hoard and the sky crown!"},
			{"speaker": "STORM OVERLORD", "text": "Then lose those wings! Tap to fire, shatter my storm guard, and survive!"},
		],
	},
	1: {
		"name": "MAGMA TITAN",
		"title": "Volcanic Warlord",
		"sprite": "res://assets/bosses/boss1_1.png",
		"sprite2": "res://assets/bosses/boss1_2.png",
		"minion1": "res://assets/bosses/minion1_1.png",
		"minion2": "res://assets/bosses/minion1_2.png",
		"target_w": 136.0,
		"biome": "desert",
		"accent": Color(0.86, 0.30, 0.10),
		"attacks": [
			"MAGMA SALVO",
			"ERUPTION PILLARS",
			"METEOR SLAM",
			"LAVA RING",
			"MAGMA MINIONS",
		],
		"dialogue": [
			{"speaker": "MAGMA TITAN", "text": "Foolish intruder! No borrowed wings survive the heat of my volcanic forge!"},
			{"speaker": "BUNNY", "text": "I have hopped through worse! Let's see how tough your lava armor really is!"},
			{"speaker": "MAGMA TITAN", "text": "Your wings are ash! Break my shield, dodge the eruptions, and prove your worth!"},
		],
	},
	2: {
		"name": "VOID DREADNOUGHT",
		"title": "Orbital Commander",
		"sprite": "res://assets/bosses/boss2_1.png",
		"sprite2": "res://assets/bosses/boss2_2.png",
		"minion1": "res://assets/bosses/minion2_1.png",
		"minion2": "res://assets/bosses/minion2_2.png",
		"target_w": 140.0,
		"biome": "space",
		"accent": Color(0.48, 0.24, 0.82),
		"attacks": [
			"PLASMA BARRAGE",
			"ORBITAL LASER",
			"WARP BLITZ",
			"GRAVITY VORTEX",
			"DRONE SQUADRON",
		],
		"dialogue": [
			{"speaker": "VOID DREADNOUGHT", "text": "ALERT! Unregistered jumper breached orbital airspace. Disabling flight wings."},
			{"speaker": "BUNNY", "text": "No wings? No problem! My upward energy bolts are locked right onto your hull!"},
			{"speaker": "VOID DREADNOUGHT", "text": "Deploying drone shield and gravity wells. Prepare for total orbital lockdown!"},
		],
	},
	3: {
		"name": "FROST LEVIATHAN",
		"title": "Glacial Monarch",
		"sprite": "res://assets/bosses/boss3_1.png",
		"sprite2": "res://assets/bosses/boss3_2.png",
		"minion1": "res://assets/bosses/minion3_1.png",
		"minion2": "res://assets/bosses/minion3_2.png",
		"target_w": 142.0,
		"biome": "ice_forest",
		"accent": Color(0.10, 0.48, 0.78),
		"attacks": [
			"BLIZZARD SHARDS",
			"GLACIAL SPIRE",
			"AVALANCHE CHARGE",
			"FROST NOVA",
			"FROST WISP SWARM",
		],
		"dialogue": [
			{"speaker": "FROST LEVIATHAN", "text": "You dare ascend my frozen peak? Even the howling blizzard kneels before me!"},
			{"speaker": "BUNNY", "text": "Brrr—chilly welcome! Good thing my bolts burn hot enough to melt that crown!"},
			{"speaker": "FROST LEVIATHAN", "text": "Your wings freeze solid now! Face my frost wisps and the glacial avalanche!"},
		],
	},
	4: {
		"name": "VENOM HYDRA",
		"title": "Canopy Tyrant",
		"sprite": "res://assets/bosses/boss4_1.png",
		"sprite2": "res://assets/bosses/boss4_2.png",
		"minion1": "res://assets/bosses/minion4_1.png",
		"minion2": "res://assets/bosses/minion4_2.png",
		"target_w": 138.0,
		"biome": "forest",
		"accent": Color(0.14, 0.56, 0.24),
		"attacks": [
			"ACID SPIT",
			"VINE ERUPTION",
			"HYDRA LUNGE",
			"SPORE RING",
			"TOXIC SPORELINGS",
		],
		"dialogue": [
			{"speaker": "VENOM HYDRA", "text": "Hssss! Three glowing eyes see every jump you make across my emerald canopy!"},
			{"speaker": "BUNNY", "text": "Three eyes just mean a bigger target! Hand over that treasure and step aside!"},
			{"speaker": "VENOM HYDRA", "text": "My vines snap your wings! Clear my toxic sporelings before the jungle claims you!"},
		],
	},
	5: {
		"name": "CITADEL AUTOMATON",
		"title": "Iron Warden",
		"sprite": "res://assets/bosses/boss5_1.png",
		"sprite2": "res://assets/bosses/boss5_2.png",
		"minion1": "res://assets/bosses/minion5_1.png",
		"minion2": "res://assets/bosses/minion5_2.png",
		"target_w": 132.0,
		"biome": "castle",
		"accent": Color(0.24, 0.42, 0.68),
		"attacks": [
			"GEAR VOLLEY",
			"SIEGE CANNON",
			"IRON CHARGE",
			"SHOCKWAVE PULSE",
			"TURRET DRONES",
		],
		"dialogue": [
			{"speaker": "CITADEL AUTOMATON", "text": "INTRUDER DETECTED ON ROYAL BATTLEMENTS. WING FLIGHT PROTOCOLS TERMINATED."},
			{"speaker": "BUNNY", "text": "Hey tin can, save the alarm bells—I'm about to short-circuit your whole fortress!"},
			{"speaker": "CITADEL AUTOMATON", "text": "ARMING SIEGE CANNONS AND TURRET DRONES. ENGAGING MAXIMUM DEFENSE!"},
		],
	},
}


func setup(gm: Node2D, p_player: CharacterBody2D, p_camera: Camera2D, p_main: Node) -> void:
	_gm     = gm
	_player = p_player
	_camera = p_camera
	_main   = p_main
	_vw     = GameConstants.VW
	_vh     = GameConstants.VH
	_visual = (DisplayServer.get_name() != "headless")
	z_index = 40

	if OS.has_feature("web") and OS.is_debug_build():
		var q_fast = JavaScriptBridge.eval("(new URLSearchParams(window.location.search)).get('boss_portal') || ''", true)
		_url_fast_portal = (str(q_fast) == "1" or str(q_fast) == "true")
		var q_bid = JavaScriptBridge.eval("(new URLSearchParams(window.location.search)).get('boss_id') || ''", true)
		var q_bid_s := str(q_bid).strip_edges()
		if q_bid_s.is_valid_int():
			_url_forced_boss = clampi(int(q_bid_s), 0, 5)

	if _fx_root == null:
		_fx_root = Node2D.new()
		_fx_root.z_index = 45
		add_child(_fx_root)
		_tether_overlay = _ArenaTetherOverlay.new()
		_tether_overlay.z_index = 49
		_tether_overlay.active = false
		_fx_root.add_child(_tether_overlay)

	if _ui_layer == null and _visual:
		_build_ui()

	reset_for_new_run(0)


func is_active() -> bool:
	return state != State.INACTIVE


func is_combat_active() -> bool:
	return state == State.COMBAT


func reset_for_new_run(run_seed: int = 0) -> void:
	_rng.seed    = (run_seed ^ 0xB055F167) if run_seed != 0 else 1337
	_fx_rng.seed = (run_seed ^ 0xF00DCAFE) if run_seed != 0 else 4242

	state = State.INACTIVE
	_state_timer = 0.0
	_bosses_defeated = 0
	_last_boss_id = -1
	_portal_plat_count = 0
	_portal_active = false
	_portal_pos = Vector2.ZERO
	_portal_time = 0.0
	_next_portal_score = 22 if _url_fast_portal else BOSS_PORTAL_MIN_SCORE

	_boss_id = 0
	_boss_hp = BOSS_MAX_HP
	_boss_max_hp = BOSS_MAX_HP
	_boss_invuln = 0.0
	_boss_hurt_flash = 0.0
	_boss_visible = true
	_boss_pos = Vector2.ZERO
	_boss_home_pos = Vector2.ZERO
	_boss_anim_t = 0.0
	_boss_contact_danger = false
	_boss_shield_active = false
	_boss_shield_hit_flash = 0.0
	_shield_wave_stage = 0
	_boss_enraged_triggered = false
	_hitstop_ticks = 0
	_boss_prev_x = 0.0

	_atk_index = -1
	_atk_last = -1
	_atk_queue.clear()
	_atk_phase = 0
	_atk_timer = 0.0
	_atk_sub_timer = 0.0
	_atk_cooldown = 0.95
	_atk_data.clear()
	_wind_force_x = 0.0
	_low_grav_timer = 0.0
	_current_atk_txt = ""
	_plat_pop_t = 1.0
	_arena_move_t = 0.0
	_shot_cooldown = 0.0
	_loot_coins_got = 0
	_loot_finish_timer = -1.0
	_loot_toast_txt = ""
	_loot_toast_timer = 0.0
	_pending_boss_rewards.clear()
	_saved_speed_boost_t = 0.0
	_saved_jump_boost_t  = 0.0
	_saved_flight_type   = ""
	_saved_flight_timer  = 0.0

	_dlg_lines.clear()
	_dlg_idx = 0
	_dlg_line_timer = 0.0
	_dlg_chars_shown = 0.0
	_defeat_hit_pos = Vector2.ZERO
	_defeat_knock_vel = Vector2.ZERO
	_defeat_drift_start = Vector2.ZERO
	_defeat_dlg_started = false

	_clear_portal()
	_clear_arena_nodes()
	_hide_all_ui()
	if is_instance_valid(_player):
		_player.GRAVITY = -1.0
		if is_instance_valid(_player._anim_sprite):
			_player._anim_sprite.rotation = 0.0


func _tex(path: String) -> Texture2D:
	if not _visual:
		return null
	if _tex_cache.has(path):
		return _tex_cache[path]
	if ResourceLoader.exists(path):
		var t := load(path) as Texture2D
		_tex_cache[path] = t
		return t
	return null


func _play_sfx(kind: String) -> void:
	if not _visual: return
	if _gm and _gm._is_seeking: return
	if is_instance_valid(_gm) and _gm.has_method("play_sfx"):
		_gm.call("play_sfx", kind)
		return
	if OS.has_feature("web"):
		JavaScriptBridge.eval("if(window._gdPlaySfx){try{window._gdPlaySfx(%s);}catch(e){}}" % JSON.stringify(kind), true)


func _discard_node_immediate(n: Node) -> void:
	if not is_instance_valid(n): return
	if _gm and _gm.has_method("_discard_node"):
		_gm.call("_discard_node", n)
		return
	if n is CollisionObject2D:
		(n as CollisionObject2D).collision_layer = 0
		(n as CollisionObject2D).collision_mask = 0
	if n.get_parent():
		n.get_parent().remove_child(n)
	n.queue_free()


# ───────────────────────────────────────────────────────────────────
#  NORMAL WORLD: STRICT RARE RANDOM MAP PORTAL SPAWNING (SCORE >= 500)
# ───────────────────────────────────────────────────────────────────
func maybe_spawn_portal(plat: Node2D, plat_score: int) -> void:
	if state != State.INACTIVE: return
	if _gm == null or _gm.calib_mode: return
	if _portal_active: return
	# Strict hard rule: NEVER spawn below 500 score in normal gameplay
	if not _url_fast_portal and plat_score < BOSS_PORTAL_MIN_SCORE:
		return
	if plat_score < _next_portal_score:
		return

	_portal_plat_count += 1
	var prob : float = 1.0 if _url_fast_portal else BOSS_PORTAL_PROB
	# Very gentle pity cap only after 140 eligible platforms above score 500
	if not _url_fast_portal and _portal_plat_count >= 140:
		prob = minf(0.03, BOSS_PORTAL_PROB + float(_portal_plat_count - 139) * 0.001)

	if _rng.randf() >= prob:
		return

	_portal_plat_count = 0
	_spawn_map_portal(plat.global_position + Vector2(0.0, -_vh * 0.068))


func _spawn_map_portal(pos: Vector2) -> void:
	_clear_portal()
	_portal_active = true
	_portal_pos = pos
	_portal_time = 0.0
	if _visual and not (_gm and _gm._is_seeking):
		_create_portal_visual()


func _create_portal_visual() -> void:
	if not _visual or is_instance_valid(_portal_node): return
	var root := Node2D.new()
	root.global_position = _portal_pos
	root.z_index = 25
	add_child(root)
	_portal_node = root

	var vis := _BossPortalVisual.new()
	vis.anim_t = _portal_time
	root.add_child(vis)
	_portal_visual = vis

	var tex_l := _tex("res://assets/particles/lighting_yellow.png")
	if tex_l and tex_l.get_width() > 0:
		var core := Sprite2D.new()
		core.texture = tex_l
		var sc := 22.0 / float(tex_l.get_width())
		core.scale = Vector2(sc, sc)
		core.modulate = Color(1.0, 0.96, 0.78, 0.52)
		root.add_child(core)
		_portal_core = core

	var lbl := Label.new()
	lbl.text = "BOSS"
	UITheme.apply_label(lbl, Color(1.0, 0.92, 0.44), 14)
	lbl.add_theme_color_override("font_outline_color", Color(0.20, 0.09, 0.03, 0.96))
	lbl.add_theme_constant_override("outline_size", 4)
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.position = Vector2(-46.0, -56.0)
	lbl.size = Vector2(92.0, 22.0)
	root.add_child(lbl)


func _clear_portal() -> void:
	_portal_active = false
	if is_instance_valid(_portal_node):
		_portal_node.queue_free()
	_portal_node = null
	_portal_visual = null
	_portal_core = null


func tick_normal_world() -> void:
	if state != State.INACTIVE: return
	if not is_instance_valid(_player): return
	if _url_fast_portal and not (_gm and _gm._is_seeking):
		_sync_test_bridge()
	if not _portal_active: return

	const delta := 1.0 / 60.0
	_portal_time += delta

	if _portal_pos.y > _gm._sim_cam_y + _vh * 0.65:
		_clear_portal()
		return

	var bob_y := sin(_portal_time * 3.8) * 5.0
	var cur_pos := _portal_pos + Vector2(0.0, bob_y)

	if _visual and not (_gm and _gm._is_seeking):
		if not is_instance_valid(_portal_node):
			_create_portal_visual()
		if is_instance_valid(_portal_node):
			_portal_node.global_position = cur_pos
		if is_instance_valid(_portal_visual):
			_portal_visual.anim_t = _portal_time
			if int(_portal_time * 60.0) % 2 == 0:
				_portal_visual.queue_redraw()
		if is_instance_valid(_portal_core):
			var pulse := 1.0 + 0.18 * sin(_portal_time * 6.8)
			_portal_core.rotation += delta * 1.6
			if _portal_core.texture and _portal_core.texture.get_width() > 0:
				var sc := (22.0 / float(_portal_core.texture.get_width())) * pulse
				_portal_core.scale = Vector2(sc, sc)

	var dist := _player.global_position.distance_to(cur_pos)
	if dist < 48.0 and not _player.is_dead:
		_enter_boss_portal(cur_pos)


func sync_test_bridge() -> void:
	if _url_fast_portal and not (_gm and _gm._is_seeking):
		_sync_test_bridge()


func _sync_test_bridge() -> void:
	if not OS.has_feature("web") or not _url_fast_portal: return
	var next_px := _vw * 0.5
	var next_py := 0.0
	if _gm and is_instance_valid(_player):
		var px := _player.global_position.x
		var py := _player.global_position.y
		var vy := _player.velocity.y
		var best_score := 999999.0
		for p in _gm._platforms:
			if not is_instance_valid(p): continue
			if p.has_method("get") and p.get("platform_type") == Platform.PlatformType.BROKEN: continue
			var dy : float = p.global_position.y - py
			if vy >= 0.0:
				if dy >= 4.0 and dy <= 260.0:
					var sc := dy + absf(p.global_position.x - px) * 0.75
					if sc < best_score:
						best_score = sc; next_px = p.global_position.x; next_py = p.global_position.y
			else:
				if dy <= -20.0 and dy >= -220.0:
					var sc := absf(dy) + absf(p.global_position.x - px) * 0.6
					if sc < best_score:
						best_score = sc; next_px = p.global_position.x; next_py = p.global_position.y
	var first_minion_x := -1.0
	var first_minion_y := -1.0
	if _minions.size() > 0:
		var mp : Vector2 = _minions[0]["pos"]
		first_minion_x = snappedf(mp.x, 0.1)
		first_minion_y = snappedf(mp.y, 0.1)
	var danger_x := -1.0
	var danger_xs : Array[float] = []
	if is_instance_valid(_player) and state == State.COMBAT:
		var ppos := _player.global_position
		var best_dd := 125.0
		for tg in _telegraphs:
			var tx : float = float(tg["x"])
			danger_xs.append(snappedf(tx, 0.1))
			var hw : float = float(tg["w"]) * 0.65 + 26.0
			if absf(ppos.x - tx) < hw:
				danger_x = snappedf(tx, 0.1)
		for h in _hazards:
			var hp : Vector2 = h["pos"]
			var hv : Vector2 = h["vel"]
			if hp.y > ppos.y - 260.0 and hp.y < ppos.y + 85.0:
				var dt_hit := clampf((ppos.y - hp.y) / maxf(60.0, hv.y), 0.0, 0.70) if hv.y > 10.0 else 0.0
				var pred_x := clampf(hp.x + hv.x * dt_hit, 30.0, _vw - 30.0)
				danger_xs.append(snappedf(pred_x, 0.1))
				if absf(pred_x - ppos.x) < best_dd:
					best_dd = absf(pred_x - ppos.x)
					danger_x = snappedf(pred_x, 0.1)
		for m in _minions:
			var mp2 : Vector2 = m["pos"]
			if absf(mp2.y - ppos.y) < 85.0:
				danger_xs.append(snappedf(mp2.x, 0.1))
	var first_loot_x := -1.0
	var first_loot_y := -1.0
	if _loot_items.size() > 0:
		var best_ld := 999999.0
		for li in _loot_items:
			if bool(li["collected"]): continue
			var lp : Vector2 = li["pos"]
			var ld := lp.distance_to(_player.global_position) if is_instance_valid(_player) else 0.0
			if ld < best_ld:
				best_ld = ld
				first_loot_x = snappedf(lp.x, 0.1)
				first_loot_y = snappedf(lp.y, 0.1)
	var loot_perks : Array[Dictionary] = []
	for li in _loot_items:
		if bool(li["collected"]): continue
		var lk : String = str(li["kind"])
		if lk != "coin":
			var lp2 : Vector2 = li["pos"]
			loot_perks.append({"kind": lk, "x": snappedf(lp2.x, 0.1), "y": snappedf(lp2.y, 0.1)})
	var d := {
		"state": int(state),
		"boss_id": _boss_id,
		"boss_hp": _boss_hp,
		"boss_shield": _boss_shield_active,
		"minions": _minions.size(),
		"minion_x": first_minion_x,
		"minion_y": first_minion_y,
		"danger_x": danger_x,
		"danger_xs": danger_xs,
		"loot_got": _loot_coins_got,
		"loot_x": first_loot_x,
		"loot_y": first_loot_y,
		"loot_perks": loot_perks,
		"pending_rewards": _pending_boss_rewards.duplicate(),
		"coins": _gm._quest_coins if _gm else 0,
		"atk_index": _atk_index,
		"score": _gm.score if _gm else 0,
		"bonus": _gm.boss_bonus_score if _gm else 0,
		"replay_mode": int(_gm._replay_mode) if _gm else 0,
		"replay_tick": int(_gm._replay_tick_count) if _gm else 0,
		"px": snappedf(_player.global_position.x, 0.1) if is_instance_valid(_player) else 0.0,
		"py": snappedf(_player.global_position.y, 0.1) if is_instance_valid(_player) else 0.0,
		"vy": snappedf(_player.velocity.y, 0.1) if is_instance_valid(_player) else 0.0,
		"hp": _player.lives if is_instance_valid(_player) else 0,
		"has_shield": bool(_player.has_shield) if is_instance_valid(_player) else false,
		"is_powered_up": bool(_player.is_powered_up) if is_instance_valid(_player) else false,
		"powerup_type": str(_player.powerup_type) if is_instance_valid(_player) else "",
		"powerup_timer": snappedf(float(_player.powerup_timer), 0.01) if is_instance_valid(_player) else 0.0,
		"speed_boost": bool(_player._speed_boost) if is_instance_valid(_player) else false,
		"speed_boost_t": snappedf(float(_player._speed_boost_timer), 0.01) if is_instance_valid(_player) else 0.0,
		"jump_boost": bool(_player._jump_boost) if is_instance_valid(_player) else false,
		"jump_boost_t": snappedf(float(_player._jump_boost_timer), 0.01) if is_instance_valid(_player) else 0.0,
		"bx": snappedf(_boss_pos.x, 0.1),
		"by": snappedf(_boss_pos.y, 0.1),
		"has_portal": _portal_active,
		"portal_x": snappedf(_portal_pos.x, 0.1),
		"portal_y": snappedf(_portal_pos.y, 0.1),
		"next_plat_x": snappedf(next_px, 0.1),
		"next_plat_y": snappedf(next_py, 0.1),
		"winged": bool(_player.is_powered_up and _player._powerup_is_wings) if is_instance_valid(_player) else false,
		"plats": _gm._platforms.size() if _gm else 0,
	}
	JavaScriptBridge.eval("window._njBossState = " + JSON.stringify(d) + ";", true)


# ───────────────────────────────────────────────────────────────────
#  BOSS ENCOUNTER FLOW: FADE -> WING ASCENT -> DIALOGUE -> COMBAT
# ───────────────────────────────────────────────────────────────────
func _pick_random_boss() -> int:
	if _url_forced_boss >= 0:
		return _url_forced_boss
	var pool : Array[int] = [
		BossId.STORM_OVERLORD,
		BossId.MAGMA_TITAN,
		BossId.VOID_DREADNOUGHT,
		BossId.FROST_LEVIATHAN,
		BossId.VENOM_HYDRA,
		BossId.CITADEL_AUTOMATON,
	]
	if _last_boss_id >= 0 and pool.size() > 1:
		pool.erase(_last_boss_id)
	var chosen : int = pool[_rng.randi() % pool.size()]
	_last_boss_id = chosen
	return chosen


func _enter_boss_portal(entry_pos: Vector2) -> void:
	_play_sfx("portal_enter")
	_spawn_burst(entry_pos, "res://assets/particles/portal_orangeParticle.png", 18, Color(1.0, 0.78, 0.25))
	_clear_portal()

	_boss_id = _pick_random_boss()
	_return_world_y = _gm._sim_cam_y
	_saved_biome = _gm._active_biome if _gm._active_biome != "" else "grass"
	_gm.apply_camera_shake(7.0, 0.30)
	_pending_boss_rewards.clear()

	# Pause/bank active normal-world boosts & flight so boss transition neither wastes nor leaks them
	_saved_speed_boost_t = _player._speed_boost_timer if _player._speed_boost else 0.0
	_saved_jump_boost_t  = _player._jump_boost_timer  if _player._jump_boost  else 0.0
	_saved_flight_type   = str(_player.powerup_type) if (_player.is_powered_up and _player.powerup_timer > 0.25) else ""
	_saved_flight_timer  = _player.powerup_timer if _saved_flight_type != "" else 0.0
	_player._speed_boost       = false
	_player._speed_boost_timer = 0.0
	_player._jump_boost        = false
	_player._jump_boost_timer  = 0.0

	# Clear active debuffs + timers + camera offset cleanly
	_player._mirror_active   = false
	_player._mirror_timer    = 0.0
	_player._drunk_active    = false
	_player._drunk_timer     = 0.0
	_player._drunk_t         = 0.0
	_player._eq_active       = false
	_player._eq_timer        = 0.0
	_player._eq_debuff_timer = 0.0
	_player._eq_offset       = Vector2.ZERO
	_player._cam_offset_active = false
	_gm._drunk_plat_timer    = 0.0
	if is_instance_valid(_camera):
		_camera.offset = Vector2.ZERO
	_gm._powerup_hud_dirty = true
	_gm._update_powerup_hud()

	state = State.FADE_IN_PORTAL
	_state_timer = 0.0
	if is_instance_valid(_fade_rect) and not (_gm and _gm._is_seeking):
		_fade_rect.visible = true
		_fade_rect.color = Color(0.0, 0.0, 0.0, 0.0)


func simulate_boss_tick(rdir: int = 0, fire_pressed: bool = false) -> void:
	const delta := 1.0 / 60.0
	if not is_instance_valid(_player):
		return
	if _player.is_dead:
		_cleanup_on_player_death()
		return

	if _hitstop_ticks > 0:
		_hitstop_ticks -= 1
		_gm._apply_camera_shake(delta)
		_tick_particles(delta)
		return

	_state_timer += delta
	_tick_particles(delta)
	_gm._apply_camera_shake(delta)

	match state:
		State.FADE_IN_PORTAL:
			_tick_fade_in_portal(delta)
		State.WING_ASCENT:
			_tick_wing_ascent(delta, rdir)
		State.DIALOGUE:
			_tick_dialogue(delta)
		State.WINGS_SHATTER:
			_tick_wings_shatter(delta, rdir)
		State.COMBAT:
			_tick_combat(delta, rdir, fire_pressed)
		State.VICTORY_LOOT:
			_tick_victory_loot(delta, rdir)
		State.VICTORY_ASCENT:
			_tick_victory_ascent(delta, rdir)
		State.FADE_RETURN:
			_tick_fade_return(delta)
		State.DEFEAT_DIALOGUE:
			_tick_defeat_dialogue(delta)
		State.DEFEAT_ASCENT:
			_tick_defeat_ascent(delta, rdir)

	if _player.is_dead:
		_cleanup_on_player_death()
		return

	if _url_fast_portal and not (_gm and _gm._is_seeking):
		_sync_test_bridge()


func _tick_fade_in_portal(_delta: float) -> void:
	const FADE_DUR := 0.34
	var t := clampf(_state_timer / FADE_DUR, 0.0, 1.0)
	if is_instance_valid(_fade_rect) and not (_gm and _gm._is_seeking):
		_fade_rect.visible = true
		_fade_rect.color = Color(0.0, 0.0, 0.0, t)
	_player.velocity = Vector2.ZERO
	if _state_timer >= FADE_DUR:
		_begin_wing_ascent()


func _spawn_ascent_clouds(base_y: float) -> void:
	for c in _ascent_clouds:
		if is_instance_valid(c["node"]):
			c["node"].queue_free()
	_ascent_clouds.clear()
	if not _visual or (_gm and _gm._is_seeking):
		return
	var cloud_tex := _tex("res://assets/enemies/cloud/idle.png")
	var smoke_tex := _tex("res://assets/particles/smoke.png")
	for i in 12:
		var spr := Sprite2D.new()
		spr.texture = cloud_tex if (i % 3 != 0 and cloud_tex != null) else smoke_tex
		var sc := _fx_rng.randf_range(0.32, 0.62)
		if spr.texture and spr.texture.get_width() > 0:
			sc = _fx_rng.randf_range(46.0, 92.0) / float(spr.texture.get_width())
		spr.scale = Vector2(sc, sc)
		spr.modulate = Color(1.0, 1.0, 1.0, _fx_rng.randf_range(0.24, 0.46))
		spr.z_index = -5
		var cx := _fx_rng.randf_range(35.0, _vw - 35.0)
		var cy := base_y - _fx_rng.randf_range(80.0, 1300.0)
		spr.global_position = Vector2(cx, cy)
		_fx_root.add_child(spr)
		_ascent_clouds.append({"node": spr, "speed": _fx_rng.randf_range(280.0, 460.0)})


func _begin_wing_ascent() -> void:
	_clear_normal_world_nodes()
	_clear_arena_nodes()

	var cfg : Dictionary = BOSS_CONFIGS[_boss_id]
	if is_instance_valid(_main) and _main.has_method("transition_background") and not (_gm and _gm._is_seeking):
		_main.call("transition_background", str(cfg["biome"]))

	_arena_y = _return_world_y - 2400.0
	var start_ascent_y := _arena_y + 1060.0

	_player.global_position = Vector2(_vw * 0.5, start_ascent_y)
	_player.velocity = Vector2(0.0, -400.0)
	_player.activate_powerup("wings")
	_player.powerup_timer = 99.0
	_player._invincible = 0.0

	_gm._sim_cam_y = start_ascent_y - 90.0
	if is_instance_valid(_camera):
		_camera.position = Vector2(_vw * 0.5, _gm._sim_cam_y)

	_spawn_ascent_clouds(start_ascent_y)

	# Show native title card during Wing Ascent for rich cinematic framing
	if is_instance_valid(_banner_panel) and not (_gm and _gm._is_seeking):
		_banner_lbl.text = str(cfg["name"])
		_banner_sub_lbl.text = "%s • ASCENDING TO ARENA..." % str(cfg["title"]).to_upper()
		_banner_sub_lbl.add_theme_color_override("font_color", cfg["accent"])
		_banner_panel.visible = true
		_banner_panel.modulate.a = 0.0
		on_viewport_resized()

	state = State.WING_ASCENT
	_state_timer = 0.0


func _tick_wing_ascent(delta: float, rdir: int) -> void:
	if is_instance_valid(_fade_rect) and not (_gm and _gm._is_seeking):
		var fa := clampf(1.0 - (_state_timer / 0.38), 0.0, 1.0)
		_fade_rect.color = Color(0.0, 0.0, 0.0, fa)
		_fade_rect.visible = (fa > 0.001)

	if is_instance_valid(_banner_panel) and not (_gm and _gm._is_seeking):
		var fade_in := clampf((_state_timer - 0.18) / 0.35, 0.0, 1.0)
		var fade_out := clampf((ASCENT_DUR - _state_timer) / 0.35, 0.0, 1.0)
		_banner_panel.modulate.a = minf(fade_in, fade_out)

	_player.velocity.x = float(rdir) * _player.MOVE_SPEED
	_player.velocity.y = -410.0
	_player.global_position += _player.velocity * delta
	if _player.global_position.x > _vw + 16.0: _player.global_position.x = -16.0
	elif _player.global_position.x < -16.0: _player.global_position.x = _vw + 16.0
	if is_instance_valid(_player._anim_sprite) and rdir != 0:
		_player._anim_sprite.flip_h = (rdir < 0)

	_player.powerup_timer = 99.0
	var flap := sin(_state_timer * 20.0) * 0.24
	if is_instance_valid(_player._overlay_wing_l): _player._overlay_wing_l.rotation = -flap
	if is_instance_valid(_player._overlay_wing_r): _player._overlay_wing_r.rotation =  flap

	var target_cam_y := maxf(_arena_y, _player.global_position.y - 110.0)
	_gm._sim_cam_y = roundf(lerpf(_gm._sim_cam_y, target_cam_y, minf(8.0 * delta, 1.0)))
	if is_instance_valid(_camera):
		_camera.position = Vector2(_vw * 0.5, _gm._sim_cam_y)

	for c in _ascent_clouds:
		var n : Sprite2D = c["node"]
		if is_instance_valid(n):
			n.global_position.y += float(c["speed"]) * delta
			if n.global_position.y > _gm._sim_cam_y + _vh * 0.65:
				n.global_position.y = _gm._sim_cam_y - _vh * 0.65
				n.global_position.x = _fx_rng.randf_range(35.0, _vw - 35.0)

	if int(_state_timer * 60.0) % 5 == 0:
		_spawn_particle(
			_player.global_position + Vector2(_fx_rng.randf_range(-18.0, 18.0), 16.0),
			Vector2(_fx_rng.randf_range(-20.0, 20.0), 90.0),
			"res://assets/particles/smoke.png",
			16.0, Color(1.0, 1.0, 1.0, 0.55), 0.35
		)

	if _state_timer >= ASCENT_DUR or _player.global_position.y <= _arena_y + 115.0:
		_begin_dialogue()


func _begin_dialogue() -> void:
	for c in _ascent_clouds:
		if is_instance_valid(c["node"]):
			c["node"].queue_free()
	_ascent_clouds.clear()

	if is_instance_valid(_banner_panel):
		_banner_panel.visible = false

	_gm._sim_cam_y = _arena_y
	if is_instance_valid(_camera):
		_camera.position = Vector2(_vw * 0.5, _arena_y)

	_player.velocity = Vector2.ZERO
	_player.powerup_timer = 99.0

	_spawn_boss_entity()
	_boss_pos = Vector2(_vw * 0.5, _arena_y - 470.0)
	_boss_home_pos = Vector2(_vw * 0.5, _arena_y - 185.0)
	if is_instance_valid(_boss_root):
		_boss_root.global_position = _boss_pos

	var cfg : Dictionary = BOSS_CONFIGS[_boss_id]
	_play_sfx("boss_roar")
	_gm.apply_camera_shake(7.5, 0.34)
	_spawn_burst(_boss_home_pos, "res://assets/particles/portal_yellowParticle.png", 18, cfg["accent"])

	_dlg_lines.clear()
	for entry in cfg["dialogue"]:
		_dlg_lines.append(entry)
	_dlg_idx = 0
	_dlg_line_timer = 0.0
	_dlg_chars_shown = 0.0
	_show_dialogue_line(0)

	state = State.DIALOGUE
	_state_timer = 0.0


func _tick_dialogue(delta: float) -> void:
	var hover_target := Vector2(_vw * 0.5, _arena_y + 95.0 + sin(_state_timer * 4.5) * 10.0)
	_player.global_position = _player.global_position.lerp(hover_target, minf(6.0 * delta, 1.0))
	_player.velocity = Vector2.ZERO
	_player.powerup_timer = 99.0
	var flap := sin(_state_timer * 14.0) * 0.16
	if is_instance_valid(_player._overlay_wing_l): _player._overlay_wing_l.rotation = -flap
	if is_instance_valid(_player._overlay_wing_r): _player._overlay_wing_r.rotation =  flap

	# Subtle dramatic boss pose shift on final threat line
	var boss_bob := Vector2(sin(_state_timer * 2.2) * 14.0, sin(_state_timer * 2.8) * 9.0)
	if _dlg_idx == _dlg_lines.size() - 1:
		boss_bob.y += 14.0
	_boss_pos = _boss_pos.lerp(_boss_home_pos + boss_bob, minf(5.5 * delta, 1.0))
	if is_instance_valid(_boss_root):
		_boss_root.global_position = _boss_pos
	_animate_boss_visuals(delta)

	if is_instance_valid(_dlg_panel) and not (_gm and _gm._is_seeking):
		_dlg_panel.modulate.a = clampf(_state_timer / 0.28, 0.0, 1.0)

	_dlg_line_timer += delta
	if _dlg_idx < _dlg_lines.size():
		var full_text : String = str(_dlg_lines[_dlg_idx]["text"])
		var prev_chars : int = int(_dlg_chars_shown)
		_dlg_chars_shown = minf(float(full_text.length()), _dlg_chars_shown + delta * 48.0)
		var cur_chars : int = int(_dlg_chars_shown)
		if cur_chars > prev_chars and cur_chars % 2 == 0 and cur_chars < full_text.length():
			var ch := full_text.substr(cur_chars - 1, 1)
			if ch != " ":
				_play_sfx("typewriter")
		if is_instance_valid(_dlg_body_lbl) and not (_gm and _gm._is_seeking):
			_dlg_body_lbl.text = full_text.substr(0, cur_chars)

		if _dlg_line_timer >= DLG_LINE_DUR:
			_advance_dialogue()


func _advance_dialogue() -> void:
	_dlg_idx += 1
	if _dlg_idx < _dlg_lines.size():
		_dlg_line_timer = 0.0
		_dlg_chars_shown = 0.0
		_show_dialogue_line(_dlg_idx)
		if _dlg_idx == _dlg_lines.size() - 1:
			var cfg : Dictionary = BOSS_CONFIGS[_boss_id]
			_gm.apply_camera_shake(5.5, 0.24)
			_spawn_burst(_boss_pos, "res://assets/particles/laser_burst.png", 10, cfg["accent"])
	else:
		if is_instance_valid(_dlg_panel):
			_dlg_panel.visible = false
		_begin_wings_shatter()


func _begin_wings_shatter() -> void:
	state = State.WINGS_SHATTER
	_state_timer = 0.0
	_plat_pop_t = 0.0
	_arena_move_t = 0.0
	_play_sfx("damage")
	_gm.apply_camera_shake(10.0, 0.42)

	_player.is_powered_up       = false
	_player.powerup_type        = ""
	_player.powerup_timer       = 0.0
	_player._powerup_is_wings   = false
	_player._powerup_is_jetpack = false
	_player._ov_wings           = false
	_player._ov_jet             = false
	_player._ov_flame           = false
	_player._glow_state         = -1
	if is_instance_valid(_player._overlay_wing_l):
		_player._overlay_wing_l.rotation = 0.0
		_player._overlay_wing_l.visible = false
	if is_instance_valid(_player._overlay_wing_r):
		_player._overlay_wing_r.rotation = 0.0
		_player._overlay_wing_r.visible = false

	_spawn_particle(_player.global_position + Vector2(-24.0, -8.0), Vector2(-135.0, -82.0), "res://assets/items/wing_left.png", 36.0, Color(1.0, 1.0, 1.0, 0.95), 0.88, -3.8)
	_spawn_particle(_player.global_position + Vector2( 24.0, -8.0), Vector2( 135.0, -82.0), "res://assets/items/wing_right.png", 36.0, Color(1.0, 1.0, 1.0, 0.95), 0.88,  3.8)
	_spawn_burst(_player.global_position, "res://assets/particles/laser_burst.png", 14, Color(1.0, 0.85, 0.35))
	_spawn_burst(_boss_pos, "res://assets/particles/portal_yellowParticle.png", 10, BOSS_CONFIGS[_boss_id]["accent"])

	_build_arena_platforms()
	_show_boss_hud()
	_gm._powerup_hud_dirty = true
	_gm._update_powerup_hud()


func _tick_wings_shatter(delta: float, rdir: int) -> void:
	_animate_boss_visuals(delta)
	_tick_platform_pop_in(delta)
	_tick_moving_platforms(delta)
	_boss_pos = _boss_pos.lerp(_boss_home_pos, minf(6.0 * delta, 1.0))
	if is_instance_valid(_boss_root):
		_boss_root.global_position = _boss_pos

	_player.set("_replay_dir", rdir)
	_player.simulate_tick()
	_tick_arena_springs(delta)

	if _player.global_position.y > _arena_y + 395.0:
		_player.global_position.y = _arena_y + 305.0
		_player.velocity.y = _player.JUMP_SPEED * 1.15
		_play_sfx("jump")

	if _state_timer >= SHATTER_DUR:
		state = State.COMBAT
		_state_timer = 0.0
		_atk_index = -1
		_atk_cooldown = 0.65
		_refill_attack_queue()


func _tick_platform_pop_in(delta: float) -> void:
	if _plat_pop_t >= 0.30:
		return
	_plat_pop_t = minf(0.30, _plat_pop_t + delta)
	var t := _plat_pop_t / 0.30
	var u := 1.0 - t
	var s := 1.0 + 1.35 * pow(t - 1.0, 3.0) + 0.35 * pow(t - 1.0, 2.0)
	s = clampf(lerpf(0.15, 1.0, 1.0 - u * u * u) if t < 0.05 else s, 0.15, 1.08)
	if _plat_pop_t >= 0.30:
		s = 1.0
	for ap in _arena_platforms:
		if is_instance_valid(ap):
			ap.scale = Vector2(s, s)


# ───────────────────────────────────────────────────────────────────
#  VARIED PER-BOSS DYNAMIC MOVING-PLATFORM ARENAS (ALL 6 BOSSES)
# ───────────────────────────────────────────────────────────────────
func _ground_score_for_biome(biome: String) -> int:
	match biome:
		"sky", "ice_forest": return 1600
		"desert":            return 600
		"forest":            return 100
		"candy":             return 2100
		"castle":            return 2600
		"space":             return 3100
	return 100


func _build_arena_platforms() -> void:
	var cfg : Dictionary = BOSS_CONFIGS[_boss_id]
	var biome_score : int = _ground_score_for_biome(str(cfg["biome"]))
	var ground_set : Dictionary = _gm._ground_set_for_score(biome_score)
	var tex : Texture2D = ground_set.get("normal", null)
	var b_tex : Texture2D = ground_set.get("broken", null)

	# Deterministic seed variation so arena rhythm feels fresh every encounter
	var phase_seed := _rng.randf_range(0.0, TAU)
	var x_nudge := _rng.randf_range(-12.0, 12.0)
	var base_y := _arena_y + 322.0

	match _boss_id:
		BossId.STORM_OVERLORD:
			# Sky Citadel: 5 safe floor clouds + 2 sweeping horizontal sky sliders + swaying upper perch
			var base_xs := [64.0, 182.0, 300.0, 418.0, 536.0]
			for bx in base_xs:
				_add_arena_plat(Vector2(bx, base_y), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_spawn_arena_spring(Vector2(68.0, base_y - _gm.PLATFORM_H * 0.5 - 14.0), -1)
			_spawn_arena_spring(Vector2(532.0, base_y - _gm.PLATFORM_H * 0.5 - 14.0), -1)
			_add_arena_plat(Vector2(175.0 + x_nudge, _arena_y + 174.0), tex, b_tex, "horiz", 72.0, 1.45, phase_seed)
			_add_arena_plat(Vector2(425.0 - x_nudge, _arena_y + 132.0), tex, b_tex, "horiz", 72.0, 1.45, phase_seed + PI)
			_add_arena_plat(Vector2(300.0, _arena_y + 14.0), tex, b_tex, "horiz", 56.0, 1.15, phase_seed + 1.2)

		BossId.MAGMA_TITAN:
			# Volcanic Furnace: Stepped base floor + 2 vertical side elevators + swaying central magma bridge!
			_add_arena_plat(Vector2(66.0, base_y), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_add_arena_plat(Vector2(182.0, base_y + 12.0), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_add_arena_plat(Vector2(300.0, base_y - 10.0), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_add_arena_plat(Vector2(418.0, base_y + 12.0), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_add_arena_plat(Vector2(534.0, base_y), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_spawn_arena_spring(Vector2(300.0, (base_y - 10.0) - _gm.PLATFORM_H * 0.5 - 14.0), -1)
			var el_l_idx := _add_arena_plat(Vector2(115.0 + x_nudge * 0.5, _arena_y + 136.0), tex, b_tex, "vert", 64.0, 1.4, phase_seed)
			var el_r_idx := _add_arena_plat(Vector2(485.0 - x_nudge * 0.5, _arena_y + 136.0), tex, b_tex, "vert", 64.0, 1.4, phase_seed + PI)
			_spawn_arena_spring(Vector2(115.0, _arena_y + 136.0 - _gm.PLATFORM_H * 0.5 - 14.0), el_l_idx)
			_spawn_arena_spring(Vector2(485.0, _arena_y + 136.0 - _gm.PLATFORM_H * 0.5 - 14.0), el_r_idx)
			_add_arena_plat(Vector2(300.0, _arena_y + 84.0), tex, b_tex, "horiz", 92.0, 1.55, phase_seed + 0.7)

		BossId.VOID_DREADNOUGHT:
			# Orbital Deck: Curved base + 2 counter-oscillating orbital sliders + central vertical elevator + upper flanks!
			_add_arena_plat(Vector2(66.0, base_y - 10.0), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_add_arena_plat(Vector2(182.0, base_y + 6.0), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_add_arena_plat(Vector2(300.0, base_y + 12.0), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_add_arena_plat(Vector2(418.0, base_y + 6.0), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_add_arena_plat(Vector2(534.0, base_y - 10.0), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_spawn_arena_spring(Vector2(68.0, (base_y - 10.0) - _gm.PLATFORM_H * 0.5 - 14.0), -1)
			_spawn_arena_spring(Vector2(532.0, (base_y - 10.0) - _gm.PLATFORM_H * 0.5 - 14.0), -1)
			_add_arena_plat(Vector2(178.0, _arena_y + 168.0), tex, b_tex, "horiz", 78.0, 1.65, phase_seed)
			_add_arena_plat(Vector2(422.0, _arena_y + 168.0), tex, b_tex, "horiz", 78.0, 1.65, phase_seed + PI)
			_add_arena_plat(Vector2(300.0 + x_nudge, _arena_y + 72.0), tex, b_tex, "vert", 54.0, 1.5, phase_seed + 0.9)
			_add_arena_plat(Vector2(138.0, _arena_y + 16.0), tex, b_tex, "horiz", 36.0, 1.2, phase_seed + 1.8)
			_add_arena_plat(Vector2(462.0, _arena_y + 16.0), tex, b_tex, "horiz", 36.0, 1.2, phase_seed + 1.8 + PI)

		BossId.FROST_LEVIATHAN:
			# Glacial Split: Snow valley base + twin opposing ice-floe sliders + bobbing central glacier lift!
			_add_arena_plat(Vector2(64.0, base_y - 14.0), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_add_arena_plat(Vector2(182.0, base_y + 4.0), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_add_arena_plat(Vector2(300.0, base_y + 14.0), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_add_arena_plat(Vector2(418.0, base_y + 4.0), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_add_arena_plat(Vector2(536.0, base_y - 14.0), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_spawn_arena_spring(Vector2(66.0, (base_y - 14.0) - _gm.PLATFORM_H * 0.5 - 14.0), -1)
			_spawn_arena_spring(Vector2(534.0, (base_y - 14.0) - _gm.PLATFORM_H * 0.5 - 14.0), -1)
			_add_arena_plat(Vector2(215.0 + x_nudge, _arena_y + 188.0), tex, b_tex, "horiz", 95.0, 1.35, phase_seed)
			_add_arena_plat(Vector2(385.0 - x_nudge, _arena_y + 104.0), tex, b_tex, "horiz", 95.0, 1.35, phase_seed + PI)
			_add_arena_plat(Vector2(300.0, _arena_y + 30.0), tex, b_tex, "vert", 42.0, 1.45, phase_seed + 0.6)

		BossId.VENOM_HYDRA:
			# Canopy Tangle: Arched forest floor + center trampoline + staggered vine lifts & high canopy slider!
			_add_arena_plat(Vector2(64.0, base_y + 8.0), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_add_arena_plat(Vector2(182.0, base_y - 6.0), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_add_arena_plat(Vector2(300.0, base_y - 16.0), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_add_arena_plat(Vector2(418.0, base_y - 6.0), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_add_arena_plat(Vector2(536.0, base_y + 8.0), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_spawn_arena_spring(Vector2(300.0, (base_y - 16.0) - _gm.PLATFORM_H * 0.5 - 14.0), -1)
			var vl_idx := _add_arena_plat(Vector2(128.0 + x_nudge * 0.6, _arena_y + 150.0), tex, b_tex, "vert", 62.0, 1.55, phase_seed)
			var vr_idx := _add_arena_plat(Vector2(472.0 - x_nudge * 0.6, _arena_y + 150.0), tex, b_tex, "vert", 62.0, 1.55, phase_seed + PI)
			_spawn_arena_spring(Vector2(128.0, _arena_y + 150.0 - _gm.PLATFORM_H * 0.5 - 14.0), vl_idx)
			_spawn_arena_spring(Vector2(472.0, _arena_y + 150.0 - _gm.PLATFORM_H * 0.5 - 14.0), vr_idx)
			_add_arena_plat(Vector2(300.0, _arena_y + 128.0), tex, b_tex, "horiz", 86.0, 1.30, phase_seed + 1.1)
			_add_arena_plat(Vector2(300.0, _arena_y + 20.0), tex, b_tex, "horiz", 112.0, 1.50, phase_seed + 2.4)

		BossId.CITADEL_AUTOMATON:
			# Clockwork Fortress: Flat battlements + interlocking gear sliders + dual vertical turret lifts!
			var c_xs := [64.0, 182.0, 300.0, 418.0, 536.0]
			for bx in c_xs:
				_add_arena_plat(Vector2(bx, base_y), tex, b_tex, "static", 0.0, 0.0, 0.0)
			_spawn_arena_spring(Vector2(182.0, base_y - _gm.PLATFORM_H * 0.5 - 14.0), -1)
			_spawn_arena_spring(Vector2(418.0, base_y - _gm.PLATFORM_H * 0.5 - 14.0), -1)
			_add_arena_plat(Vector2(168.0, _arena_y + 180.0), tex, b_tex, "horiz", 68.0, 1.60, phase_seed)
			_add_arena_plat(Vector2(432.0, _arena_y + 180.0), tex, b_tex, "horiz", 68.0, 1.60, phase_seed + PI)
			_add_arena_plat(Vector2(98.0 + x_nudge * 0.4, _arena_y + 84.0), tex, b_tex, "vert", 52.0, 1.45, phase_seed + 0.5)
			_add_arena_plat(Vector2(502.0 - x_nudge * 0.4, _arena_y + 84.0), tex, b_tex, "vert", 52.0, 1.45, phase_seed + 0.5 + PI)
			_add_arena_plat(Vector2(300.0, _arena_y + 38.0), tex, b_tex, "horiz", 76.0, 1.40, phase_seed + 1.6)


func _add_arena_plat(pos: Vector2, tex: Texture2D, b_tex: Texture2D, move_type: String, amp: float, freq: float, phase: float) -> int:
	var p := _make_arena_platform(pos, tex, b_tex)
	var idx := _arena_platforms.size()
	_arena_platforms.append(p)
	_plat_motions.append({
		"node": p,
		"base_x": pos.x,
		"base_y": pos.y,
		"move_type": move_type,
		"amp": amp,
		"freq": freq,
		"phase": phase,
		"prev_pos": pos,
	})
	return idx


func _make_arena_platform(pos: Vector2, tex: Texture2D, _b_tex: Texture2D) -> StaticBody2D:
	var plat := StaticBody2D.new()
	plat.position = pos
	_gm.add_child(plat)
	plat.set_script(_gm._platform_script)
	plat.setup(Platform.PlatformType.NORMAL, tex, Vector2(_gm.PLATFORM_W, _gm.PLATFORM_H), tex, 0.0)
	plat.MAX_JUMPS = 999999
	plat.game_manager = _gm
	_gm._platforms.append(plat)
	plat.scale = Vector2(0.15, 0.15)
	return plat


func _tick_moving_platforms(delta: float) -> void:
	_arena_move_t += delta
	for i in _plat_motions.size():
		var pm : Dictionary = _plat_motions[i]
		var n : Node2D = pm["node"]
		if not is_instance_valid(n): continue
		var mtype : String = str(pm["move_type"])
		var prev_p : Vector2 = n.position
		pm["prev_pos"] = prev_p
		n.set("prev_pos", prev_p)
		if mtype == "horiz":
			var nx : float = float(pm["base_x"]) + GameConstants.lut_sin(_arena_move_t * float(pm["freq"]) + float(pm["phase"])) * float(pm["amp"])
			n.position.x = snappedf(clampf(nx, 64.0, _vw - 64.0), 0.01)
		elif mtype == "vert":
			var ny : float = float(pm["base_y"]) + GameConstants.lut_sin(_arena_move_t * float(pm["freq"]) + float(pm["phase"])) * float(pm["amp"])
			n.position.y = snappedf(ny, 0.01)


func _spawn_arena_spring(pos: Vector2, plat_idx: int) -> void:
	var spr : Sprite2D = null
	var tex_out : Texture2D = null
	var tex_in  : Texture2D = null
	if _visual:
		spr = Sprite2D.new()
		tex_out = _tex("res://assets/items/spring_out.png")
		tex_in  = _tex("res://assets/items/spring_in.png")
		spr.texture = tex_out
		if tex_out and tex_out.get_width() > 0:
			var sc := 32.0 / float(tex_out.get_width())
			spr.scale = Vector2(sc, sc)
		spr.global_position = pos
		spr.z_index = 18
		_fx_root.add_child(spr)
	_arena_springs.append({
		"node": spr,
		"pos": pos,
		"plat_idx": plat_idx,
		"cooldown": 0.0,
		"tex_out": tex_out,
		"tex_in": tex_in,
	})


func _tick_arena_springs(delta: float) -> void:
	for s in _arena_springs:
		var pidx : int = int(s["plat_idx"])
		if pidx >= 0 and pidx < _arena_platforms.size() and is_instance_valid(_arena_platforms[pidx]):
			var pp := _arena_platforms[pidx].position
			var npos := Vector2(pp.x, pp.y - _gm.PLATFORM_H * 0.5 - 14.0)
			s["pos"] = npos
			if is_instance_valid(s["node"]):
				s["node"].global_position = npos
		var cd : float = float(s["cooldown"])
		if cd > 0.0:
			cd = maxf(0.0, cd - delta)
			s["cooldown"] = cd
			if cd <= 0.0 and is_instance_valid(s["node"]):
				s["node"].texture = s["tex_out"]
		elif _player.velocity.y > 0.0:
			var sp : Vector2 = s["pos"]
			if absf(_player.global_position.x - sp.x) < 34.0 and absf(_player.global_position.y - sp.y) < 30.0:
				_player.do_spring_jump()
				_play_sfx("spring")
				s["cooldown"] = 0.22
				if is_instance_valid(s["node"]):
					s["node"].texture = s["tex_in"]
				_spawn_burst(sp, "res://assets/particles/portal_yellowParticle.png", 6, Color(1.0, 0.95, 0.45))


# ───────────────────────────────────────────────────────────────────
#  BOSS ENTITY SETUP & VISUAL ANIMATION (KENNEY CC0, NO HEAD MARKER)
# ───────────────────────────────────────────────────────────────────
func _spawn_boss_entity() -> void:
	var cfg : Dictionary = BOSS_CONFIGS[_boss_id]
	_boss_hp = BOSS_MAX_HP
	_boss_max_hp = BOSS_MAX_HP
	_boss_invuln = 0.0
	_boss_hurt_flash = 0.0
	_boss_anim_t = 0.0
	_boss_visible = true
	_boss_contact_danger = false
	_boss_shield_active = false
	_boss_shield_hit_flash = 0.0
	_shield_wave_stage = 0

	if not _visual:
		return

	_boss_root = Node2D.new()
	_boss_root.z_index = 55
	_fx_root.add_child(_boss_root)

	var aura := Sprite2D.new()
	aura.texture = _tex("res://assets/items/bubble.png")
	if aura.texture and aura.texture.get_width() > 0:
		var asc := (float(cfg["target_w"]) * 1.15) / float(aura.texture.get_width())
		aura.scale = Vector2(asc, asc)
	var acc : Color = cfg["accent"]
	aura.modulate = Color(acc.r, acc.g, acc.b, 0.22)
	aura.z_index = -1
	_boss_root.add_child(aura)
	_boss_aura = aura

	var spr := Sprite2D.new()
	var main_tex := _tex(str(cfg["sprite"]))
	spr.texture = main_tex
	var tw : float = float(cfg["target_w"])
	if main_tex and main_tex.get_width() > 0:
		var sc := tw / float(main_tex.get_width())
		_boss_base_scale = Vector2(sc, sc)
	else:
		_boss_base_scale = Vector2.ONE
	spr.scale = _boss_base_scale
	_boss_root.add_child(spr)
	_boss_sprite = spr

	# Translucent Energy Shield Visual (visible ONLY when minions are protecting Boss!)
	var sv := _BossShieldVisual.new()
	sv.radius = tw * 0.62
	sv.visible = false
	sv.z_index = 4
	_boss_root.add_child(sv)
	_boss_shield_vis = sv

	# Compact World-Space Floating HP Bar + Shield Tag right above the Boss
	var fhud := _BossFloatingHUD.new()
	fhud.position = Vector2(0.0, -tw * 0.56)
	fhud.hp = _boss_hp
	fhud.max_hp = _boss_max_hp
	fhud.boss_name = str(cfg["name"])
	fhud.visible = false
	fhud.z_index = 12
	_boss_root.add_child(fhud)
	_boss_floating_hud = fhud


func _animate_boss_visuals(delta: float) -> void:
	_boss_anim_t += delta
	if _boss_hurt_flash > 0.0:
		_boss_hurt_flash = maxf(0.0, _boss_hurt_flash - delta)
	if _boss_shield_hit_flash > 0.0:
		_boss_shield_hit_flash = maxf(0.0, _boss_shield_hit_flash - delta)
	if not _visual or not is_instance_valid(_boss_sprite):
		return

	var cfg : Dictionary = BOSS_CONFIGS[_boss_id]
	var tex1 := _tex(str(cfg["sprite"]))
	var tex2 := _tex(str(cfg["sprite2"]))
	if tex1 and tex2 and tex1 != tex2:
		_boss_sprite.texture = tex1 if (int(_boss_anim_t * 3.8) % 2 == 0) else tex2

	var pulse_x := 1.0 + (0.065 if _boss_hp <= 10 else 0.045) * sin(_boss_anim_t * (6.2 if _boss_hp <= 10 else 4.5))
	var pulse_y := 1.0 - (0.065 if _boss_hp <= 10 else 0.045) * sin(_boss_anim_t * (6.2 if _boss_hp <= 10 else 4.5))
	_boss_sprite.scale = Vector2(_boss_base_scale.x * pulse_x, _boss_base_scale.y * pulse_y)
	# Expressive lean into horizontal sweep velocity
	var vx_est := (_boss_pos.x - _boss_prev_x) / maxf(delta, 0.001)
	_boss_prev_x = _boss_pos.x
	_boss_sprite.rotation = lerpf(_boss_sprite.rotation, clampf(vx_est * 0.00045, -0.18, 0.18), minf(10.0 * delta, 1.0))

	if _boss_hurt_flash > 0.0:
		_boss_sprite.modulate = Color(1.0, 0.35, 0.35) if (int(_boss_hurt_flash * 26.0) % 2 == 0) else Color(1.3, 1.3, 1.3)
	elif _boss_hp <= 10:
		var rage := 0.5 + 0.5 * sin(_boss_anim_t * 14.0)
		_boss_sprite.modulate = Color(1.05, lerpf(0.70, 1.0, rage), lerpf(0.60, 1.0, rage))
	else:
		_boss_sprite.modulate = Color.WHITE

	if is_instance_valid(_boss_aura):
		var ap := 1.0 + (0.16 if _boss_hp <= 10 else 0.08) * sin(_boss_anim_t * (9.0 if _boss_hp <= 10 else 5.2))
		if _boss_aura.texture and _boss_aura.texture.get_width() > 0:
			var asc := (float(cfg["target_w"]) * (1.28 if _boss_hp <= 10 else 1.15) * ap) / float(_boss_aura.texture.get_width())
			_boss_aura.scale = Vector2(asc, asc)
		var acc_c : Color = cfg["accent"]
		_boss_aura.modulate = Color(1.0, 0.32, 0.16, 0.36) if _boss_hp <= 10 else Color(acc_c.r, acc_c.g, acc_c.b, 0.22)

	var _redraw_tick := (int(_boss_anim_t * 60.0) % 3 == 0)

	if is_instance_valid(_boss_shield_vis):
		var sh_changed := (_boss_shield_vis.visible != _boss_shield_active)
		_boss_shield_vis.visible = _boss_shield_active
		if _boss_shield_active:
			_boss_shield_vis.anim_t = _boss_anim_t
			_boss_shield_vis.hit_flash = _boss_shield_hit_flash
			if _redraw_tick or sh_changed or _boss_shield_hit_flash > 0.01:
				_boss_shield_vis.queue_redraw()

	if is_instance_valid(_boss_floating_hud):
		var show_fhud := (state == State.COMBAT or state == State.WINGS_SHATTER)
		var hud_changed : bool = (_boss_floating_hud.visible != show_fhud) \
			or (_boss_floating_hud.hp != _boss_hp) \
			or (_boss_floating_hud.shield_on != _boss_shield_active) \
			or (_boss_floating_hud.minion_count != _minions.size())
		_boss_floating_hud.visible = show_fhud
		if show_fhud:
			var cfg2 : Dictionary = BOSS_CONFIGS[_boss_id]
			var min_y_off := (_arena_y - 312.0) - _boss_pos.y
			_boss_floating_hud.position.y = maxf(-float(cfg2["target_w"]) * 0.56, min_y_off)
			_boss_floating_hud.hp = _boss_hp
			_boss_floating_hud.max_hp = _boss_max_hp
			_boss_floating_hud.shield_on = _boss_shield_active
			_boss_floating_hud.minion_count = _minions.size()
			_boss_floating_hud.anim_t = _boss_anim_t
			_boss_floating_hud.rage_mode = (_boss_hp <= 10)
			if _redraw_tick or hud_changed:
				_boss_floating_hud.queue_redraw()

	if is_instance_valid(_tether_overlay):
		var tether_on := (state == State.COMBAT and _boss_shield_active and _minions.size() > 0)
		var t_changed := (_tether_overlay.visible != tether_on)
		_tether_overlay.active = tether_on
		_tether_overlay.visible = tether_on
		if tether_on and (_redraw_tick or t_changed):
			_tether_overlay.boss_pos = _boss_pos
			var mpts : Array[Vector2] = []
			for m in _minions:
				mpts.append(m["pos"])
			_tether_overlay.minion_pos = mpts
			_tether_overlay.anim_t = _boss_anim_t
			_tether_overlay.queue_redraw()


# ───────────────────────────────────────────────────────────────────
#  MAIN COMBAT TICK (PLAYER UPWARD SHOTS + STOMP + SHIELDED MINIONS)
# ───────────────────────────────────────────────────────────────────
func _tick_combat(delta: float, rdir: int, fire_pressed: bool) -> void:
	_tick_platform_pop_in(delta)
	_tick_moving_platforms(delta)

	if _boss_invuln > 0.0:
		_boss_invuln = maxf(0.0, _boss_invuln - delta)
	if _shot_cooldown > 0.0:
		_shot_cooldown = maxf(0.0, _shot_cooldown - delta)

	# Temporary low gravity modifier (Void Dreadnought Gravity Vortex)
	if _low_grav_timer > 0.0:
		_low_grav_timer = maxf(0.0, _low_grav_timer - delta)
		_player.GRAVITY = 1040.0 if _low_grav_timer > 0.0 else -1.0
	else:
		_player.GRAVITY = -1.0

	# Simulate player deterministically
	_player.set("_replay_dir", rdir)
	_player.simulate_tick()

	if absf(_wind_force_x) > 1.0:
		_player.global_position.x += _wind_force_x * delta
		if _player.global_position.x > _vw + 16.0: _player.global_position.x = -16.0
		elif _player.global_position.x < -16.0: _player.global_position.x = _vw + 16.0

	# Safety floor rescue if player ever slips under bottom row
	var floor_limit := _arena_y + 395.0
	if _player.global_position.y > floor_limit:
		_player.global_position.y = _arena_y + 305.0
		_player.velocity.y = _player.JUMP_SPEED * 1.15
		_play_sfx("jump")

	# Ceiling clamp inside boss arena
	var ceil_limit := _arena_y - 365.0
	if _player.global_position.y < ceil_limit:
		_player.global_position.y = ceil_limit
		if _player.velocity.y < 0.0:
			_player.velocity.y = 0.0

	# Upward energy bolt firing (Tap screen / Click / Space / Up — recorded via 0x03 in RLE!)
	if fire_pressed and _shot_cooldown <= 0.0:
		_fire_player_shot()

	_tick_arena_springs(delta)
	_tick_player_shots(delta)
	_tick_boss_ai(delta)
	_tick_hazards(delta)
	_tick_telegraphs(delta)
	_tick_minions(delta)
	_check_player_vs_boss()
	_animate_boss_visuals(delta)

	if is_instance_valid(_boss_root):
		_boss_root.global_position = _boss_pos


func _fire_player_shot() -> void:
	_shot_cooldown = PLAYER_SHOT_COOLDOWN
	var spawn_pos := _player.global_position + Vector2(0.0, -28.0)
	_play_sfx("laser_shot")
	var spr : Sprite2D = null
	if _visual and not (_gm and _gm._is_seeking):
		spr = Sprite2D.new()
		spr.texture = _tex("res://assets/bosses/player_carrot_shot.svg")
		if spr.texture == null:
			spr.texture = _tex("res://assets/bosses/player_shot.png")
		if spr.texture and spr.texture.get_width() > 0:
			var sc := 28.0 / float(spr.texture.get_width())
			spr.scale = Vector2(sc, sc)
		spr.global_position = spawn_pos
		spr.z_index = 62
		_fx_root.add_child(spr)
	_player_shots.append({
		"node": spr,
		"pos": spawn_pos,
		"vy": -PLAYER_SHOT_SPEED,
		"life": 1.25,
	})
	_spawn_particle(spawn_pos + Vector2(0.0, 10.0), Vector2(0.0, 45.0), "res://assets/particles/portal_orangeParticle.png", 14.0, Color(1.0, 0.72, 0.25, 0.85), 0.16)


func _tick_player_shots(delta: float) -> void:
	for i in range(_player_shots.size() - 1, -1, -1):
		var sh : Dictionary = _player_shots[i]
		sh["life"] = float(sh["life"]) - delta
		var pos : Vector2 = sh["pos"]
		pos.y += float(sh["vy"]) * delta
		sh["pos"] = pos
		var n : Sprite2D = sh["node"]
		if is_instance_valid(n):
			n.global_position = pos

		var consumed := false
		# 1. Check hit against active minions FIRST!
		for mi in range(_minions.size() - 1, -1, -1):
			var m : Dictionary = _minions[mi]
			var mpos : Vector2 = m["pos"]
			if pos.distance_to(mpos) < 44.0:
				_kill_minion(mi)
				consumed = true
				break

		# 2. Check hit against Boss!
		if not consumed and _boss_visible and state == State.COMBAT:
			if pos.distance_to(_boss_pos) < 70.0:
				consumed = true
				if _boss_shield_active:
					# Shield deflects shot! Remind player to defeat minions
					_boss_shield_hit_flash = 0.25
					_play_sfx("damage")
					_spawn_burst(pos, "res://assets/particles/portal_yellowParticle.png", 6, Color(0.35, 0.92, 1.0))
					_set_atk_callout("SHIELDED! DEFEAT MINIONS FIRST!", Color(0.12, 0.52, 0.78))
				elif _boss_invuln <= 0.0:
					_damage_boss(1, pos)
					if state != State.COMBAT:
						return

		if consumed or float(sh["life"]) <= 0.0 or pos.y < _arena_y - 420.0:
			if is_instance_valid(n): n.queue_free()
			if i < _player_shots.size():
				_player_shots.remove_at(i)


func _damage_boss(amount: int, hit_pos: Vector2) -> void:
	_boss_hp = maxi(0, _boss_hp - amount)
	_boss_invuln = 0.16 if amount == 1 else 0.45
	_boss_hurt_flash = 0.28
	_play_sfx("boss_hit")
	if amount >= 2:
		_hitstop_ticks = 3
	_gm.apply_camera_shake(6.5 if amount == 1 else 11.5, 0.22 if amount == 1 else 0.36)
	_spawn_burst(hit_pos, "res://assets/particles/portal_yellowParticle.png", 9 if amount == 1 else 16, Color(1.0, 0.88, 0.35))
	_update_boss_hp_ui()

	if _boss_hp <= 0:
		_hitstop_ticks = 6
		_trigger_boss_victory()
		return

	# Phase-2 Rage Roar at half HP (10 HP) — dramatic aura + shockwave!
	if not _boss_enraged_triggered and _boss_hp <= 10:
		_boss_enraged_triggered = true
		_hitstop_ticks = 3
		_play_sfx("boss_roar")
		_gm.apply_camera_shake(11.0, 0.38)
		_spawn_burst(_boss_pos, "res://assets/particles/laser_burst.png", 20, Color(1.0, 0.42, 0.18))
		_set_atk_callout("PHASE 2 — ENRAGED! WATCH OUT!", Color(0.86, 0.22, 0.10))

	# 2-Phase Guaranteed Shielded Minion Waves for multi-phase battles:
	# Wave 1 at <= 14 HP (2 minions), Enraged Wave 2 at <= 7 HP (3 minions)!
	if _shield_wave_stage < 1 and _boss_hp <= 14 and _minions.is_empty():
		_shield_wave_stage = 1
		_start_shielded_minion_phase(false)
	elif _shield_wave_stage < 2 and _boss_hp <= 7 and _minions.is_empty():
		_shield_wave_stage = 2
		_start_shielded_minion_phase(true)


func _start_shielded_minion_phase(enraged: bool = false) -> void:
	_boss_shield_active = true
	_boss_contact_danger = false
	_atk_index = 4
	_atk_phase = 0
	_atk_timer = 0.0
	_atk_sub_timer = 0.0
	_atk_data.clear()
	_wind_force_x = 0.0

	var cfg : Dictionary = BOSS_CONFIGS[_boss_id]
	var atk_names : Array = cfg["attacks"]
	var count : int = 3 if enraged else 2
	for k in count:
		var tx := lerpf(118.0, _vw - 118.0, float(k) / float(maxi(1, count - 1)))
		var ty := _arena_y - 92.0 + float(k % 2) * 38.0
		_spawn_minion(Vector2(tx, ty), k)

	_play_sfx("boss_roar")
	_gm.apply_camera_shake(9.0 if enraged else 6.5, 0.32)
	_spawn_burst(_boss_pos, "res://assets/particles/portal_yellowParticle.png", 18 if enraged else 14, Color(0.35, 0.92, 1.0))
	var prefix := "ENRAGED! " if enraged else ""
	_set_atk_callout("%s%s — DEFEAT %d MINIONS TO BREAK SHIELD!" % [prefix, str(atk_names[4]), _minions.size()], Color(0.10, 0.50, 0.78))


func _spawn_minion(target_pos: Vector2, idx: int) -> void:
	var cfg : Dictionary = BOSS_CONFIGS[_boss_id]
	var spr : Sprite2D = null
	var t1 := _tex(str(cfg["minion1"]))
	var t2 := _tex(str(cfg["minion2"]))
	if _visual and not (_gm and _gm._is_seeking):
		spr = Sprite2D.new()
		spr.texture = t1
		if t1 and t1.get_width() > 0:
			var sc := 54.0 / float(t1.get_width())
			spr.scale = Vector2(sc, sc)
		spr.global_position = _boss_pos
		spr.z_index = 59
		_fx_root.add_child(spr)
	_minions.append({
		"node": spr,
		"pos": _boss_pos,
		"home": target_pos,
		"phase": float(idx) * 2.1,
		"t": 0.0,
		"shoot_cd": 1.35 + float(idx) * 0.45,
		"tex1": t1,
		"tex2": t2,
	})


func _kill_minion(idx: int) -> void:
	if idx < 0 or idx >= _minions.size(): return
	var m : Dictionary = _minions[idx]
	var mpos : Vector2 = m["pos"]
	if is_instance_valid(m["node"]):
		m["node"].queue_free()
	_minions.remove_at(idx)
	_play_sfx("enemy_stomp")
	_gm.on_enemy_killed()
	_spawn_burst(mpos, "res://assets/particles/portal_orangeParticle.png", 11, Color(1.0, 0.85, 0.30))

	if _boss_shield_active:
		if _minions.is_empty():
			# SHIELD SHATTERED! Reward player with +1 Heart (up to 3) + dramatic hitstop!
			_boss_shield_active = false
			_atk_index = -1
			_atk_cooldown = 1.15
			_hitstop_ticks = 4
			if is_instance_valid(_player) and _player.lives < 3:
				_player.add_life(1)
			_play_sfx("boss_shield_break")
			_gm.apply_camera_shake(10.5, 0.38)
			_spawn_burst(_boss_pos, "res://assets/particles/laser_burst.png", 22, Color(0.45, 0.96, 1.0))
			_set_atk_callout("SHIELD BROKEN! +1 HEART • BLAST THE BOSS!", Color(0.14, 0.56, 0.24))
		else:
			_set_atk_callout("DEFEAT %d MORE MINION%s TO BREAK SHIELD!" % [_minions.size(), "S" if _minions.size() > 1 else ""], Color(0.10, 0.50, 0.78))


func _tick_minions(delta: float) -> void:
	for i in range(_minions.size() - 1, -1, -1):
		var m : Dictionary = _minions[i]
		m["t"] = float(m["t"]) + delta
		var mt : float = float(m["t"])
		var home : Vector2 = m["home"]
		var desired := home + Vector2(sin(mt * 2.4 + float(m["phase"])) * 78.0, cos(mt * 3.1 + float(m["phase"])) * 24.0)
		desired.x = clampf(desired.x, 58.0, _vw - 58.0)
		var pos : Vector2 = (m["pos"] as Vector2).lerp(desired, minf(5.5 * delta, 1.0))
		m["pos"] = pos

		var n : Sprite2D = m["node"]
		if is_instance_valid(n):
			n.global_position = pos
			if m["tex1"] and m["tex2"]:
				n.texture = m["tex1"] if (int(mt * 6.0) % 2 == 0) else m["tex2"]

		# Minion fires occasional readable warning orb downward so player stays active
		m["shoot_cd"] = float(m["shoot_cd"]) - delta
		if float(m["shoot_cd"]) <= 0.0:
			m["shoot_cd"] = 2.55
			var to_p := (_player.global_position - pos).normalized()
			var vel := Vector2(to_p.x * 150.0, maxf(175.0, to_p.y * 210.0))
			_spawn_hazard(pos, vel, "res://assets/particles/portal_orangeParticle.png", 20.0, 11.0, Color(1.0, 0.65, 0.25), 0.0, 3.2, 5.0)

		# Player head-stomp on minion kills it too!
		var d := _player.global_position.distance_to(pos)
		if d < 36.0:
			if _player.velocity.y > 0.0 and _player.global_position.y < pos.y + 8.0:
				_player.velocity.y = _player.JUMP_SPEED * 1.08
				_kill_minion(i)
			else:
				_hurt_player()
				if state != State.COMBAT: return


func _set_atk_callout(txt: String, _col: Color) -> void:
	_current_atk_txt = txt
	if is_instance_valid(_boss_bar_panel):
		_boss_bar_panel.visible = false


# ───────────────────────────────────────────────────────────────────
#  ATTACK SCHEDULER & 6 BOSSES x 5 CUSTOM ATTACK PATTERNS
# ───────────────────────────────────────────────────────────────────
func _refill_attack_queue() -> void:
	# Attacks 0..3 cycle cleanly; Attack 4 (Shielded Minion Wave) triggers at 16 HP & 8 HP milestones
	_atk_queue = [0, 1, 2, 3]
	for i in range(_atk_queue.size() - 1, 0, -1):
		var j := _rng.randi() % (i + 1)
		var tmp := _atk_queue[i]
		_atk_queue[i] = _atk_queue[j]
		_atk_queue[j] = tmp
	if _atk_queue.size() > 1 and _atk_queue[0] == _atk_last:
		var tmp2 := _atk_queue[0]
		_atk_queue[0] = _atk_queue[1]
		_atk_queue[1] = tmp2


func _pick_next_attack() -> void:
	if _atk_queue.is_empty():
		_refill_attack_queue()
	_atk_index = _atk_queue.pop_front()
	_atk_last = _atk_index

	_atk_phase = 0
	_atk_timer = 0.0
	_atk_sub_timer = 0.0
	_atk_data.clear()
	_wind_force_x = 0.0
	_boss_contact_danger = false

	var cfg : Dictionary = BOSS_CONFIGS[_boss_id]
	var atk_names : Array = cfg["attacks"]
	var nm : String = str(atk_names[_atk_index]) if _atk_index < atk_names.size() else "ATTACK!"
	_set_atk_callout("%s  •  TAP TO FIRE CARROTS!" % nm, cfg["accent"])


func _finish_attack(cooldown: float = 0.98) -> void:
	_atk_index = -1
	_atk_phase = 0
	_atk_timer = 0.0
	_atk_sub_timer = 0.0
	_atk_data.clear()
	_wind_force_x = 0.0
	_boss_contact_danger = false
	_atk_cooldown = cooldown * (0.84 if _boss_hp <= 7 else 1.0)
	_set_atk_callout("TAP SCREEN TO FIRE CARROTS!", Color(0.42, 0.28, 0.14))


func _tick_boss_ai(delta: float) -> void:
	# While Shielded Minion Wave is active: Boss hovers high and waits for minions to fall!
	if _boss_shield_active:
		var hover := _boss_home_pos + Vector2(sin(_state_timer * 1.9) * 120.0, -24.0 + cos(_state_timer * 2.8) * 10.0)
		_boss_pos = _boss_pos.lerp(hover, minf(4.5 * delta, 1.0))
		if _minions.is_empty():
			_boss_shield_active = false
			_finish_attack(0.85)
		return

	if _atk_index < 0:
		var idle_target := _boss_home_pos + Vector2(sin(_state_timer * 1.8) * 155.0, cos(_state_timer * 2.6) * 16.0)
		_boss_pos = _boss_pos.lerp(idle_target, minf(4.8 * delta, 1.0))
		_atk_cooldown -= delta
		if _atk_cooldown <= 0.0:
			_pick_next_attack()
		return

	_atk_timer += delta
	match _boss_id:
		BossId.STORM_OVERLORD:
			_tick_storm_attack(delta)
		BossId.MAGMA_TITAN:
			_tick_magma_attack(delta)
		BossId.VOID_DREADNOUGHT:
			_tick_void_attack(delta)
		BossId.FROST_LEVIATHAN:
			_tick_frost_attack(delta)
		BossId.VENOM_HYDRA:
			_tick_venom_attack(delta)
		BossId.CITADEL_AUTOMATON:
			_tick_citadel_attack(delta)


# ── BOSS 0: STORM OVERLORD (5 Custom Attacks) ────────────────────
func _tick_storm_attack(delta: float) -> void:
	match _atk_index:
		0:  # LIGHTNING VOLLEY: 3-bolt spread — vivid crimson-red for max contrast against blue sky!
			var target := _boss_home_pos + Vector2(sin(_atk_timer * 2.4) * 145.0, 12.0)
			_boss_pos = _boss_pos.lerp(target, minf(5.5 * delta, 1.0))
			_atk_sub_timer += delta
			var fired : int = int(_atk_data.get("fired", 0))
			if _atk_sub_timer >= 0.72 and fired < 2:
				_atk_sub_timer = 0.0
				_atk_data["fired"] = fired + 1
				var aim := (_player.global_position - _boss_pos).angle()
				for offset in [-0.30, 0.0, 0.30]:
					var v := Vector2(cos(aim + offset), sin(aim + offset)) * 315.0
					_spawn_hazard(_boss_pos + Vector2(0.0, 26.0), v, "res://assets/particles/lighting_yellow.png", 26.0, 14.0, Color(1.0, 0.20, 0.16), 0.0, 3.0, 6.0)
				_play_sfx("boss_attack")
			if fired >= 2 and _atk_timer >= 2.05:
				_finish_attack(0.85)

		1:  # THUNDER STRIKE: 2 telegraphed vertical columns (vivid coral-red on blue sky)
			_boss_pos = _boss_pos.lerp(_boss_home_pos + Vector2(0.0, -18.0), minf(5.0 * delta, 1.0))
			if _atk_phase == 0:
				_atk_phase = 1
				var x1 := clampf(_player.global_position.x, 86.0, _vw - 86.0)
				var x2 := clampf(x1 + (175.0 if x1 < _vw * 0.5 else -175.0), 86.0, _vw - 86.0)
				_spawn_telegraph(x1, 50.0, 0.80, Color(1.0, 0.24, 0.18), "lightning")
				_spawn_telegraph(x2, 50.0, 0.80, Color(1.0, 0.24, 0.18), "lightning")
				_play_sfx("boss_attack")
			if _atk_timer >= 1.85:
				_finish_attack(0.85)

		2:  # STORM DIVE: Swooping diagonal dive across mid-arena + wind gust
			if _atk_phase == 0:
				var side : float = -1.0 if _player.global_position.x >= _vw * 0.5 else 1.0
				_atk_data["side"] = side
				_atk_data["target"] = Vector2(_vw * 0.5 + side * 205.0, _arena_y - 115.0)
				_atk_phase = 1
			elif _atk_phase == 1:
				_boss_pos = _boss_pos.lerp(_atk_data["target"], minf(6.5 * delta, 1.0))
				if _atk_timer >= 0.65:
					_atk_phase = 2
					_atk_timer = 0.0
					_boss_contact_danger = true
					_wind_force_x = -float(_atk_data["side"]) * 75.0
					_play_sfx("boss_attack")
			elif _atk_phase == 2:
				var side2 : float = float(_atk_data["side"])
				var t := clampf(_atk_timer / 1.05, 0.0, 1.0)
				_boss_pos.x = lerpf(_vw * 0.5 + side2 * 205.0, _vw * 0.5 - side2 * 205.0, t)
				_boss_pos.y = _arena_y - 115.0 + sin(t * PI) * 185.0
				if int(_atk_timer * 60.0) % 12 == 0:
					_spawn_hazard(_boss_pos, Vector2(0.0, 210.0), "res://assets/particles/lighting_yellow.png", 22.0, 12.0, Color(1.0, 0.26, 0.18), 0.0, 2.2, 5.0)
				if t >= 1.0:
					_finish_attack(0.95)

		3:  # CLOUD SPIRAL: 5-orb radial burst (vivid red-orange on blue sky)
			_boss_pos = _boss_pos.lerp(_boss_home_pos + Vector2(0.0, 16.0), minf(5.0 * delta, 1.0))
			if _atk_phase == 0 and _atk_timer >= 0.55:
				_atk_phase = 1
				var base_a := _rng.randf_range(0.0, 0.6)
				for k in 5:
					var a := lerpf(0.35, PI - 0.35, float(k) / 4.0) + base_a * 0.15
					var v := Vector2(cos(a), sin(a)) * 275.0
					_spawn_hazard(_boss_pos, v, "res://assets/particles/portal_orangeParticle.png", 24.0, 13.0, Color(1.0, 0.22, 0.16), 0.0, 3.2, 6.0)
				_play_sfx("boss_attack")
			if _atk_timer >= 1.75:
				_finish_attack(0.85)


# ── BOSS 1: MAGMA TITAN (5 Custom Attacks) ───────────────────────
func _tick_magma_attack(delta: float) -> void:
	match _atk_index:
		0:  # MAGMA SALVO: 4 arcing fireballs with gravity
			var target := _boss_home_pos + Vector2(sin(_atk_timer * 2.1) * 130.0, 0.0)
			_boss_pos = _boss_pos.lerp(target, minf(5.0 * delta, 1.0))
			if _atk_phase == 0 and _atk_timer >= 0.52:
				_atk_phase = 1
				for k in 4:
					var vx := lerpf(-230.0, 230.0, float(k) / 3.0) + _rng.randf_range(-20.0, 20.0)
					_spawn_hazard(_boss_pos + Vector2(0.0, 12.0), Vector2(vx, -120.0), "res://assets/particles/portal_orangeParticle.png", 26.0, 14.0, Color(1.0, 0.45, 0.12), 540.0, 3.5, 7.0)
				_play_sfx("jump")
			if _atk_timer >= 1.90:
				_finish_attack(0.85)

		1:  # ERUPTION PILLARS: 3 telegraphed magma columns
			_boss_pos = _boss_pos.lerp(_boss_home_pos + Vector2(0.0, -16.0), minf(5.0 * delta, 1.0))
			if _atk_phase == 0:
				_atk_phase = 1
				var xs := [112.0, _vw * 0.5, _vw - 112.0]
				var skip := _rng.randi() % 3
				for idx in 3:
					var ox := float(xs[idx]) + (_rng.randf_range(-24.0, 24.0) if idx != skip else 0.0)
					_spawn_telegraph(ox, 48.0, 0.85, Color(1.0, 0.42, 0.14), "magma")
				_play_sfx("jump")
			if _atk_timer >= 1.90:
				_finish_attack(0.85)

		2:  # METEOR SLAM: Lock-on dive + fiery shockwave embers
			if _atk_phase == 0:
				var lock_x := clampf(_player.global_position.x, 96.0, _vw - 96.0)
				_atk_data["lock_x"] = lock_x
				_atk_phase = 1
			elif _atk_phase == 1:
				_boss_pos = _boss_pos.lerp(Vector2(float(_atk_data["lock_x"]), _arena_y - 210.0), minf(7.5 * delta, 1.0))
				if _atk_timer >= 0.65:
					_atk_phase = 2
					_atk_timer = 0.0
					_boss_contact_danger = true
					_play_sfx("jump")
			elif _atk_phase == 2:
				_boss_pos.y += 610.0 * delta
				if _boss_pos.y >= _arena_y + 110.0:
					_boss_contact_danger = false
					_gm.apply_camera_shake(10.0, 0.30)
					_spawn_burst(_boss_pos, "res://assets/particles/portal_orangeParticle.png", 14, Color(1.0, 0.50, 0.12))
					for sdir in [-1.0, 1.0]:
						_spawn_hazard(_boss_pos, Vector2(sdir * 260.0, -140.0), "res://assets/particles/portal_orangeParticle.png", 24.0, 13.0, Color(1.0, 0.55, 0.14), 520.0, 2.8, 8.0)
					_atk_phase = 3
					_atk_timer = 0.0
			elif _atk_phase == 3:
				_boss_pos = _boss_pos.lerp(_boss_home_pos, minf(5.0 * delta, 1.0))
				if _atk_timer >= 0.65:
					_finish_attack(0.92)

		3:  # LAVA RING: Rotating 6-ember burst ring
			_boss_pos = _boss_pos.lerp(_boss_home_pos + Vector2(0.0, 14.0), minf(5.0 * delta, 1.0))
			if _atk_phase == 0 and _atk_timer >= 0.52:
				_atk_phase = 1
				for k in 6:
					var a := lerpf(0.28, PI - 0.28, float(k) / 5.0)
					var v := Vector2(cos(a), sin(a)) * 270.0
					_spawn_hazard(_boss_pos, v, "res://assets/particles/portal_yellowParticle.png", 24.0, 13.0, Color(1.0, 0.52, 0.14), 0.0, 3.0, 7.0)
				_play_sfx("jump")
			if _atk_timer >= 1.75:
				_finish_attack(0.85)


# ── BOSS 2: VOID DREADNOUGHT (5 Custom Attacks) ──────────────────
func _tick_void_attack(delta: float) -> void:
	match _atk_index:
		0:  # PLASMA BARRAGE: Fast 5-bolt purple plasma fan
			var target := _boss_home_pos + Vector2(sin(_atk_timer * 2.5) * 145.0, 0.0)
			_boss_pos = _boss_pos.lerp(target, minf(5.5 * delta, 1.0))
			if _atk_phase == 0 and _atk_timer >= 0.50:
				_atk_phase = 1
				var aim := (_player.global_position - _boss_pos).angle()
				for offset in [-0.42, -0.21, 0.0, 0.21, 0.42]:
					var v := Vector2(cos(aim + offset), sin(aim + offset)) * 320.0
					_spawn_hazard(_boss_pos + Vector2(0.0, 22.0), v, "res://assets/particles/portal_orangeParticle.png", 24.0, 13.0, Color(0.82, 0.36, 1.0), 0.0, 3.0, 8.0)
				_play_sfx("jump")
			if _atk_timer >= 1.85:
				_finish_attack(0.85)

		1:  # ORBITAL LASER: 3 telegraphed void laser beams
			_boss_pos = _boss_pos.lerp(_boss_home_pos + Vector2(0.0, -18.0), minf(5.0 * delta, 1.0))
			if _atk_phase == 0:
				_atk_phase = 1
				var x0 := clampf(_player.global_position.x, 90.0, _vw - 90.0)
				_spawn_telegraph(x0, 44.0, 0.80, Color(0.80, 0.34, 1.0), "laser")
				_spawn_telegraph(clampf(x0 - 165.0, 72.0, _vw - 72.0), 44.0, 0.80, Color(0.80, 0.34, 1.0), "laser")
				_spawn_telegraph(clampf(x0 + 165.0, 72.0, _vw - 72.0), 44.0, 0.80, Color(0.80, 0.34, 1.0), "laser")
				_play_sfx("jump")
			if _atk_timer >= 1.85:
				_finish_attack(0.85)

		2:  # WARP BLITZ: Teleports to flank and zips across mid-sky firing plasma
			if _atk_phase == 0:
				var side : float = -1.0 if (_rng.randi() % 2 == 0) else 1.0
				_atk_data["side"] = side
				_spawn_burst(_boss_pos, "res://assets/particles/portal_yellowParticle.png", 10, Color(0.75, 0.35, 1.0))
				_boss_pos = Vector2(_vw * 0.5 + side * 225.0, _arena_y - 125.0)
				_spawn_burst(_boss_pos, "res://assets/particles/portal_yellowParticle.png", 10, Color(0.75, 0.35, 1.0))
				_atk_phase = 1
				_atk_timer = 0.0
				_play_sfx("jump")
			elif _atk_phase == 1:
				if _atk_timer >= 0.48:
					_atk_phase = 2
					_atk_timer = 0.0
					_boss_contact_danger = true
			elif _atk_phase == 2:
				var side2 : float = float(_atk_data["side"])
				var t := clampf(_atk_timer / 0.95, 0.0, 1.0)
				_boss_pos.x = lerpf(_vw * 0.5 + side2 * 225.0, _vw * 0.5 - side2 * 225.0, t)
				_boss_pos.y = _arena_y - 125.0 + sin(t * PI) * 85.0
				if int(_atk_timer * 60.0) % 14 == 0:
					_spawn_hazard(_boss_pos + Vector2(0.0, 20.0), Vector2(0.0, 275.0), "res://assets/particles/lighting_yellow.png", 22.0, 12.0, Color(0.85, 0.42, 1.0), 0.0, 2.4, 5.0)
				if t >= 1.0:
					_finish_attack(0.90)

		3:  # GRAVITY VORTEX: Low-gravity pulse + 6 spiraling cosmic orbs
			_boss_pos = _boss_pos.lerp(_boss_home_pos + Vector2(0.0, 14.0), minf(5.0 * delta, 1.0))
			if _atk_phase == 0 and _atk_timer >= 0.48:
				_atk_phase = 1
				_low_grav_timer = 2.4
				for k in 6:
					var a := lerpf(0.26, PI - 0.26, float(k) / 5.0)
					var v := Vector2(cos(a), sin(a)) * 265.0
					_spawn_hazard(_boss_pos, v, "res://assets/particles/portal_yellowParticle.png", 24.0, 13.0, Color(0.76, 0.38, 1.0), 0.0, 3.2, 7.0)
				_play_sfx("jump")
			if _atk_timer >= 1.80:
				_finish_attack(0.85)


# ── BOSS 3: FROST LEVIATHAN (5 Custom Attacks) ───────────────────
func _tick_frost_attack(delta: float) -> void:
	match _atk_index:
		0:  # BLIZZARD SHARDS: 2 staggered 4-shard fan salvos (high-contrast crimson on icy blue arena!)
			var target := _boss_home_pos + Vector2(sin(_atk_timer * 2.2) * 150.0, 8.0)
			_boss_pos = _boss_pos.lerp(target, minf(5.2 * delta, 1.0))
			_atk_sub_timer += delta
			var fired : int = int(_atk_data.get("fired", 0))
			if _atk_sub_timer >= 0.68 and fired < 2:
				_atk_sub_timer = 0.0
				_atk_data["fired"] = fired + 1
				var aim := (_player.global_position - _boss_pos).angle()
				var offsets := [-0.36, -0.12, 0.12, 0.36] if fired == 0 else [-0.42, -0.18, 0.18, 0.42]
				for off in offsets:
					var v := Vector2(cos(aim + off), sin(aim + off)) * 305.0
					_spawn_hazard(_boss_pos + Vector2(0.0, 24.0), v, "res://assets/particles/lighting_yellow.png", 25.0, 13.0, Color(1.0, 0.22, 0.18), 0.0, 3.1, 8.0)
				_play_sfx("boss_attack")
			if fired >= 2 and _atk_timer >= 2.05:
				_finish_attack(0.85)

		1:  # GLACIAL SPIRE: 3 cascading telegraphed pillars (vivid crimson-coral against icy blue)
			_boss_pos = _boss_pos.lerp(_boss_home_pos + Vector2(0.0, -20.0), minf(5.0 * delta, 1.0))
			if _atk_phase == 0:
				_atk_phase = 1
				var px := clampf(_player.global_position.x, 96.0, _vw - 96.0)
				_spawn_telegraph(px, 48.0, 0.78, Color(1.0, 0.24, 0.18), "frost")
				_spawn_telegraph(clampf(px - 170.0, 70.0, _vw - 70.0), 46.0, 0.96, Color(1.0, 0.32, 0.22), "frost")
				_spawn_telegraph(clampf(px + 170.0, 70.0, _vw - 70.0), 46.0, 1.14, Color(1.0, 0.32, 0.22), "frost")
				_play_sfx("boss_attack")
			if _atk_timer >= 2.10:
				_finish_attack(0.85)

		2:  # AVALANCHE CHARGE: Blizzard headwind + horizontal ice sweep dropping icicles
			if _atk_phase == 0:
				var side : float = -1.0 if (_rng.randi() % 2 == 0) else 1.0
				_atk_data["side"] = side
				_atk_data["target"] = Vector2(_vw * 0.5 + side * 215.0, _arena_y - 88.0)
				_atk_phase = 1
			elif _atk_phase == 1:
				_boss_pos = _boss_pos.lerp(_atk_data["target"], minf(6.5 * delta, 1.0))
				if _atk_timer >= 0.62:
					_atk_phase = 2
					_atk_timer = 0.0
					_boss_contact_danger = true
					_wind_force_x = -float(_atk_data["side"]) * 90.0
					_play_sfx("boss_attack")
			elif _atk_phase == 2:
				var side2 : float = float(_atk_data["side"])
				var t := clampf(_atk_timer / 1.08, 0.0, 1.0)
				_boss_pos.x = lerpf(_vw * 0.5 + side2 * 215.0, _vw * 0.5 - side2 * 215.0, t)
				_boss_pos.y = _arena_y - 88.0 + sin(t * PI) * 145.0
				if int(_atk_timer * 60.0) % 11 == 0:
					_spawn_hazard(_boss_pos + Vector2(0.0, 22.0), Vector2(0.0, 235.0), "res://assets/particles/portal_orangeParticle.png", 23.0, 12.0, Color(1.0, 0.24, 0.18), 120.0, 2.5, 6.0)
				if t >= 1.0:
					_finish_attack(0.90)

		3:  # FROST NOVA: Twin expanding bursts (vivid crimson on icy blue sky!)
			_boss_pos = _boss_pos.lerp(_boss_home_pos + Vector2(0.0, 12.0), minf(5.0 * delta, 1.0))
			if _atk_phase == 0 and _atk_timer >= 0.48:
				_atk_phase = 1
				for k in 5:
					var a := lerpf(0.32, PI - 0.32, float(k) / 4.0)
					_spawn_hazard(_boss_pos, Vector2(cos(a), sin(a)) * 255.0, "res://assets/particles/portal_orangeParticle.png", 24.0, 13.0, Color(1.0, 0.22, 0.16), 0.0, 3.2, 7.0)
				_play_sfx("boss_attack")
			elif _atk_phase == 1 and _atk_timer >= 1.05:
				_atk_phase = 2
				for k in 4:
					var a := lerpf(0.52, PI - 0.52, float(k) / 3.0)
					_spawn_hazard(_boss_pos, Vector2(cos(a), sin(a)) * 295.0, "res://assets/particles/lighting_yellow.png", 22.0, 12.0, Color(1.0, 0.28, 0.18), 0.0, 3.0, 9.0)
				_play_sfx("boss_attack")
			if _atk_timer >= 1.95:
				_finish_attack(0.85)


# ── BOSS 4: VENOM HYDRA (5 Custom Attacks) ───────────────────────
func _tick_venom_attack(delta: float) -> void:
	match _atk_index:
		0:  # ACID SPIT: 5 arcing gravity-affected venom globs across canopy
			var target := _boss_home_pos + Vector2(sin(_atk_timer * 2.5) * 140.0, 6.0)
			_boss_pos = _boss_pos.lerp(target, minf(5.4 * delta, 1.0))
			if _atk_phase == 0 and _atk_timer >= 0.48:
				_atk_phase = 1
				for k in 5:
					var vx := lerpf(-245.0, 245.0, float(k) / 4.0) + _rng.randf_range(-16.0, 16.0)
					_spawn_hazard(_boss_pos + Vector2(0.0, 14.0), Vector2(vx, -135.0), "res://assets/particles/portal_orangeParticle.png", 25.0, 13.0, Color(0.32, 0.95, 0.24), 510.0, 3.6, 6.5)
				_play_sfx("jump")
			if _atk_timer >= 1.90:
				_finish_attack(0.85)

		1:  # VINE ERUPTION: 3 telegraphed emerald thorn columns
			_boss_pos = _boss_pos.lerp(_boss_home_pos + Vector2(0.0, -14.0), minf(5.0 * delta, 1.0))
			if _atk_phase == 0:
				_atk_phase = 1
				var xs := [104.0, _vw * 0.5, _vw - 104.0]
				var shift := _rng.randf_range(-28.0, 28.0)
				for idx in 3:
					var ox := clampf(float(xs[idx]) + shift, 74.0, _vw - 74.0)
					_spawn_telegraph(ox, 48.0, 0.82, Color(0.24, 0.88, 0.30), "vine")
				_play_sfx("jump")
			if _atk_timer >= 1.90:
				_finish_attack(0.85)

		2:  # HYDRA LUNGE: Double-snap serpentine strike leaving venom droplets
			if _atk_phase == 0:
				var side : float = -1.0 if _player.global_position.x >= _vw * 0.5 else 1.0
				_atk_data["side"] = side
				_atk_data["start"] = Vector2(_vw * 0.5 + side * 195.0, _arena_y - 140.0)
				_atk_phase = 1
			elif _atk_phase == 1:
				_boss_pos = _boss_pos.lerp(_atk_data["start"], minf(7.0 * delta, 1.0))
				if _atk_timer >= 0.55:
					_atk_phase = 2
					_atk_timer = 0.0
					_boss_contact_danger = true
					_play_sfx("jump")
			elif _atk_phase == 2:
				var side2 : float = float(_atk_data["side"])
				var t := clampf(_atk_timer / 1.15, 0.0, 1.0)
				_boss_pos.x = lerpf(_vw * 0.5 + side2 * 195.0, _vw * 0.5 - side2 * 195.0, t)
				_boss_pos.y = _arena_y - 120.0 + absf(sin(t * PI * 2.0)) * 180.0
				if int(_atk_timer * 60.0) % 13 == 0:
					_spawn_hazard(_boss_pos + Vector2(0.0, 18.0), Vector2(0.0, 225.0), "res://assets/particles/portal_yellowParticle.png", 22.0, 12.0, Color(0.46, 0.98, 0.28), 160.0, 2.5, 5.0)
				if t >= 1.0:
					_finish_attack(0.90)

		3:  # SPORE RING: Twin alternating poisonous spore rings
			_boss_pos = _boss_pos.lerp(_boss_home_pos + Vector2(0.0, 16.0), minf(5.0 * delta, 1.0))
			if _atk_phase == 0 and _atk_timer >= 0.45:
				_atk_phase = 1
				for k in 6:
					var a := lerpf(0.24, PI - 0.24, float(k) / 5.0)
					_spawn_hazard(_boss_pos, Vector2(cos(a), sin(a)) * 235.0, "res://assets/particles/portal_orangeParticle.png", 24.0, 13.0, Color(0.45, 0.96, 0.22), 0.0, 3.4, 5.0)
				_play_sfx("jump")
			elif _atk_phase == 1 and _atk_timer >= 1.08:
				_atk_phase = 2
				var aim := (_player.global_position - _boss_pos).angle()
				for off in [-0.26, 0.0, 0.26]:
					_spawn_hazard(_boss_pos, Vector2(cos(aim + off), sin(aim + off)) * 290.0, "res://assets/particles/portal_yellowParticle.png", 22.0, 12.0, Color(0.75, 1.0, 0.28), 0.0, 3.0, 7.0)
				_play_sfx("jump")
			if _atk_timer >= 1.95:
				_finish_attack(0.85)


# ── BOSS 5: CITADEL AUTOMATON (5 Custom Attacks) ─────────────────
func _tick_citadel_attack(delta: float) -> void:
	match _atk_index:
		0:  # GEAR VOLLEY: 2 rhythmic salvos of 4 spinning steel bolts
			var target := _boss_home_pos + Vector2(sin(_atk_timer * 2.3) * 145.0, 4.0)
			_boss_pos = _boss_pos.lerp(target, minf(5.5 * delta, 1.0))
			_atk_sub_timer += delta
			var fired : int = int(_atk_data.get("fired", 0))
			if _atk_sub_timer >= 0.66 and fired < 2:
				_atk_sub_timer = 0.0
				_atk_data["fired"] = fired + 1
				var aim := (_player.global_position - _boss_pos).angle()
				var spreads := [-0.34, -0.11, 0.11, 0.34] if fired == 0 else [-0.46, -0.16, 0.16, 0.46]
				for off in spreads:
					var v := Vector2(cos(aim + off), sin(aim + off)) * 320.0
					_spawn_hazard(_boss_pos + Vector2(0.0, 22.0), v, "res://assets/particles/portal_orangeParticle.png", 24.0, 13.0, Color(0.96, 0.42, 0.22), 0.0, 3.0, 11.0)
				_play_sfx("jump")
			if fired >= 2 and _atk_timer >= 2.02:
				_finish_attack(0.85)

		1:  # SIEGE CANNON: 3 synchronized crimson artillery lock-on beams
			_boss_pos = _boss_pos.lerp(_boss_home_pos + Vector2(0.0, -18.0), minf(5.0 * delta, 1.0))
			if _atk_phase == 0:
				_atk_phase = 1
				var x0 := clampf(_player.global_position.x, 96.0, _vw - 96.0)
				_spawn_telegraph(x0, 46.0, 0.80, Color(0.95, 0.28, 0.24), "cannon")
				_spawn_telegraph(clampf(x0 - 160.0, 74.0, _vw - 74.0), 44.0, 0.80, Color(0.95, 0.28, 0.24), "cannon")
				_spawn_telegraph(clampf(x0 + 160.0, 74.0, _vw - 74.0), 44.0, 0.80, Color(0.95, 0.28, 0.24), "cannon")
				_play_sfx("jump")
			if _atk_timer >= 1.88:
				_finish_attack(0.85)

		2:  # IRON CHARGE: Lock-on armored slam + twin steel shockwave sparks
			if _atk_phase == 0:
				var lock_x := clampf(_player.global_position.x, 96.0, _vw - 96.0)
				_atk_data["lock_x"] = lock_x
				_atk_phase = 1
			elif _atk_phase == 1:
				_boss_pos = _boss_pos.lerp(Vector2(float(_atk_data["lock_x"]), _arena_y - 215.0), minf(7.5 * delta, 1.0))
				if _atk_timer >= 0.62:
					_atk_phase = 2
					_atk_timer = 0.0
					_boss_contact_danger = true
					_play_sfx("jump")
			elif _atk_phase == 2:
				_boss_pos.y += 640.0 * delta
				if _boss_pos.y >= _arena_y + 112.0:
					_boss_contact_danger = false
					_gm.apply_camera_shake(10.5, 0.32)
					_spawn_burst(_boss_pos, "res://assets/particles/laser_burst.png", 14, Color(0.45, 0.78, 1.0))
					for sdir in [-1.0, 1.0]:
						_spawn_hazard(_boss_pos, Vector2(sdir * 275.0, -125.0), "res://assets/particles/lighting_yellow.png", 24.0, 13.0, Color(0.55, 0.85, 1.0), 480.0, 2.8, 10.0)
						_spawn_hazard(_boss_pos, Vector2(sdir * 160.0, -190.0), "res://assets/particles/portal_yellowParticle.png", 22.0, 12.0, Color(1.0, 0.55, 0.24), 500.0, 2.8, 9.0)
					_atk_phase = 3
					_atk_timer = 0.0
			elif _atk_phase == 3:
				_boss_pos = _boss_pos.lerp(_boss_home_pos, minf(5.2 * delta, 1.0))
				if _atk_timer >= 0.65:
					_finish_attack(0.90)

		3:  # SHOCKWAVE PULSE: Overcharged 7-bolt mechanical arc wave
			_boss_pos = _boss_pos.lerp(_boss_home_pos + Vector2(0.0, 12.0), minf(5.0 * delta, 1.0))
			if _atk_phase == 0 and _atk_timer >= 0.50:
				_atk_phase = 1
				_spawn_burst(_boss_pos, "res://assets/particles/laser_burst.png", 10, Color(0.50, 0.82, 1.0))
				for k in 7:
					var a := lerpf(0.22, PI - 0.22, float(k) / 6.0)
					_spawn_hazard(_boss_pos, Vector2(cos(a), sin(a)) * 275.0, "res://assets/particles/portal_yellowParticle.png", 23.0, 12.0, Color(0.52, 0.84, 1.0), 0.0, 3.1, 8.0)
				_play_sfx("jump")
			if _atk_timer >= 1.80:
				_finish_attack(0.85)


# ───────────────────────────────────────────────────────────────────
#  HAZARDS, TELEGRAPHS & BOSS COLLISIONS
# ───────────────────────────────────────────────────────────────────
func _spawn_hazard(pos: Vector2, vel: Vector2, tex_path: String, size_px: float, hit_r: float, col: Color, grav: float = 0.0, life: float = 3.2, rot_spd: float = 4.0) -> void:
	# Contrast safety: if the boss arena has a bluish/icy/sky backdrop and the projectile
	# tint is bluish (b > r + 0.15), shift it to vivid crimson-red so hazards are NEVER camouflaged!
	var final_col := col
	var arena_bluish := (_boss_id == BossId.STORM_OVERLORD or _boss_id == BossId.FROST_LEVIATHAN or _boss_id == BossId.CITADEL_AUTOMATON)
	if arena_bluish and final_col.b > final_col.r + 0.15:
		final_col = Color(1.0, 0.22, 0.16, final_col.a)
	var spr : Sprite2D = null
	if _visual and not (_gm and _gm._is_seeking):
		spr = Sprite2D.new()
		spr.texture = _tex(tex_path)
		if spr.texture and spr.texture.get_width() > 0:
			var sc := size_px / float(spr.texture.get_width())
			spr.scale = Vector2(sc, sc)
		spr.modulate = final_col
		spr.global_position = pos
		spr.z_index = 60
		_fx_root.add_child(spr)
	_hazards.append({
		"node": spr,
		"pos": pos,
		"vel": vel,
		"hit_r": hit_r,
		"grav": grav,
		"life": life,
		"rot_spd": rot_spd,
	})


func _tick_hazards(delta: float) -> void:
	for i in range(_hazards.size() - 1, -1, -1):
		var h : Dictionary = _hazards[i]
		h["life"] = float(h["life"]) - delta
		var vel : Vector2 = h["vel"]
		vel.y += float(h["grav"]) * delta
		h["vel"] = vel
		var pos : Vector2 = (h["pos"] as Vector2) + vel * delta
		h["pos"] = pos

		var n : Sprite2D = h["node"]
		if is_instance_valid(n):
			n.global_position = pos
			n.rotation += float(h["rot_spd"]) * delta

		var remove := float(h["life"]) <= 0.0 or pos.y > _arena_y + 440.0 or pos.x < -80.0 or pos.x > _vw + 80.0
		if not remove and _player.global_position.distance_to(pos) < float(h["hit_r"]) + 16.0:
			_hurt_player()
			if state != State.COMBAT: return
			remove = true

		if remove:
			if is_instance_valid(n): n.queue_free()
			_hazards.remove_at(i)


func _spawn_telegraph(x: float, width: float, warn_dur: float, col: Color, kind: String) -> void:
	var rect : ColorRect = null
	if _visual and not (_gm and _gm._is_seeking):
		rect = ColorRect.new()
		rect.size = Vector2(width, _vh + 120.0)
		rect.position = Vector2(x - width * 0.5, _arena_y - _vh * 0.5 - 60.0)
		rect.color = Color(col.r, col.g, col.b, 0.22)
		rect.z_index = 48
		_fx_root.add_child(rect)
	_telegraphs.append({
		"node": rect,
		"x": x,
		"w": width,
		"warn_dur": warn_dur,
		"strike_dur": 0.42,
		"t": 0.0,
		"col": col,
		"kind": kind,
		"struck": false,
	})


func _tick_telegraphs(delta: float) -> void:
	for i in range(_telegraphs.size() - 1, -1, -1):
		var tg : Dictionary = _telegraphs[i]
		tg["t"] = float(tg["t"]) + delta
		var t : float = float(tg["t"])
		var warn_dur : float = float(tg["warn_dur"])
		var strike_dur : float = float(tg["strike_dur"])
		var col : Color = tg["col"]
		var rect : ColorRect = tg["node"]

		if t < warn_dur:
			if is_instance_valid(rect):
				var blink := 0.16 + 0.16 * absf(sin(t * 18.0))
				rect.color = Color(col.r, col.g, col.b, blink)
		elif t < warn_dur + strike_dur:
			if not bool(tg["struck"]):
				tg["struck"] = true
				_play_sfx("damage")
				_gm.apply_camera_shake(7.0, 0.22)
				_spawn_burst(Vector2(float(tg["x"]), _arena_y + 290.0), "res://assets/particles/lighting_yellow.png", 10, col)
			if is_instance_valid(rect):
				rect.color = Color(1.0, 1.0, 1.0, 0.85).lerp(Color(col.r, col.g, col.b, 0.72), 0.35)
			if absf(_player.global_position.x - float(tg["x"])) < float(tg["w"]) * 0.44:
				_hurt_player()
				if state != State.COMBAT: return
		else:
			if is_instance_valid(rect): rect.queue_free()
			_telegraphs.remove_at(i)


func _check_player_vs_boss() -> void:
	if not _boss_visible or state != State.COMBAT: return
	var d := _player.global_position.distance_to(_boss_pos)
	if d > 76.0: return

	# Head-stomp bonus (2 dmg!) when falling onto Boss while unshielded
	if _player.velocity.y > 0.0 and _player.global_position.y < _boss_pos.y + 8.0:
		_player.velocity.y = _player.JUMP_SPEED * 1.18
		if _boss_shield_active:
			_boss_shield_hit_flash = 0.30
			_play_sfx("damage")
			_set_atk_callout("SHIELDED! DEFEAT MINIONS FIRST!", Color(0.12, 0.52, 0.78))
		elif _boss_invuln <= 0.0:
			_damage_boss(2, _boss_pos + Vector2(0.0, -34.0))
	elif _boss_contact_danger and d < 66.0:
		_hurt_player()
	elif d < 34.0 and _player.velocity.y >= -140.0:
		_hurt_player()


func _hurt_player() -> void:
	if not is_instance_valid(_player): return
	if _player.god_mode or _player.is_powered_up or _player._star_active or _player._invincible > 0.0: return
	var had_shield := bool(_player.has_shield)
	if not had_shield and _player.lives <= 1:
		_play_sfx("damage")
		_gm.apply_camera_shake(11.0, 0.42)
		_spawn_burst(_player.global_position, "res://assets/particles/portal_orangeParticle.png", 18, Color(1.0, 0.42, 0.22))
		_spawn_burst(_player.global_position, "res://assets/particles/portal_yellowParticle.png", 10, Color(1.0, 0.92, 0.72))
		_begin_defeat_cutscene()
		return
	_player.hit_enemy()
	_play_sfx("damage")
	_gm.apply_camera_shake(6.0, 0.22)
	if had_shield:
		_spawn_burst(_player.global_position, "res://assets/particles/portal_yellowParticle.png", 10, Color(0.35, 0.90, 1.0))
	else:
		_spawn_burst(_player.global_position, "res://assets/particles/portal_orangeParticle.png", 10, Color(1.0, 0.35, 0.30))
	_gm._powerup_hud_dirty = true
	_gm._update_powerup_hud()


func _begin_defeat_cutscene() -> void:
	if state == State.DEFEAT_DIALOGUE or state == State.DEFEAT_ASCENT or state == State.FADE_RETURN:
		return
	_wind_force_x = 0.0
	_low_grav_timer = 0.0
	_boss_shield_active = false
	_boss_contact_danger = false
	_clear_combat_hazards()
	if is_instance_valid(_player):
		_defeat_hit_pos = _player.global_position
		var away_x := _player.global_position.x - _boss_pos.x
		var knock_dir := -1.0 if away_x < -4.0 else (1.0 if away_x > 4.0 else (-1.0 if _player.global_position.x > _vw * 0.5 else 1.0))
		_defeat_knock_vel = Vector2(knock_dir * 225.0, -240.0)
		_defeat_drift_start = _defeat_hit_pos
		_player.GRAVITY = -1.0
		_player.lives = 0
		_player.emit_signal("lives_changed", 0)
		_player._hurt_flash = 0.72
		_player._invincible = 99.0
		_player.velocity = Vector2.ZERO
		if is_instance_valid(_player._anim_sprite):
			_player._anim_sprite.play("hurt")
	if is_instance_valid(_tether_overlay):
		_tether_overlay.active = false
		_tether_overlay.visible = false
	if is_instance_valid(_banner_panel):
		_banner_panel.visible = false
	if is_instance_valid(_dlg_panel):
		_dlg_panel.visible = false
		_dlg_panel.modulate.a = 0.0
	if is_instance_valid(_fade_rect) and not (_gm and _gm._is_seeking):
		_fade_rect.visible = true
		_fade_rect.color = Color(0.75, 0.08, 0.08, 0.24)

	var cfg : Dictionary = BOSS_CONFIGS[_boss_id]
	var boss_name : String = str(cfg["name"])
	_dlg_lines.clear()
	_dlg_lines.append({
		"speaker": boss_name,
		"text": "Hold! You have heart, little jumper. Keep your wings—I will spare you for now. Return stronger!"
	})
	_dlg_lines.append({
		"speaker": "BUNNY",
		"text": "Whoa... you're really letting me go?! Wings up—time to get back to the climb and come back tougher!"
	})
	_dlg_idx = 0
	_dlg_line_timer = 0.0
	_dlg_chars_shown = 0.0
	_defeat_dlg_started = false
	_play_sfx("boss_roar")

	state = State.DEFEAT_DIALOGUE
	_state_timer = 0.0


func _tick_defeat_dialogue(delta: float) -> void:
	if is_instance_valid(_player) and _player._hurt_flash > 0.0:
		_player._hurt_flash = maxf(0.0, _player._hurt_flash - delta)

	var boss_bob := Vector2(sin(_state_timer * 1.8) * 10.0, cos(_state_timer * 2.4) * 7.0)
	_boss_pos = _boss_pos.lerp(_boss_home_pos + boss_bob, minf(3.2 * delta, 1.0))
	if is_instance_valid(_boss_root):
		_boss_root.global_position = _boss_pos
	_animate_boss_visuals(delta)

	# Phase 1: Brief hitstop right at impact spot (player stays put in hurt pose)
	if _state_timer < DEFEAT_HITSTOP_DUR:
		if is_instance_valid(_player):
			var jit := sin(_state_timer * 95.0) * 3.0
			_player.global_position = _defeat_hit_pos + Vector2(jit, -jit * 0.4)
			_player.velocity = Vector2.ZERO
			if is_instance_valid(_player._anim_sprite):
				_player._anim_sprite.modulate = Color(1.0, 0.35, 0.35, 1.0)
		return

	# Fade out boss fight HUD smoothly rather than vanishing in 1 frame
	var hud_a := clampf(1.0 - (_state_timer - DEFEAT_HITSTOP_DUR) / 0.42, 0.0, 1.0)
	if is_instance_valid(_boss_bar_panel) and not (_gm and _gm._is_seeking):
		_boss_bar_panel.modulate.a = hud_a
		if hud_a <= 0.01:
			_boss_bar_panel.visible = false
	if is_instance_valid(_boss_floating_hud) and not (_gm and _gm._is_seeking):
		_boss_floating_hud.modulate.a = hud_a
		if hud_a <= 0.01:
			_boss_floating_hud.visible = false

	# Soft red hit pulse on screen fading cleanly out
	if is_instance_valid(_fade_rect) and not (_gm and _gm._is_seeking):
		var pulse_a := clampf(0.24 * (1.0 - (_state_timer - DEFEAT_HITSTOP_DUR) / 0.62), 0.0, 0.24)
		_fade_rect.visible = (pulse_a > 0.005)
		_fade_rect.color = Color(0.75, 0.08, 0.08, pulse_a)

	# Phase 2: Weighty damped knockback & stagger before any movement toward center
	if _state_timer < DEFEAT_IMPACT_DUR:
		if is_instance_valid(_player):
			_defeat_knock_vel.x *= maxf(0.0, 1.0 - 2.6 * delta)
			_defeat_knock_vel.y += 520.0 * delta
			_player.global_position += _defeat_knock_vel * delta
			_player.global_position.x = clampf(_player.global_position.x, 48.0, _vw - 48.0)
			_player.global_position.y = clampf(_player.global_position.y, _arena_y - 105.0, _arena_y + 275.0)
			_player.velocity = _defeat_knock_vel
			if is_instance_valid(_player._anim_sprite):
				var tilt_dir := 1.0 if _defeat_knock_vel.x >= 0.0 else -1.0
				var imp_t := clampf((_state_timer - DEFEAT_HITSTOP_DUR) / 0.35, 0.0, 1.0)
				_player._anim_sprite.rotation = lerpf(0.0, tilt_dir * 0.42, imp_t)
				var red_fade := clampf((_state_timer - DEFEAT_HITSTOP_DUR) / 0.55, 0.0, 1.0)
				_player._anim_sprite.modulate = Color(1.0, 0.35 + 0.65 * red_fade, 0.35 + 0.65 * red_fade, 1.0)
		return

	# Phase 3: Mercy beat — restore 1 spare heart, sparkle burst, ease gently to hover spot, fade in dialogue
	if not _defeat_dlg_started:
		_defeat_dlg_started = true
		_defeat_drift_start = _player.global_position if is_instance_valid(_player) else Vector2(_vw * 0.5, _arena_y + 20.0)
		if is_instance_valid(_player):
			_player.lives = 1
			_player.emit_signal("lives_changed", 1)
			_player._hurt_flash = 0.0
			_player.velocity = Vector2.ZERO
			if is_instance_valid(_player._anim_sprite):
				_player._anim_sprite.play("stand")
				_player._anim_sprite.modulate = Color.WHITE
			_spawn_burst(_player.global_position, "res://assets/particles/portal_yellowParticle.png", 12, Color(0.68, 0.92, 1.0))
		if is_instance_valid(_boss_bar_panel):
			_boss_bar_panel.visible = false
			_boss_bar_panel.modulate.a = 1.0
		if is_instance_valid(_boss_floating_hud):
			_boss_floating_hud.visible = false
			_boss_floating_hud.modulate.a = 1.0
		if is_instance_valid(_fade_rect):
			_fade_rect.visible = false
		_dlg_line_timer = 0.0
		_dlg_chars_shown = 0.0
		_show_dialogue_line(0)
		if is_instance_valid(_dlg_panel) and not (_gm and _gm._is_seeking):
			_dlg_panel.visible = true
			_dlg_panel.modulate.a = 0.0

	var dlg_elapsed := _state_timer - DEFEAT_IMPACT_DUR
	var hover_target := Vector2(_vw * 0.5, _arena_y + 20.0 + sin(dlg_elapsed * 3.8) * 7.0)
	if is_instance_valid(_player):
		var dt := clampf(dlg_elapsed / DEFEAT_DRIFT_DUR, 0.0, 1.0)
		var smooth := dt * dt * (3.0 - 2.0 * dt)
		_player.global_position = _defeat_drift_start.lerp(hover_target, smooth)
		_player.velocity = Vector2.ZERO
		if is_instance_valid(_player._anim_sprite):
			_player._anim_sprite.rotation = lerpf(_player._anim_sprite.rotation, 0.0, minf(6.5 * delta, 1.0))

	if is_instance_valid(_dlg_panel) and not (_gm and _gm._is_seeking):
		_dlg_panel.modulate.a = clampf(dlg_elapsed / 0.35, 0.0, 1.0)

	_dlg_line_timer += delta
	if _dlg_idx < _dlg_lines.size():
		var full_text : String = str(_dlg_lines[_dlg_idx]["text"])
		var prev_chars : int = int(_dlg_chars_shown)
		_dlg_chars_shown = minf(float(full_text.length()), _dlg_chars_shown + delta * 52.0)
		var cur_chars : int = int(_dlg_chars_shown)
		if cur_chars > prev_chars and cur_chars % 2 == 0 and cur_chars < full_text.length():
			var ch := full_text.substr(cur_chars - 1, 1)
			if ch != " ":
				_play_sfx("typewriter")
		if is_instance_valid(_dlg_body_lbl) and not (_gm and _gm._is_seeking):
			_dlg_body_lbl.text = full_text.substr(0, cur_chars)
		if _dlg_line_timer >= DEFEAT_LINE_DUR:
			_dlg_idx += 1
			if _dlg_idx < _dlg_lines.size():
				_dlg_line_timer = 0.0
				_dlg_chars_shown = 0.0
				_show_dialogue_line(_dlg_idx)
			else:
				if is_instance_valid(_dlg_panel):
					_dlg_panel.visible = false
				_begin_defeat_ascent()


func _begin_defeat_ascent() -> void:
	for s in _arena_springs:
		if is_instance_valid(s["node"]): s["node"].queue_free()
	_arena_springs.clear()
	for ap in _arena_platforms:
		if is_instance_valid(ap):
			_gm._platforms.erase(ap)
			_discard_node_immediate(ap)
	_arena_platforms.clear()
	_plat_motions.clear()

	if is_instance_valid(_player._anim_sprite):
		_player._anim_sprite.rotation = 0.0
		_player._anim_sprite.modulate = Color.WHITE
	if is_instance_valid(_boss_bar_panel):
		_boss_bar_panel.visible = false
		_boss_bar_panel.modulate.a = 1.0
	if is_instance_valid(_boss_floating_hud):
		_boss_floating_hud.visible = false
		_boss_floating_hud.modulate.a = 1.0
	if is_instance_valid(_fade_rect):
		_fade_rect.visible = false

	_player.activate_powerup("wings")
	_player.powerup_timer = 99.0
	_player.velocity = Vector2(0.0, -400.0)
	_play_sfx("jump")
	_spawn_burst(_player.global_position, "res://assets/particles/portal_yellowParticle.png", 12, Color(0.65, 0.90, 1.0))
	_spawn_ascent_clouds(_player.global_position.y)

	if is_instance_valid(_banner_panel) and not (_gm and _gm._is_seeking):
		var cfg : Dictionary = BOSS_CONFIGS[_boss_id]
		_banner_lbl.text = "SPARED BY %s" % str(cfg["name"])
		_banner_sub_lbl.add_theme_color_override("font_color", Color(0.24, 0.48, 0.72))
		_banner_sub_lbl.text = "WINGING BACK TO THE CLIMB..."
		_banner_panel.visible = true
		_banner_panel.modulate.a = 1.0
		on_viewport_resized()

	state = State.DEFEAT_ASCENT
	_state_timer = 0.0


func _tick_defeat_ascent(delta: float, rdir: int) -> void:
	_player.velocity.x = float(rdir) * _player.MOVE_SPEED
	_player.velocity.y = -410.0
	_player.global_position += _player.velocity * delta
	if _player.global_position.x > _vw + 16.0: _player.global_position.x = -16.0
	elif _player.global_position.x < -16.0: _player.global_position.x = _vw + 16.0
	if is_instance_valid(_player._anim_sprite) and rdir != 0:
		_player._anim_sprite.flip_h = (rdir < 0)

	_player.powerup_timer = 99.0
	var flap := sin(_state_timer * 20.0) * 0.24
	if is_instance_valid(_player._overlay_wing_l): _player._overlay_wing_l.rotation = -flap
	if is_instance_valid(_player._overlay_wing_r): _player._overlay_wing_r.rotation =  flap

	_gm._sim_cam_y = roundf(lerpf(_gm._sim_cam_y, _player.global_position.y - 100.0, minf(8.0 * delta, 1.0)))
	if is_instance_valid(_camera):
		_camera.position = Vector2(_vw * 0.5, _gm._sim_cam_y)

	for c in _ascent_clouds:
		var n : Sprite2D = c["node"]
		if is_instance_valid(n):
			n.global_position.y += float(c["speed"]) * delta
			if n.global_position.y > _gm._sim_cam_y + _vh * 0.65:
				n.global_position.y = _gm._sim_cam_y - _vh * 0.65
				n.global_position.x = _fx_rng.randf_range(35.0, _vw - 35.0)

	if _state_timer >= DEFEAT_ASCENT_DUR:
		state = State.FADE_RETURN
		_state_timer = 0.0
		_atk_data = {"defeat_mercy": true}
		if is_instance_valid(_fade_rect) and not (_gm and _gm._is_seeking):
			_fade_rect.visible = true
			_fade_rect.color = Color(0.0, 0.0, 0.0, 0.0)


# ───────────────────────────────────────────────────────────────────
#  VICTORY FLOW:
#   1. VICTORY_LOOT: Boss explodes -> 20 NIM Coins + 3 Safe Bonus Items
#      physically drop onto arena platforms (NEVER a Boss Portal!)
#   2. VICTORY_ASCENT: Wings granted again -> Sky Ascent through clouds
#   3. FADE_RETURN: Smooth black fade -> Normal World with +500 Score
# ───────────────────────────────────────────────────────────────────
func _trigger_boss_victory() -> void:
	state = State.VICTORY_LOOT
	_state_timer = 0.0
	_loot_coins_got = 0
	_loot_finish_timer = -1.0
	_loot_toast_txt = ""
	_loot_toast_timer = 0.0
	_wind_force_x = 0.0
	_low_grav_timer = 0.0
	_boss_shield_active = false
	_player.GRAVITY = -1.0
	_clear_combat_hazards()

	if is_instance_valid(_boss_bar_panel):
		_boss_bar_panel.visible = false

	_gm.apply_camera_shake(13.0, 0.70)
	_play_sfx("boss_victory")
	_spawn_burst(_boss_pos, "res://assets/particles/portal_yellowParticle.png", 26, Color(1.0, 0.90, 0.32))
	_spawn_burst(_boss_pos, "res://assets/particles/laser_burst.png", 18, Color(1.0, 0.72, 0.24))

	# Spawn admin-configured Boss NIM Drop + 3 Random Safe Bonus Items + 1 Bonus Treasure Chest!
	_sync_boss_kill_reward_from_main()
	_spawn_victory_loot_fountain()

	if is_instance_valid(_banner_panel) and not (_gm and _gm._is_seeking):
		var cfg : Dictionary = BOSS_CONFIGS[_boss_id]
		_banner_lbl.text = "%s DEFEATED!" % str(cfg["name"])
		_banner_sub_lbl.add_theme_color_override("font_color", Color(0.160, 0.560, 0.220))
		_banner_sub_lbl.text = _format_loot_banner_sub(int(ceilf(LOOT_MAX_DUR)))
		_banner_panel.visible = true
		_banner_panel.modulate.a = 0.0
		on_viewport_resized()


func set_boss_kill_reward_nim(val: float) -> void:
	_boss_kill_reward_nim = maxf(0.0, val)


func _sync_boss_kill_reward_from_main() -> void:
	if is_instance_valid(_main):
		var v = _main.get("_boss_kill_reward_nim")
		if v != null:
			_boss_kill_reward_nim = maxf(0.0, float(v))


func _boss_reward_currency_label() -> String:
	if is_instance_valid(_main) and _main.has_method("_is_nimiq_mode"):
		return "NIM" if bool(_main.call("_is_nimiq_mode")) else "COINS"
	return "NIM"


func _format_boss_nim_amount(v: float) -> String:
	if absf(v - roundf(v)) < 0.001:
		return str(int(roundf(v)))
	return "%.2f" % v


func _format_loot_banner_sub(rem_s: int) -> String:
	var cur := _boss_reward_currency_label()
	if _loot_coin_target <= 0:
		return "COLLECT BONUS LOOT! • %ds" % rem_s
	return "COLLECT LOOT! +%s %s (%d/%d) • %ds" % [_format_boss_nim_amount(_boss_kill_reward_nim), cur, _loot_coins_got, _loot_coin_target, rem_s]


func _reward_display_name(kind: String) -> String:
	match kind:
		"jetpack":       return "JETPACK"
		"wings":         return "WINGS"
		"speed_boost":   return "SPEED BOOST"
		"jump_boost":    return "SUPER BOOTS"
		"magnet":        return "COIN MAGNET"
		"star":          return "STAR POWER"
		"carrot":        return "+1 HEART"
		"golden_carrot": return "GOLDEN CARROT"
		"bubble":        return "SHIELD+"
		"chest":         return "LOOT CHEST"
	return kind.to_upper()


func _format_pending_rewards_summary() -> String:
	if _pending_boss_rewards.is_empty():
		return "RETURN SHIELD READY!"
	var names : Array[String] = []
	for rk in _pending_boss_rewards:
		names.append(_reward_display_name(rk))
	return "RETURN: SHIELD + " + ", ".join(names)


func _spawn_victory_loot_fountain() -> void:
	_clear_loot_items()
	var plat_count := _arena_platforms.size()
	if plat_count == 0:
		return

	# 1. Roll the 3 distinct non-conflicting bonus perks + 1 Treasure Chest from
	#    simulation _rng FIRST so changing admin BossKillRewardNIM never shifts
	#    deterministic replay RNG state!
	var flight_pick : String = "jetpack" if (_rng.randi() % 2 == 0) else "wings"
	var boost_pool  : Array[String] = ["speed_boost", "jump_boost", "magnet", "star"]
	var boost_pick  : String = boost_pool[_rng.randi() % boost_pool.size()]
	var heal_pick   : String = "golden_carrot" if (_rng.randi() % 3 == 0) else "carrot"
	var chosen_perks : Array[String] = [flight_pick, boost_pick, heal_pick, "chest"]
	var plat_indices : Array[int] = []
	for pi in plat_count:
		plat_indices.append(pi)
	for si in range(plat_indices.size() - 1, 0, -1):
		var sj := _rng.randi() % (si + 1)
		var tmp := plat_indices[si]
		plat_indices[si] = plat_indices[sj]
		plat_indices[sj] = tmp
	for j in chosen_perks.size():
		var kind : String = chosen_perks[j]
		var pidx : int = plat_indices[j % plat_indices.size()]
		var plat := _arena_platforms[pidx]
		var ox := _rng.randf_range(-24.0, 24.0)
		var target_pos := plat.position + Vector2(ox, -_gm.PLATFORM_H * 0.5 - 22.0)
		var flight_t := _rng.randf_range(0.55, 0.90)
		var grav := 1120.0
		var vx := (target_pos.x - _boss_pos.x) / flight_t
		var vy := (target_pos.y - _boss_pos.y - 0.5 * grav * flight_t * flight_t) / flight_t
		_create_loot_entry(kind, _boss_pos, Vector2(vx, vy), grav, pidx, ox, flight_t)

	# 2. Spawn visual NIM coin shower matching admin-configured boss_kill_reward_nim
	#    (clamped 0..BOSS_LOOT_COIN_COUNT, rolled strictly on _fx_rng so simulation
	#    determinism is 100% preserved).
	if _boss_kill_reward_nim <= 0.0:
		_loot_coin_target = 0
	else:
		_loot_coin_target = clampi(maxi(1, int(roundf(_boss_kill_reward_nim))), 1, BOSS_LOOT_COIN_COUNT)
	for i in _loot_coin_target:
		var pidx := i % plat_count
		var plat := _arena_platforms[pidx]
		var ox := _fx_rng.randf_range(-34.0, 34.0)
		var target_pos := plat.position + Vector2(ox, -_gm.PLATFORM_H * 0.5 - 18.0)
		var flight_t := _fx_rng.randf_range(0.45, 0.85)
		var grav := 1180.0
		var vx := (target_pos.x - _boss_pos.x) / flight_t
		var vy := (target_pos.y - _boss_pos.y - 0.5 * grav * flight_t * flight_t) / flight_t
		_create_loot_entry("coin", _boss_pos, Vector2(vx, vy), grav, pidx, ox, flight_t)


func _create_loot_entry(kind: String, start_pos: Vector2, vel: Vector2, grav: float, plat_idx: int, ox: float, flight_t: float) -> void:
	var tex_path := "res://assets/items/nimiq_hexagon_item.png"
	var sz := 30.0
	var tint := Color.WHITE
	match kind:
		"jetpack":
			tex_path = "res://assets/items/reindeer_sleigh_item.svg" if NewYearTheme.enabled else "res://assets/items/jetpack_item.png"
			sz = 34.0
		"wings":
			tex_path = "res://assets/items/reindeer_wings_item.svg" if NewYearTheme.enabled else "res://assets/items/powerup_wings.png"
			sz = 34.0
		"speed_boost":
			tex_path = "res://assets/items/powerup_speed.png"
			sz = 34.0
		"jump_boost":
			tex_path = "res://assets/items/powerup_boots.png"
			sz = 34.0
		"magnet":
			tex_path = "res://assets/items/powerup_magnet.png"
			sz = 34.0
		"star":
			tex_path = "res://assets/items/powerup_star.png"
			sz = 34.0
		"bubble":
			tex_path = "res://assets/items/powerup_bubble.png"
			sz = 34.0
		"carrot":
			tex_path = "res://assets/items/carrot.png"
			sz = 32.0
		"golden_carrot":
			tex_path = "res://assets/items/carrot_gold.png"
			sz = 34.0
		"chest":
			tex_path = "res://assets/items/treasure_chest.png"
			sz = 50.0
	var spr : Sprite2D = null
	if _visual and not (_gm and _gm._is_seeking):
		spr = Sprite2D.new()
		spr.texture = _tex(tex_path)
		if spr.texture and spr.texture.get_width() > 0:
			var sc := sz / float(spr.texture.get_width())
			spr.scale = Vector2(sc, sc)
		spr.modulate = tint
		spr.global_position = start_pos
		spr.z_index = 61
		_fx_root.add_child(spr)
	_loot_items.append({
		"node": spr,
		"kind": kind,
		"start_pos": start_pos,
		"arc_h": clampf(95.0 + absf(vel.x) * 0.25, 85.0, 170.0),
		"pos": start_pos,
		"vel": vel,
		"grav": grav,
		"plat_idx": plat_idx,
		"ox": ox,
		"flight_t": maxf(0.25, flight_t),
		"t": 0.0,
		"landed": false,
		"detached": false,
		"rest_pos": start_pos,
		"collected": false,
	})


func refresh_holiday_loot() -> void:
	if not _visual:
		return
	var tex_jet := _tex("res://assets/items/reindeer_sleigh_item.svg" if NewYearTheme.enabled else "res://assets/items/jetpack_item.png")
	var tex_wng := _tex("res://assets/items/reindeer_wings_item.svg" if NewYearTheme.enabled else "res://assets/items/powerup_wings.png")
	for entry in _loot_items:
		if not (entry is Dictionary) or bool(entry.get("collected", false)):
			continue
		var kind := str(entry.get("kind", ""))
		if kind != "jetpack" and kind != "wings":
			continue
		var spr = entry.get("node")
		if not is_instance_valid(spr) or not (spr is Sprite2D):
			continue
		var tex : Texture2D = tex_jet if kind == "jetpack" else tex_wng
		if tex != null and tex.get_width() > 0:
			spr.texture = tex
			var sc := 34.0 / float(tex.get_width())
			spr.scale = Vector2(sc, sc)


func _tick_victory_loot(delta: float, rdir: int) -> void:
	_tick_moving_platforms(delta)

	_player.set("_replay_dir", rdir)
	_player.simulate_tick()
	_tick_arena_springs(delta)

	# Safety floor clamp during loot scramble
	if _player.global_position.y > _arena_y + 395.0:
		_player.global_position.y = _arena_y + 305.0
		_player.velocity.y = _player.JUMP_SPEED * 1.15

	if _loot_toast_timer > 0.0:
		_loot_toast_timer = maxf(0.0, _loot_toast_timer - delta)

	if is_instance_valid(_banner_panel) and not (_gm and _gm._is_seeking):
		_banner_panel.modulate.a = clampf(_state_timer / 0.25, 0.0, 1.0)
		var rem_s := maxi(0, int(ceilf(LOOT_MAX_DUR - _state_timer)))
		if _loot_toast_timer > 0.0 and _loot_toast_txt != "":
			if _loot_coin_target > 0:
				_banner_sub_lbl.text = "%s • %d/%d %s • %ds" % [_loot_toast_txt, _loot_coins_got, _loot_coin_target, _boss_reward_currency_label(), rem_s]
			else:
				_banner_sub_lbl.text = "%s • %ds" % [_loot_toast_txt, rem_s]
		else:
			_banner_sub_lbl.text = _format_loot_banner_sub(rem_s)

	# Boss dramatic dissolve in first 0.85s
	if _boss_visible and is_instance_valid(_boss_root) and not (_gm and _gm._is_seeking):
		_boss_root.rotation += delta * 7.5
		_boss_root.scale = _boss_root.scale.lerp(Vector2(0.04, 0.04), minf(4.2 * delta, 1.0))
		if int(_state_timer * 60.0) % 7 == 0 and _state_timer < 0.85:
			var offset := Vector2(_fx_rng.randf_range(-48.0, 48.0), _fx_rng.randf_range(-36.0, 36.0))
			_spawn_burst(_boss_pos + offset, "res://assets/particles/portal_yellowParticle.png", 6, Color(1.0, 0.88, 0.30))
	if _state_timer >= 0.85:
		_boss_visible = false
		if is_instance_valid(_boss_root):
			_boss_root.visible = false

	# Simulate dropped coins & bonus perks:
	# 1. During flight, smoothly track the live moving platform position so landing NEVER micro-teleports!
	# 2. Once magnet pulls a loot item, mark detached=true & remember rest_pos so if the player
	#    moves away it stays floating right where it was pulled instead of snapping back!
	for li in _loot_items:
		if bool(li["collected"]): continue
		li["t"] = float(li["t"]) + delta
		var lt : float = float(li["t"])
		var pidx : int = int(li["plat_idx"])
		var landed : bool = bool(li["landed"])
		var pos : Vector2 = li["pos"]

		if not landed:
			var ft : float = float(li["flight_t"])
			var u : float = clampf(lt / ft, 0.0, 1.0)
			var start_p : Vector2 = li["start_pos"]
			var dst_p : Vector2 = pos
			if pidx >= 0 and pidx < _arena_platforms.size() and is_instance_valid(_arena_platforms[pidx]):
				var plat_live := _arena_platforms[pidx]
				dst_p = plat_live.position + Vector2(float(li["ox"]), -_gm.PLATFORM_H * 0.5 - 18.0)
			else:
				dst_p = start_p + Vector2(0.0, 160.0)
			var arc_lift := sin(u * PI) * float(li["arc_h"])
			pos = start_p.lerp(dst_p, u) - Vector2(0.0, arc_lift)
			if u >= 1.0:
				li["landed"] = true
				pos = dst_p
				li["rest_pos"] = pos
			li["pos"] = pos
		else:
			var dist_to_p := _player.global_position.distance_to(pos)
			if dist_to_p < 135.0 and dist_to_p > 1.0:
				# Smooth close-range magnet pull — detaches from platform permanently!
				li["detached"] = true
				var pull := (_player.global_position - pos).normalized() * (360.0 * delta)
				pos += pull
				li["pos"] = pos
				li["rest_pos"] = pos
			elif bool(li.get("detached", false)):
				# Stay gently bobbing RIGHT where the player left it (never snap back to old platform!)
				var rp : Vector2 = li["rest_pos"]
				var bob_d := sin(lt * 5.0 + float(pidx)) * 3.5
				pos = Vector2(rp.x, rp.y + bob_d)
				li["pos"] = pos
			elif pidx >= 0 and pidx < _arena_platforms.size() and is_instance_valid(_arena_platforms[pidx]):
				var plat := _arena_platforms[pidx]
				var bob := sin(lt * 5.5 + float(pidx)) * 4.0
				pos = plat.position + Vector2(float(li["ox"]), -_gm.PLATFORM_H * 0.5 - 18.0 + bob)
				li["pos"] = pos
				li["rest_pos"] = pos

		var n : Sprite2D = li["node"]
		if is_instance_valid(n):
			n.global_position = pos
			if not landed:
				n.rotation = lerpf(0.0, TAU * 0.5, clampf(lt / float(li["flight_t"]), 0.0, 1.0))
			else:
				n.rotation = lerpf(n.rotation, 0.0, minf(12.0 * delta, 1.0))

		# Generous fair pickup check (58px) after brief spawn launch (0.22s)
		if lt >= 0.22 and _player.global_position.distance_to(pos) < 58.0:
			li["collected"] = true
			if is_instance_valid(n):
				n.visible = false
			_apply_loot_pickup(str(li["kind"]), pos)

	# Check whether all deterministic perk loot items have been collected.
	# Cosmetic "coin" items use _fx_rng and server-configurable count, so
	# excluding them prevents early-exit timing desyncs between client & server.
	var all_collected := true
	for li in _loot_items:
		if str(li.get("kind", "")) == "coin":
			continue
		if not bool(li["collected"]):
			all_collected = false
			break

	# Finish early once ALL coins + perks are collected (0.40s celebration pause)
	if all_collected:
		if _loot_finish_timer < 0.0 or _loot_finish_timer > 0.40:
			_loot_finish_timer = 0.40
	if _loot_finish_timer >= 0.0:
		_loot_finish_timer -= delta
		if _loot_finish_timer <= 0.0:
			_begin_victory_ascent()
			return

	if _state_timer >= LOOT_MAX_DUR:
		_begin_victory_ascent()


func _apply_loot_pickup(kind: String, pos: Vector2) -> void:
	if kind == "coin":
		_loot_coins_got += 1
		_gm.award_boss_coin()
		_play_sfx("coin")
		_spawn_burst(pos, "res://assets/particles/portal_yellowParticle.png", 5, Color(1.0, 0.90, 0.28))
		return

	if kind == "chest":
		_gm._quest_chests_found += 1
		_play_sfx("chest_pickup")
		_spawn_burst(pos, "res://assets/particles/portal_yellowParticle.png", 14, Color(1.0, 0.85, 0.25))
		_loot_toast_txt = "+1 BONUS LOOT CHEST!"
		_loot_toast_timer = 1.80
		return

	# Bonus perks picked up in the boss arena are BANKED in _pending_boss_rewards
	# and ONLY activated once the player returns to the normal world!
	_pending_boss_rewards.append(kind)
	_play_sfx("carrot" if kind == "carrot" else "powerup")
	var col := Color(0.50, 1.0, 0.65)
	match kind:
		"jetpack":       col = Color(1.0, 0.55, 0.16)
		"wings":         col = Color(0.42, 0.86, 1.0)
		"speed_boost":   col = Color(0.32, 0.96, 1.0)
		"jump_boost":    col = Color(0.50, 1.0, 0.45)
		"magnet":        col = Color(0.95, 0.32, 0.88)
		"star":          col = Color(1.0, 0.92, 0.28)
		"carrot":        col = Color(1.0, 0.62, 0.20)
		"golden_carrot": col = Color(1.0, 0.92, 0.30)
		"bubble":        col = Color(0.45, 0.90, 1.0)
	_spawn_burst(pos, "res://assets/particles/portal_yellowParticle.png", 10, col)
	_loot_toast_txt = "STORED %s" % _reward_display_name(kind)
	_loot_toast_timer = 1.60


func _begin_victory_ascent() -> void:
	# Vanish arena platforms & remaining loot — grant WINGS again for epic sky ascent return!
	_clear_loot_items()
	for s in _arena_springs:
		if is_instance_valid(s["node"]): s["node"].queue_free()
	_arena_springs.clear()
	for ap in _arena_platforms:
		if is_instance_valid(ap):
			_gm._platforms.erase(ap)
			_discard_node_immediate(ap)
	_arena_platforms.clear()
	_plat_motions.clear()

	_player.activate_powerup("wings")
	_player.powerup_timer = 99.0
	_player.velocity = Vector2(0.0, -430.0)
	_play_sfx("jump")
	_spawn_burst(_player.global_position, "res://assets/particles/portal_yellowParticle.png", 14, Color(1.0, 0.95, 0.55))
	_spawn_ascent_clouds(_player.global_position.y)

	if is_instance_valid(_banner_panel) and not (_gm and _gm._is_seeking):
		_banner_lbl.text = "VICTORY! +%d SCORE!" % BOSS_WIN_SCORE_BONUS
		_banner_sub_lbl.add_theme_color_override("font_color", Color(0.160, 0.560, 0.220))
		if _boss_kill_reward_nim > 0.0:
			_banner_sub_lbl.text = "+%s %s • %s" % [_format_boss_nim_amount(_boss_kill_reward_nim), _boss_reward_currency_label(), _format_pending_rewards_summary()]
		else:
			_banner_sub_lbl.text = _format_pending_rewards_summary()
		_banner_panel.visible = true
		_banner_panel.modulate.a = 1.0
		on_viewport_resized()

	state = State.VICTORY_ASCENT
	_state_timer = 0.0


func _tick_victory_ascent(delta: float, rdir: int) -> void:
	_player.velocity.x = float(rdir) * _player.MOVE_SPEED
	_player.velocity.y = -440.0
	_player.global_position += _player.velocity * delta
	if _player.global_position.x > _vw + 16.0: _player.global_position.x = -16.0
	elif _player.global_position.x < -16.0: _player.global_position.x = _vw + 16.0
	if is_instance_valid(_player._anim_sprite) and rdir != 0:
		_player._anim_sprite.flip_h = (rdir < 0)

	_player.powerup_timer = 99.0
	var flap := sin(_state_timer * 22.0) * 0.26
	if is_instance_valid(_player._overlay_wing_l): _player._overlay_wing_l.rotation = -flap
	if is_instance_valid(_player._overlay_wing_r): _player._overlay_wing_r.rotation =  flap

	_gm._sim_cam_y = roundf(lerpf(_gm._sim_cam_y, _player.global_position.y - 100.0, minf(8.0 * delta, 1.0)))
	if is_instance_valid(_camera):
		_camera.position = Vector2(_vw * 0.5, _gm._sim_cam_y)

	for c in _ascent_clouds:
		var n : Sprite2D = c["node"]
		if is_instance_valid(n):
			n.global_position.y += float(c["speed"]) * delta
			if n.global_position.y > _gm._sim_cam_y + _vh * 0.65:
				n.global_position.y = _gm._sim_cam_y - _vh * 0.65
				n.global_position.x = _fx_rng.randf_range(35.0, _vw - 35.0)

	if int(_state_timer * 60.0) % 4 == 0:
		_spawn_particle(
			_player.global_position + Vector2(_fx_rng.randf_range(-20.0, 20.0), 18.0),
			Vector2(_fx_rng.randf_range(-22.0, 22.0), 110.0),
			"res://assets/particles/portal_yellowParticle.png",
			16.0, Color(1.0, 0.94, 0.50, 0.68), 0.36
		)

	if _state_timer >= EXIT_ASCENT_DUR:
		state = State.FADE_RETURN
		_state_timer = 0.0
		_atk_data.clear()
		if is_instance_valid(_fade_rect) and not (_gm and _gm._is_seeking):
			_fade_rect.visible = true
			_fade_rect.color = Color(0.0, 0.0, 0.0, 0.0)


func _tick_fade_return(_delta: float) -> void:
	const HALF := 0.34
	if _state_timer < HALF:
		var t := clampf(_state_timer / HALF, 0.0, 1.0)
		if is_instance_valid(_fade_rect) and not (_gm and _gm._is_seeking):
			_fade_rect.visible = true
			_fade_rect.color = Color(0.0, 0.0, 0.0, t)
		_player.velocity = Vector2.ZERO
	elif not _atk_data.get("restored", false):
		_atk_data["restored"] = true
		if _atk_data.get("defeat_mercy", false):
			_restore_normal_world_after_defeat()
		else:
			_restore_normal_world_with_bonus()
	else:
		var t2 := clampf(1.0 - ((_state_timer - HALF) / HALF), 0.0, 1.0)
		if is_instance_valid(_fade_rect) and not (_gm and _gm._is_seeking):
			_fade_rect.color = Color(0.0, 0.0, 0.0, t2)
		if _state_timer >= HALF * 2.0:
			if is_instance_valid(_fade_rect):
				_fade_rect.visible = false
			if is_instance_valid(_banner_panel):
				_banner_panel.visible = false
			state = State.INACTIVE
			_atk_data.clear()


func _restore_normal_world_with_bonus() -> void:
	_clear_arena_nodes()
	if is_instance_valid(_banner_panel):
		_banner_panel.visible = false

	# Clear temporary exit wings cleanly before normal world + deferred rewards activate
	_player.is_powered_up       = false
	_player.powerup_type        = ""
	_player.powerup_timer       = 0.0
	_player._powerup_is_wings   = false
	_player._powerup_is_jetpack = false
	_player._ov_wings           = false
	_player._ov_jet             = false
	_player._ov_flame           = false
	_player._glow_state         = -1
	if is_instance_valid(_player._overlay_wing_l):
		_player._overlay_wing_l.rotation = 0.0
		_player._overlay_wing_l.visible = false
	if is_instance_valid(_player._overlay_wing_r):
		_player._overlay_wing_r.rotation = 0.0
		_player._overlay_wing_r.visible = false

	# Exact +500 Score Bonus + server-tracked boss defeat count (grants bonus Chest at match end!)
	_bosses_defeated += 1
	_gm._quest_bosses_defeated += 1
	_gm.boss_bonus_score += BOSS_WIN_SCORE_BONUS
	_gm.score = (_gm.highest_y / 10) + _gm.boss_bonus_score
	if not (_gm and _gm._is_seeking):
		if _gm._main_has_score and is_instance_valid(_main):
			_main.call("update_score_display", _gm.score)
	if _gm.score > _gm.best_score:
		_gm.best_score = _gm.score
		if not (_gm and _gm._is_seeking) and _gm._main_has_best and is_instance_valid(_main):
			_main.call("update_best_display", _gm.best_score)

	var new_biome : String = _gm._biome_name_for_score(_gm.score)
	_gm._active_biome = new_biome
	if not (_gm and _gm._is_seeking) and is_instance_valid(_main) and _main.has_method("transition_background"):
		_main.call("transition_background", new_biome)

	_next_portal_score = _gm.score + (40 if _url_fast_portal else BOSS_PORTAL_COOLDOWN_SCORE)
	_portal_plat_count = 0

	var base_y := _return_world_y
	_gm._sim_cam_y = base_y
	if is_instance_valid(_camera):
		_camera.position = Vector2(_vw * 0.5, base_y)

	var ground_y := base_y + 185.0
	_gm._spawn_platform(Vector2(_vw * 0.5, ground_y), false, true)
	_gm._spawn_platform(Vector2(_vw * 0.22, ground_y + 20.0), false, true)
	_gm._spawn_platform(Vector2(_vw * 0.78, ground_y + 20.0), false, true)

	_gm._highest_plat_y = ground_y
	for _i in 12:
		_gm._highest_plat_y -= _gm.BASE_GAP * 0.85
		var rx := _rng.randf_range(_vw * 0.14, _vw * 0.86)
		_gm._spawn_platform(Vector2(rx, _gm._highest_plat_y), false, true)

	_player.global_position = Vector2(_vw * 0.5, ground_y - _gm.PLATFORM_H * 0.5 - _vh * 0.025 - 6.0)
	_player.velocity = Vector2(0.0, _player.JUMP_SPEED)

	# 1. Restore any paused pre-boss boosts/flight first
	if _saved_speed_boost_t > 0.0:
		_player._speed_boost = true
		_player._speed_boost_timer = _saved_speed_boost_t
	if _saved_jump_boost_t > 0.0:
		_player._jump_boost = true
		_player._jump_boost_timer = _saved_jump_boost_t
	if _saved_flight_type != "" and _saved_flight_timer > 0.25:
		_player.activate_powerup(_saved_flight_type)
		_player.powerup_timer = _saved_flight_timer
	_saved_speed_boost_t = 0.0
	_saved_jump_boost_t  = 0.0
	_saved_flight_type   = ""
	_saved_flight_timer  = 0.0

	# 2. ALWAYS grant the guaranteed Fixed Return Shield in the real world!
	_player.apply_shield()
	_player._glow_state = -1
	_player._invincible = 1.6

	# 3. NOW activate all deferred Boss Loot perks collected inside the boss arena!
	for rk in _pending_boss_rewards:
		match rk:
			"jetpack", "wings":
				_player.activate_powerup(rk)
			"speed_boost", "jump_boost":
				_player.activate_powerup(rk)
			"magnet":
				_player.activate_magnet(9.0)
			"star":
				_player.activate_star(8.0)
			"carrot":
				_player.add_life(1)
				_player.activate_powerup_flash()
			"golden_carrot":
				_player.full_heal()
				_player.activate_powerup_flash()
			"bubble":
				_player.apply_shield()
				_player._glow_state = -1
				_player._invincible = maxf(_player._invincible, 2.6)
				_player.activate_powerup_flash()
		_gm.on_boss_reward_applied(rk)
	_pending_boss_rewards.clear()

	_gm._ci_prev_pos_valid = false
	_gm._powerup_hud_dirty = true
	_gm._update_powerup_hud()


func _restore_normal_world_after_defeat() -> void:
	_clear_arena_nodes()
	_pending_boss_rewards.clear()
	if is_instance_valid(_banner_panel):
		_banner_panel.visible = false

	_player.is_powered_up       = false
	_player.powerup_type        = ""
	_player.powerup_timer       = 0.0
	_player._powerup_is_wings   = false
	_player._powerup_is_jetpack = false
	_player._ov_wings           = false
	_player._ov_jet             = false
	_player._ov_flame           = false
	_player._glow_state         = -1
	if is_instance_valid(_player._anim_sprite):
		_player._anim_sprite.rotation = 0.0
		_player._anim_sprite.modulate = Color.WHITE
	if is_instance_valid(_player._overlay_wing_l):
		_player._overlay_wing_l.rotation = 0.0
		_player._overlay_wing_l.visible = false
	if is_instance_valid(_player._overlay_wing_r):
		_player._overlay_wing_r.rotation = 0.0
		_player._overlay_wing_r.visible = false

	# Zero boss bonus score, zero boss chest, zero defeat credit — return to saved climb height
	var ret_biome : String = _saved_biome if _saved_biome != "" else _gm._biome_name_for_score(_gm.score)
	_gm._active_biome = ret_biome
	if not (_gm and _gm._is_seeking) and is_instance_valid(_main) and _main.has_method("transition_background"):
		_main.call("transition_background", ret_biome)

	_next_portal_score = _gm.score + (40 if _url_fast_portal else BOSS_PORTAL_COOLDOWN_SCORE)
	_portal_plat_count = 0

	var base_y := _return_world_y
	_gm._sim_cam_y = base_y
	if is_instance_valid(_camera):
		_camera.position = Vector2(_vw * 0.5, base_y)

	var ground_y := base_y + 185.0
	_gm._spawn_platform(Vector2(_vw * 0.5, ground_y), false, true)
	_gm._spawn_platform(Vector2(_vw * 0.22, ground_y + 20.0), false, true)
	_gm._spawn_platform(Vector2(_vw * 0.78, ground_y + 20.0), false, true)

	_gm._highest_plat_y = ground_y
	for _i in 12:
		_gm._highest_plat_y -= _gm.BASE_GAP * 0.85
		var rx := _rng.randf_range(_vw * 0.14, _vw * 0.86)
		_gm._spawn_platform(Vector2(rx, _gm._highest_plat_y), false, true)

	_player.global_position = Vector2(_vw * 0.5, ground_y - _gm.PLATFORM_H * 0.5 - _vh * 0.025 - 6.0)
	_player.velocity = Vector2(0.0, _player.JUMP_SPEED)

	# Restore any pre-boss paused boosts/flight + restore healthy lives & grace shield
	if _saved_speed_boost_t > 0.0:
		_player._speed_boost = true
		_player._speed_boost_timer = _saved_speed_boost_t
	if _saved_jump_boost_t > 0.0:
		_player._jump_boost = true
		_player._jump_boost_timer = _saved_jump_boost_t
	if _saved_flight_type != "" and _saved_flight_timer > 0.25:
		_player.activate_powerup(_saved_flight_type)
		_player.powerup_timer = _saved_flight_timer
	_saved_speed_boost_t = 0.0
	_saved_jump_boost_t  = 0.0
	_saved_flight_type   = ""
	_saved_flight_timer  = 0.0

	_player.lives = _player.MAX_LIVES
	_player.emit_signal("lives_changed", _player.lives)
	_player.apply_shield()
	_player._glow_state = -1
	_player._invincible = 2.4

	_gm._ci_prev_pos_valid = false
	_gm._powerup_hud_dirty = true
	_gm._update_powerup_hud()


# ───────────────────────────────────────────────────────────────────
#  SEEK VISUAL SYNC (Called by GameManager.seek_to_tick())
# ───────────────────────────────────────────────────────────────────
func sync_visuals_after_seek() -> void:
	if not _visual:
		return

	_hide_all_ui()

	if _portal_active and state == State.INACTIVE:
		if not is_instance_valid(_portal_node):
			_create_portal_visual()
		if is_instance_valid(_portal_node):
			var bob_y := sin(_portal_time * 3.8) * 5.0
			_portal_node.global_position = _portal_pos + Vector2(0.0, bob_y)
		if is_instance_valid(_portal_visual):
			_portal_visual.anim_t = _portal_time
			_portal_visual.queue_redraw()
		return

	if state == State.INACTIVE:
		return

	var cfg : Dictionary = BOSS_CONFIGS[_boss_id]
	if is_instance_valid(_main) and _main.has_method("transition_background"):
		_main.call("transition_background", str(cfg["biome"]))

	if is_instance_valid(_boss_root):
		_boss_root.visible = _boss_visible
		_boss_root.global_position = _boss_pos
	for ap in _arena_platforms:
		if is_instance_valid(ap):
			ap.scale = Vector2.ONE

	match state:
		State.FADE_IN_PORTAL:
			if is_instance_valid(_fade_rect):
				_fade_rect.visible = true
				_fade_rect.color = Color(0.0, 0.0, 0.0, clampf(_state_timer / 0.34, 0.0, 1.0))
		State.WING_ASCENT:
			if is_instance_valid(_fade_rect):
				var fa := clampf(1.0 - (_state_timer / 0.38), 0.0, 1.0)
				_fade_rect.visible = (fa > 0.001)
				_fade_rect.color = Color(0.0, 0.0, 0.0, fa)
			if is_instance_valid(_banner_panel):
				_banner_lbl.text = str(cfg["name"])
				_banner_sub_lbl.text = "%s • ASCENDING TO ARENA..." % str(cfg["title"]).to_upper()
				_banner_sub_lbl.add_theme_color_override("font_color", cfg["accent"])
				_banner_panel.visible = true
				var fade_in := clampf((_state_timer - 0.18) / 0.35, 0.0, 1.0)
				var fade_out := clampf((ASCENT_DUR - _state_timer) / 0.35, 0.0, 1.0)
				_banner_panel.modulate.a = minf(fade_in, fade_out)
		State.DIALOGUE:
			_show_dialogue_line(_dlg_idx)
			if is_instance_valid(_dlg_panel):
				_dlg_panel.modulate.a = clampf(_state_timer / 0.28, 0.0, 1.0)
			if is_instance_valid(_dlg_body_lbl) and _dlg_idx < _dlg_lines.size():
				_dlg_body_lbl.text = str(_dlg_lines[_dlg_idx]["text"]).substr(0, int(_dlg_chars_shown))
		State.WINGS_SHATTER, State.COMBAT:
			_show_boss_hud()
			if _current_atk_txt != "" and is_instance_valid(_boss_atk_lbl):
				_boss_atk_lbl.text = _current_atk_txt
		State.VICTORY_LOOT:
			if is_instance_valid(_banner_panel):
				var rem_s := maxi(0, int(ceilf(LOOT_MAX_DUR - _state_timer)))
				_banner_lbl.text = "%s DEFEATED!" % str(cfg["name"])
				_banner_sub_lbl.add_theme_color_override("font_color", Color(0.160, 0.560, 0.220))
				_banner_sub_lbl.text = _format_loot_banner_sub(rem_s)
				_banner_panel.visible = true
				_banner_panel.modulate.a = 1.0
		State.VICTORY_ASCENT:
			if is_instance_valid(_banner_panel):
				_banner_lbl.text = "VICTORY! +%d SCORE!" % BOSS_WIN_SCORE_BONUS
				_banner_sub_lbl.add_theme_color_override("font_color", Color(0.160, 0.560, 0.220))
				if _boss_kill_reward_nim > 0.0:
					_banner_sub_lbl.text = "+%s %s • %s" % [_format_boss_nim_amount(_boss_kill_reward_nim), _boss_reward_currency_label(), _format_pending_rewards_summary()]
				else:
					_banner_sub_lbl.text = _format_pending_rewards_summary()
				_banner_panel.visible = true
				_banner_panel.modulate.a = 1.0
		State.FADE_RETURN:
			if is_instance_valid(_fade_rect):
				const HALF := 0.34
				var alpha := clampf(_state_timer / HALF, 0.0, 1.0) if _state_timer < HALF else clampf(1.0 - ((_state_timer - HALF) / HALF), 0.0, 1.0)
				_fade_rect.visible = (alpha > 0.001)
				_fade_rect.color = Color(0.0, 0.0, 0.0, alpha)
		State.DEFEAT_DIALOGUE:
			if _defeat_dlg_started:
				_show_dialogue_line(_dlg_idx)
				if is_instance_valid(_dlg_panel):
					_dlg_panel.visible = true
					_dlg_panel.modulate.a = clampf((_state_timer - DEFEAT_IMPACT_DUR) / 0.35, 0.0, 1.0)
				if is_instance_valid(_dlg_body_lbl) and _dlg_idx < _dlg_lines.size():
					_dlg_body_lbl.text = str(_dlg_lines[_dlg_idx]["text"]).substr(0, int(_dlg_chars_shown))
			elif is_instance_valid(_dlg_panel):
				_dlg_panel.visible = false
		State.DEFEAT_ASCENT:
			if is_instance_valid(_banner_panel):
				_banner_lbl.text = "SPARED BY %s" % str(cfg["name"])
				_banner_sub_lbl.add_theme_color_override("font_color", Color(0.24, 0.48, 0.72))
				_banner_sub_lbl.text = "WINGING BACK TO THE CLIMB..."
				_banner_panel.visible = true
				_banner_panel.modulate.a = 1.0

	on_viewport_resized()


# ───────────────────────────────────────────────────────────────────
#  PARTICLES (PURELY COSMETIC -> _fx_rng) & CLEANUP HELPERS
# ───────────────────────────────────────────────────────────────────
func _spawn_particle(pos: Vector2, vel: Vector2, tex_path: String, size_px: float, col: Color, life: float, rot_spd: float = 0.0) -> void:
	if not _visual or (_gm and _gm._is_seeking): return
	var spr := Sprite2D.new()
	spr.texture = _tex(tex_path)
	if spr.texture and spr.texture.get_width() > 0:
		var sc := size_px / float(spr.texture.get_width())
		spr.scale = Vector2(sc, sc)
	spr.modulate = col
	spr.global_position = pos
	spr.z_index = 68
	_fx_root.add_child(spr)
	_particles.append({
		"node": spr, "pos": pos, "vel": vel,
		"t": 0.0, "life": life, "base_a": col.a, "rot_spd": rot_spd,
	})


func _spawn_burst(pos: Vector2, tex_path: String, count: int, col: Color) -> void:
	if not _visual or (_gm and _gm._is_seeking): return
	for _i in count:
		var a := _fx_rng.randf_range(0.0, TAU)
		var spd := _fx_rng.randf_range(80.0, 260.0)
		_spawn_particle(pos, Vector2(cos(a), sin(a)) * spd, tex_path, _fx_rng.randf_range(16.0, 32.0), col, _fx_rng.randf_range(0.28, 0.55), _fx_rng.randf_range(-5.0, 5.0))


func _tick_particles(delta: float) -> void:
	for i in range(_particles.size() - 1, -1, -1):
		var p : Dictionary = _particles[i]
		p["t"] = float(p["t"]) + delta
		var n : Sprite2D = p["node"]
		if float(p["t"]) >= float(p["life"]) or not is_instance_valid(n):
			if is_instance_valid(n): n.queue_free()
			_particles.remove_at(i)
			continue
		var pos : Vector2 = p["pos"]
		pos += (p["vel"] as Vector2) * delta
		p["pos"] = pos
		n.global_position = pos
		n.rotation += float(p["rot_spd"]) * delta
		var frac := 1.0 - (float(p["t"]) / float(p["life"]))
		n.modulate.a = float(p["base_a"]) * frac


func _clear_normal_world_nodes() -> void:
	for plat in _gm._platforms:
		_discard_node_immediate(plat)
	_gm._platforms.clear()
	for e in _gm._enemies:
		_discard_node_immediate(e)
	_gm._enemies.clear()
	for entry in _gm._interactables:
		var a = entry.get("area")
		_discard_node_immediate(a)
	_gm._interactables.clear()
	_gm._pending_spring_resets.clear()


func _clear_combat_hazards() -> void:
	for sh in _player_shots:
		if is_instance_valid(sh["node"]): sh["node"].queue_free()
	_player_shots.clear()
	for h in _hazards:
		if is_instance_valid(h["node"]): h["node"].queue_free()
	_hazards.clear()
	for tg in _telegraphs:
		if is_instance_valid(tg["node"]): tg["node"].queue_free()
	_telegraphs.clear()
	for m in _minions:
		if is_instance_valid(m["node"]): m["node"].queue_free()
	_minions.clear()


func _clear_loot_items() -> void:
	for li in _loot_items:
		if is_instance_valid(li["node"]): li["node"].queue_free()
	_loot_items.clear()


func _clear_arena_nodes() -> void:
	_clear_combat_hazards()
	_clear_loot_items()
	for c in _ascent_clouds:
		if is_instance_valid(c["node"]): c["node"].queue_free()
	_ascent_clouds.clear()
	for s in _arena_springs:
		if is_instance_valid(s["node"]): s["node"].queue_free()
	_arena_springs.clear()
	for p in _particles:
		if is_instance_valid(p["node"]): p["node"].queue_free()
	_particles.clear()
	for ap in _arena_platforms:
		if is_instance_valid(ap):
			_gm._platforms.erase(ap)
			_discard_node_immediate(ap)
	_arena_platforms.clear()
	_plat_motions.clear()
	if is_instance_valid(_tether_overlay):
		_tether_overlay.active = false
		_tether_overlay.visible = false
	if is_instance_valid(_boss_root):
		_boss_root.queue_free()
	_boss_root = null
	_boss_sprite = null
	_boss_aura = null
	_boss_shield_vis = null
	_boss_floating_hud = null


func _cleanup_on_player_death() -> void:
	_wind_force_x = 0.0
	_low_grav_timer = 0.0
	_pending_boss_rewards.clear()
	_saved_speed_boost_t = 0.0
	_saved_jump_boost_t  = 0.0
	_saved_flight_type   = ""
	_saved_flight_timer  = 0.0
	if is_instance_valid(_player):
		_player.GRAVITY = -1.0
	_clear_arena_nodes()
	_hide_all_ui()
	state = State.INACTIVE
	sync_test_bridge()


# ───────────────────────────────────────────────────────────────────
#  100% NATIVE NIMJUMP UI (UITheme NINE-PATCH + RESPONSIVE SCALING)
# ───────────────────────────────────────────────────────────────────
func _build_ui() -> void:
	_ui_layer = CanvasLayer.new()
	_ui_layer.layer = 35
	add_child(_ui_layer)

	_hud_root = Control.new()
	_hud_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_hud_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ui_layer.add_child(_hud_root)

	# 1. Boss Health Bar — native NimJump solid panel_lg_normal.png + slider_track_1/2.png
	_boss_bar_panel = PanelContainer.new()
	_boss_bar_panel.anchor_left = 0.5; _boss_bar_panel.anchor_right = 0.5
	_boss_bar_panel.anchor_top  = 0.0; _boss_bar_panel.anchor_bottom = 0.0
	_boss_bar_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	UITheme.apply_panel(_boss_bar_panel)
	_hud_root.add_child(_boss_bar_panel)

	_boss_bar_mc = MarginContainer.new()
	_boss_bar_mc.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_boss_bar_panel.add_child(_boss_bar_mc)

	_boss_bar_vb = VBoxContainer.new()
	_boss_bar_vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_boss_bar_mc.add_child(_boss_bar_vb)

	var top_row := HBoxContainer.new()
	top_row.add_theme_constant_override("separation", 6)
	top_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_boss_bar_vb.add_child(top_row)

	_boss_bar_icon = UITheme.lucide_icon("zap", 18, Color(0.82, 0.36, 0.08))
	_boss_bar_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_row.add_child(_boss_bar_icon)

	_boss_name_lbl = Label.new()
	_boss_name_lbl.text = "BOSS"
	_boss_name_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	UITheme.apply_label(_boss_name_lbl, Color(0.220, 0.130, 0.060), 15)
	top_row.add_child(_boss_name_lbl)

	_boss_hp_text = Label.new()
	_boss_hp_text.text = "%d/%d" % [BOSS_MAX_HP, BOSS_MAX_HP]
	UITheme.apply_label(_boss_hp_text, Color(0.760, 0.220, 0.140), 14)
	top_row.add_child(_boss_hp_text)

	_boss_hp_wrap = Control.new()
	_boss_hp_wrap.custom_minimum_size = Vector2(0, 14)
	_boss_hp_wrap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_boss_bar_vb.add_child(_boss_hp_wrap)

	_boss_hp_track = NinePatchRect.new()
	_boss_hp_track.texture = _tex(UITheme.UI + "slider_track_1.png")
	_boss_hp_track.patch_margin_left = 4; _boss_hp_track.patch_margin_right = 4
	_boss_hp_track.patch_margin_top  = 4; _boss_hp_track.patch_margin_bottom = 4
	_boss_hp_track.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_boss_hp_track.modulate = Color(0.78, 0.68, 0.56, 0.95)
	_boss_hp_track.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_boss_hp_wrap.add_child(_boss_hp_track)

	_boss_hp_fill = NinePatchRect.new()
	_boss_hp_fill.texture = _tex(UITheme.UI + "slider_track_2.png")
	_boss_hp_fill.patch_margin_left = 4; _boss_hp_fill.patch_margin_right = 4
	_boss_hp_fill.patch_margin_top  = 4; _boss_hp_fill.patch_margin_bottom = 4
	_boss_hp_fill.anchor_left = 0.0; _boss_hp_fill.anchor_top = 0.0
	_boss_hp_fill.anchor_bottom = 1.0; _boss_hp_fill.anchor_right = 1.0
	_boss_hp_fill.offset_left = 0.0; _boss_hp_fill.offset_top = 0.0
	_boss_hp_fill.offset_right = 0.0; _boss_hp_fill.offset_bottom = 0.0
	_boss_hp_fill.modulate = Color(0.95, 0.28, 0.20, 1.0)
	_boss_hp_fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_boss_hp_wrap.add_child(_boss_hp_fill)

	_boss_atk_lbl = Label.new()
	_boss_atk_lbl.text = ""
	_boss_atk_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	UITheme.apply_label(_boss_atk_lbl, Color(0.480, 0.300, 0.140), 12)
	_boss_bar_vb.add_child(_boss_atk_lbl)

	# 2. Animated Boss Dialogue Card — native NimJump panel_lg_normal.png (raised cleanly ABOVE hearts!)
	_dlg_panel = PanelContainer.new()
	_dlg_panel.anchor_left = 0.5; _dlg_panel.anchor_right = 0.5
	_dlg_panel.anchor_top  = 1.0; _dlg_panel.anchor_bottom = 1.0
	_dlg_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	UITheme.apply_panel(_dlg_panel)
	_hud_root.add_child(_dlg_panel)

	_dlg_mc = MarginContainer.new()
	_dlg_mc.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_dlg_panel.add_child(_dlg_mc)

	_dlg_hb = HBoxContainer.new()
	_dlg_hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_dlg_mc.add_child(_dlg_hb)

	_dlg_portrait_box = PanelContainer.new()
	_dlg_portrait_box.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_dlg_portrait_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	UITheme.apply_panel_dark(_dlg_portrait_box)
	_dlg_hb.add_child(_dlg_portrait_box)

	_dlg_portrait_mc = MarginContainer.new()
	_dlg_portrait_mc.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_dlg_portrait_box.add_child(_dlg_portrait_mc)

	_dlg_portrait = TextureRect.new()
	_dlg_portrait.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_dlg_portrait.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_dlg_portrait.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_dlg_portrait_mc.add_child(_dlg_portrait)

	_dlg_vb = VBoxContainer.new()
	_dlg_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_dlg_vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_dlg_hb.add_child(_dlg_vb)

	var dlg_hdr := HBoxContainer.new()
	dlg_hdr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_dlg_vb.add_child(dlg_hdr)

	_dlg_speaker_lbl = Label.new()
	_dlg_speaker_lbl.text = "BOSS"
	_dlg_speaker_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	UITheme.apply_label(_dlg_speaker_lbl, Color(0.780, 0.340, 0.100), 16)
	dlg_hdr.add_child(_dlg_speaker_lbl)

	_dlg_step_lbl = Label.new()
	_dlg_step_lbl.text = "1/2"
	UITheme.apply_label(_dlg_step_lbl, Color(0.550, 0.400, 0.250), 12)
	dlg_hdr.add_child(_dlg_step_lbl)

	_dlg_body_lbl = Label.new()
	_dlg_body_lbl.text = ""
	_dlg_body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_dlg_body_lbl.size_flags_vertical = Control.SIZE_EXPAND_FILL
	UITheme.apply_label(_dlg_body_lbl, Color(0.220, 0.130, 0.060), 14)
	_dlg_vb.add_child(_dlg_body_lbl)

	# 3. Victory / Loot Banner — native NimJump panel_lg_normal.png + lucide trophy
	_banner_panel = PanelContainer.new()
	_banner_panel.anchor_left = 0.5; _banner_panel.anchor_right = 0.5
	_banner_panel.anchor_top  = 0.0; _banner_panel.anchor_bottom = 0.0
	_banner_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	UITheme.apply_panel(_banner_panel)
	_hud_root.add_child(_banner_panel)

	_banner_mc = MarginContainer.new()
	_banner_mc.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_banner_panel.add_child(_banner_mc)

	_banner_vb = VBoxContainer.new()
	_banner_vb.alignment = BoxContainer.ALIGNMENT_CENTER
	_banner_vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_banner_mc.add_child(_banner_vb)

	var bn_hdr := HBoxContainer.new()
	bn_hdr.alignment = BoxContainer.ALIGNMENT_CENTER
	bn_hdr.add_theme_constant_override("separation", 8)
	bn_hdr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_banner_vb.add_child(bn_hdr)

	_banner_icon = UITheme.lucide_icon("trophy", 22, Color(0.84, 0.54, 0.08))
	_banner_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bn_hdr.add_child(_banner_icon)

	_banner_lbl = Label.new()
	_banner_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	UITheme.apply_label(_banner_lbl, Color(0.220, 0.130, 0.060), 18)
	bn_hdr.add_child(_banner_lbl)

	_banner_sub_lbl = Label.new()
	_banner_sub_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	UITheme.apply_label(_banner_sub_lbl, Color(0.160, 0.560, 0.220), 15)
	_banner_vb.add_child(_banner_sub_lbl)

	# 4. Screen Fade Rect
	_fade_rect = ColorRect.new()
	_fade_rect.color = Color(0.0, 0.0, 0.0, 0.0)
	_fade_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_fade_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ui_layer.add_child(_fade_rect)

	if get_viewport() and not get_viewport().size_changed.is_connected(on_viewport_resized):
		get_viewport().size_changed.connect(on_viewport_resized)

	on_viewport_resized()
	_hide_all_ui()


func on_viewport_resized() -> void:
	if not _visual or not is_instance_valid(_hud_root):
		return
	var vp_node := get_viewport()
	if not is_instance_valid(vp_node):
		return
	var vp := vp_node.get_visible_rect().size
	if vp.x <= 1.0 or vp.y <= 1.0:
		return
	var ref := minf(minf(vp.x, vp.y), GameConstants.VW)

	# 1. Responsive Boss HP Bar (top-center, safely below native Score HUD)
	if is_instance_valid(_boss_bar_panel):
		var bw := clampf(vp.x * 0.78, ref * 0.62, minf(vp.x - 20.0, ref * 0.84))
		var top_y := maxf(vp.y * 0.090, ref * 0.140)
		var bh := clampf(ref * 0.180, 72.0, 102.0)
		_boss_bar_panel.offset_left   = -bw * 0.5
		_boss_bar_panel.offset_right  =  bw * 0.5
		_boss_bar_panel.offset_top    =  top_y
		_boss_bar_panel.offset_bottom =  top_y + bh

		var mx := int(roundf(ref * 0.034))
		var my := int(roundf(ref * 0.024))
		_boss_bar_mc.add_theme_constant_override("margin_left",   mx)
		_boss_bar_mc.add_theme_constant_override("margin_right",  mx)
		_boss_bar_mc.add_theme_constant_override("margin_top",    my)
		_boss_bar_mc.add_theme_constant_override("margin_bottom", my)
		_boss_bar_vb.add_theme_constant_override("separation", maxi(3, int(roundf(ref * 0.010))))
		_boss_hp_wrap.custom_minimum_size = Vector2(0, maxi(12, int(roundf(ref * 0.032))))

		var ic := maxi(14, int(roundf(ref * 0.040)))
		_boss_bar_icon.custom_minimum_size = Vector2(ic, ic)
		_boss_bar_icon.size = Vector2(ic, ic)
		_boss_name_lbl.add_theme_font_size_override("font_size", maxi(13, int(roundf(ref * 0.034))))
		_boss_hp_text.add_theme_font_size_override("font_size",  maxi(12, int(roundf(ref * 0.032))))
		_boss_atk_lbl.add_theme_font_size_override("font_size",  maxi(10, int(roundf(ref * 0.025))))

	# 2. Responsive Boss Dialogue Card — RAISED CLEANLY ABOVE BOTTOM-LEFT HEARTS!
	if is_instance_valid(_dlg_panel):
		var dw := clampf(vp.x * 0.88, ref * 0.72, minf(vp.x - 20.0, ref * 0.90))
		var dh := clampf(ref * 0.265, 104.0, 148.0)
		var bot_pad := maxf(vp.y * 0.175, ref * 0.235)
		_dlg_panel.offset_left   = -dw * 0.5
		_dlg_panel.offset_right  =  dw * 0.5
		_dlg_panel.offset_bottom = -bot_pad
		_dlg_panel.offset_top    = -bot_pad - dh

		var dmx := int(roundf(ref * 0.034))
		var dmy := int(roundf(ref * 0.026))
		_dlg_mc.add_theme_constant_override("margin_left",   dmx)
		_dlg_mc.add_theme_constant_override("margin_right",  dmx)
		_dlg_mc.add_theme_constant_override("margin_top",    dmy)
		_dlg_mc.add_theme_constant_override("margin_bottom", dmy)
		_dlg_hb.add_theme_constant_override("separation", maxi(10, int(roundf(ref * 0.028))))
		_dlg_vb.add_theme_constant_override("separation", maxi(4, int(roundf(ref * 0.012))))

		var pm := maxi(5, int(roundf(ref * 0.014)))
		_dlg_portrait_mc.add_theme_constant_override("margin_left",   pm)
		_dlg_portrait_mc.add_theme_constant_override("margin_right",  pm)
		_dlg_portrait_mc.add_theme_constant_override("margin_top",    pm)
		_dlg_portrait_mc.add_theme_constant_override("margin_bottom", pm)
		var ps := maxi(54, int(roundf(ref * 0.145)))
		_dlg_portrait.custom_minimum_size = Vector2(ps, ps)

		_dlg_speaker_lbl.add_theme_font_size_override("font_size", maxi(14, int(roundf(ref * 0.036))))
		_dlg_step_lbl.add_theme_font_size_override("font_size",    maxi(11, int(roundf(ref * 0.026))))
		_dlg_body_lbl.add_theme_font_size_override("font_size",    maxi(13, int(roundf(ref * 0.030))))

	# 3. Responsive Victory / Loot Banner (top-center during Loot so platforms stay 100% clear!)
	if is_instance_valid(_banner_panel):
		var vw_b := clampf(vp.x * 0.84, ref * 0.68, minf(vp.x - 24.0, ref * 0.86))
		var vh_b := clampf(ref * 0.205, 84.0, 124.0)
		var b_top := maxf(vp.y * 0.092, ref * 0.145)
		_banner_panel.offset_left   = -vw_b * 0.5
		_banner_panel.offset_right  =  vw_b * 0.5
		_banner_panel.offset_top    =  b_top
		_banner_panel.offset_bottom =  b_top + vh_b

		var bmx := int(roundf(ref * 0.034))
		var bmy := int(roundf(ref * 0.026))
		_banner_mc.add_theme_constant_override("margin_left",   bmx)
		_banner_mc.add_theme_constant_override("margin_right",  bmx)
		_banner_mc.add_theme_constant_override("margin_top",    bmy)
		_banner_mc.add_theme_constant_override("margin_bottom", bmy)
		_banner_vb.add_theme_constant_override("separation", maxi(4, int(roundf(ref * 0.012))))

		var ti := maxi(18, int(roundf(ref * 0.048)))
		_banner_icon.custom_minimum_size = Vector2(ti, ti)
		_banner_icon.size = Vector2(ti, ti)
		_banner_lbl.add_theme_font_size_override("font_size",     maxi(15, int(roundf(ref * 0.040))))
		_banner_sub_lbl.add_theme_font_size_override("font_size", maxi(13, int(roundf(ref * 0.033))))


func _hide_all_ui() -> void:
	if is_instance_valid(_boss_bar_panel): _boss_bar_panel.visible = false
	if is_instance_valid(_dlg_panel):      _dlg_panel.visible = false
	if is_instance_valid(_banner_panel):   _banner_panel.visible = false
	if is_instance_valid(_fade_rect):      _fade_rect.visible = false


func _show_dialogue_line(idx: int) -> void:
	if not is_instance_valid(_dlg_panel) or idx >= _dlg_lines.size(): return
	if _gm and _gm._is_seeking: return
	var cfg : Dictionary = BOSS_CONFIGS[_boss_id]
	var line : Dictionary = _dlg_lines[idx]
	var spk : String = str(line["speaker"])
	_dlg_speaker_lbl.text = spk
	_dlg_step_lbl.text = "%d/%d" % [idx + 1, _dlg_lines.size()]
	_dlg_body_lbl.text = ""
	if spk == "BUNNY":
		_dlg_speaker_lbl.add_theme_color_override("font_color", Color(0.14, 0.52, 0.22))
		var bunny_tex : Texture2D = null
		if is_instance_valid(_player) and is_instance_valid(_player._anim_sprite) and _player._anim_sprite.sprite_frames != null:
			if _player._anim_sprite.sprite_frames.has_animation("stand"):
				bunny_tex = _player._anim_sprite.sprite_frames.get_frame_texture("stand", 0)
		_dlg_portrait.texture = bunny_tex if bunny_tex != null else _tex(str(cfg["sprite"]))
	else:
		var acc : Color = cfg["accent"]
		_dlg_speaker_lbl.add_theme_color_override("font_color", acc.darkened(0.12))
		_dlg_portrait.texture = _tex(str(cfg["sprite"]))
	_dlg_panel.visible = true
	if idx == 0:
		_dlg_panel.modulate.a = 0.0


func _show_boss_hud() -> void:
	if is_instance_valid(_boss_bar_panel):
		_boss_bar_panel.visible = false
	_update_boss_hp_ui()


func _update_boss_hp_ui() -> void:
	if is_instance_valid(_boss_bar_panel):
		_boss_bar_panel.visible = false
	if is_instance_valid(_boss_floating_hud):
		_boss_floating_hud.hp = _boss_hp
		_boss_floating_hud.max_hp = _boss_max_hp
		_boss_floating_hud.shield_on = _boss_shield_active
		_boss_floating_hud.minion_count = _minions.size()
		_boss_floating_hud.rage_mode = (_boss_hp <= 10)
		_boss_floating_hud.queue_redraw()
