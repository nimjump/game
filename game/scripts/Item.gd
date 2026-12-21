extends Area2D
class_name Item

enum ItemType { NIMIQ, CARROT, JETPACK, WINGS, BUBBLE, GOLDEN_CARROT, MYSTERY_BOX, MAGNET, SUPER_BOOTS, STAR, CHEST }

const ITEM_POINTS := {
	0: 1, 1: 1, 2: 0, 3: 0, 4: 0, 5: 0, 6: 0, 7: 0, 8: 0, 9: 0, 10: 0,
}

var item_type  : ItemType
var attached_platform : Node2D = null
var attached_offset   : Vector2 = Vector2.ZERO
var _anim      : AnimatedSprite2D
var _collected := false
var _vw : float = GameConstants.VW
var _vh : float = GameConstants.VH
# Visual-only RNG — partiküller ve animasyon görselleri için.
# Game state'i etkilemez, ama replay'de aynı görünmesi için seed'leniyor.
var _visual_rng : RandomNumberGenerator = RandomNumberGenerator.new()

signal item_collected(type: int, points: int)

# [PERF] Small square texture for particle FX — generated once
static var _fx_pixel_cache  : Dictionary = {}  # Color.to_html() -> ImageTexture


func _ready() -> void:
	# Match GameManager's fixed virtual world — same space Player/Enemy
	# use, so item size/animation stays consistent across all real screen sizes.
	# Single source of truth: GameConstants.
	_vw = GameConstants.VW
	_vh = GameConstants.VH
	collision_layer = 4
	collision_mask  = 1
	# DETERMINISM FIX: pickup is handled exclusively by GameManager's
	# tick-accurate loop — _check_interactables() finds overlap with a plain
	# AABB/circle test against the player's tick position and then manually
	# calls _on_body_entered() (see GameManager._trigger_interactable() and
	# _register_interactable(), which itself does `area.monitoring = false`
	# right after every item is spawned). That means Area2D's own physics-
	# server collision detection was never actually meant to be used for
	# gameplay: it fires once per RENDERED FRAME, not once per simulation
	# tick, so it's frame-rate/frame-timing dependent and can behave
	# differently between live play and any replay or headless run.
	# Previously this connected body_entered AND left monitoring on in
	# _ready(), relying on GameManager to turn it back off a few lines later
	# in every spawn path — true today, but one forgotten `monitoring = false`
	# in a future spawn path (or any spawn order change) would silently bring
	# back frame-based, non-deterministic pickups. Defaulting monitoring off
	# and never connecting the signal removes that whole class of risk instead
	# of relying on every caller remembering to disable it.
	monitoring  = false
	monitorable = false

	# CollisionShape2D is always added — required for mechanics in headless mode
	var cs := CircleShape2D.new()
	cs.radius = int(_vw * 0.027 * 1.2)   # 1.2x bigger hitbox (user request) — easier pickup
	var col := CollisionShape2D.new()
	col.shape = cs
	add_child(col)

	add_to_group("items")

	# Do not create any visual nodes in headless mode
	if DisplayServer.get_name() == "headless":
		visible = false
		return

	# ── EVERYTHING BELOW THIS LINE IS VISUAL MODE ONLY ──
	_anim = AnimatedSprite2D.new()
	add_child(_anim)


func setup(itype: ItemType, anim_frames: Array) -> void:
	item_type = itype

	# Skip all visual setup in headless mode
	if DisplayServer.get_name() == "headless":
		if itype == ItemType.CHEST:
			for child in get_children():
				if child is CollisionShape2D and child.shape is CircleShape2D:
					child.shape.radius = int(_vw * 0.027 * 1.65)
		return

	if itype == ItemType.NIMIQ:
		if is_instance_valid(_anim):
			_anim.visible = false

		var spr := Sprite2D.new()
		if anim_frames.size() > 0 and anim_frames[0]:
			spr.texture = anim_frames[0]
		spr.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		# nimiq_hexagon_item.png = 1024x922px
		var s := (_vw * 0.0656) / 1024.0
		spr.scale = Vector2(s, s)
		spr.z_index = 1
		add_child(spr)

		spr.position.y = 0.0  # Sabit başlangıç — random offset replay görselini bozuyordu
		var bob := create_tween()
		if bob:
			bob.set_process_mode(Tween.TWEEN_PROCESS_PHYSICS)
			bob.set_loops()
			bob.tween_property(spr, "position:y", -_vh * 0.005, 0.55).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
			bob.tween_property(spr, "position:y",  _vh * 0.005, 0.55).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)

		_nimiq_spin_loop(spr, s, true)
		return

	if not is_instance_valid(_anim):
		return

	var sf := SpriteFrames.new()
	sf.add_animation("idle")
	sf.set_animation_loop("idle", true)
	var anim_speed := 12.0 if itype == ItemType.MYSTERY_BOX else 6.0
	sf.set_animation_speed("idle", anim_speed)
	for tex in anim_frames:
		if tex: sf.add_frame("idle", tex)
	_anim.sprite_frames = sf
	_anim.play("idle")
	if anim_frames.size() > 0 and anim_frames[0]:
		var tex : Texture2D = anim_frames[0]
		var md := maxf(float(tex.get_width()), float(tex.get_height()))
		if md > 0:
			_anim.scale = Vector2((_vw * 0.053) / md, (_vw * 0.053) / md)
	if itype == ItemType.GOLDEN_CARROT:
		_anim.scale *= 1.35
	elif itype == ItemType.SUPER_BOOTS:
		_anim.scale *= 1.28
	elif itype == ItemType.STAR:
		_anim.scale *= 1.48
		for child in get_children():
			if child is CollisionShape2D and child.shape is CircleShape2D:
				child.shape.radius = int(_vw * 0.027 * 1.45)
	elif itype == ItemType.CHEST:
		_anim.scale *= 2.15
		for child in get_children():
			if child is CollisionShape2D and child.shape is CircleShape2D:
				child.shape.radius = int(_vw * 0.027 * 2.05)
	var _bob_start := 0.0  # Sabit başlangıç — random offset replay görselini bozuyordu
	_anim.position.y = _bob_start
	var tw := create_tween()
	if tw:
		tw.set_process_mode(Tween.TWEEN_PROCESS_PHYSICS)
		tw.set_loops()
		tw.tween_property(_anim, "position:y", -_vh * 0.00625, 0.6).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
		tw.tween_property(_anim, "position:y",  _vh * 0.00625, 0.6).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)


# ── FIX: self + spr validity check added ──────────────────────────────────
func _nimiq_spin_loop(spr: Sprite2D, s: float, first_call: bool = false) -> void:
	if DisplayServer.get_name() == "headless":
		return
	if _collected or not is_instance_valid(self) or not is_instance_valid(spr):
		return
	var tw := create_tween()
	if not tw: return
	tw.set_process_mode(Tween.TWEEN_PROCESS_PHYSICS)
	if first_call:
		tw.tween_interval(0.4)  # Sabit başlangıç gecikmesi — randf_range(0,1.5) replay görselini bozuyordu
	tw.tween_property(spr, "scale:x", 0.0, 0.20).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN)
	tw.tween_property(spr, "scale:x", s,   0.20).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	tw.tween_interval(0.55)
	tw.tween_callback(func():
		if not _collected and is_instance_valid(self) and is_instance_valid(spr):
			_nimiq_spin_loop(spr, s)
	)
# ───────────────────────────────────────────────────────────────────────────


func _on_body_entered(body: Node) -> void:
	if _collected or not body.is_in_group("player"): return
	_collected = true

	match item_type:
		ItemType.JETPACK:       body.activate_powerup("jetpack")
		ItemType.WINGS:         body.activate_powerup("wings")
		ItemType.BUBBLE:        body.apply_shield()
		ItemType.MYSTERY_BOX:   body.open_mystery_box()
		ItemType.CARROT:        body.add_life(1)
		ItemType.GOLDEN_CARROT: body.full_heal()
		ItemType.MAGNET:
			if body.has_method("activate_magnet"): body.call("activate_magnet", 8.0)
		ItemType.SUPER_BOOTS:
			if body.has_method("activate_jump_boost"): body.call("activate_jump_boost", 8.0)
		ItemType.STAR:
			if body.has_method("activate_star"): body.call("activate_star", 6.0)
		ItemType.CHEST:
			pass # Tracked in GameManager._on_item_collected -> server grants chest!
		_: pass
	var pts : int = ITEM_POINTS.get(int(item_type), 0)
	if item_type == ItemType.NIMIQ and bool(body.get("_star_active")):
		pts *= 2
	emit_signal("item_collected", int(item_type), pts)

	if DisplayServer.get_name() != "headless":
		_spawn_collect_fx(pts, bool(body.get("_star_active")))

	queue_free()


func _spawn_collect_fx(pts: int, star_x2: bool = false) -> void:
	if DisplayServer.get_name() == "headless":
		return

	var parent := get_parent()
	if not parent: return

	var col : Color
	match item_type:
		ItemType.NIMIQ, ItemType.GOLDEN_CARROT: col = Color(1.0,  0.85, 0.1,  1.0)
		ItemType.JETPACK:                        col = Color(1.0,  0.5,  0.1,  1.0)
		ItemType.WINGS:                          col = Color(0.4,  0.8,  1.0,  1.0)
		ItemType.BUBBLE:                         col = Color(0.3,  0.9,  1.0,  1.0)
		ItemType.MAGNET:                         col = Color(1.0,  0.32, 0.42, 1.0)
		ItemType.SUPER_BOOTS:                    col = Color(1.0,  0.76, 0.18, 1.0)
		ItemType.STAR:                           col = Color(1.0,  0.92, 0.28, 1.0)
		ItemType.CHEST:                          col = Color(1.0,  0.82, 0.15, 1.0)
		_:                                       col = Color(0.5,  1.0,  0.4,  1.0)

	var px_tex := _get_fx_pixel(col)

	for i in 10:
		var p := Sprite2D.new()
		p.texture  = px_tex
		p.z_index  = 10
		parent.add_child(p)
		p.global_position = global_position
		var angle := (float(i) / 10.0) * TAU + _visual_rng.randf_range(-0.3, 0.3)
		var speed := _visual_rng.randf_range(_vw * 0.117, _vw * 0.267)
		var vel   := Vector2(cos(angle), sin(angle)) * speed
		var dur   := _visual_rng.randf_range(0.25, 0.45)
		var tw    := p.create_tween()
		if tw:
			tw.set_process_mode(Tween.TWEEN_PROCESS_PHYSICS)
			tw.tween_property(p, "global_position", p.global_position + vel * dur, dur).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
			tw.parallel().tween_property(p, "scale", Vector2(2.0, 2.0), dur * 0.6)
			tw.parallel().tween_property(p, "modulate:a", 0.0, dur)
			tw.tween_callback(func(): if is_instance_valid(p): p.queue_free())

	var ring := Sprite2D.new()
	var ring_sz := int(_vw * 0.08)
	ring.texture = _get_ring_tex(col, ring_sz)
	ring.z_index = 9
	ring.modulate = col
	parent.add_child(ring)
	ring.global_position = global_position
	var rtw := ring.create_tween()
	if rtw:
		rtw.set_process_mode(Tween.TWEEN_PROCESS_PHYSICS)
		rtw.tween_property(ring, "scale", Vector2(2.8, 2.8), 0.30).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
		rtw.parallel().tween_property(ring, "modulate:a", 0.0, 0.30)
		rtw.tween_callback(func(): if is_instance_valid(ring): ring.queue_free())

	var popup_txt := ""
	if item_type == ItemType.GOLDEN_CARROT: popup_txt = "FULL HP!"
	elif item_type == ItemType.MAGNET: popup_txt = "MAGNET!"
	elif item_type == ItemType.SUPER_BOOTS: popup_txt = "SUPER JUMP!"
	elif item_type == ItemType.STAR: popup_txt = "STAR POWER! 2x COINS!"
	elif item_type == ItemType.CHEST: popup_txt = "+1 CHEST!"
	elif item_type == ItemType.NIMIQ and star_x2: popup_txt = "+2 (2x!)"
	elif pts > 0: popup_txt = "+%d" % pts

	if popup_txt != "":
		var lbl := Label.new()
		lbl.text = popup_txt
		lbl.z_index = 15
		lbl.add_theme_font_size_override("font_size", int(_vw * 0.033))
		lbl.add_theme_color_override("font_color", col)
		parent.add_child(lbl)
		lbl.global_position = global_position + Vector2(-_vw * 0.055, -_vh * 0.03)
		var ltw := lbl.create_tween()
		if ltw:
			ltw.set_process_mode(Tween.TWEEN_PROCESS_PHYSICS)
			ltw.tween_property(lbl, "global_position", lbl.global_position + Vector2(0, -_vh * 0.056), 0.55).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
			ltw.parallel().tween_property(lbl, "modulate:a", 0.0, 0.55).set_delay(0.25)
			ltw.tween_callback(func(): if is_instance_valid(lbl): lbl.queue_free())


# [PERF] Single pixel FX texture — generated once per color
func _get_fx_pixel(col: Color) -> ImageTexture:
	if DisplayServer.get_name() == "headless":
		return null
	var key := col.to_html()
	if _fx_pixel_cache.has(key):
		return _fx_pixel_cache[key]
	var img := Image.create(6, 6, false, Image.FORMAT_RGBA8)
	img.fill(col)
	var t := ImageTexture.create_from_image(img)
	_fx_pixel_cache[key] = t
	return t


# [PERF] Ring texture cache — do not regenerate for the same color
static var _ring_tex_cache : Dictionary = {}

func _get_ring_tex(col: Color, ring_sz: int) -> ImageTexture:
	if DisplayServer.get_name() == "headless":
		return null
	var key := "%s_%d" % [col.to_html(), ring_sz]
	if _ring_tex_cache.has(key):
		return _ring_tex_cache[key]
	var ring_img := Image.create(ring_sz, ring_sz, false, Image.FORMAT_RGBA8)
	for rx in ring_sz:
		for ry in ring_sz:
			var dx := rx - ring_sz * 0.5
			var dy := ry - ring_sz * 0.5
			var d  := sqrt(dx*dx + dy*dy)
			var a  := clampf(1.0 - abs(d - ring_sz * 0.417) / (ring_sz * 0.083), 0.0, 1.0)
			ring_img.set_pixel(rx, ry, Color(col.r, col.g, col.b, a * 0.85))
	var t := ImageTexture.create_from_image(ring_img)
	_ring_tex_cache[key] = t
	return t
