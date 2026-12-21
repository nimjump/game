extends StaticBody2D
class_name Platform

# ═══════════════════════════════════════════════════════ #
#  Platform.gd — Break stages
#  NORMAL: cracks slowly under prolonged pressure → breaks
#  BROKEN: first contact = instant break
# ═══════════════════════════════════════════════════════

signal platform_broke

enum PlatformType { NORMAL, BROKEN, CRUMBLE }

const BREAK_TIME   := 0.45
var MAX_JUMPS      := 6   # decreases with difficulty (range 3-6)

var platform_type  : PlatformType = PlatformType.NORMAL
var _sprite        : Sprite2D
var _col_shape     : CollisionShape2D
var _break_tex     : Texture2D
var _normal_tex    : Texture2D

# Quest/altitude counter guard — true once this platform has been counted, so
# repeated landings on the SAME platform don't inflate the total (see
# on_player_landed). Platforms are never pooled, so this never needs resetting.
var _quest_counted := false

# Break state
var _breaking      := false
var _break_timer   := 0.0
var _crack_level   := 0     # 0=intact 1=light 2=medium 3=critical
var _jump_count    := 0     # number of times jumped on

# Crumble state (CRUMBLE type — falls after 2 steps)
var _crumble_count   := 0    # 0=pristine, 1=shaking, 2=falling
var _crumble_shaking := false
var _crumble_shake_t := 0.0
const CRUMBLE_SHAKE_TIME := 0.55  # seconds of shake before fall

# Deterministic moving platform state (0=static, 1=horizontal, 2=vertical)
var move_axis    : int     = 0
var move_amp     : float   = 0.0
var move_speed   : float   = 0.0
var move_phase   : float   = 0.0
var _move_ticks  : int     = 0
var base_pos     : Vector2 = Vector2.ZERO
var prev_pos     : Vector2 = Vector2.ZERO
var delta_pos    : Vector2 = Vector2.ZERO
var _move_decor    : Node2D   = null
var _move_conveyor : Sprite2D = null
var _move_gear_l   : Sprite2D = null
var _move_gear_r   : Sprite2D = null
var _move_wing_l   : Sprite2D = null
var _move_wing_r   : Sprite2D = null

const _TEX_MOVE_CONVEYOR := preload("res://assets/pack/conveyor.png")
const _TEX_MOVE_GEAR     := preload("res://assets/pack/saw.png")
const _TEX_MOVE_WING_L   := preload("res://assets/items/wing_left.png")
const _TEX_MOVE_WING_R   := preload("res://assets/items/wing_right.png")
const _TEX_SNOW_NORMAL   := preload("res://assets/environment/ground_snow.png")
const _TEX_SNOW_BROKEN   := preload("res://assets/environment/ground_snow_broken.png")

var game_manager     : Node
var _rng             : RandomNumberGenerator = RandomNumberGenerator.new()  # independent — visual effects only
var _vw : float = GameConstants.VW
var _vh : float = GameConstants.VH


func _ready() -> void:
	_vw = GameConstants.VW
	_vh = GameConstants.VH
	collision_layer = 2
	collision_mask  = 0


func setup(ptype: PlatformType, texture: Texture2D, plat_size: Vector2, broken_tex: Texture2D = null, diff: float = 0.0) -> void:
	platform_type = ptype
	var use_tex : Texture2D = _TEX_SNOW_NORMAL if NewYearTheme.enabled else texture
	var use_brk : Texture2D = _TEX_SNOW_BROKEN if NewYearTheme.enabled else broken_tex
	_normal_tex   = use_tex
	_break_tex    = use_brk
	base_pos      = global_position
	prev_pos      = global_position
	delta_pos     = Vector2.ZERO
	# Gentler progression (7 → 4 jumps) for 2x smoother climbing
	MAX_JUMPS = max(4, int(round(7.0 - diff * 3.0)))

	var rect := RectangleShape2D.new()
	rect.size = plat_size
	_col_shape = CollisionShape2D.new()
	_col_shape.shape = rect
	_col_shape.name = "CollisionShape2D"
	add_child(_col_shape)

	if DisplayServer.get_name() == "headless": return

	_sprite = Sprite2D.new()
	_sprite.texture = use_tex
	if use_tex and use_tex.get_width() > 0:
		_sprite.scale = Vector2(plat_size.x / use_tex.get_width(),
								plat_size.y / use_tex.get_height())
	add_child(_sprite)

	if ptype == PlatformType.BROKEN and use_brk != null:
		_sprite.texture = use_brk
		if use_brk.get_width() > 0:
			_sprite.scale.x = plat_size.x / use_brk.get_width()
		_sprite.modulate = Color(1.0, 0.85, 0.75)

	if ptype == PlatformType.CRUMBLE:
		if use_brk != null:
			_sprite.texture = use_brk
			if use_brk.get_width() > 0:
				_sprite.scale.x = plat_size.x / use_brk.get_width()
		_sprite.modulate = Color(1.0, 0.75, 0.4)


## Enables deterministic 60Hz sinusoidal movement (axis: 1=horizontal, 2=vertical).
func configure_motion(axis: int, amp: float, speed: float, phase: float) -> void:
	move_axis  = axis
	move_amp   = snappedf(amp, 0.01)
	move_speed = snappedf(speed, 0.01)
	move_phase = snappedf(phase, 0.01)
	base_pos   = Vector2(snappedf(global_position.x, 0.01), snappedf(global_position.y, 0.01))
	prev_pos   = base_pos
	delta_pos  = Vector2.ZERO
	_move_ticks = 0
	if DisplayServer.get_name() != "headless" and is_instance_valid(_sprite):
		# Keep full vibrant sprite colors and attach real Kenney motion hardware underneath:
		#   axis 1 (horizontal): Kenney conveyor directional module + twin spinning steel gears
		#   axis 2 (vertical):   Kenney Jumper Pack fluttering wings on left/right underside
		_sprite.modulate = Color.WHITE
		if is_instance_valid(_move_decor):
			_move_decor.queue_free()
			_move_decor = null
		_move_conveyor = null
		_move_gear_l   = null
		_move_gear_r   = null
		_move_wing_l   = null
		_move_wing_r   = null

		var pw := 96.0
		var ph := 22.0
		if is_instance_valid(_col_shape) and _col_shape.shape is RectangleShape2D:
			var rsz : Vector2 = (_col_shape.shape as RectangleShape2D).size
			pw = rsz.x
			ph = rsz.y

		_move_decor = Node2D.new()
		_move_decor.name = "_MoveDecor"
		_move_decor.z_index = -1
		add_child(_move_decor)

		if axis == 1:
			# Mechanical slider carriage: twin spinning Kenney steel cogs + center directional conveyor
			var gear_y := ph * 0.5 + 3.5
			var gear_dx := maxf(18.0, pw * 0.25)
			var g_sc := Vector2(0.24, 0.24)

			_move_gear_l = Sprite2D.new()
			_move_gear_l.texture = _TEX_MOVE_GEAR
			_move_gear_l.position = Vector2(-gear_dx, gear_y)
			_move_gear_l.scale = g_sc
			_move_decor.add_child(_move_gear_l)

			_move_gear_r = Sprite2D.new()
			_move_gear_r.texture = _TEX_MOVE_GEAR
			_move_gear_r.position = Vector2(gear_dx, gear_y)
			_move_gear_r.scale = g_sc
			_move_decor.add_child(_move_gear_r)

			_move_conveyor = Sprite2D.new()
			_move_conveyor.texture = _TEX_MOVE_CONVEYOR
			_move_conveyor.position = Vector2(0.0, ph * 0.5 + 4.0)
			_move_conveyor.scale = Vector2(0.29, 0.29)
			_move_decor.add_child(_move_conveyor)
		elif axis == 2:
			# Winged floating elevator: symmetric Kenney Jumper Pack wings fluttering on the sides
			var wing_dx := maxf(34.0, pw * 0.43)
			var wing_y  := ph * 0.14
			var w_sc    := Vector2(0.32, 0.32)

			_move_wing_l = Sprite2D.new()
			_move_wing_l.texture = _TEX_MOVE_WING_L
			_move_wing_l.offset = Vector2(-34.0, -8.0)
			_move_wing_l.position = Vector2(-wing_dx, wing_y)
			_move_wing_l.scale = w_sc
			_move_decor.add_child(_move_wing_l)

			_move_wing_r = Sprite2D.new()
			_move_wing_r.texture = _TEX_MOVE_WING_R
			_move_wing_r.offset = Vector2(34.0, -8.0)
			_move_wing_r.position = Vector2(wing_dx, wing_y)
			_move_wing_r.scale = w_sc
			_move_decor.add_child(_move_wing_r)


func _physics_process(_delta: float) -> void:
	pass  # ticked by GM via simulate_tick() — Godot delta is not used


## GM calls this every tick — fixed delta, 100% deterministic
func simulate_tick() -> bool:
	const delta := 1.0 / 60.0
	prev_pos = global_position
	delta_pos = Vector2.ZERO

	# Deterministic moving platform displacement (runs BEFORE player landing & enemy AI)
	if move_axis != 0 and not _breaking:
		_move_ticks += 1
		var ang : float = move_phase + float(_move_ticks) * delta * move_speed
		var offset : float = GameConstants.lut_sin(ang) * move_amp
		if move_axis == 1:
			var nx : float = snappedf(clampf(base_pos.x + offset, _vw * 0.11, _vw * 0.89), 0.01)
			global_position.x = nx
		elif move_axis == 2:
			var ny : float = snappedf(base_pos.y + offset, 0.01)
			global_position.y = ny
		delta_pos = Vector2(
			snappedf(global_position.x - prev_pos.x, 0.01),
			snappedf(global_position.y - prev_pos.y, 0.01)
		)
		# Visual-only Kenney motion hardware animation (never runs headless / zero replay impact)
		if DisplayServer.get_name() != "headless" and is_instance_valid(_move_decor):
			if move_axis == 1:
				if is_instance_valid(_move_conveyor) and absf(delta_pos.x) > 0.01:
					_move_conveyor.flip_h = (delta_pos.x < 0.0)
				var spin := delta_pos.x * 0.095
				if is_instance_valid(_move_gear_l): _move_gear_l.rotation += spin
				if is_instance_valid(_move_gear_r): _move_gear_r.rotation += spin
			elif move_axis == 2:
				var flap := sin(float(_move_ticks) * 0.17) * 0.28 + clampf(-delta_pos.y * 0.04, -0.14, 0.14)
				if is_instance_valid(_move_wing_l): _move_wing_l.rotation = flap
				if is_instance_valid(_move_wing_r): _move_wing_r.rotation = -flap

	# Crumble shake countdown — before full fall
	if _crumble_shaking:
		_crumble_shake_t -= delta
		if not DisplayServer.get_name() == "headless" and is_instance_valid(_sprite):
			var intensity := clampf(_crumble_shake_t / CRUMBLE_SHAKE_TIME, 0.1, 1.0)
			_sprite.position.x = roundf(sin(_crumble_shake_t * 90.0) * (_vw * 0.010) * intensity)
			_sprite.modulate = Color(1.0, 0.4 + intensity * 0.35, 0.2 + intensity * 0.2)
		if _crumble_shake_t <= 0.0:
			_crumble_shaking = false
			_start_break()
		return false

	# Normal break fade
	if not _breaking: return false
	_break_timer -= delta
	if not DisplayServer.get_name() == "headless" and is_instance_valid(_sprite):
		var a := clampf(_break_timer / BREAK_TIME, 0.0, 1.0)
		_sprite.modulate.a = a
		_sprite.position.x = roundf(sin(_break_timer * 80.0) * (_vw * 0.008) * (_break_timer / BREAK_TIME))
		if is_instance_valid(_move_decor):
			_move_decor.modulate.a = a
	if _break_timer <= 0.0:
		return true  # remove
	return false


# Called on each jump
func on_player_landed() -> void:
	if _breaking: return
	if not _quest_counted and is_instance_valid(game_manager) and game_manager.has_method("on_platform_landed"):
		_quest_counted = true
		game_manager.call("on_platform_landed")

	if platform_type == PlatformType.BROKEN:
		_start_break()
		return

	if platform_type == PlatformType.CRUMBLE:
		_crumble_count += 1
		if _crumble_count == 1:
			_crumble_shaking = true
			_crumble_shake_t = CRUMBLE_SHAKE_TIME
			if is_instance_valid(game_manager) and game_manager.has_method("play_sfx"):
				game_manager.call("play_sfx", "plat_crack")
		elif _crumble_count >= 2 and not _crumble_shaking and not _breaking:
			_start_break()
		return

	# Accumulate damage each jump
	_jump_count += 1
	var new_level := 0
	if _jump_count >= 5:   new_level = 3
	elif _jump_count >= 3: new_level = 2
	elif _jump_count >= 2: new_level = 1

	if new_level != _crack_level:
		_crack_level = new_level
		if is_instance_valid(game_manager) and game_manager.has_method("play_sfx"):
			game_manager.call("play_sfx", "plat_crack")
		if not DisplayServer.get_name() == "headless": _apply_crack_visual()

	if _jump_count >= MAX_JUMPS:
		_start_break()


func on_player_left() -> void:
	pass  # jump-based system — does not reset when player leaves


func _apply_crack_visual() -> void:
	if DisplayServer.get_name() == "headless": return
	if not is_instance_valid(_sprite): return
	match _crack_level:
		1:
			# Light vibration, slightly yellow
			_sprite.modulate = Color(1.0, 0.95, 0.8)
			var tw := create_tween()
			if tw:
				tw.tween_property(_sprite, "position:x", _vw * 0.003, 0.05)
				tw.tween_property(_sprite, "position:x", -_vw * 0.003, 0.05)
				tw.tween_property(_sprite, "position:x", 0.0, 0.05)
		2:
			# Switch to broken texture, orange
			if _break_tex:
				_sprite.texture = _break_tex
				if _break_tex.get_width() > 0 and _col_shape.shape:
					var sz : Vector2 = (_col_shape.shape as RectangleShape2D).size
					_sprite.scale.x = sz.x / _break_tex.get_width()
			_sprite.modulate = Color(1.0, 0.8, 0.6)
			# Medium vibration
			var tw := create_tween()
			if tw:
				tw.set_loops(3)
				tw.tween_property(_sprite, "position:x", _vw * 0.005, 0.04)
				tw.tween_property(_sprite, "position:x", -_vw * 0.005, 0.04)
				tw.tween_property(_sprite, "position:x", 0.0, 0.04)
			# Reset position after tween ends
			var reset_tw := create_tween()
			if reset_tw:
				reset_tw.tween_interval(3 * 0.04 * 3)
				reset_tw.tween_callback(func():
					if is_instance_valid(_sprite): _sprite.position.x = 0.0
				)
		3:
			# Critical — red, strong vibration
			_sprite.modulate = Color(1.0, 0.5, 0.4)
			var tw := create_tween()
			if tw:
				tw.set_loops(5)
				tw.tween_property(_sprite, "position:x", _vw * 0.008, 0.03)
				tw.tween_property(_sprite, "position:x", -_vw * 0.008, 0.03)
				tw.tween_property(_sprite, "position:x", 0.0, 0.03)
			var reset_tw := create_tween()
			if reset_tw:
				reset_tw.tween_interval(5 * 0.03 * 3)
				reset_tw.tween_callback(func():
					if is_instance_valid(_sprite): _sprite.position.x = 0.0
				)


func connect_enemy(enemy: Node) -> void:
	# Give the enemy a reference to this platform — needed for patrol boundary calculation
	# Use set() — safely assigns inherited properties too
	enemy.set("_platform", self)
	# BUG FIX: platform_broke can fire long after this enemy was spawned — the
	# platform lives until it scrolls off-screen or breaks, but the enemy can
	# be freed much earlier by an unrelated path (player stomp, projectile
	# damage, off-screen despawn). Capturing `enemy` (a Node) directly in this
	# lambda made Godot's engine log
	#   "ERROR: Lambda capture at index 0 was freed. Passed 'null' instead."
	# EVERY time platform_broke fired after the enemy was already gone — even
	# though the is_instance_valid() guard below already made this perfectly
	# safe at runtime. The engine logs that ERROR unconditionally whenever any
	# captured Object was freed before the lambda runs, regardless of what the
	# body does with it afterward — it's not a crash, just log noise, but it's
	# real production noise on every ordinary "stomp enemy, platform breaks
	# later" sequence, which is extremely common live gameplay.
	# Fix: capture the enemy's instance ID (a plain int, not an Object
	# reference) instead — Godot's lambda-capture-freed check only triggers
	# for captured Objects, not ints. Resolve back to the object at call time
	# via instance_from_id() + is_instance_valid(), which safely returns null
	# for an already-freed enemy with no ERROR logged at all.
	var enemy_id := enemy.get_instance_id()
	platform_broke.connect(func():
		var e := instance_from_id(enemy_id)
		# ZOMBIE-NODE FIX: is_instance_valid() alone isn't enough here. During
		# a server-replay's seek_to_tick() burst, queue_free() never flushes
		# mid-run (no frame yields), so an enemy that already died earlier in
		# THIS SAME MATCH still reads as valid when this platform breaks
		# later — re-firing _die()/_fall_off_platform() on it a second time
		# and double-counting kills, which desyncs the server's verified
		# stats from what the client actually recorded (a false mismatch on
		# a legitimate run). Checking e._removed (set synchronously the
		# instant the enemy actually died/was removed, before any deferred
		# free happens) catches that even though the node object is still
		# technically alive.
		if is_instance_valid(e) and not bool(e.get("_removed")):
			if e.has_method("_fall_off_platform"):
				e.call("_fall_off_platform")
			elif e.has_method("_die"):
				e.call("_die")
	)


func _start_break() -> void:
	if _breaking: return
	_breaking    = true
	_break_timer = BREAK_TIME
	collision_layer = 0
	if is_instance_valid(game_manager) and game_manager.has_method("play_sfx"):
		game_manager.call("play_sfx", "plat_break")

	emit_signal("platform_broke")
	_spawn_debris()


const _DEBRIS_TEXS : Array[Texture2D] = [
	preload("res://assets/particles/particle_brown.png"),
	preload("res://assets/particles/particle_grey.png"),
	preload("res://assets/particles/particle_darkBrown.png"),
	preload("res://assets/particles/particle_darkGrey.png"),
	preload("res://assets/particles/particle_beige.png"),
	preload("res://assets/particles/smoke.png"),
]

func _spawn_debris() -> void:
	if DisplayServer.get_name() == "headless": return
	if _rng == null:
		push_error("[Platform] _spawn_debris: _rng is null — debris atlandı, replay görselini bozardı")
		return

	var rng_count := _rng.randi_range(3, 5)
	for i in rng_count:
		var p := Sprite2D.new()
		p.texture = _DEBRIS_TEXS[_rng.randi() % _DEBRIS_TEXS.size()]
		var sc := _rng.randf_range(0.18, 0.42)
		p.scale   = Vector2(sc, sc)
		p.z_index = 5
		get_parent().add_child(p)
		p.global_position = global_position + Vector2(
			_rng.randf_range(-_vw * 0.075, _vw * 0.075),
			-_vh * 0.00625)

		var angle := _rng.randf_range(-PI * 0.95, -PI * 0.05)
		var speed := _rng.randf_range(_vw * 0.133, _vw * 0.333)
		var vel   := Vector2(cos(angle), sin(angle)) * speed
		var dur   := _rng.randf_range(0.3, 0.55)
		var tw    := p.create_tween()
		if tw:
			tw.tween_property(p, "position", p.position + vel * dur, dur).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
			tw.parallel().tween_property(p, "rotation_degrees",
				_rng.randf_range(-270.0, 270.0), dur)
			tw.parallel().tween_property(p, "modulate:a", 0.0, dur * 0.85)
			tw.tween_callback(func(): if is_instance_valid(p): p.queue_free())
