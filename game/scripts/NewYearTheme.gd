extends RefCounted
class_name NewYearTheme

# ═══════════════════════════════════════════════════════════════════════════
#  NewYearTheme.gd — Ultra-Lightweight Kenney-Native Winter Holiday Theme
#  Strictly client-visual only (never alters physics, RNG, or replay stream).
#  Performance architecture:
#    - Backdrop    : Baked once on resize into a single SubViewport texture
#                    (UPDATE_ONCE) -> 22+ overlapping alpha quads become ONE
#                    opaque full-screen draw call (1x fill-rate, 0 CPU/frame).
#    - SnowOverlay : 26 flakes drawn with ONE cached 16x16 soft-dot texture
#                    (single batched draw call, 0 draw_circle tessellation),
#                    throttled to 30 FPS and auto-paused when hidden.
#    - Garland     : Static pine/bow child drawn ONCE on resize + lightweight
#                    12 FPS bulb glow overlay using cached soft-dot texture;
#                    checks is_visible_in_tree() so 0 cost during gameplay.
# ═══════════════════════════════════════════════════════════════════════════

static var enabled : bool = true

static var _soft_dot_tex : ImageTexture = null

static func _get_soft_dot_tex() -> ImageTexture:
	if _soft_dot_tex != null:
		return _soft_dot_tex
	if DisplayServer.get_name() == "headless":
		return null
	const SZ := 16
	var img := Image.create(SZ, SZ, false, Image.FORMAT_RGBA8)
	var c := (SZ - 1) * 0.5
	var r := SZ * 0.5
	for y in SZ:
		for x in SZ:
			var dx := float(x) - c
			var dy := float(y) - c
			var d := sqrt(dx * dx + dy * dy) / r
			if d >= 1.0:
				img.set_pixel(x, y, Color(1.0, 1.0, 1.0, 0.0))
			else:
				var a := 1.0 - smoothstep(0.45, 1.0, d)
				img.set_pixel(x, y, Color(1.0, 1.0, 1.0, a))
	_soft_dot_tex = ImageTexture.create_from_image(img)
	return _soft_dot_tex


# ───────────────────────────────────────────────────────────────────────────
#  1. BAKED KENNEY WINTER VILLAGE BACKDROP (CanvasLayer -10, 1 Draw Call)
# ───────────────────────────────────────────────────────────────────────────
class Backdrop extends Control:
	const _ELEM_DIR := "res://assets/backgrounds/Backgrounds/Elements/"
	const _PNG_DIR  := "res://assets/backgrounds/PNG/Default/"
	const _GPU_MAX_DIM := 2048

	# Static sky gradient + crisp pastel stars (baked once inside SubViewport)
	class _SkyCanvas extends Control:
		var _stars : Array[Vector3] = []

		func _init() -> void:
			mouse_filter = Control.MOUSE_FILTER_IGNORE
			set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
			var rng := RandomNumberGenerator.new()
			rng.seed = 20270101
			for _i in 24:
				_stars.append(Vector3(
					rng.randf_range(0.05, 0.95),
					rng.randf_range(0.03, 0.44),
					rng.randf_range(1.1, 2.2)
				))

		func _draw() -> void:
			var w : float = size.x
			var h : float = size.y
			if w <= 2.0 or h <= 2.0:
				return
			var stops_y : Array[float] = [0.0, 0.34, 0.64, 1.0]
			var stops_c : Array[Color] = [
				Color(0.14, 0.28, 0.48, 1.0),  # crisp Nordic evening blue
				Color(0.24, 0.44, 0.68, 1.0),  # soft winter sky blue
				Color(0.48, 0.72, 0.89, 1.0),  # pastel frost horizon
				Color(0.84, 0.94, 0.99, 1.0),  # snow glow base
			]
			for i in range(stops_y.size() - 1):
				var y0 : float = stops_y[i] * h
				var y1 : float = stops_y[i + 1] * h
				var c0 : Color = stops_c[i]
				var c1 : Color = stops_c[i + 1]
				draw_polygon(
					PackedVector2Array([Vector2(0.0, y0), Vector2(w, y0), Vector2(w, y1), Vector2(0.0, y1)]),
					PackedColorArray([c0, c0, c1, c1])
				)
			var dot_tex := NewYearTheme._get_soft_dot_tex()
			var star_col := Color(0.98, 0.98, 0.92, 0.82)
			var res_mul : float = maxf(1.0, minf(w, h) / 600.0)
			for st in _stars:
				var pos := Vector2(st.x * w, st.y * h)
				var rad : float = st.z * 1.35 * res_mul
				if dot_tex != null:
					draw_texture_rect(dot_tex, Rect2(pos.x - rad, pos.y - rad, rad * 2.0, rad * 2.0), false, star_col)
				else:
					draw_circle(pos, st.z * res_mul, star_col)

	var _sprites  : Array[Dictionary] = []
	var _sub_vp   : SubViewport = null
	var _stage    : Control = null
	var _out_rect : TextureRect = null
	var _baked_sz : Vector2i = Vector2i.ZERO
	var _bake_pending : bool = false

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		clip_contents = true

		# Off-screen SubViewport that renders the layered winter village ONCE per resize
		_sub_vp = SubViewport.new()
		_sub_vp.disable_3d = true
		_sub_vp.transparent_bg = false
		_sub_vp.gui_disable_input = true
		_sub_vp.handle_input_locally = false
		_sub_vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_LINEAR
		_sub_vp.render_target_clear_mode = SubViewport.CLEAR_MODE_ONCE
		_sub_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
		_sub_vp.size = Vector2i(360, 640)
		add_child(_sub_vp)

		_stage = Control.new()
		_stage.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_stage.position = Vector2.ZERO
		_stage.size = Vector2(360.0, 640.0)
		_sub_vp.add_child(_stage)

		# Layer 0: Static winter twilight sky gradient + stars
		_stage.add_child(_SkyCanvas.new())

		# Layer 1: Kenney crescent moon & soft winter clouds in upper sky
		_add_prop(_PNG_DIR + "moon.png",   0.83, 0.135, 0.125, Color(1.0, 0.98, 0.88, 0.95), false)
		_add_prop(_PNG_DIR + "cloud1.png", 0.20, 0.25,  0.28,  Color(0.84, 0.93, 1.0, 0.30), false)
		_add_prop(_PNG_DIR + "cloud2.png", 0.78, 0.32,  0.24,  Color(0.84, 0.93, 1.0, 0.26), false)

		# Layer 2: Soft Kenney horizon cloud band
		_add_band(_ELEM_DIR + "cloudLayer1.png", 0.50, 0.30, Color(0.76, 0.89, 0.98, 0.42))

		# Layer 3: Kenney snowy alpine mountain range
		_add_band(_ELEM_DIR + "mountains.png", 0.56, 0.32, Color(0.42, 0.65, 0.84, 0.92))

		# Layer 4: Back-row Kenney snowy hills
		_add_band(_ELEM_DIR + "hills.png", 0.68, 0.34, Color(0.74, 0.89, 0.98, 0.96))

		# Layer 5: Distant frost-tinted Kenney pines perched along the back snow ridge
		_add_prop(_PNG_DIR + "treePineFrozen.png", 0.08, 0.745, 0.12, Color(0.74, 0.88, 0.98, 0.92), true)
		_add_prop(_PNG_DIR + "treeLongSnow.png",   0.26, 0.750, 0.10, Color(0.76, 0.90, 0.98, 0.90), true)
		_add_prop(_PNG_DIR + "treePineFrozen.png", 0.54, 0.740, 0.11, Color(0.74, 0.88, 0.98, 0.90), true)
		_add_prop(_PNG_DIR + "treePineFrozen.png", 0.76, 0.748, 0.12, Color(0.74, 0.88, 0.98, 0.92), true)
		_add_prop(_PNG_DIR + "treeLongSnow.png",   0.93, 0.745, 0.11, Color(0.76, 0.90, 0.98, 0.90), true)

		# Layer 6: Cozy Kenney winter cabins + snow-covered pine trees in the midground
		_add_cabin(_PNG_DIR + "house1.png", 0.23, 0.835, 0.19, true)
		_add_cabin(_PNG_DIR + "house2.png", 0.78, 0.845, 0.21, false)

		_add_prop(_PNG_DIR + "treePineSnow.png", 0.07, 0.865, 0.165, Color(0.92, 0.97, 1.0, 1.0), true)
		_add_prop(_PNG_DIR + "treeSnow.png",     0.38, 0.855, 0.135, Color(0.90, 0.96, 1.0, 1.0), true)
		_add_prop(_PNG_DIR + "treePineSnow.png", 0.62, 0.860, 0.150, Color(0.92, 0.97, 1.0, 1.0), true)
		_add_prop(_PNG_DIR + "treePineSnow.png", 0.94, 0.870, 0.175, Color(0.92, 0.97, 1.0, 1.0), true)

		# Layer 7: Clean Kenney snow ground foreground at bottom edge
		_add_band(_ELEM_DIR + "groundLayer1.png", 0.845, 0.20, Color(0.93, 0.98, 1.0, 1.0))

		# Single full-screen TextureRect displaying the baked SubViewport output
		_out_rect = TextureRect.new()
		_out_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_out_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_out_rect.stretch_mode = TextureRect.STRETCH_SCALE
		_out_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_out_rect.texture = _sub_vp.get_texture()
		add_child(_out_rect)

	func _load_tex(path: String) -> Texture2D:
		if ResourceLoader.exists(path):
			return load(path) as Texture2D
		return null

	func _add_band(path: String, top_ratio: float, height_ratio: float, tint: Color) -> void:
		var tex := _load_tex(path)
		if tex == null:
			return
		var tr := TextureRect.new()
		tr.texture = tex
		tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
		tr.modulate = tint
		tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_stage.add_child(tr)
		_sprites.append({
			"node": tr,
			"kind": "band",
			"top": top_ratio,
			"h": height_ratio,
		})

	func _add_prop(path: String, cx_ratio: float, y_ratio: float, width_ratio: float, tint: Color, anchor_bottom: bool) -> void:
		var tex := _load_tex(path)
		if tex == null:
			return
		var tr := TextureRect.new()
		tr.texture = tex
		tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		tr.modulate = tint
		tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_stage.add_child(tr)
		var aspect : float = float(tex.get_height()) / maxf(1.0, float(tex.get_width()))
		_sprites.append({
			"node": tr,
			"kind": "prop",
			"cx": cx_ratio,
			"y": y_ratio,
			"w": width_ratio,
			"aspect": aspect,
			"anchor_bottom": anchor_bottom,
		})

	func _add_cabin(path: String, cx_ratio: float, y_ratio: float, width_ratio: float, is_tall: bool) -> void:
		var tex := _load_tex(path)
		if tex == null:
			return
		var holder := Control.new()
		holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_stage.add_child(holder)

		var tr := TextureRect.new()
		tr.texture = tex
		tr.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tr.stretch_mode = TextureRect.STRETCH_SCALE
		tr.modulate = Color(0.86, 0.93, 1.0, 1.0)
		tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
		holder.add_child(tr)

		if is_tall:
			_add_win_glow(holder, 0.35, 0.74, 0.055, 0.14)
		else:
			_add_win_glow(holder, 0.19, 0.73, 0.065, 0.16)
			_add_win_glow(holder, 0.33, 0.73, 0.065, 0.16)

		var aspect : float = float(tex.get_height()) / maxf(1.0, float(tex.get_width()))
		_sprites.append({
			"node": holder,
			"kind": "prop",
			"cx": cx_ratio,
			"y": y_ratio,
			"w": width_ratio,
			"aspect": aspect,
			"anchor_bottom": true,
		})

	func _add_win_glow(parent: Control, ax: float, ay: float, aw: float, ah: float) -> void:
		var glow := ColorRect.new()
		glow.color = Color(1.0, 0.86, 0.44, 0.92)
		glow.anchor_left = ax
		glow.anchor_top = ay
		glow.anchor_right = ax + aw
		glow.anchor_bottom = ay + ah
		glow.offset_left = 0.0
		glow.offset_top = 0.0
		glow.offset_right = 0.0
		glow.offset_bottom = 0.0
		glow.mouse_filter = Control.MOUSE_FILTER_IGNORE
		parent.add_child(glow)

	func _notification(what: int) -> void:
		if what == NOTIFICATION_RESIZED or what == NOTIFICATION_READY or what == NOTIFICATION_VISIBILITY_CHANGED:
			if visible:
				_schedule_bake()

	func _schedule_bake() -> void:
		if _bake_pending:
			return
		_bake_pending = true
		call_deferred("_layout_and_bake")

	func _layout_and_bake() -> void:
		_bake_pending = false
		if not visible or not is_instance_valid(_sub_vp) or not is_instance_valid(_stage):
			return
		var w : float = size.x
		var h : float = size.y
		if w <= 2.0 or h <= 2.0:
			return
		# Bake at FULL native display pixel resolution (no pixel reduction/blur!)
		# while keeping the single-draw-call UPDATE_ONCE performance win.
		var px_scale := Vector2.ONE
		var vp := get_viewport()
		if is_instance_valid(vp):
			var sc := vp.get_final_transform().get_scale()
			px_scale = Vector2(maxf(1.0, absf(sc.x)), maxf(1.0, absf(sc.y)))
		var raw_w : float = w * px_scale.x
		var raw_h : float = h * px_scale.y
		var cap_f : float = minf(1.0, minf(float(_GPU_MAX_DIM) / maxf(1.0, raw_w), float(_GPU_MAX_DIM) / maxf(1.0, raw_h)))
		var bw : int = maxi(64, int(round(raw_w * cap_f)))
		var bh : int = maxi(64, int(round(raw_h * cap_f)))
		var target_sz := Vector2i(bw, bh)
		if target_sz == _baked_sz:
			return
		_baked_sz = target_sz
		_sub_vp.size = target_sz
		_stage.position = Vector2.ZERO
		_stage.size = Vector2(float(bw), float(bh))

		var fw := float(bw)
		var fh := float(bh)
		var ref_w : float = minf(fw, fh * 0.62)
		for entry in _sprites:
			var ctrl : Control = entry["node"]
			if not is_instance_valid(ctrl):
				continue
			if entry["kind"] == "band":
				var by : float = float(entry["top"]) * fh
				var bhh : float = float(entry["h"]) * fh
				ctrl.position = Vector2(0.0, by)
				ctrl.size = Vector2(fw, bhh)
			else:
				var pw : float = float(entry["w"]) * ref_w
				var ph : float = pw * float(entry["aspect"])
				var px : float = float(entry["cx"]) * fw - pw * 0.5
				var py : float = float(entry["y"]) * fh - (ph if bool(entry["anchor_bottom"]) else ph * 0.5)
				ctrl.position = Vector2(px, py)
				ctrl.size = Vector2(pw, ph)

		# Render the SubViewport once on the GPU; afterwards it stays static (0 overdraw!)
		_sub_vp.render_target_clear_mode = SubViewport.CLEAR_MODE_ONCE
		_sub_vp.render_target_update_mode = SubViewport.UPDATE_ONCE


# ───────────────────────────────────────────────────────────────────────────
#  2. BATCHED GENTLE SNOWFALL OVERLAY (1 draw call, 30 FPS, auto-paused)
# ───────────────────────────────────────────────────────────────────────────
class SnowOverlay extends Control:
	const FLAKE_COUNT := 24
	const STEP_SEC    := 1.0 / 30.0
	var _t   : float = 0.0
	var _acc : float = 0.0
	var _fx  : PackedFloat32Array = PackedFloat32Array()
	var _fy  : PackedFloat32Array = PackedFloat32Array()
	var _fr  : PackedFloat32Array = PackedFloat32Array()
	var _fs  : PackedFloat32Array = PackedFloat32Array()
	var _fp  : PackedFloat32Array = PackedFloat32Array()
	var _fa  : PackedFloat32Array = PackedFloat32Array()
	var _dot_tex : ImageTexture = null

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_fx.resize(FLAKE_COUNT)
		_fy.resize(FLAKE_COUNT)
		_fr.resize(FLAKE_COUNT)
		_fs.resize(FLAKE_COUNT)
		_fp.resize(FLAKE_COUNT)
		_fa.resize(FLAKE_COUNT)
		var rng := RandomNumberGenerator.new()
		rng.seed = 20271231
		for i in FLAKE_COUNT:
			_fx[i] = rng.randf()
			_fy[i] = rng.randf()
			_fp[i] = rng.randf_range(0.0, TAU)
			if i % 2 == 0:
				_fr[i] = rng.randf_range(1.8, 2.7)
				_fs[i] = rng.randf_range(0.036, 0.058)
				_fa[i] = rng.randf_range(0.42, 0.65)
			else:
				_fr[i] = rng.randf_range(2.8, 4.0)
				_fs[i] = rng.randf_range(0.060, 0.088)
				_fa[i] = rng.randf_range(0.55, 0.78)

	func _ready() -> void:
		_dot_tex = NewYearTheme._get_soft_dot_tex()
		set_process(visible)

	func _notification(what: int) -> void:
		if what == NOTIFICATION_VISIBILITY_CHANGED:
			set_process(visible)

	func trigger_celebration() -> void:
		pass

	func _process(delta: float) -> void:
		if not visible:
			set_process(false)
			return
		_acc += minf(delta, 0.05)
		if _acc < STEP_SEC:
			return
		var dt : float = _acc
		_acc = 0.0
		_t += dt
		for i in FLAKE_COUNT:
			var ny : float = _fy[i] + _fs[i] * dt
			var nx : float = _fx[i] + (sin(_t + _fp[i]) * 0.014 + 0.005) * dt
			if ny > 1.03:
				ny = -0.03
				nx = fposmod(nx + 0.19, 1.0)
			if nx > 1.03:
				nx -= 1.06
			elif nx < -0.03:
				nx += 1.06
			_fx[i] = nx
			_fy[i] = ny
		queue_redraw()

	func _draw() -> void:
		var w : float = size.x
		var h : float = size.y
		if w <= 2.0 or h <= 2.0:
			return
		if _dot_tex == null:
			_dot_tex = NewYearTheme._get_soft_dot_tex()
		if _dot_tex != null:
			for i in FLAKE_COUNT:
				var r : float = _fr[i]
				var d : float = r * 2.0
				draw_texture_rect(
					_dot_tex,
					Rect2(_fx[i] * w - r, _fy[i] * h - r, d, d),
					false,
					Color(1.0, 1.0, 1.0, _fa[i])
				)
		else:
			for i in FLAKE_COUNT:
				draw_circle(Vector2(_fx[i] * w, _fy[i] * h), _fr[i], Color(1.0, 1.0, 1.0, _fa[i]))


# ───────────────────────────────────────────────────────────────────────────
#  3. LOBBY EVERGREEN PINE GARLAND & FAIRY LIGHTS
#     Static pine/cord/bow child drawn ONCE on resize; only tiny fairy-light
#     bulbs update at 12 FPS via batched texture quads, and pause when hidden!
# ───────────────────────────────────────────────────────────────────────────
class Garland extends Control:
	const BULB_STEP_SEC := 1.0 / 12.0

	class _StaticPine extends Control:
		func _init() -> void:
			mouse_filter = Control.MOUSE_FILTER_IGNORE
			set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

		func _draw() -> void:
			var w : float = size.x
			var h : float = size.y
			if w <= 10.0:
				return
			var sag_y : float = minf(h * 0.42, 30.0)
			var wire_pts := PackedVector2Array()
			var segs : int = 26
			for i in segs + 1:
				var f : float = float(i) / float(segs)
				var local_f : float = f * 2.0 if f < 0.5 else (f - 0.5) * 2.0
				var sag : float = sin(local_f * PI) * sag_y
				wire_pts.append(Vector2(f * w, 5.0 + sag))

			var dot_tex := NewYearTheme._get_soft_dot_tex()
			for i in wire_pts.size():
				var pt : Vector2 = wire_pts[i]
				var r_bough : float = 8.4 + 2.2 * sin(float(i) * 1.4)
				if dot_tex != null:
					var d1 := r_bough * 2.1
					var d2 := r_bough * 1.38
					draw_texture_rect(dot_tex, Rect2(pt.x - d1 * 0.5, pt.y + 2.0 - d1 * 0.5, d1, d1), false, Color(0.07, 0.34, 0.25, 0.96))
					draw_texture_rect(dot_tex, Rect2(pt.x - d2 * 0.5, pt.y - 1.0 - d2 * 0.5, d2, d2), false, Color(0.11, 0.52, 0.38, 0.94))
					if i % 3 == 0:
						draw_texture_rect(dot_tex, Rect2(pt.x - 1.5, pt.y - 7.0, 6.0, 6.0), false, Color(0.95, 0.99, 1.0, 0.88))
				else:
					draw_circle(pt + Vector2(0.0, 2.0), r_bough, Color(0.07, 0.34, 0.25, 0.94))
					draw_circle(pt + Vector2(0.0, -1.0), r_bough * 0.65, Color(0.11, 0.52, 0.38, 0.92))

			draw_polyline(wire_pts, Color(0.05, 0.22, 0.16, 0.95), 2.0, false)

			# Cute red bow + golden bells at center-top (x = 0.5*w)
			var cx : float = w * 0.5
			var cy : float = 10.0
			var bow_l := PackedVector2Array([
				Vector2(cx, cy), Vector2(cx - 15.0, cy - 7.5), Vector2(cx - 13.0, cy + 6.5)
			])
			var bow_r := PackedVector2Array([
				Vector2(cx, cy), Vector2(cx + 15.0, cy - 7.5), Vector2(cx + 13.0, cy + 6.5)
			])
			draw_colored_polygon(bow_l, Color(0.86, 0.14, 0.18))
			draw_colored_polygon(bow_r, Color(0.86, 0.14, 0.18))
			draw_line(Vector2(cx - 3.0, cy + 3.0), Vector2(cx - 9.5, cy + 16.0), Color(0.76, 0.11, 0.16), 3.2, false)
			draw_line(Vector2(cx + 3.0, cy + 3.0), Vector2(cx + 9.5, cy + 16.0), Color(0.76, 0.11, 0.16), 3.2, false)
			if dot_tex != null:
				draw_texture_rect(dot_tex, Rect2(cx - 5.2, cy - 5.2, 10.4, 10.4), false, Color(0.95, 0.22, 0.24, 1.0))
				draw_texture_rect(dot_tex, Rect2(cx - 6.8, cy + 3.8, 6.8, 6.8), false, Color(1.0, 0.82, 0.24, 1.0))
				draw_texture_rect(dot_tex, Rect2(cx + 0.0, cy + 3.8, 6.8, 6.8), false, Color(1.0, 0.82, 0.24, 1.0))
			else:
				draw_circle(Vector2(cx, cy), 4.6, Color(0.95, 0.22, 0.24))
				draw_circle(Vector2(cx - 3.4, cy + 7.2), 3.0, Color(1.0, 0.82, 0.24))
				draw_circle(Vector2(cx + 3.4, cy + 7.2), 3.0, Color(1.0, 0.82, 0.24))

	class _FairyBulbs extends Control:
		var anim_t : float = 0.0
		var _bulb_pts : PackedVector2Array = PackedVector2Array()
		var _cached_sz : Vector2 = Vector2.ZERO
		const _BULB_COLS : Array[Color] = [
			Color(1.00, 0.82, 0.26),  # warm gold
			Color(0.96, 0.26, 0.28),  # cranberry red
			Color(0.45, 0.86, 1.00),  # frost cyan
			Color(0.32, 0.88, 0.48),  # holiday emerald
		]

		func _init() -> void:
			mouse_filter = Control.MOUSE_FILTER_IGNORE
			set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

		func _rebuild_pts() -> void:
			_cached_sz = size
			_bulb_pts.clear()
			var w : float = size.x
			var h : float = size.y
			if w <= 10.0:
				return
			var sag_y : float = minf(h * 0.42, 30.0)
			const SEGS := 26
			for bi in range(2, SEGS, 2):
				var f : float = float(bi) / float(SEGS)
				var local_f : float = f * 2.0 if f < 0.5 else (f - 0.5) * 2.0
				var sag : float = sin(local_f * PI) * sag_y
				_bulb_pts.append(Vector2(f * w, 11.0 + sag))

		func _draw() -> void:
			if size != _cached_sz:
				_rebuild_pts()
			if _bulb_pts.is_empty():
				return
			var dot_tex := NewYearTheme._get_soft_dot_tex()
			if dot_tex == null:
				return
			for idx in _bulb_pts.size():
				var bp : Vector2 = _bulb_pts[idx]
				var bc : Color = _BULB_COLS[idx % _BULB_COLS.size()]
				var pulse : float = 0.72 + 0.28 * sin(anim_t * 2.4 + float(idx) * 1.7)
				var halo_r : float = 9.0 * pulse
				draw_texture_rect(dot_tex, Rect2(bp.x - halo_r, bp.y - halo_r, halo_r * 2.0, halo_r * 2.0), false, Color(bc.r, bc.g, bc.b, 0.26 * pulse))
				draw_texture_rect(dot_tex, Rect2(bp.x - 4.4, bp.y - 4.4, 8.8, 8.8), false, Color(bc.r, bc.g, bc.b, 0.98))
				draw_texture_rect(dot_tex, Rect2(bp.x - 2.4, bp.y - 2.4, 3.2, 3.2), false, Color(1.0, 1.0, 0.96, 0.85))

	var _t     : float = 0.0
	var _acc   : float = 0.0
	var _bulbs : _FairyBulbs = null

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		set_anchors_preset(Control.PRESET_TOP_WIDE)
		offset_top = 0
		offset_bottom = 68
		add_child(_StaticPine.new())
		_bulbs = _FairyBulbs.new()
		add_child(_bulbs)

	func _ready() -> void:
		set_process(visible)

	func _notification(what: int) -> void:
		if what == NOTIFICATION_VISIBILITY_CHANGED:
			set_process(visible)

	func _process(delta: float) -> void:
		if not visible or not is_visible_in_tree():
			return
		_acc += minf(delta, 0.05)
		if _acc < BULB_STEP_SEC:
			return
		_t += _acc
		_acc = 0.0
		if is_instance_valid(_bulbs):
			_bulbs.anim_t = _t
			_bulbs.queue_redraw()
