extends CharacterBody2D

var _vw : float = GameConstants.VW
var _vh : float = GameConstants.VH

# ── Hitbox sabitleri — TÜM çarpışma kontrolleri buradan okur ──
const HITBOX_W_RATIO : float = 0.024   # p_half_w = _vw * bu
const HITBOX_H_RATIO : float = 0.025   # p_half_h = _vh * bu
var _gravity_override     : float = -1.0
var _jump_override        : float = -1.0
var _spring_override      : float = -1.0
var _move_override        : float = -1.0
var _jetpack_override     : float = -1.0

var GRAVITY      : float:
	get: return _gravity_override     if _gravity_override     != -1.0 else _vh * 2.25
	set(v): _gravity_override     = v
var JUMP_SPEED   : float:
	get: return _jump_override        if _jump_override        != -1.0 else -_vh * 1.1875
	set(v): _jump_override        = v
var SPRING_SPEED : float:
	get: return _spring_override      if _spring_override      != -1.0 else -_vh * 1.9
	set(v): _spring_override      = v
var MOVE_SPEED   : float:
	get: return _move_override        if _move_override        != -1.0 else _vw * 0.475
	set(v): _move_override        = v
var JETPACK_LIFT : float:
	get: return _jetpack_override     if _jetpack_override     != -1.0 else -_vh * 0.525
	set(v): _jetpack_override     = v

var CHAR_STATS : Array[Dictionary] = []

var is_dead        := false
var _manual_tick   := false
var _game_manager  : Node  = null  # GM reference — for manual platform collision
# NOT cached on purpose: PLATFORM_W/PLATFORM_H are read directly from
# _game_manager every tick in the landing-check block below. This used to be
# cached here (PL-01) to skip two float reads a tick — a negligible saving —
# but caching state that outlives a single tick, on a Player node that
# persists across repeated replay views in the same page session, is exactly
# the class of bug this whole file has been fighting (see the _prev_velocity_y
# and _was_on_floor fixes elsewhere). Every cache here is one more place a
# reset can be forgotten. Reading directly costs nothing measurable and can
# never go stale.
var _visual_tick   : int  = 0    # increments each physics frame for visual fx (sin waves etc)
# _visual_time — real elapsed seconds (delta-accumulated), NOT a tick count.
# The jetpack/wings "running out" glow pulse used to drive its sine wave off
# _visual_tick directly (sin(_visual_tick * 0.015)) — a per-TICK counter, not
# per-SECOND. Any hitch in the visual physics_process rate (mobile browser
# tab throttling, a GC pause, a slow frame — this runs inside a webview,
# frame pacing is never perfectly steady there) changes how many ticks land
# in a given real-world second, so the sine wave's actual speed wobbled with
# frame rate instead of staying constant — that unevenness is what read as
# "flickering / not quite smooth" on jetpack and wings alike (both go
# through this same glow-pulse code, unlike the jetpack-only flame blink).
# Driving it off real elapsed time instead makes the pulse rate constant
# regardless of any frame-rate hiccups.
var _visual_time  : float = 0.0
var _initialized   := false
var has_shield     := false
var is_powered_up  := false
var powerup_timer  := 0.0
var powerup_type   := ""
var lives          := 3
const MAX_LIVES    := 3

signal died
signal collected_item(type: String)
signal lives_changed(new_lives: int)
signal jumped

var _anim_sprite   : AnimatedSprite2D
var _hurt_flash    := 0.0
var _invincible    := 0.0
var _idle_tween    : Tween

var _overlay_jetpack  : Sprite2D
var _overlay_wing_l   : Sprite2D
var _overlay_wing_r   : Sprite2D
var _overlay_bubble   : Sprite2D
var _overlay_flame    : Sprite2D
var _overlay_flame_r  : Sprite2D
var _overlay_boots_l  : Sprite2D
var _overlay_boots_r  : Sprite2D
var _overlay_boot_flame_l : Sprite2D
var _overlay_boot_flame_r : Sprite2D
var _overlay_magnet   : Node2D
var _overlay_speed    : Node2D
var _overlay_star_ring: Node2D
var _overlay_star_sprs: Array[Sprite2D] = []
var _overlay_sleigh     : Sprite2D = null
var _overlay_reindeer_l : Sprite2D = null
var _overlay_reindeer_r : Sprite2D = null
var _overlay_reins_l    : Line2D   = null
var _overlay_reins_r    : Line2D   = null
var _overlay_sleigh_sparkles : Array[Sprite2D] = []
var _flame_timer      := 0.0
var _flame_visible    := true
# Cached overlay state — only write visible/flip when changed
var _ov_jet    := false
var _ov_wings  := false
var _ov_sleigh := false
var _ov_shield := false
var _ov_flame  := true
var _ov_boots  := false
var _ov_magnet := false
var _ov_speed  := false
var _ov_star   := false
# GL-01: cached glow state — 0=off, 1=jetpack, 2=wings/shield
var _glow_state  : int = 0
# OV-01: cached powerup type flags — avoids powerup_type == "jetpack"/"wings" string compare every frame
var _powerup_is_jetpack := false
var _powerup_is_wings   := false
# OV-02: cached modulate to detect if Color.WHITE write can be skipped
var _ov_modulate_white  := true
# CD-01: true when camera offset is non-zero, so drift-back lerp is skipped when at rest
var _cam_offset_active  := false
# CM-01: cached area collision mask bit — only call set_collision_mask_value when it actually changes
var _area_col_enabled   := true

# ── Debuff state ─────────────────────────────────────────────
var _mirror_active    := false
var _mirror_timer     := 0.0
var _drunk_active     := false
var _drunk_t          := 0.0
var _drunk_timer      := 0.0
var _eq_active        := false
var _eq_timer         := 0.0
var _eq_offset        := Vector2.ZERO
var _eq_debuff_timer  := 0.0
const DEBUFF_DURATION := 5.0
# Sprite visual dimensions — calculated in _ready based on _vh
var _sc  := 0.28       
var _sh  := 75.88      
var _sw  := 42.0       
var _sy  := -19.0      
var _st  := -57.0      
var _sb  := 19.0       

# ── Speed / Jump boost ──────────────────────────────────────
# BUG FIX: speed_boost and jump_boost used to share a single _boost_timer.
# Picking up either type reset that ONE shared timer, so if you picked up
# speed_boost, then jump_boost a moment later, the timer got reset for
# BOTH — meaning whichever one you grabbed LAST decided when they both wore
# off together, instead of each running its own independent countdown from
# when it was actually picked up. Split into two separate timers so each
# powerup type's remaining time is its own.
var _speed_boost       := false
var _jump_boost        := false
var _speed_boost_timer := 0.0
var _speed_boost_tmax  := 6.0
var _jump_boost_timer  := 0.0
var _jump_boost_tmax   := 8.0
var _magnet_active     := false
var _magnet_timer      := 0.0
var _magnet_tmax       := 8.0
var _star_active       := false
var _star_timer        := 0.0
var _star_tmax         := 7.0
const BOOST_DURATION   := 6.0

# ── DEBUG: God Mode ──────────────────────────────────────────
var god_mode          := false
var _jetpack_debug    := false
var _wings_debug      := false
var _god_key_held     := false
var _j_key_held       := false
var _k_key_held       := false
var _h_key_held       := false
var _show_hitbox      := false
var _hitbox_overlay_node : Node = null

const _TEX_PWR_BOOTS  := preload("res://assets/cosmetics/shoes/shoes_rocket.png")
const _TEX_BOOT_FLAME := preload("res://assets/particles/flame.png")
const _TEX_PWR_MAGNET := preload("res://assets/items/powerup_magnet.png")
const _TEX_PWR_SPEED  := preload("res://assets/items/powerup_speed.png")
const _TEX_PWR_STAR   := preload("res://assets/items/powerup_star.png")
const _TEX_SANTA_SLEIGH    := preload("res://assets/items/santa_sleigh.svg")
const _TEX_REINDEER_FLYER  := preload("res://assets/items/reindeer_flyer.svg")
const _TEX_SLEIGH_SPARKLE  := preload("res://assets/particles/portal_yellowParticle.png")
const _BOOT_BASE_SCALE := Vector2.ONE

class _HitboxOverlay extends Node2D:
	var _player : Node
	func _init(p: Node) -> void:
		_player = p
	func _ready() -> void:
		set_process(false)
	func _process(_d: float) -> void:
		if not is_instance_valid(_player) or not _player._show_hitbox:
			set_process(false)
			return
		queue_redraw()
	func _draw() -> void:
		if not is_instance_valid(_player): return
		if not _player.get("_show_hitbox"): return
		# AABB — GameManager'ın kullandığı gerçek çarpışma kutusu
		var gm : Node = _player.get("_game_manager")
		if not is_instance_valid(gm): return
		var hw : float = float(gm.get("VW")) * HITBOX_W_RATIO
		var hh : float = float(gm.get("VH")) * HITBOX_H_RATIO
		var c  := Color(0.0, 1.0, 0.2, 1.0)
		# Fizik (platform) hitbox — mavi
		draw_rect(Rect2(-hw, -hh, hw * 2.0, hh * 2.0), Color(0.2, 0.6, 1.0, 1.0), false, 2.0)
		# Düşman AABB — yeşil (aynı boyut)
		draw_rect(Rect2(-hw, -hh, hw * 2.0, hh * 2.0), c, false, 1.0)

class _MagnetAuraOverlay extends Node2D:
	var active_time : float = 0.0
	func _draw() -> void:
		if not visible: return
		var t := active_time
		for ring_i in 2:
			var r : float = 25.0 + float(ring_i) * 8.0 + sin(t * 5.0 + float(ring_i)) * 2.0
			var a0 : float = t * (2.8 if ring_i == 0 else -2.2) + float(ring_i) * PI
			var col : Color = Color(0.28, 0.92, 1.0, 0.72) if ring_i == 0 else Color(1.0, 0.32, 0.72, 0.65)
			draw_arc(Vector2.ZERO, r, a0, a0 + 1.25, 16, col, 2.4, true)
			draw_arc(Vector2.ZERO, r, a0 + PI, a0 + PI + 1.25, 16, col, 2.4, true)

class _SpeedStreakOverlay extends Node2D:
	var active_time : float = 0.0
	var dir_sign    : float = 1.0
	func _draw() -> void:
		if not visible: return
		var t := active_time
		for i in 3:
			var phase := fmod(t * 6.0 + float(i) * 0.33, 1.0)
			var bx : float = -dir_sign * (15.0 + phase * 18.0)
			var by : float = -12.0 + float(i) * 11.0
			var a  : float = (1.0 - phase) * 0.85
			var col := Color(0.35, 0.92, 1.0, a) if (i % 2 == 0) else Color(1.0, 0.88, 0.32, a)
			var pts := PackedVector2Array([
				Vector2(bx, by - 4.0),
				Vector2(bx + dir_sign * 7.0, by),
				Vector2(bx, by + 4.0),
			])
			draw_polyline(pts, col, 2.4, true)

var _drunk_ghost_timer := 0.0
const DRUNK_GHOST_INTERVAL := 0.08   
const DRUNK_GHOST_TICKS := 7   # ticks between ghost echoes

var _replay_dir    : int = 0

# ── Movement ramp (smooth accel/decel instead of snapping to full speed) ──
# Deterministic, replay-safe by construction: driven ONLY by _replay_dir,
# which is already recorded/replayed tick-for-tick identically (see
# GameManager.gd's RLE record/playback) — no raw sensor data, no new
# per-tick state needed in the replay log itself, and the server's headless
# replay runs this exact same GDScript, so it reproduces the ramp exactly.
#
# GYRO-ONLY: set once per match (never mid-tick) via set_gyro_control_active()
# below, from a NEW per-session metadata field ("gyro_active") that now
# travels alongside seed/char/replay_log through the whole submit → stored
# Session → server replay-verification worker pipeline (mirrors exactly how
# `char` already does — see GameManager.gd's _submit_session and the
# backend's workerJob/Session structs). Tap stays instantly snappy, gyro
# ramps up smoothly — and because this flag is fixed for the whole match
# (not read live from a settings toggle that could change between record
# time and replay time), a recording and its later replay/server-verify
# always agree on which behavior to use, even if the player's live control
# setting has since changed.
var _gyro_control_active_run := false   # set once via set_gyro_control_active(), not written per-tick
## TUNING (reduced per player feedback — "smoothingi abartmışsın", felt too
## floaty/laggy vs. the old instant-snap feel): was 10 (~0.167s to reach full
## speed from a standing start, ~0.333s for a full reversal). Cut to 4
## (~0.067s from standstill, ~0.133s reversal) — GYRO-ONLY still (see
## simulate_tick()'s `if _gyro_control_active_run:` branch; tap/keyboard
## remains completely instant/unsmoothed, unaffected by this constant either
## way), just a much shorter, snappier acceleration window instead of the
## harsh instant-partial-speed-snap the smoothing was originally added to fix.
const MOVE_RAMP_TICKS := 4


## Called once per match — by GameManager at match start when recording live
## (from the current control-mode setting) and again when seeking/replaying
## a finished log (from that log's own recorded "gyro_active" metadata, NOT
## whatever the live settings toggle currently says) — see this var's own
## declaration comment for why that distinction matters for determinism.
func set_gyro_control_active(active: bool) -> void:
	_gyro_control_active_run = active

var _rng              : RandomNumberGenerator = RandomNumberGenerator.new()
var _visual_rng       : RandomNumberGenerator = RandomNumberGenerator.new()  # visual-only, never affects game state

var _was_on_floor     := false
var _prev_velocity_y  := 0.0
# DETERMINISM FIX: snapshot of velocity.y taken at the very start of this
# tick, i.e. the TRUE previous tick's final velocity. is_stomping() must use
# this instead of _prev_velocity_y — that variable gets overwritten with
# THIS tick's post-physics velocity at the bottom of simulate_tick(), and
# GameManager runs `player.simulate_tick()` BEFORE `for e in _enemies:
# e.simulate_tick()` in the same tick. So by the time an enemy calls
# is_stomping() (from its own simulate_tick(), later in the same GM tick),
# _prev_velocity_y no longer holds "last tick's velocity" — it already holds
# "this tick's velocity", which can be a freshly-bounced upward value if the
# player landed on a platform earlier in this same tick. That misclassifies
# a legitimate stomp as a non-stomp (or vice versa). _tick_entry_velocity_y
# is captured before ANY of this tick's physics runs, so it's stable and
# correct regardless of what happens to velocity later in the same tick.
var _tick_entry_velocity_y := 0.0
# TUNNEL FIX: snapshot of global_position taken at the very start of this
# tick, before this tick's motion is applied. Same rationale and same
# ordering hazard as _tick_entry_velocity_y right above: GameManager runs
# player.simulate_tick() BEFORE each enemy's simulate_tick() in the same
# GM tick, so by the time an enemy's _tick_player_overlap() runs, the
# player's global_position already reflects THIS tick's move — testing
# overlap against only that post-move point is a plain point-in-circle
# test with no memory of where the player was a moment ago. At high fall
# speed the player can cross an enemy's entire overlap radius within one
# tick and never register as "inside" on the post-move point alone (the
# same tunneling bug fixed for spring/item/spike in GameManager's
# _check_interactables — see its _ci_prev_pos comment). Enemies read this
# field directly (get("_tick_entry_position")) to sweep prev→current
# instead of testing a single point.
var _tick_entry_position := Vector2.ZERO
var _trail_timer      := 0.0
const TRAIL_INTERVAL  := 0.04
const TRAIL_TICKS      := 5   # ticks between trail spawns (≈ TRAIL_INTERVAL at 60fps)
var _base_scale       := Vector2(0.28, 0.28)
var _glow_spr         : Sprite2D
var _cam_ref          : Camera2D = null

# ── Cosmetics (character customization: hat/glasses/outfit/shoes) ──────────
# Slot -> Sprite2D. Textures are looked up at "res://assets/cosmetics/<slot>/<item_id>.png".
# Until real art exists for a slot, ResourceLoader.exists() is false and the
# sprite just stays invisible with no texture — nothing to do here once the
# assets are dropped in, set_cosmetics() picks them up automatically.
var _cosmetic_sprites     : Dictionary = {}   # slot(String) -> Sprite2D (outfit/glasses/hat)
var _cosmetic_outfit_back : Sprite2D = null   # Back layer (z=-1) for capes/cloaks
var _cosmetic_shoes_l     : Sprite2D = null   # Left boot half (tracks stand/walk/jump feet)
var _cosmetic_shoes_r     : Sprite2D = null   # Right boot half (tracks stand/walk/jump feet)
var _equipped_cosmetics   : Dictionary = {}   # slot(String) -> item_id(String), last applied
var _festive_hat          : Sprite2D   = null # Cozy New Year Santa hat sprite (shown when no wardrobe hat equipped)

# Exact local pixel offsets relative to the 150x271 bunny sprite center (75.0, 135.5)
const _COS_Y_OUTFIT_BACK := 224.0 - 135.5
const _COS_Y_OUTFIT      := 226.0 - 135.5
const _COS_Y_SHOES       := 258.0 - 135.5
const _COS_Y_GLASSES     := 175.0 - 135.5
const _COS_Y_HAT         := 108.0 - 135.5
const _COS_Y_HALO        :=  55.0 - 135.5

static var _dust_tex  : ImageTexture = null
static var _trail_tex : ImageTexture = null

var _frames_stand  : Array[Texture2D] = []
var _frames_walk   : Array[Texture2D] = []
var _frames_jump   : Array[Texture2D] = []
var _frames_hurt   : Array[Texture2D] = []
var _frames_ready  : Array[Texture2D] = []

var _current_anim  := "stand"

static var _glow_tex_cache : ImageTexture = null
static var _glow_tex_size  : int = -1

# PL-09: StringName constants for animation strings
const _ANIM_STAND := &"stand"
const _ANIM_JUMP  := &"jump"
const _ANIM_WALK  := &"walk"
const _ANIM_RUN   := &"run"

# PL-01/02: Cached GM properties — read once, avoids .get() overhead per tick
var _gm_platforms    = null   # untyped — GM array ref (not deep-copied)
var _gm_in_replay    : bool = false

# PL-05: Cached _replay_mode
var _gm_replay_mode : bool = false

# PL-10: Cached has_method for damage call
var _gm_has_hit : bool = false

# PL-07: Dirty flag for glow scale
var _glow_active : bool = false

# PL-11/12: Reuse squash and hurt tweens
var _squash_tween : Tween = null
var _hurt_tween   : Tween = null

# PL-03: Zero-GC object pool for landing sparks (driven in _physics_process, zero Tweens)
const _SPARK_POOL_SIZE := 12
var _spark_pool       : Array[Sprite2D] = []
var _spark_idx        : int = 0
var _spark_t          : PackedFloat32Array = PackedFloat32Array()
var _spark_dur        : PackedFloat32Array = PackedFloat32Array()
var _spark_sx         : PackedFloat32Array = PackedFloat32Array()
var _spark_sy         : PackedFloat32Array = PackedFloat32Array()
var _spark_dx         : PackedFloat32Array = PackedFloat32Array()
var _spark_dy         : PackedFloat32Array = PackedFloat32Array()
var _spark_active_cnt : int = 0

# PL-04: Zero-GC object pool for trail ghosts
const _TRAIL_POOL_SIZE := 8
var _trail_pool       : Array[Sprite2D] = []
var _trail_idx        : int = 0
var _trail_t          : PackedFloat32Array = PackedFloat32Array()
var _trail_active_cnt : int = 0

# PL-05: Zero-GC object pool for drunk ghost echoes (2 per trigger x max overlap)
const _DRUNK_GHOST_POOL_SIZE := 6
var _drunk_ghost_pool       : Array[Sprite2D] = []
var _drunk_ghost_idx        : int = 0
var _drunk_ghost_t          : PackedFloat32Array = PackedFloat32Array()
var _drunk_ghost_active_cnt : int = 0

# Dirty-cache for _sync_cosmetic_anim_pose() (avoids 3x/frame redundant sprite writes)
var _last_cos_anim : StringName = &""
var _last_cos_frm  : int = -1
var _last_cos_flip : bool = false
var _last_cos_hat  : String = ""
var _cos_pose_dirty : bool = true


func _ready() -> void:
	_vw = GameConstants.VW
	_vh = GameConstants.VH
	_sc = (_vh * 0.095) / 271.0
	_sh = 271.0 * _sc
	_sw = 150.0 * _sc
	_sy = -_sh * 0.25          
	_st = _sy - _sh * 0.5
	_sb = _sy + _sh * 0.5
	_base_scale = Vector2(_sc, _sc)
	# All characters share identical physics — cosmetic-only selection.
	# Values match the property defaults (gravity=_vh*2.25, jump=-_vh*1.1875,
	# spring=-_vh*1.9, move=_vw*0.475, jetpack=-_vh*0.525) so that
	# set_char() applying these overrides produces the same result as having
	# no override at all. This also eliminates server/client score divergence
	# that arose when a non-default character index was sent in the replay.
	var _cs := { "gravity": _vh * 2.25, "jump": -_vh * 1.1875, "spring": -_vh * 1.9, "move": _vw * 0.475, "jetpack": -_vh * 0.525 }
	CHAR_STATS = [_cs, _cs, _cs, _cs, _cs]
	add_to_group("player")
	z_index = 100

	if OS.is_debug_build():
		var dbg := _HitboxOverlay.new(self)
		dbg.name     = "HitboxOverlay"
		dbg.z_index  = 200
		dbg.top_level = false
		add_child(dbg)
		_hitbox_overlay_node = dbg

	var rect := RectangleShape2D.new()
	rect.size = Vector2(_vw * HITBOX_W_RATIO * 2.0, _vh * HITBOX_H_RATIO * 2.0)
	var col := CollisionShape2D.new()
	col.shape    = rect
	col.position = Vector2(0, 0)
	col.name     = "PlayerCollision"
	add_child(col)
	col.owner    = get_tree().edited_scene_root if Engine.is_editor_hint() else self

	collision_layer = 1
	collision_mask  = 2 | 4

	if _is_headless:
		return

	_load_frames(0)

	_anim_sprite = AnimatedSprite2D.new()
	# Same class of bug as Platform.gd's CollisionShape2D: without an explicit
	# name, add_child()'s default force_readable_name=false gives this an
	# internal placeholder name, breaking GameManager._spawn_ghost_sprite()'s
	# get_node_or_null("AnimatedSprite2D") lookup (used to source the ghost
	# effect's texture) — it silently found nothing and skipped the visual.
	_anim_sprite.name = "AnimatedSprite2D"
	_anim_sprite.sprite_frames = _build_sprite_frames()
	_anim_sprite.scale = Vector2(_sc, _sc)
	_anim_sprite.position = Vector2(0, _sy)
	_anim_sprite.play("stand")
	add_child(_anim_sprite)

	_overlay_jetpack = _make_overlay("res://assets/items/jetpack.png",
		Vector2(0, -2.0),
		Vector2(0.316, 0.316), -1)
	_overlay_wing_l  = _make_overlay("res://assets/items/wing_left.png",
		Vector2(-25.0, -10.0),
		Vector2(0.32, 0.32), 1)
	_overlay_wing_r  = _make_overlay("res://assets/items/wing_right.png",
		Vector2( 25.0, -10.0),
		Vector2(0.32, 0.32), 1)
	_overlay_bubble  = _make_overlay("res://assets/items/bubble.png",
		Vector2(0, _sy),
		Vector2(0.388, 0.388), 1)
	_overlay_flame   = _make_overlay("res://assets/particles/flame.png",
		Vector2(-13.0, 35.0),
		Vector2(0.30, 0.30), -1)
	_overlay_flame_r = _make_overlay("res://assets/particles/flame.png",
		Vector2( 13.0, 35.0),
		Vector2(0.30, 0.30), -1)

	# Christmas flight override: Santa's sleigh cradle + twin flying Rudolph reindeer + golden reins
	_overlay_sleigh = Sprite2D.new()
	_overlay_sleigh.texture = _TEX_SANTA_SLEIGH
	_overlay_sleigh.position = Vector2(0.0, 8.0)
	_overlay_sleigh.scale = Vector2(0.46, 0.46)
	_overlay_sleigh.z_index = 2
	_overlay_sleigh.visible = false
	add_child(_overlay_sleigh)

	_overlay_reins_l = Line2D.new()
	_overlay_reins_l.width = 2.0
	_overlay_reins_l.default_color = Color(1.0, 0.85, 0.32, 0.92)
	_overlay_reins_l.z_index = 1
	_overlay_reins_l.visible = false
	_overlay_reins_l.points = PackedVector2Array([Vector2(-14.0, 2.0), Vector2(-34.0, -32.0)])
	add_child(_overlay_reins_l)

	_overlay_reins_r = Line2D.new()
	_overlay_reins_r.width = 2.0
	_overlay_reins_r.default_color = Color(1.0, 0.85, 0.32, 0.92)
	_overlay_reins_r.z_index = 1
	_overlay_reins_r.visible = false
	_overlay_reins_r.points = PackedVector2Array([Vector2(14.0, 2.0), Vector2(34.0, -32.0)])
	add_child(_overlay_reins_r)

	_overlay_reindeer_l = Sprite2D.new()
	_overlay_reindeer_l.texture = _TEX_REINDEER_FLYER
	_overlay_reindeer_l.position = Vector2(-35.0, -38.0)
	_overlay_reindeer_l.scale = Vector2(0.36, 0.36)
	_overlay_reindeer_l.flip_h = true
	_overlay_reindeer_l.z_index = 3
	_overlay_reindeer_l.visible = false
	add_child(_overlay_reindeer_l)

	_overlay_reindeer_r = Sprite2D.new()
	_overlay_reindeer_r.texture = _TEX_REINDEER_FLYER
	_overlay_reindeer_r.position = Vector2(35.0, -38.0)
	_overlay_reindeer_r.scale = Vector2(0.36, 0.36)
	_overlay_reindeer_r.z_index = 3
	_overlay_reindeer_r.visible = false
	add_child(_overlay_reindeer_r)

	for _sp_i in 3:
		var sp := Sprite2D.new()
		sp.texture = _TEX_SLEIGH_SPARKLE
		sp.scale = Vector2(0.18, 0.18)
		sp.z_index = 1
		sp.visible = false
		add_child(sp)
		_overlay_sleigh_sparkles.append(sp)
	# Super Boots attach directly to _anim_sprite using the sculpted Rocket Sneaker pair
	# split into left & right 52x38 AtlasTextures — exact same anchor geometry as cosmetic shoes.
	var _btw := float(_TEX_PWR_BOOTS.get_width())
	var _bth := float(_TEX_PWR_BOOTS.get_height())
	var _bhw := floorf(_btw * 0.5)
	var _boot_at_l := AtlasTexture.new()
	_boot_at_l.atlas = _TEX_PWR_BOOTS
	_boot_at_l.region = Rect2(0.0, 0.0, _bhw, _bth)
	var _boot_at_r := AtlasTexture.new()
	_boot_at_r.atlas = _TEX_PWR_BOOTS
	_boot_at_r.region = Rect2(_bhw, 0.0, _btw - _bhw, _bth)

	_overlay_boots_l = _make_cosmetic_child(Vector2(-26.0, _COS_Y_SHOES), 2)
	_overlay_boots_l.texture = _boot_at_l
	_overlay_boots_l.scale   = _BOOT_BASE_SCALE
	_overlay_boots_l.flip_h  = false
	_overlay_boot_flame_l = Sprite2D.new()
	_overlay_boot_flame_l.texture = _TEX_BOOT_FLAME
	_overlay_boot_flame_l.position = Vector2(0.0, 21.0)
	_overlay_boot_flame_l.scale = Vector2(0.28, 0.28)
	_overlay_boot_flame_l.z_index = -1
	_overlay_boot_flame_l.z_as_relative = true
	_overlay_boots_l.add_child(_overlay_boot_flame_l)

	_overlay_boots_r = _make_cosmetic_child(Vector2( 26.0, _COS_Y_SHOES), 2)
	_overlay_boots_r.texture = _boot_at_r
	_overlay_boots_r.scale   = _BOOT_BASE_SCALE
	_overlay_boots_r.flip_h  = false
	_overlay_boot_flame_r = Sprite2D.new()
	_overlay_boot_flame_r.texture = _TEX_BOOT_FLAME
	_overlay_boot_flame_r.position = Vector2(0.0, 21.0)
	_overlay_boot_flame_r.scale = Vector2(0.28, 0.28)
	_overlay_boot_flame_r.z_index = -1
	_overlay_boot_flame_r.z_as_relative = true
	_overlay_boots_r.add_child(_overlay_boot_flame_r)

	_overlay_magnet = _MagnetAuraOverlay.new()
	_overlay_magnet.position = Vector2(0, _sy)
	_overlay_magnet.z_index = 4
	_overlay_magnet.visible = false
	var _mag_badge := Sprite2D.new()
	_mag_badge.texture = _TEX_PWR_MAGNET
	_mag_badge.position = Vector2(21.0, 2.0)
	_mag_badge.scale = Vector2(0.22, 0.22)
	_overlay_magnet.add_child(_mag_badge)
	add_child(_overlay_magnet)

	_overlay_speed = _SpeedStreakOverlay.new()
	_overlay_speed.position = Vector2(0, _sy)
	_overlay_speed.z_index = 4
	_overlay_speed.visible = false
	var _spd_badge := Sprite2D.new()
	_spd_badge.texture = _TEX_PWR_SPEED
	_spd_badge.position = Vector2(-19.0, -4.0)
	_spd_badge.scale = Vector2(0.20, 0.20)
	_overlay_speed.add_child(_spd_badge)
	add_child(_overlay_speed)

	_overlay_star_ring = Node2D.new()
	_overlay_star_ring.position = Vector2(0, _sy)
	_overlay_star_ring.z_index = 4
	_overlay_star_ring.visible = false
	add_child(_overlay_star_ring)
	for _s_idx in 3:
		var _st_spr := Sprite2D.new()
		_st_spr.texture = _TEX_PWR_STAR
		_st_spr.scale = Vector2(0.15, 0.15)
		_overlay_star_ring.add_child(_st_spr)
		_overlay_star_sprs.append(_st_spr)

	# Attach cosmetics directly to _anim_sprite so they inherit exact bunny scale,
	# lobby resize (0.28), and jump/landing squash-stretch automatically.
	_cosmetic_outfit_back        = _make_cosmetic_child(Vector2(0.0, _COS_Y_OUTFIT_BACK), -1)
	_cosmetic_sprites["outfit"]  = _make_cosmetic_child(Vector2(0.0, _COS_Y_OUTFIT),       1)
	_cosmetic_shoes_l            = _make_cosmetic_child(Vector2(-26.0, _COS_Y_SHOES),      2)
	_cosmetic_shoes_r            = _make_cosmetic_child(Vector2( 26.0, _COS_Y_SHOES),      2)
	_cosmetic_sprites["glasses"] = _make_cosmetic_child(Vector2(0.0, _COS_Y_GLASSES),      3)
	_cosmetic_sprites["hat"]     = _make_cosmetic_child(Vector2(0.0, _COS_Y_HAT),          4)
	_festive_hat                 = _make_cosmetic_child(Vector2(0.0, _COS_Y_HAT),          4)
	_festive_hat.visible         = false  # Managed exclusively via inventory equipped["hat"] == "hat_santa"

	_glow_spr = Sprite2D.new()
	_glow_spr.z_index = -2
	_glow_spr.visible = false
	var glow_sz := int(_vw * 0.107)
	if _glow_tex_cache == null or _glow_tex_size != glow_sz:
		_glow_tex_size = glow_sz
		var glow_img := Image.create(glow_sz, glow_sz, false, Image.FORMAT_RGBA8)
		var half := glow_sz * 0.5
		for gx in glow_sz:
			for gy in glow_sz:
				var dx := gx - half
				var dy := gy - half
				var dist := sqrt(dx*dx + dy*dy) / half
				var alpha := clampf(1.0 - dist, 0.0, 1.0)
				alpha = alpha * alpha * 0.55
				glow_img.set_pixel(gx, gy, Color(1.0, 1.0, 1.0, alpha))
		_glow_tex_cache = ImageTexture.create_from_image(glow_img)
	_glow_spr.texture = _glow_tex_cache
	_glow_spr.scale   = Vector2(1.2, 1.2)
	add_child(_glow_spr)

	if _dust_tex == null:
		var dsz := int(_vw * 0.013)
		var di := Image.create(dsz, dsz, false, Image.FORMAT_RGBA8)
		di.fill(Color(0.85, 0.82, 0.75, 0.9))
		_dust_tex = ImageTexture.create_from_image(di)
	if _trail_tex == null:
		var tsz := int(_vw * 0.007)
		var ti := Image.create(tsz, tsz, false, Image.FORMAT_RGBA8)
		ti.fill(Color(1.0, 1.0, 1.0, 1.0))
		_trail_tex = ImageTexture.create_from_image(ti)

	_gravity_override  = -1.0
	_jump_override     = -1.0
	_spring_override   = -1.0
	_move_override     = -1.0
	_jetpack_override  = -1.0

	# PL-03: Pre-create spark pool (top_level so global_position is world-space)
	for _si in _SPARK_POOL_SIZE:
		var _sp := Sprite2D.new()
		_sp.texture   = _dust_tex
		_sp.z_index   = 3
		_sp.visible   = false
		_sp.top_level = true
		add_child(_sp)
		_spark_pool.append(_sp)
	_spark_t.resize(_SPARK_POOL_SIZE);   _spark_t.fill(-1.0)
	_spark_dur.resize(_SPARK_POOL_SIZE); _spark_dur.fill(0.3)
	_spark_sx.resize(_SPARK_POOL_SIZE);  _spark_sx.fill(0.0)
	_spark_sy.resize(_SPARK_POOL_SIZE);  _spark_sy.fill(0.0)
	_spark_dx.resize(_SPARK_POOL_SIZE);  _spark_dx.fill(0.0)
	_spark_dy.resize(_SPARK_POOL_SIZE);  _spark_dy.fill(0.0)

	# PL-04: Pre-create trail pool (top_level so global_position is world-space)
	for _ti in _TRAIL_POOL_SIZE:
		var _tp := Sprite2D.new()
		_tp.z_index   = -2
		_tp.visible   = false
		_tp.top_level = true
		add_child(_tp)
		_trail_pool.append(_tp)
	_trail_t.resize(_TRAIL_POOL_SIZE); _trail_t.fill(-1.0)

	# PL-05: Pre-create drunk ghost pool (top_level, world-space echoes)
	for _dgi in _DRUNK_GHOST_POOL_SIZE:
		var _dg := Sprite2D.new()
		_dg.z_index   = -1
		_dg.visible   = false
		_dg.top_level = true
		add_child(_dg)
		_drunk_ghost_pool.append(_dg)
	_drunk_ghost_t.resize(_DRUNK_GHOST_POOL_SIZE); _drunk_ghost_t.fill(-1.0)

	position = Vector2(_vw * 0.5, _vh * 0.70)
	_cam_ref = get_viewport().get_camera_2d() if get_viewport() else null
	_start_idle_anim()


func set_char(index: int) -> void:
	if _is_headless: return
	_load_frames(index)
	if is_instance_valid(_anim_sprite):
		_anim_sprite.sprite_frames = _build_sprite_frames()
		_anim_sprite.play(_current_anim)


func _load_frames(index: int = 0) -> void:
	var dir  := "res://assets/players/bunny%d/" % (index + 1)
	var _t   := func(n): return load(dir + n) if ResourceLoader.exists(dir + n) else _fallback_tex(Color(1, 0.8, 0.2))
	_frames_stand = [_t.call("stand.png")]
	_frames_ready = [_t.call("ready.png")]
	_frames_walk  = [_t.call("walk1.png"), _t.call("walk2.png")]
	_frames_jump  = [_t.call("jump.png")]
	_frames_hurt  = [_t.call("hurt.png")]


func _build_sprite_frames() -> SpriteFrames:
	var sf := SpriteFrames.new()
	sf.add_animation("stand");
	sf.set_animation_loop("stand", true);  sf.set_animation_speed("stand", 4.0)
	for t in _frames_stand: sf.add_frame("stand", t)
	sf.add_animation("walk");  sf.set_animation_loop("walk", true);   sf.set_animation_speed("walk", 8.0)
	for t in _frames_walk:  sf.add_frame("walk", t)
	sf.add_animation("jump");
	sf.set_animation_loop("jump", false);  sf.set_animation_speed("jump", 4.0)
	for t in _frames_jump:  sf.add_frame("jump", t)
	sf.add_animation("hurt");  sf.set_animation_loop("hurt", false);  sf.set_animation_speed("hurt", 6.0)
	for t in _frames_hurt:  sf.add_frame("hurt", t)
	sf.add_animation("ready");
	sf.set_animation_loop("ready", false); sf.set_animation_speed("ready", 4.0)
	for t in _frames_ready: sf.add_frame("ready", t)
	return sf


func _make_overlay(path: String, offset: Vector2, sc: Vector2, z: int = 1) -> Sprite2D:
	var spr := Sprite2D.new()
	if ResourceLoader.exists(path): spr.texture = load(path)
	spr.position = offset
	spr.scale    = sc
	spr.visible  = false
	spr.z_index  = z
	add_child(spr)
	return spr


func _make_cosmetic_child(offset: Vector2, z: int) -> Sprite2D:
	var spr := Sprite2D.new()
	spr.position      = offset
	spr.scale         = Vector2.ONE
	spr.visible       = false
	spr.z_index       = z
	spr.z_as_relative = true
	spr.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	if is_instance_valid(_anim_sprite):
		_anim_sprite.add_child(spr)
	else:
		add_child(spr)
	return spr


## Apply the player's equipped cosmetics (called by whoever owns the
## purchase/equip UI — CustomizePanel.gd — right after a successful equip
## call, and once on menu/game start once the backend catalog response
## arrives). `equipped` is {slot: item_id}, same shape the backend returns.
## Missing slot keys / unknown textures just render nothing — safe to call
## with a partial or even empty dictionary at any time.
func set_cosmetics(equipped: Dictionary) -> void:
	if _is_headless: return
	for slot in ["hat", "glasses", "outfit", "shoes"]:
		var item_id : String = str(equipped.get(slot, ""))
		if _equipped_cosmetics.get(slot, "") == item_id:
			continue
		_equipped_cosmetics[slot] = item_id

		if slot == "shoes":
			if item_id == "":
				if is_instance_valid(_cosmetic_shoes_l): _cosmetic_shoes_l.visible = false; _cosmetic_shoes_l.texture = null
				if is_instance_valid(_cosmetic_shoes_r): _cosmetic_shoes_r.visible = false; _cosmetic_shoes_r.texture = null
				continue
			var spath := _resolve_cosmetic_path("shoes", item_id)
			if spath != "":
				var stex : Texture2D = load(spath)
				if stex != null:
					var tw := float(stex.get_width())
					var th := float(stex.get_height())
					var hw := floorf(tw * 0.5)
					var at_l := AtlasTexture.new()
					at_l.atlas = stex
					at_l.region = Rect2(0.0, 0.0, hw, th)
					var at_r := AtlasTexture.new()
					at_r.atlas = stex
					at_r.region = Rect2(hw, 0.0, tw - hw, th)
					if is_instance_valid(_cosmetic_shoes_l):
						_cosmetic_shoes_l.texture = at_l
						_cosmetic_shoes_l.visible = not _jump_boost
					if is_instance_valid(_cosmetic_shoes_r):
						_cosmetic_shoes_r.texture = at_r
						_cosmetic_shoes_r.visible = not _jump_boost
			else:
				if is_instance_valid(_cosmetic_shoes_l): _cosmetic_shoes_l.visible = false; _cosmetic_shoes_l.texture = null
				if is_instance_valid(_cosmetic_shoes_r): _cosmetic_shoes_r.visible = false; _cosmetic_shoes_r.texture = null
			continue

		if slot == "outfit":
			var spr_front : Sprite2D = _cosmetic_sprites.get("outfit")
			if item_id == "":
				if is_instance_valid(_cosmetic_outfit_back): _cosmetic_outfit_back.visible = false; _cosmetic_outfit_back.texture = null
				if is_instance_valid(spr_front): spr_front.visible = false; spr_front.texture = null
				continue
			var base_path  := _resolve_cosmetic_path("outfit", item_id)
			var front_path := _resolve_cosmetic_path("outfit", item_id, "_front")
			if front_path != "" and base_path != "":
				# Layered back cape/cloak behind bunny + front collar/clasp in front
				if is_instance_valid(_cosmetic_outfit_back):
					_cosmetic_outfit_back.texture = load(base_path)
					_cosmetic_outfit_back.visible = true
				if is_instance_valid(spr_front):
					spr_front.texture = load(front_path)
					spr_front.visible = true
			elif base_path != "":
				if is_instance_valid(_cosmetic_outfit_back):
					_cosmetic_outfit_back.visible = false
					_cosmetic_outfit_back.texture = null
				if is_instance_valid(spr_front):
					spr_front.texture = load(base_path)
					spr_front.visible = true
			else:
				if is_instance_valid(_cosmetic_outfit_back): _cosmetic_outfit_back.visible = false; _cosmetic_outfit_back.texture = null
				if is_instance_valid(spr_front): spr_front.visible = false; spr_front.texture = null
			continue

		var spr : Sprite2D = _cosmetic_sprites.get(slot)
		if not is_instance_valid(spr): continue
		if item_id == "":
			spr.visible = false
			spr.texture = null
			continue
		var path := _resolve_cosmetic_path(slot, item_id)
		if path != "":
			spr.texture = load(path)
			spr.visible = true
		else:
			spr.texture = null
			spr.visible = false
	_sync_cosmetic_anim_pose(true)


func _resolve_cosmetic_path(slot: String, item_id: String, suffix: String = "") -> String:
	if item_id == "":
		return ""
	var png_p := "res://assets/cosmetics/%s/%s%s.png" % [slot, item_id, suffix]
	if ResourceLoader.exists(png_p):
		return png_p
	var svg_p := "res://assets/cosmetics/%s/%s%s.svg" % [slot, item_id, suffix]
	if ResourceLoader.exists(svg_p):
		return svg_p
	return ""


func _sync_cosmetic_anim_pose(force: bool = false) -> void:
	if _is_headless or not is_instance_valid(_anim_sprite):
		return
	var anim := _anim_sprite.animation
	var frm  := _anim_sprite.frame
	var fh   := _anim_sprite.flip_h
	var hat_id : String = str(_equipped_cosmetics.get("hat", ""))
	if not force and not _cos_pose_dirty and anim == _last_cos_anim and frm == _last_cos_frm and fh == _last_cos_flip and hat_id == _last_cos_hat:
		return
	_last_cos_anim = anim
	_last_cos_frm  = frm
	_last_cos_flip = fh
	_last_cos_hat  = hat_id
	_cos_pose_dirty = false
	var dy   := 0.0
	if anim == &"jump":
		dy = 20.0
	elif anim == &"hurt":
		dy = 27.0
	elif anim == &"ready":
		dy = 10.0
	elif anim == &"walk" and frm == 1:
		dy = -7.0

	var hat_base_y := _COS_Y_HALO if hat_id == "hat_halo" else _COS_Y_HAT
	if is_instance_valid(_cosmetic_outfit_back):
		_cosmetic_outfit_back.position = Vector2(0.0, _COS_Y_OUTFIT_BACK + dy)
		_cosmetic_outfit_back.flip_h = fh
	var spr_out : Sprite2D = _cosmetic_sprites.get("outfit")
	if is_instance_valid(spr_out):
		spr_out.position = Vector2(0.0, _COS_Y_OUTFIT + dy)
		spr_out.flip_h = fh
	var spr_gl : Sprite2D = _cosmetic_sprites.get("glasses")
	if is_instance_valid(spr_gl):
		spr_gl.position = Vector2(0.0, _COS_Y_GLASSES + dy)
		spr_gl.flip_h = fh
	var spr_hat : Sprite2D = _cosmetic_sprites.get("hat")
	if is_instance_valid(spr_hat):
		spr_hat.position = Vector2(0.0, hat_base_y + dy)
		spr_hat.flip_h = fh
	if is_instance_valid(_festive_hat):
		_festive_hat.visible = false

	# Split boots track exact foot coordinates across stand, walk, ready, jump, hurt
	if is_instance_valid(_cosmetic_shoes_l) and is_instance_valid(_cosmetic_shoes_r):
		if anim == "jump" or anim == "hurt":
			_cosmetic_shoes_l.position = Vector2(-55.0, _COS_Y_SHOES + 2.0)
			_cosmetic_shoes_l.rotation = deg_to_rad(25.0)
			_cosmetic_shoes_r.position = Vector2( 55.0, _COS_Y_SHOES + 2.0)
			_cosmetic_shoes_r.rotation = deg_to_rad(-25.0)
		elif anim == "walk" and frm == 1:
			_cosmetic_shoes_l.position = Vector2(-15.0, _COS_Y_SHOES - 1.0)
			_cosmetic_shoes_l.rotation = 0.0
			_cosmetic_shoes_r.position = Vector2( 15.0, _COS_Y_SHOES - 1.0)
			_cosmetic_shoes_r.rotation = 0.0
		else:
			_cosmetic_shoes_l.position = Vector2(-26.0, _COS_Y_SHOES)
			_cosmetic_shoes_l.rotation = 0.0
			_cosmetic_shoes_r.position = Vector2( 26.0, _COS_Y_SHOES)
			_cosmetic_shoes_r.rotation = 0.0

	# Super Boots powerup tracks the exact same bunny leg/foot animation poses as cosmetic shoes
	if is_instance_valid(_overlay_boots_l) and is_instance_valid(_overlay_boots_r):
		if anim == "jump" or anim == "hurt":
			_overlay_boots_l.position = Vector2(-55.0, _COS_Y_SHOES + 2.0)
			_overlay_boots_l.rotation = deg_to_rad(25.0)
			_overlay_boots_r.position = Vector2( 55.0, _COS_Y_SHOES + 2.0)
			_overlay_boots_r.rotation = deg_to_rad(-25.0)
		elif anim == "walk" and frm == 1:
			_overlay_boots_l.position = Vector2(-15.0, _COS_Y_SHOES - 1.0)
			_overlay_boots_l.rotation = 0.0
			_overlay_boots_r.position = Vector2( 15.0, _COS_Y_SHOES - 1.0)
			_overlay_boots_r.rotation = 0.0
		else:
			_overlay_boots_l.position = Vector2(-26.0, _COS_Y_SHOES)
			_overlay_boots_l.rotation = 0.0
			_overlay_boots_r.position = Vector2( 26.0, _COS_Y_SHOES)
			_overlay_boots_r.rotation = 0.0


func get_cosmetics() -> Dictionary:
	return _equipped_cosmetics.duplicate()


## DEBUG: set overlay offsets at runtime
func debug_set_jetpack_offset(x: float, y: float) -> void:
	if is_instance_valid(_overlay_jetpack):
		_overlay_jetpack.position = Vector2(x, y)
	# flame'ler jetpack'in alt kısmında (_sb - _sy kadar aşağısında)
	var flame_dy := (_sb - _sy) + _vh * 0.006
	if is_instance_valid(_overlay_flame):
		_overlay_flame.position  = Vector2(x - _sw * 0.18, y + flame_dy)
	if is_instance_valid(_overlay_flame_r):
		_overlay_flame_r.position = Vector2(x + _sw * 0.18, y + flame_dy)

func debug_set_wings_offset(x: float, y: float) -> void:
	if is_instance_valid(_overlay_wing_l):
		_overlay_wing_l.position = Vector2(-x, y)
	if is_instance_valid(_overlay_wing_r):
		_overlay_wing_r.position = Vector2( x, y)

func debug_get_info() -> Dictionary:
	return {
		"sy": _sy, "st": _st, "sb": _sb, "sh": _sh, "sw": _sw,
		"jp_pos": _overlay_jetpack.position if is_instance_valid(_overlay_jetpack) else Vector2.ZERO,
		"wl_pos": _overlay_wing_l.position  if is_instance_valid(_overlay_wing_l)  else Vector2.ZERO,
		"fl_pos": _overlay_flame.position   if is_instance_valid(_overlay_flame)   else Vector2.ZERO,
	}

func debug_set_flame_offset(x: float, y: float) -> void:
	if is_instance_valid(_overlay_flame):
		_overlay_flame.position  = Vector2(-absf(x), y)
	if is_instance_valid(_overlay_flame_r):
		_overlay_flame_r.position = Vector2( absf(x), y)


func _fallback_tex(color: Color) -> ImageTexture:
	var fw := int(_sw) if _sw > 1.0 else int(_vw * 0.07)
	var fh := int(_sh) if _sh > 1.0 else int(_vh * 0.095)
	var img := Image.create(fw, fh, false, Image.FORMAT_RGBA8)
	img.fill(color)
	return ImageTexture.create_from_image(img)


func _start_idle_anim() -> void:
	_run_idle_loop()

func _run_idle_loop() -> void:
	if _is_headless: return
	if _initialized or is_dead: return
	_anim_sprite.scale = Vector2(0.28, 0.28)
	_anim_sprite.play("stand")
	_sync_cosmetic_anim_pose()
	var tw := create_tween()
	if not tw: return
	_idle_tween = tw
	tw.set_process_mode(Tween.TWEEN_PROCESS_PHYSICS)
	tw.tween_interval(0.9)
	tw.tween_callback(func():
		if not _initialized and not is_dead:
			_anim_sprite.play("ready")
			_sync_cosmetic_anim_pose()
	)
	tw.tween_interval(0.7)
	tw.tween_callback(func():
		if not _initialized and not is_dead:
			_run_idle_loop()
	)


func activate() -> void:
	# DETERMINISM FIX: Idempotency guard — never zero velocity or reset landing
	# gates if the player is already active in a live/recorded run.
	if _initialized:
		return
	if _idle_tween:
		_idle_tween.kill()
		_idle_tween = null
	is_dead      = false
	velocity     = Vector2.ZERO
	_replay_dir  = 0
	_tick_entry_position = global_position
	_powerup_is_jetpack = false
	_powerup_is_wings   = false
	_initialized = true
	# NOTE: PLATFORM_W/PLATFORM_H used to be cached here (see field comment
	# above) with a reset-on-activate() as a bandaid. There's no cache left
	# to reset anymore — the landing check now reads _game_manager.PLATFORM_W/H
	# directly every tick, so this class of bug can't happen again.

	# BUG FIX (the real "first jump sometimes doesn't count" bug): landing on
	# a platform only calls on_player_landed() — the thing that actually
	# increments the platform's break counter — if `_prev_velocity_y > _vh *
	# 0.0625` (see the landing block, ~line 758). _prev_velocity_y was NEVER
	# reset here, same stale-across-replay-plays class of bug as the
	# PLATFORM_W/H cache above: since the Player node persists across
	# repeated replay views in the same page session, this variable kept
	# whatever value it had at the exact instant the PREVIOUS replay ended
	# (could be anything — mid-fall, mid-jump, any sign/magnitude). On the
	# very first landing of a NEW replay, THAT leftover value — not the
	# current run's own fall speed — decided whether this gate passed. If it
	# happened to sit below the threshold, the first landing was silently
	# never counted at all, requiring one fewer real bounce to reach
	# MAX_JUMPS on that platform — exactly the "first jump sometimes counted
	# by the platform, sometimes not" behavior reported, independent of any
	# float-boundary tie-break. Reset it here so every new game/replay
	# starts this gate clean, just like a live "Play Again" full scene
	# reload already does for free (since that path recreates Player from
	# scratch, defaults included) — this only mattered for the
	# no-scene-reload replay-viewing path.
	_prev_velocity_y = 0.0
	# Same reason as _prev_velocity_y above — this is the newer sibling
	# variable used by is_stomping(); must not leak a value from whatever
	# replay/session ran before this one.
	_tick_entry_velocity_y = 0.0

	# DEFENSIVE: same stale-across-replay-views risk class as the two fixes
	# above — _was_on_floor drives just_landed/just_jumped edge detection
	# (~line 798-800). Currently only feeds squash/stretch VFX (cosmetic), so
	# this isn't a confirmed score/determinism bug today, but it's one future
	# gameplay hook away from becoming one, and it costs nothing to reset it
	# alongside the other two so every new game/replay starts every
	# landing-adjacent gate from a clean, identical state.
	_was_on_floor = false

	# NOTE: the old movement-ramp tick counter that used to be reset here
	# (_move_ramp_ticks/_move_ramp_last_dir) was removed — turning
	# acceleration is now driven by move_toward() on velocity.x directly (see
	# simulate_tick()), which needs no separate counter state of its own:
	# velocity itself is already reset to Vector2.ZERO alongside this function
	# (see the reset a few lines above this one), so a fresh game/replay
	# starts turning acceleration from a clean state automatically.

	if !_is_headless:
		_anim_sprite.scale = Vector2(0.28, 0.28)
		_anim_sprite.play("stand")
		_sync_cosmetic_anim_pose()


## Called when returning to lobby after a replay ends.
## Fixes character to the "stand" frame and restarts the idle animation loop.
func reset_to_idle() -> void:
	if _is_headless: return
	if _idle_tween:
		_idle_tween.kill()
		_idle_tween = null
	# DEFENSIVE ("iyice kontrol et... hiçbir eksik kalmasın"): a squash/
	# stretch tween (from a landing/jump the instant before the replay
	# ended) is still running and still owns _anim_sprite.scale — without
	# killing it here, it would keep overwriting the scale reset two lines
	# below for whatever's left of its ~0.06-0.22s, one or two frames of
	# the idle character visibly squashed/stretched right after returning
	# to the lobby.
	if _squash_tween and _squash_tween.is_valid():
		_squash_tween.kill()
		_squash_tween = null
	_initialized   = false
	_current_anim  = "stand"
	velocity       = Vector2.ZERO
	if is_instance_valid(_anim_sprite):
		_anim_sprite.scale = Vector2(0.28, 0.28)
		_anim_sprite.stop()
		_anim_sprite.play("stand")
		_anim_sprite.set_frame_and_progress(0, 0.0)
		_sync_cosmetic_anim_pose()
	# BUG FIX ("watched a replay, went back to the lobby, character is
	# sitting there with a jetpack still attached"): _update_overlays_visual()
	# — the function that actually turns the jetpack/wings/shield/flame
	# overlay sprites on and off — only ever runs from _physics_process(),
	# which bails out immediately whenever `_initialized` is false (see that
	# function's own guard). Setting _initialized = false two lines above
	# (to freeze the character back into its idle lobby pose) means that
	# update loop never runs again — so if a powerup happened to still be
	# active on the very last frame before this ran (e.g. watching a replay
	# that ended mid-jetpack, or a live run that ended the same way), its
	# overlay sprite's `.visible = true` was the last write it ever got and
	# just stays stuck on forever, floating on top of the now-idle
	# character. Clearing the powerup state AND directly hiding every
	# overlay sprite here — instead of leaving it for a visual-update loop
	# that's about to stop running — guarantees the lobby character always
	# comes back clean regardless of what was happening the instant before.
	is_powered_up       = false
	powerup_type         = ""
	_powerup_is_jetpack  = false
	_powerup_is_wings    = false
	has_shield           = false
	_speed_boost         = false
	_speed_boost_timer   = 0.0
	_speed_boost_tmax    = BOOST_DURATION
	_jump_boost          = false
	_jump_boost_timer    = 0.0
	_jump_boost_tmax     = 8.0
	_magnet_active       = false
	_magnet_timer        = 0.0
	_magnet_tmax         = 8.0
	_star_active         = false
	_star_timer          = 0.0
	_star_tmax           = 7.0
	_ov_jet    = false
	_ov_wings  = false
	_ov_shield = false
	_ov_flame  = false
	_ov_boots  = false
	_ov_magnet = false
	_ov_speed  = false
	_ov_star   = false
	_glow_state = 0
	if is_instance_valid(_overlay_jetpack):   _overlay_jetpack.visible   = false
	if is_instance_valid(_overlay_wing_l):    _overlay_wing_l.visible    = false
	if is_instance_valid(_overlay_wing_r):    _overlay_wing_r.visible    = false
	if is_instance_valid(_overlay_bubble):    _overlay_bubble.visible    = false
	if is_instance_valid(_overlay_flame):     _overlay_flame.visible     = false
	if is_instance_valid(_overlay_flame_r):   _overlay_flame_r.visible   = false
	if is_instance_valid(_overlay_boots_l):   _overlay_boots_l.visible   = false
	if is_instance_valid(_overlay_boots_r):   _overlay_boots_r.visible   = false
	var has_cos_shoes := str(_equipped_cosmetics.get("shoes", "")) != ""
	if is_instance_valid(_cosmetic_shoes_l):  _cosmetic_shoes_l.visible  = has_cos_shoes and _cosmetic_shoes_l.texture != null
	if is_instance_valid(_cosmetic_shoes_r):  _cosmetic_shoes_r.visible  = has_cos_shoes and _cosmetic_shoes_r.texture != null
	if is_instance_valid(_overlay_magnet):    _overlay_magnet.visible    = false
	if is_instance_valid(_overlay_speed):     _overlay_speed.visible     = false
	if is_instance_valid(_overlay_star_ring): _overlay_star_ring.visible = false
	if is_instance_valid(_glow_spr):          _glow_spr.visible          = false
	_start_idle_anim()


static var _is_headless : bool = (DisplayServer.get_name() == "headless")


func _physics_process(delta: float) -> void:
	# Physics state is ticked by GM via simulate_tick().
	# Visual-only updates run here once per rendered frame — independent of replay speed.
	if _is_headless: return
	if _spark_active_cnt > 0 or _trail_active_cnt > 0 or _drunk_ghost_active_cnt > 0:
		_tick_fx_pools(minf(delta, 0.05))
	if not _initialized or is_dead: return
	_update_animation()
	_update_overlays_visual(delta)
	_update_glow()
	_update_camera_drift(delta)
	_visual_tick += 1
	_visual_time += delta


func simulate_tick() -> void:
	const delta := 1.0 / 60.0   # fixed delta — deterministic physics independent of frame drops
	if is_dead or not _initialized: return

	# DETERMINISM FIX: capture the true previous-tick velocity BEFORE this
	# tick changes it. See the comment on _tick_entry_velocity_y above.
	_tick_entry_velocity_y = velocity.y
	# TUNNEL FIX: same idea, for position — see _tick_entry_position comment above.
	_tick_entry_position = global_position

	# PL-02: _gm_in_replay cached — re-read each tick (replay mode can change mid-game)
	# Direct field access avoids .get() string lookup
	if _game_manager != null:
		_gm_in_replay = (_game_manager._replay_mode == 2)
	# SECURITY/DETERMINISM FIX: this whole block reads Input.is_key_pressed()
	# directly, INSIDE the deterministic per-tick simulation function. That
	# makes it a hidden input channel that never goes through the recorded
	# rdir/RLE replay log — the server's headless re-simulation of a match
	# only ever replays logged rdir values, so it can NEVER see G/J/K being
	# pressed, no matter how many times it re-runs the log.
	#
	# It used to be gated on `OS.is_debug_build()` alone. That is NOT a safe
	# production gate: `is_debug_build()` is true for *any* debug-template
	# export, not just editor runs, and it is easy to accidentally ship a
	# debug-template Web build (this happened before — see export history).
	# If that ever happens again, any live player could hold G to get
	# god_mode (99 lives + a 1.5x JUMP_SPEED save-bounce every time they fall
	# off-camera, applied every single fall for the rest of the run — see
	# GameManager.gd's `if player.god_mode:` branch) or J/K for infinite
	# jetpack/wings — all of which directly inflate `highest_y`/`score`
	# every tick after activation, while the replay log the server verifies
	# against contains no record of it ever happening. That reproduces
	# EXACTLY the "client score dramatically higher than server, for the
	# identical recorded input, every single retry" signature reported by
	# the game owner (the server retry is deterministic because it never
	# had access to the key-press in the first place).
	#
	# Fix: gate on `OS.has_feature("editor")` instead — true ONLY when
	# actually running inside the Godot editor, never true in ANY exported
	# build (debug or release, web/desktop/headless). This closes the gap
	# without touching editor-based debugging workflows.
	if not _gm_in_replay and OS.has_feature("editor"):
		if Input.is_key_pressed(KEY_G) and not _god_key_held:
			_god_key_held = true
			god_mode = true
			lives = 99
			emit_signal("lives_changed", lives)
		if not Input.is_key_pressed(KEY_G):
			_god_key_held = false

		if Input.is_key_pressed(KEY_J) and not _j_key_held:
			_j_key_held = true
			_jetpack_debug = not _jetpack_debug
			if _jetpack_debug:
				activate_powerup("jetpack")
				powerup_timer = 999999.0
			else:
				is_powered_up = false
				powerup_type  = ""
		if not Input.is_key_pressed(KEY_J):
			_j_key_held = false

		if Input.is_key_pressed(KEY_K) and not _k_key_held:
			_k_key_held = true
			_wings_debug = not _wings_debug
			if _wings_debug:
				activate_powerup("wings")
				powerup_timer = 999999.0
			else:
				is_powered_up = false
				powerup_type  = ""
		if not Input.is_key_pressed(KEY_K):
			_k_key_held = false

		if Input.is_key_pressed(KEY_H) and not _h_key_held:
			_h_key_held = true
			_show_hitbox = not _show_hitbox
		if not Input.is_key_pressed(KEY_H):
			_h_key_held = false


	if is_powered_up:
		powerup_timer -= delta
		if powerup_timer <= 0.0:
			is_powered_up       = false
			powerup_type        = ""
			_powerup_is_jetpack = false
			_powerup_is_wings   = false
			_glow_state = -1  # force glow refresh

	# Speed / Jump boost timers — independent, see note at declaration above
	if _speed_boost:
		_speed_boost_timer -= delta
		if _speed_boost_timer <= 0.0:
			_speed_boost = false
	if _jump_boost:
		_jump_boost_timer -= delta
		if _jump_boost_timer <= 0.0:
			_jump_boost = false
			_glow_state = -1
	if _magnet_active:
		_magnet_timer -= delta
		if _magnet_timer <= 0.0:
			_magnet_active = false
			_glow_state = -1
	if _star_active:
		_star_timer -= delta
		if _star_timer <= 0.0:
			_star_active = false
			_glow_state = -1

	# Debuff timers — each independent
	if _mirror_active:
		_mirror_timer -= delta
		if _mirror_timer <= 0.0:
			_mirror_active = false
	if _drunk_active:
		_drunk_timer -= delta
		_drunk_t += delta * 1.8  # physics timer — drives visual sway in _physics_process
		if _drunk_timer <= 0.0:
			_drunk_active = false
	if _eq_active:
		_eq_debuff_timer -= delta
		_eq_timer += delta
		_eq_offset = Vector2(sin(_eq_timer * 18.0) * _vw * 0.012, cos(_eq_timer * 14.0) * _vh * 0.006)
		if _eq_debuff_timer <= 0.0:
			_eq_active  = false
			_eq_offset  = Vector2.ZERO
			_eq_timer   = 0.0
			if is_instance_valid(_cam_ref): _cam_ref.offset = Vector2.ZERO
	# Visual: drunk cam sway + color pulse run in _physics_process per frame

	# [PERF] process invincible and hurt_flash in one block
	if _invincible > 0.0:
		_invincible = maxf(0.0, _invincible - delta)
	if _hurt_flash > 0.0:
		_hurt_flash -= delta
	# modulate updates are visual — handled in _physics_process

	if is_powered_up:
		velocity.y = move_toward(velocity.y, JETPACK_LIFT, GRAVITY * delta * 0.6)
	else:
		velocity.y += GRAVITY * delta

	# Input: GM sets _replay_dir in all modes
	var dir_int : int = _replay_dir
	# Mirror debuff — reverse controls
	if _mirror_active:
		dir_int = -dir_int
	var dir := float(dir_int)

	var current_move := MOVE_SPEED * (1.35 if _speed_boost else 1.0)

	# Movement smoothing — GYRO-ONLY (tap stays instant/snappy, unchanged).
	#
	# BUG FIX (player feedback: gyro direction flips felt "sert/salakça" —
	# harsh/jarring): the old scheme counted ticks-held-in-one-direction and
	# snapped velocity.x to a FRACTION of full speed (MOVE_RAMP_START_FRAC,
	# 45%) the INSTANT any new direction registered, THEN ramped from there up
	# to 100% over MOVE_RAMP_TICKS. For a genuine direction reversal (say,
	# moving full speed left, gyro tips right) that meant an instant one-tick
	# jump from -MOVE_SPEED to +0.45*MOVE_SPEED — a visible "warp" rather than
	# a turn, and since raw tilt naturally flickers near the trigger threshold
	# (see GYRO_BASE_THRESHOLD_DEG in Main.gd), a wobbling hand could produce
	# a series of these instant partial-speed snaps in quick succession,
	# which read as jittery/unnatural.
	#
	# Replaced with move_toward() capping how much velocity.x can change in a
	# single tick, continuously sliding from WHEREVER velocity.x already is
	# toward the new target — including smoothly through zero and through a
	# full sign flip — instead of snapping to a fixed fraction. Same overall
	# acceleration budget as before (0 to full speed over MOVE_RAMP_TICKS
	# ticks from a standing start: max_delta_v = current_move / MOVE_RAMP_TICKS
	# per tick), so a deliberate hold-in-one-direction still reaches full
	# speed in the same ~0.167s as before — only the FEEL of a direction
	# change is smoother now, not the top speed or how fast it's reached from
	# rest.
	#
	# DETERMINISM: still a pure function of state that's identical on live
	# client and server replay-verification — velocity.x from the previous
	# tick (itself built up tick-by-tick the same way on both sides) and this
	# tick's discretized dir (the only gyro-derived value that ever enters the
	# recorded replay log — see Main.gd's determinism note by
	# GYRO_BASE_THRESHOLD_DEG). No wall-clock time, no client-only state, and
	# no separate counter variable needed (unlike the old scheme) — velocity
	# is already part of Player's per-tick simulated state on both sides.
	if _gyro_control_active_run:
		var target_vx := dir * current_move
		# Fast crisp braking when leveled (no sliding past platforms!) + responsive turns
		var max_delta_v := current_move / (2.2 if dir == 0.0 else 3.2)
		velocity.x = move_toward(velocity.x, target_vx, max_delta_v)
	else:
		velocity.x = dir * current_move

	# Platform collision active only when falling (checked with manual AABB)
	var want_plat_col : bool = velocity.y > 0 and not is_powered_up
	# CM-01: cache area collision mask state — avoid physics server query every tick
	var want_area_col : bool = not is_powered_up
	if want_area_col != _area_col_enabled:
		_area_col_enabled = want_area_col
		set_collision_mask_value(4, want_area_col)

	# Manual AABB platform collision — independent of Godot physics server,
	# deterministic even across multiple calls in the same frame.
	var motion := velocity * delta
	var landed := false
	var _landed_collider = null

	if want_plat_col and _game_manager != null:
		# Apply motion
		global_position += motion

		# Player bounds — tek kaynak: GameManager p_half_w / p_half_h
		var p_hw     : float = _vw * HITBOX_W_RATIO
		var p_hh     : float = _vh * HITBOX_H_RATIO
		var p_bottom : float = global_position.y + p_hh
		var p_left   : float = global_position.x - p_hw
		var p_right  : float = global_position.x + p_hw
		var p_bottom_prev : float = (global_position.y - motion.y) + p_hh

		# PL-01: direct field access — avoids .get() string hash every tick
		var platforms : Array = _game_manager._platforms
		# NOT cached — read live every tick (see field-declaration comment).
		var pw : float = _game_manager.PLATFORM_W
		var ph : float = _game_manager.PLATFORM_H
		const LAND_EPS := 0.05
		if platforms != null:
			for plat in platforms:
				if not is_instance_valid(plat): continue
				if bool(plat.get("_breaking")): continue
				# Platform bounds — sweep against moving platform prev_pos as well so
				# upward-moving platforms never tunnel through feet and horizontal ones stay crisp.
				var cur_p  : Vector2 = plat.global_position
				var prev_p : Vector2 = cur_p
				var raw_prev = plat.get("prev_pos")
				if raw_prev is Vector2:
					prev_p = raw_prev
				var plat_top      : float = cur_p.y - ph * 0.5
				var plat_bottom   : float = cur_p.y + ph * 0.5
				var plat_top_prev : float = prev_p.y - ph * 0.5
				var plat_bot_prev : float = prev_p.y + ph * 0.5
				var plat_left     : float = minf(cur_p.x, prev_p.x) - pw * 0.5
				var plat_right    : float = maxf(cur_p.x, prev_p.x) + pw * 0.5

				if p_right < plat_left or p_left > plat_right: continue
				if p_bottom_prev <= maxf(plat_bottom, plat_bot_prev) + LAND_EPS and p_bottom >= minf(plat_top, plat_top_prev) - LAND_EPS:
					# Land on platform top
					global_position.y = plat_top - p_hh
					landed = true
					_landed_collider = plat
					break
	else:
		# Moving up / jetpack — no platforms, just apply motion
		global_position += motion

	# Earthquake offset computed above — applied visually in _physics_process

	# Platform collision: landed flag set above
	if landed:
		velocity.y = JUMP_SPEED * (1.35 if _jump_boost else 1.0)
		emit_signal("jumped")
		# BUG FIX: this gate used to require _prev_velocity_y > _vh * 0.0625 —
		# i.e. "must have been falling reasonably fast" — before counting the
		# landing toward the platform's break counter at all. Reported bug:
		# jumping UP onto a platform at a steep/shallow angle (arc barely
		# clears the platform's top edge before immediately coming back down
		# onto it) legitimately lands with only a SMALL fall velocity — that
		# real, physical landing was silently never counted, so platforms
		# reached this way could never break no matter how many times you
		# actually bounced on them. The gate conflated "how far did I fall
		# before touching down" with "did I actually land" — those aren't the
		# same thing, and only the latter should matter. Lowered to a tiny
		# epsilon that only filters out the genuine non-cases (moving upward,
		# or exactly stationary — floating-point noise, not a real landing),
		# without rejecting legitimate shallow-arc landings.
		if _prev_velocity_y > 0.001:
			if _landed_collider and _landed_collider.has_method("on_player_landed"):
				_landed_collider.on_player_landed()
			# A spring is gameplay, not a frame-rate visual overlap. Resolve
			# springs attached to the exact platform we just landed on here,
			# before the platform break timer can remove it. The GM also keeps
			# the swept-interactable path as a fallback; used_ref prevents a
			# double bounce in the same tick.
			if _game_manager != null and _game_manager.has_method("trigger_springs_on_landing"):
				_game_manager.call("trigger_springs_on_landing", _landed_collider)

	# Screen edge wrap
	if global_position.x > _vw + 20.0:
		global_position.x = -20.0
	elif global_position.x < -20.0:
		global_position.x = _vw + 20.0

	if !_is_headless and is_instance_valid(_anim_sprite):
		var want_flip := velocity.x < 0
		if velocity.x != 0 and _anim_sprite.flip_h != want_flip:
			_anim_sprite.flip_h = want_flip
		_sync_cosmetic_anim_pose()

	# Squash & Stretch — is_on_floor() doesn't work with move_and_collide,
	# use landed flag and velocity change instead
	var just_landed := landed and not _was_on_floor
	var just_jumped := _was_on_floor and not landed and velocity.y < -_vh * 0.25
	_was_on_floor = landed

	if just_landed:
		_do_squash()
		_spawn_dust()
	elif just_jumped:
		_do_stretch()

	# Motion trail — tick-based so speed-invariant
	if !_is_headless:
		var fast_vertical := not landed and velocity.y < -_vh * 0.875
		if fast_vertical:
			_trail_timer += 1  # count ticks, not seconds
			if _trail_timer >= TRAIL_TICKS:
				_trail_timer = 0
				_spawn_trail()
		else:
			_trail_timer = 0

		# Drunk ghost echo — tick-based
		if _drunk_active:
			_drunk_ghost_timer += 1
			if _drunk_ghost_timer >= DRUNK_GHOST_TICKS:
				_drunk_ghost_timer = 0
				_spawn_drunk_ghost()

	# Cross-platform determinism: snap physics state to fixed grid (WASM vs native drift)
	global_position.x = snappedf(global_position.x, 0.01)
	global_position.y = snappedf(global_position.y, 0.01)
	velocity.x = snappedf(velocity.x, 0.01)
	velocity.y = snappedf(velocity.y, 0.01)
	# DETERMINISM FIX: capture _prev_velocity_y AFTER snapping, not before. This
	# used to run one line above the snappedf() block, so it stored the RAW
	# (pre-snap) velocity.y — the one float in this tick that was NOT forced
	# onto the fixed 0.01 grid the rest of the physics state uses specifically
	# to eliminate WASM-vs-native last-bit drift (see comment below). Next
	# tick, the landing gate at `if _prev_velocity_y > 0.001:` (which decides
	# whether a landing counts toward the platform's break counter) reads
	# that unsnapped value — so a shallow/near-zero-velocity landing (the
	# exact case the 0.0625→0.001 gate fix above was written for) could sit
	# right at that tiny 0.001 threshold and tip a different way on the
	# client (recording) than on the server (replay) purely from ULP-level
	# float noise, silently miscounting a platform's hit total by one.
	# Snapping before the capture makes _prev_velocity_y exactly reproduce
	# the same grid-quantized value both sides already agree on.
	_prev_velocity_y = velocity.y
	# _update_animation / _update_overlays / _update_glow run in _physics_process (frame-rate)


func _update_animation() -> void:
	if _is_headless: return
	# Let a hurt animation play out its flash window without being overridden.
	if _hurt_flash > 0.0: return
	var target := "stand"
	if velocity.y < -100:       target = "jump"
	elif abs(velocity.x) > 10: target = "walk"
	# BUG FIX ("jetpack/fly animation sometimes stuck on the normal pose"):
	# compare against the sprite's ACTUAL current animation, not the cached
	# _current_anim. Other code (do_spring_jump, take-damage/hurt and its revert
	# tween, die) calls _anim_sprite.play(...) DIRECTLY without updating
	# _current_anim — so the cache would go stale and, whenever the stale value
	# happened to equal `target`, this early-outed and left the sprite frozen on
	# whatever clip that direct play() had set (e.g. "stand"/"hurt" while flying
	# a jetpack, where target is "jump"). Reading the real animation self-heals
	# every such desync.
	if _anim_sprite.animation != target:
		_current_anim = target
		_anim_sprite.play(target)
	_sync_cosmetic_anim_pose()


func _update_overlays_visual(delta: float) -> void:
	if _is_headless: return
	_sync_cosmetic_anim_pose()
	# Drunk camera sway + color
	if _drunk_active:
		if is_instance_valid(_cam_ref):
			_cam_ref.offset = Vector2(
				sin(_drunk_t * 1.1) * _vw * 0.025,
				cos(_drunk_t * 0.8) * _vh * 0.018
			)
			_cam_offset_active = true
		var pulse := (sin(_drunk_t * 2.5) + 1.0) * 0.5
		if is_instance_valid(_anim_sprite):
			_anim_sprite.modulate = Color(1.0, 0.85 + pulse * 0.15, 0.3 + pulse * 0.2)
		_ov_modulate_white = false
	# Earthquake cam offset
	if _eq_active and is_instance_valid(_cam_ref):
		_cam_ref.offset    = _eq_offset
		_cam_offset_active = true
	# Hurt flash
	# OV-02: only write modulate when changing state — avoids Color.WHITE write every frame when idle
	if _hurt_flash > 0.0:
		if is_instance_valid(_anim_sprite):
			_anim_sprite.modulate = Color(1, 0.3, 0.3, 1)
		_ov_modulate_white = false
	elif _star_active:
		var hue := fmod(_visual_time * 1.4, 1.0)
		if is_instance_valid(_anim_sprite):
			_anim_sprite.modulate = Color.from_hsv(hue, 0.35, 1.15, 1.0)
		_ov_modulate_white = false
	elif not _drunk_active:
		if not _ov_modulate_white and is_instance_valid(_anim_sprite):
			_anim_sprite.modulate = Color.WHITE
			_ov_modulate_white = true
	# OV-01: Use cached bool flags instead of powerup_type string comparison every frame
	var flying_sleigh := is_powered_up and (_powerup_is_jetpack or _powerup_is_wings) and NewYearTheme.enabled
	var jet   := is_powered_up and _powerup_is_jetpack and not flying_sleigh
	var wings := is_powered_up and _powerup_is_wings and not flying_sleigh
	if jet != _ov_jet:
		_ov_jet = jet
		_overlay_jetpack.visible = jet
	if wings != _ov_wings:
		_ov_wings = wings
		_overlay_wing_l.visible = wings
		_overlay_wing_r.visible = wings
	if flying_sleigh != _ov_sleigh:
		_ov_sleigh = flying_sleigh
		if is_instance_valid(_overlay_sleigh): _overlay_sleigh.visible = flying_sleigh
		if is_instance_valid(_overlay_reindeer_l): _overlay_reindeer_l.visible = flying_sleigh
		if is_instance_valid(_overlay_reindeer_r): _overlay_reindeer_r.visible = flying_sleigh
		if is_instance_valid(_overlay_reins_l): _overlay_reins_l.visible = flying_sleigh
		if is_instance_valid(_overlay_reins_r): _overlay_reins_r.visible = flying_sleigh
		for sp in _overlay_sleigh_sparkles:
			if is_instance_valid(sp): sp.visible = flying_sleigh
	if flying_sleigh:
		var blink_a := 1.0 if powerup_timer >= 1.5 else (0.55 + 0.45 * (0.5 + 0.5 * sin(_visual_time * 12.0)))
		var bob_l := sin(_visual_time * 9.0) * 3.8
		var bob_r := sin(_visual_time * 9.0 + 1.4) * 3.8
		var tilt_l := -0.14 + sin(_visual_time * 9.0) * 0.08
		var tilt_r := 0.14 - sin(_visual_time * 9.0 + 1.4) * 0.08
		var sl_tilt := clampf(velocity.x / 400.0, -0.18, 0.18)
		if is_instance_valid(_overlay_sleigh):
			_overlay_sleigh.rotation = sl_tilt
			_overlay_sleigh.modulate.a = blink_a
		if is_instance_valid(_overlay_reindeer_l):
			_overlay_reindeer_l.position = Vector2(-35.0, -38.0 + bob_l)
			_overlay_reindeer_l.rotation = tilt_l
			_overlay_reindeer_l.modulate.a = blink_a
		if is_instance_valid(_overlay_reindeer_r):
			_overlay_reindeer_r.position = Vector2(35.0, -38.0 + bob_r)
			_overlay_reindeer_r.rotation = tilt_r
			_overlay_reindeer_r.modulate.a = blink_a
		if is_instance_valid(_overlay_reins_l):
			_overlay_reins_l.set_point_position(1, Vector2(-31.0, -31.0 + bob_l))
			_overlay_reins_l.modulate.a = blink_a
		if is_instance_valid(_overlay_reins_r):
			_overlay_reins_r.set_point_position(1, Vector2(31.0, -31.0 + bob_r))
			_overlay_reins_r.modulate.a = blink_a
		for si in _overlay_sleigh_sparkles.size():
			var sp : Sprite2D = _overlay_sleigh_sparkles[si]
			if not is_instance_valid(sp): continue
			var ph := fmod(_visual_time * 2.2 + float(si) * 0.33, 1.0)
			sp.position = Vector2(-18.0 + float(si) * 18.0 + sin(_visual_time * 5.0 + float(si)) * 4.0, 22.0 + ph * 24.0)
			sp.modulate = Color(1.0, 0.94, 0.65, (1.0 - ph) * blink_a)
	if wings and is_instance_valid(_anim_sprite):
		var fh := _anim_sprite.flip_h
		if _overlay_wing_l.flip_h != fh:
			_overlay_wing_l.flip_h = fh
			_overlay_wing_r.flip_h = fh
	if has_shield != _ov_shield:
		_ov_shield = has_shield
		_overlay_bubble.visible = has_shield

	if jet:
		if not _ov_flame:
			_ov_flame = true
			_overlay_flame.visible   = true
			_overlay_flame_r.visible = true
		# Smooth jetpack exhaust pulse (no harsh visible=false strobing/flickering!)
		var fl_alpha := 0.95
		var fl_scale_y := 1.0 + 0.10 * sin(_visual_time * 18.0)
		if powerup_timer < 1.5:
			fl_alpha = 0.50 + 0.45 * (0.5 + 0.5 * sin(_visual_time * 12.0))
		_overlay_flame.modulate.a   = fl_alpha
		_overlay_flame_r.modulate.a = fl_alpha
		_overlay_flame.scale.y   = absf(_overlay_flame.scale.x) * fl_scale_y
		_overlay_flame_r.scale.y = absf(_overlay_flame_r.scale.x) * fl_scale_y
	else:
		if _ov_flame:
			_ov_flame = false
			_overlay_flame.visible   = false
			_overlay_flame_r.visible = false

	# Worn Super Boots overlay (attached directly to _anim_sprite foot anchors)
	if _jump_boost != _ov_boots:
		_ov_boots = _jump_boost
		if is_instance_valid(_overlay_boots_l): _overlay_boots_l.visible = _jump_boost
		if is_instance_valid(_overlay_boots_r): _overlay_boots_r.visible = _jump_boost
		var show_cos_shoes := (not _jump_boost) and str(_equipped_cosmetics.get("shoes", "")) != ""
		if is_instance_valid(_cosmetic_shoes_l): _cosmetic_shoes_l.visible = show_cos_shoes and _cosmetic_shoes_l.texture != null
		if is_instance_valid(_cosmetic_shoes_r): _cosmetic_shoes_r.visible = show_cos_shoes and _cosmetic_shoes_r.texture != null
		if _jump_boost:
			_sync_cosmetic_anim_pose()
	if _jump_boost:
		var boot_pulse := 1.0 + 0.04 * sin(_visual_time * 9.0)
		var boot_alpha := 0.98 if (_jump_boost_timer > 1.5 or int(_visual_time * 8.0) % 2 == 0) else 0.40
		var boot_col := Color(1.06, 1.04, 1.02, boot_alpha)
		var flame_sy := 0.28 * (1.0 + 0.22 * sin(_visual_time * 22.0))
		if is_instance_valid(_overlay_boots_l):
			_overlay_boots_l.scale = _BOOT_BASE_SCALE * boot_pulse
			_overlay_boots_l.modulate = boot_col
		if is_instance_valid(_overlay_boots_r):
			_overlay_boots_r.scale = _BOOT_BASE_SCALE * boot_pulse
			_overlay_boots_r.modulate = boot_col
		if is_instance_valid(_overlay_boot_flame_l):
			_overlay_boot_flame_l.scale.y = flame_sy
		if is_instance_valid(_overlay_boot_flame_r):
			_overlay_boot_flame_r.scale.y = flame_sy

	# Worn Magnet aura + emblem overlay (20Hz redraw)
	if _magnet_active != _ov_magnet:
		_ov_magnet = _magnet_active
		if is_instance_valid(_overlay_magnet): _overlay_magnet.visible = _magnet_active
	if _magnet_active and is_instance_valid(_overlay_magnet):
		_overlay_magnet.active_time = _visual_time
		var mag_blink := (_magnet_timer > 1.5 or int(_visual_time * 8.0) % 2 == 0)
		_overlay_magnet.modulate.a = 0.96 if mag_blink else 0.42
		if int(_visual_time * 60.0) % 3 == 0:
			_overlay_magnet.queue_redraw()

	# Worn Speed Boost kinetic streaks + badge (20Hz redraw)
	if _speed_boost != _ov_speed:
		_ov_speed = _speed_boost
		if is_instance_valid(_overlay_speed): _overlay_speed.visible = _speed_boost
	if _speed_boost and is_instance_valid(_overlay_speed):
		_overlay_speed.active_time = _visual_time
		_overlay_speed.dir_sign = -1.0 if (is_instance_valid(_anim_sprite) and _anim_sprite.flip_h) else 1.0
		_overlay_speed.modulate.a = 0.96 if (_speed_boost_timer > 1.5 or int(_visual_time * 8.0) % 2 == 0) else 0.42
		if int(_visual_time * 60.0) % 3 == 0:
			_overlay_speed.queue_redraw()

	# Worn Star Power orbiting golden stars
	if _star_active != _ov_star:
		_ov_star = _star_active
		if is_instance_valid(_overlay_star_ring): _overlay_star_ring.visible = _star_active
	if _star_active and is_instance_valid(_overlay_star_ring):
		for si in _overlay_star_sprs.size():
			var st_spr : Sprite2D = _overlay_star_sprs[si]
			if not is_instance_valid(st_spr): continue
			var ang := _visual_time * 3.8 + float(si) * (TAU / 3.0)
			st_spr.position = Vector2(cos(ang) * 28.0, sin(ang) * 19.0)
			st_spr.rotation = sin(_visual_time * 4.5 + float(si)) * 0.35
			st_spr.z_index = 4 if sin(ang) >= 0.0 else -1
			st_spr.modulate.a = 0.98 if (_star_timer > 1.5 or int(_visual_time * 10.0) % 2 == 0) else 0.45


func do_spring_jump() -> void:
	if is_powered_up and (_powerup_is_jetpack or _powerup_is_wings): return
	velocity.y = SPRING_SPEED * (1.4 if _jump_boost else 1.0)
	if is_instance_valid(_anim_sprite): _anim_sprite.play("jump")


func activate_powerup(type: String) -> void:
	match type:
		"jetpack":
			is_powered_up = true
			powerup_timer = 5.0
			powerup_type  = type
			_powerup_is_jetpack = true
			_powerup_is_wings   = false
			velocity.y    = -_vh * 0.75
			_glow_state = -1  # force glow refresh on next frame
			activate_powerup_flash()
		"wings":
			is_powered_up = true
			powerup_timer = 4.0
			powerup_type  = type
			_powerup_is_jetpack = false
			_powerup_is_wings   = true
			velocity.y    = -_vh * 0.75
			_glow_state = -1
			activate_powerup_flash()
		"speed_boost":
			_speed_boost = true
			_speed_boost_timer = BOOST_DURATION
			_speed_boost_tmax  = BOOST_DURATION
			activate_powerup_flash()
		"jump_boost":
			_jump_boost  = true
			_jump_boost_timer = BOOST_DURATION
			_jump_boost_tmax  = BOOST_DURATION
			activate_powerup_flash()
		# ── Kalkan ───────────────────────────────────────────
		"bubble":
			has_shield  = true
			_glow_state = -1
			activate_powerup_flash()
		# ── Debufflar ────────────────────────────────────────
		"mirror":
			_mirror_active = true
			_mirror_timer  = DEBUFF_DURATION
			activate_powerup_flash()
		"earthquake":
			_eq_active       = true
			_eq_timer        = 0.0
			_eq_debuff_timer = DEBUFF_DURATION
			activate_powerup_flash()
		"drunk":
			_drunk_active = true
			_drunk_t      = 0.0
			_drunk_timer  = DEBUFF_DURATION
			activate_powerup_flash()


func open_mystery_box() -> void:
	var outcomes := ["speed_boost", "jump_boost", "mirror", "earthquake", "drunk"]
	if _rng == null:
		push_error("[Player] open_mystery_box: _rng is null — replay determinizmi bozulur!")
		return
	var picked : String = outcomes[_rng.randi() % outcomes.size()]
	activate_powerup(picked)


func apply_shield() -> void:
	has_shield = true
	_glow_state = -1


func activate_magnet(dur: float = 8.0) -> void:
	_magnet_active = true
	_magnet_timer = maxf(_magnet_timer, dur)
	_magnet_tmax  = maxf(_magnet_timer, dur)
	_glow_state = -1
	activate_powerup_flash()


func activate_jump_boost(dur: float = 8.0) -> void:
	_jump_boost = true
	_jump_boost_timer = maxf(_jump_boost_timer, dur)
	_jump_boost_tmax  = maxf(_jump_boost_timer, dur)
	_glow_state = -1
	activate_powerup_flash()


func activate_star(dur: float = 7.0) -> void:
	_star_active = true
	_star_timer = maxf(_star_timer, dur)
	_star_tmax  = maxf(_star_timer, dur)
	_glow_state = -1
	activate_powerup_flash()


func add_life(amount: int = 1) -> void:
	lives = min(lives + amount, MAX_LIVES)
	emit_signal("lives_changed", lives)


func full_heal() -> void:
	lives = MAX_LIVES
	has_shield = true
	_glow_state = -1
	emit_signal("lives_changed", lives)


## Clears every leftover match-transient flag/timer — lives, damage/i-frame
## state, powerups, and every debuff — WITHOUT touching position/seed/scene
## (callers decide those separately). Single source of truth for "this
## player is clean, nothing carried over from a previous run", used
## anywhere a live session gets reused/reactivated instead of freshly
## rebuilt (see GameManager.gd's stop_replay() and Main.gd's
## _do_start_game() shortcut) — kept in ONE place specifically so this list
## can't quietly drift out of sync between the several call sites that need
## it, which is exactly how the "hurt-flash/invincibility/boosts left over
## from a watched replay" bug happened in the first place.
func reset_transient_state() -> void:
	is_dead        = false
	lives          = MAX_LIVES
	emit_signal("lives_changed", lives)
	has_shield     = false
	is_powered_up  = false
	powerup_timer  = 0.0
	powerup_type   = ""
	_powerup_is_jetpack = false
	_powerup_is_wings   = false
	_replay_dir    = 0
	_mirror_active = false
	_mirror_timer  = 0.0
	_drunk_active  = false
	_drunk_timer   = 0.0
	_drunk_t       = 0.0
	_eq_active       = false
	_eq_timer        = 0.0
	_eq_debuff_timer = 0.0
	_eq_offset       = Vector2.ZERO
	_speed_boost       = false
	_jump_boost        = false
	_speed_boost_timer = 0.0
	_speed_boost_tmax  = BOOST_DURATION
	_jump_boost_timer  = 0.0
	_jump_boost_tmax   = 8.0
	_magnet_active     = false
	_magnet_timer      = 0.0
	_magnet_tmax       = 8.0
	_star_active       = false
	_star_timer        = 0.0
	_star_tmax         = 7.0
	_invincible    = 0.0
	_hurt_flash    = 0.0
	god_mode       = false
	_glow_state    = -1


func revive_with_shield(shield_dur: float = 4.0) -> void:
	is_dead     = false
	lives       = 1
	emit_signal("lives_changed", lives)
	has_shield  = true
	_invincible = maxf(_invincible, shield_dur)
	_hurt_flash = 0.0
	_glow_state = -1
	velocity    = Vector2(0.0, snappedf(JUMP_SPEED * 1.15, 0.01))
	_current_anim = "jump"
	if is_instance_valid(_anim_sprite):
		_anim_sprite.modulate = Color.WHITE
		_anim_sprite.play("jump")
	_update_glow()
	_update_overlays_visual(0.0)


func is_stomping() -> bool:
	# DETERMINISM FIX: was reading _prev_velocity_y, but by the time an enemy
	# calls this (later in the same GM tick, after player.simulate_tick() has
	# already run and already overwritten _prev_velocity_y with THIS tick's
	# outcome), that no longer means "previous tick". Use the tick-entry
	# snapshot instead — see _tick_entry_velocity_y declaration.
	return _tick_entry_velocity_y > _vh * 0.04


func _seek_silent() -> bool:
	# True while GameManager.seek_to_tick() is running its hidden re-sim
	# burst. Gameplay STATE changes (lives, score, is_dead, quest signals)
	# must still run unconditionally below — only the purely-visual side
	# effects (tweens, particles, flashes) are safe to skip, since the world
	# isn't drawn until the seek finishes and nobody sees these anyway.
	return _game_manager != null and _game_manager._is_seeking


func hit_enemy() -> void:
	if god_mode: return
	if is_powered_up or _star_active: return
	if _invincible > 0: return
	if has_shield:
		has_shield  = false
		_glow_state = -1
		emit_signal("collected_item", "shield_lost")
		if is_instance_valid(_game_manager) and _game_manager.has_method("play_sfx"):
			_game_manager.call("play_sfx", "shield_break")
		_hurt_flash = 0.8
		_invincible = 1.2
		if is_instance_valid(_anim_sprite): _anim_sprite.play("hurt")
		return
	if lives <= 1 and is_instance_valid(_game_manager) and _game_manager.has_method("is_boss_combat") and bool(_game_manager.call("is_boss_combat")):
		var bm = _game_manager.get("_boss_manager")
		if is_instance_valid(bm) and bm.has_method("_begin_defeat_cutscene"):
			bm.call("_begin_defeat_cutscene")
		return
	lives -= 1
	emit_signal("lives_changed", lives)
	# Notify GameManager for quest tracking
	if is_instance_valid(_game_manager) and _game_manager.has_method("on_player_took_damage"):
		_game_manager.call("on_player_took_damage")
	if lives <= 0:
		die()
		return
	_invincible = 1.2
	_hurt_flash = 0.8
	if is_instance_valid(_anim_sprite): _anim_sprite.play("hurt")
	if !_is_headless and not _seek_silent():
		var tw := create_tween()
		if tw:
			tw.set_process_mode(Tween.TWEEN_PROCESS_PHYSICS)
			tw.tween_interval(0.5)
			tw.tween_callback(func():
				if not is_dead and is_instance_valid(_anim_sprite): _anim_sprite.play("stand")
			)


func try_beam_hit() -> bool:
	if god_mode: return false
	if is_powered_up or _star_active: return false
	if _invincible > 0.0: return false
	hit_enemy()
	return true


func die() -> void:
	if is_dead: return
	is_dead = true
	print("[PLAYER_DIE] lives=%d pos=(%.1f,%.1f) vel=(%.1f,%.1f)" % [lives, global_position.x, global_position.y, velocity.x, velocity.y])
	if is_instance_valid(_anim_sprite): _anim_sprite.play("hurt")
	if !_is_headless and not _seek_silent():
		var gm := get_parent()
		if is_instance_valid(gm) and gm.has_method("play_sfx"):
			gm.call("play_sfx", "player_fall")
		if is_instance_valid(_anim_sprite):
			var tw := create_tween()
			if tw:
				tw.set_process_mode(Tween.TWEEN_PROCESS_PHYSICS)
				tw.tween_property(_anim_sprite, "modulate", Color(1.2, 0.2, 0.2, 1.0), 0.08)
				tw.tween_property(_anim_sprite, "modulate", Color(1.0, 1.0, 1.0, 1.0), 0.15)
	emit_signal("died")


func _do_squash() -> void:
	if _is_headless or _seek_silent(): return
	if _squash_tween and _squash_tween.is_valid(): _squash_tween.kill()
	_squash_tween = create_tween()
	if not _squash_tween: return
	_squash_tween.set_process_mode(Tween.TWEEN_PROCESS_PHYSICS)
	_squash_tween.tween_property(_anim_sprite, "scale", Vector2(_base_scale.x * 1.12, _base_scale.y * 0.90), 0.05).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_squash_tween.tween_property(_anim_sprite, "scale", _base_scale, 0.12).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)

func _do_stretch() -> void:
	if _is_headless or _seek_silent(): return
	if _squash_tween and _squash_tween.is_valid(): _squash_tween.kill()
	_squash_tween = create_tween()
	if not _squash_tween: return
	_squash_tween.set_process_mode(Tween.TWEEN_PROCESS_PHYSICS)
	_squash_tween.tween_property(_anim_sprite, "scale", Vector2(_base_scale.x * 0.90, _base_scale.y * 1.12), 0.06).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_squash_tween.tween_property(_anim_sprite, "scale", _base_scale, 0.15).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)


func _tick_fx_pools(dt: float) -> void:
	if _spark_active_cnt > 0:
		var rem := 0
		for i in _SPARK_POOL_SIZE:
			var t := _spark_t[i]
			if t < 0.0: continue
			t += dt
			var dur := _spark_dur[i]
			var p : Sprite2D = _spark_pool[i]
			if t >= dur or not is_instance_valid(p):
				_spark_t[i] = -1.0
				if is_instance_valid(p): p.visible = false
				continue
			_spark_t[i] = t
			rem += 1
			var u := t / dur
			var ease_u := 1.0 - (1.0 - u) * (1.0 - u)  # TRANS_QUAD EASE_OUT
			p.global_position = Vector2(_spark_sx[i] + _spark_dx[i] * ease_u, _spark_sy[i] + _spark_dy[i] * ease_u)
			var sc := lerpf(1.0, 2.5, minf(u / 0.7, 1.0))
			p.scale = Vector2(sc, sc)
			p.modulate.a = 1.0 - u
		_spark_active_cnt = rem

	if _trail_active_cnt > 0:
		var rem_t := 0
		for i in _TRAIL_POOL_SIZE:
			var t := _trail_t[i]
			if t < 0.0: continue
			t += dt
			var g : Sprite2D = _trail_pool[i]
			if t >= 0.18 or not is_instance_valid(g):
				_trail_t[i] = -1.0
				if is_instance_valid(g): g.visible = false
				continue
			_trail_t[i] = t
			rem_t += 1
			g.modulate.a = 0.35 * (1.0 - t / 0.18)
		_trail_active_cnt = rem_t

	if _drunk_ghost_active_cnt > 0:
		var rem_d := 0
		for i in _DRUNK_GHOST_POOL_SIZE:
			var t := _drunk_ghost_t[i]
			if t < 0.0: continue
			t += dt
			var g : Sprite2D = _drunk_ghost_pool[i]
			if t >= 0.22 or not is_instance_valid(g):
				_drunk_ghost_t[i] = -1.0
				if is_instance_valid(g): g.visible = false
				continue
			_drunk_ghost_t[i] = t
			rem_d += 1
			g.modulate.a = 0.45 * (1.0 - t / 0.22)
		_drunk_ghost_active_cnt = rem_d


func _spawn_dust() -> void:
	# PL-03: Zero-GC pooled landing sparks — zero create_tween() / lambda allocs per landing
	if _is_headless or _seek_silent(): return
	if _spark_pool.is_empty(): return
	for i in 6:
		var _sidx : int = _spark_idx
		var p : Sprite2D = _spark_pool[_sidx]
		_spark_idx = (_sidx + 1) % _spark_pool.size()
		if not is_instance_valid(p): continue
		var sx : float = global_position.x + _visual_rng.randf_range(-_vw * 0.03, _vw * 0.03)
		var sy : float = global_position.y + _vh * 0.0125
		var angle  := _visual_rng.randf_range(PI * 0.85, PI * 1.15) + (i - 3) * 0.22
		var speed  := _visual_rng.randf_range(_vh * 0.069, _vh * 0.15)
		var dur    := _visual_rng.randf_range(0.22, 0.38)
		p.scale    = Vector2(1.0, 1.0)
		p.modulate = Color(1.0, 1.0, 1.0, 1.0)
		p.global_position = Vector2(sx, sy)
		p.visible  = true
		if _spark_t[_sidx] < 0.0:
			_spark_active_cnt += 1
		_spark_t[_sidx]   = 0.0
		_spark_dur[_sidx] = dur
		_spark_sx[_sidx]  = sx
		_spark_sy[_sidx]  = sy
		_spark_dx[_sidx]  = cos(angle) * speed * dur
		_spark_dy[_sidx]  = sin(angle) * speed * dur


func _spawn_trail() -> void:
	# PL-04: Zero-GC pooled flight trail ghosts — zero create_tween() / lambda allocs
	if _is_headless or _seek_silent(): return
	if not is_instance_valid(_anim_sprite): return
	if _trail_pool.is_empty(): return
	var sf := _anim_sprite.sprite_frames
	if not sf: return
	var anim_name := _anim_sprite.animation
	if not sf.has_animation(anim_name): return
	var frame_idx := _anim_sprite.frame
	if frame_idx >= sf.get_frame_count(anim_name): return
	var _tidx : int = _trail_idx
	var ghost : Sprite2D = _trail_pool[_tidx]
	_trail_idx = (_tidx + 1) % _trail_pool.size()
	if not is_instance_valid(ghost): return
	ghost.texture  = sf.get_frame_texture(anim_name, frame_idx)
	ghost.scale    = _anim_sprite.scale * (1.0 / _anim_sprite.scale.x) * 0.26
	ghost.flip_h   = _anim_sprite.flip_h
	ghost.modulate = Color(0.5, 0.8, 1.0, 0.35)
	ghost.global_position = global_position
	ghost.visible  = true
	if _trail_t[_tidx] < 0.0:
		_trail_active_cnt += 1
	_trail_t[_tidx] = 0.0


func _spawn_drunk_ghost() -> void:
	# PL-05: Zero-GC pooled drunk ghost echoes — zero create_tween() / lambda allocs
	if _is_headless or _seek_silent(): return
	if not is_instance_valid(_anim_sprite): return
	if _drunk_ghost_pool.is_empty(): return
	var sf := _anim_sprite.sprite_frames
	if not sf: return
	var anim_name := _anim_sprite.animation
	if not sf.has_animation(anim_name): return
	var frame_idx := _anim_sprite.frame
	if frame_idx >= sf.get_frame_count(anim_name): return
	var tex := sf.get_frame_texture(anim_name, frame_idx)

	for i in 2:
		var _didx : int = _drunk_ghost_idx
		var ghost : Sprite2D = _drunk_ghost_pool[_didx]
		_drunk_ghost_idx = (_didx + 1) % _drunk_ghost_pool.size()
		if not is_instance_valid(ghost): continue
		ghost.texture  = tex
		ghost.scale    = _anim_sprite.scale
		ghost.flip_h   = _anim_sprite.flip_h
		ghost.modulate = Color(1.2, 0.4, 0.3, 0.45) if i == 0 else Color(0.3, 0.6, 1.2, 0.45)
		var offset_x := (-1 if i == 0 else 1) * _vw * 0.018
		ghost.global_position = global_position + Vector2(_anim_sprite.position.x + offset_x, _anim_sprite.position.y)
		ghost.visible  = true
		if _drunk_ghost_t[_didx] < 0.0:
			_drunk_ghost_active_cnt += 1
		_drunk_ghost_t[_didx] = 0.0


func _update_camera_drift(delta: float) -> void:
	# CD-01: _cam_offset_active tracks whether the offset is non-zero — avoids length_squared
	# + lerp computation every frame when the camera is already at rest.
	if _is_headless: return
	if not is_instance_valid(_cam_ref): return
	if not _drunk_active and not _eq_active:
		if _cam_offset_active:
			if _cam_ref.offset.length_squared() > 0.01:
				_cam_ref.offset = _cam_ref.offset.lerp(Vector2.ZERO, minf(12.0 * delta, 1.0))
			else:
				_cam_ref.offset  = Vector2.ZERO
				_cam_offset_active = false


func _update_glow() -> void:
	# GL-01: Use _glow_state dirty tracking to avoid per-frame modulate+scale writes when nothing changed.
	# State: -1=force refresh, 0=off, 1=jetpack, 2=wings/shield
	if _is_headless: return
	if not is_instance_valid(_glow_spr): return
	if is_powered_up:
		# Flickering alpha when timer < 1.5 must run every frame — but only when actually flickering
		if powerup_timer < 1.5:
			var col : Color = Color(1.0, 0.5, 0.1, 0.7) if _powerup_is_jetpack else Color(0.3, 0.7, 1.0, 0.7)
			# Time-based (not tick-based, see _visual_time's doc comment) —
			# 0.9 rad/sec matches the old tick-based rate at a steady 60fps,
			# but now stays that same speed even when frame pacing wobbles.
			col.a = 0.7 * (0.4 + 0.6 * sin(_visual_time * 0.9))
			if _glow_state != 1: _glow_spr.visible = true
			_glow_spr.modulate = col
			_glow_spr.scale    = Vector2(1.4, 1.4)
			_glow_state = 1
		else:
			var want_state : int = 1
			if _glow_state != want_state:
				_glow_state = want_state
				_glow_spr.visible  = true
				_glow_spr.modulate = Color(1.0, 0.5, 0.1, 0.7) if _powerup_is_jetpack else Color(0.3, 0.7, 1.0, 0.7)
				_glow_spr.scale    = Vector2(1.4, 1.4)
	elif _star_active:
		var pulse := 0.55 + 0.35 * sin(_visual_time * 6.0)
		_glow_spr.visible  = true
		_glow_spr.modulate = Color(1.0, 0.88, 0.25, pulse)
		_glow_spr.scale    = Vector2(1.45, 1.45)
		_glow_state        = 3
	elif has_shield:
		if _glow_state != 2:
			_glow_state        = 2
			_glow_spr.visible  = true
			_glow_spr.modulate = Color(0.2, 0.8, 1.0, 0.45)
			_glow_spr.scale    = Vector2(1.1, 1.1)
	elif _magnet_active:
		if _glow_state != 4:
			_glow_state        = 4
			_glow_spr.visible  = true
			_glow_spr.modulate = Color(0.95, 0.3, 0.85, 0.45)
			_glow_spr.scale    = Vector2(1.25, 1.25)
	elif _jump_boost:
		if _glow_state != 5:
			_glow_state        = 5
			_glow_spr.visible  = true
			_glow_spr.modulate = Color(0.35, 1.0, 0.45, 0.42)
			_glow_spr.scale    = Vector2(1.15, 1.15)
	else:
		if _glow_state != 0:
			_glow_state       = 0
			_glow_spr.visible = false


func activate_powerup_flash() -> void:
	# Pulse the additive glow sprite instead of fighting _anim_sprite.modulate (which
	# _update_overlays_visual resets to Color.WHITE each frame, causing a strobe flicker).
	if _is_headless or _seek_silent(): return
	if not is_instance_valid(_glow_spr): return
	var tw := create_tween()
	if not tw: return
	tw.set_process_mode(Tween.TWEEN_PROCESS_PHYSICS)
	tw.tween_property(_glow_spr, "scale", Vector2(1.85, 1.85), 0.09).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tw.tween_property(_glow_spr, "scale", Vector2(1.40, 1.40), 0.22).set_trans(Tween.TRANS_QUAD)
