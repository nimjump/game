extends RefCounted
class_name NewYearTheme

# ═══════════════════════════════════════════════════════════════════════════
#  NewYearTheme.gd — Lightweight Kenney-Native Winter Holiday Theme
#  Strictly client-visual only (never alters physics, RNG, or replay stream).
#  Built 100% from the project's existing Kenney background & environment
#  sprites so the art style matches seamlessly with near-zero CPU overhead:
#    - Backdrop    (static layered Kenney winter evening sky, moon, clouds,
#                   mountains, hills, snow-tipped pines & cozy cabins — ZERO _process)
#    - SnowOverlay (gentle 26-flake lightweight snowfall)
#    - SantaHat    (snugly fitted cartoon Santa hat for the hero)
# ═══════════════════════════════════════════════════════════════════════════

static var enabled : bool = true


# ───────────────────────────────────────────────────────────────────────────
#  1. STATIC KENNEY WINTER VILLAGE BACKDROP (CanvasLayer -10, ZERO _process)
# ───────────────────────────────────────────────────────────────────────────
class Backdrop extends Control:
	const _ELEM_DIR := "res://assets/backgrounds/Backgrounds/Elements/"
	const _PNG_DIR  := "res://assets/backgrounds/PNG/Default/"

	# Static sky gradient + tiny twinkling-free pastel stars (redrawn ONLY on resize)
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
			# Soft storybook Kenney winter twilight palette (bright enough to stay cute & cheerful)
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
			# Crisp delicate static stars in upper winter sky
			for st in _stars:
				var pos := Vector2(st.x * w, st.y * h)
				draw_circle(pos, st.z, Color(0.98, 0.98, 0.92, 0.78))

	var _sprites : Array[Dictionary] = []

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		clip_contents = true

		# Layer 0: Static winter twilight sky gradient + stars
		add_child(_SkyCanvas.new())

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
		add_child(tr)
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
		add_child(tr)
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
		add_child(holder)

		var tr := TextureRect.new()
		tr.texture = tex
		tr.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tr.stretch_mode = TextureRect.STRETCH_SCALE
		tr.modulate = Color(0.86, 0.93, 1.0, 1.0)
		tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
		holder.add_child(tr)

		# Subtle warm golden glow inside the Kenney cabin windows (pure static ColorRect)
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
		if what == NOTIFICATION_RESIZED or what == NOTIFICATION_READY:
			_layout()

	func _layout() -> void:
		var w : float = size.x
		var h : float = size.y
		if w <= 2.0 or h <= 2.0:
			return
		var ref_w : float = minf(w, h * 0.62)
		for entry in _sprites:
			var ctrl : Control = entry["node"]
			if not is_instance_valid(ctrl):
				continue
			if entry["kind"] == "band":
				var by : float = float(entry["top"]) * h
				var bh : float = float(entry["h"]) * h
				ctrl.position = Vector2(0.0, by)
				ctrl.size = Vector2(w, bh)
			else:
				var pw : float = float(entry["w"]) * ref_w
				var ph : float = pw * float(entry["aspect"])
				var px : float = float(entry["cx"]) * w - pw * 0.5
				var py : float = float(entry["y"]) * h - (ph if bool(entry["anchor_bottom"]) else ph * 0.5)
				ctrl.position = Vector2(px, py)
				ctrl.size = Vector2(pw, ph)


# ───────────────────────────────────────────────────────────────────────────
#  2. LIGHTWEIGHT GENTLE SNOWFALL OVERLAY (zero-GC fixed pool, 26 flakes)
# ───────────────────────────────────────────────────────────────────────────
class SnowOverlay extends Control:
	const FLAKE_COUNT := 26
	var _t : float = 0.0
	var _fx : PackedFloat32Array = PackedFloat32Array()
	var _fy : PackedFloat32Array = PackedFloat32Array()
	var _fr : PackedFloat32Array = PackedFloat32Array()
	var _fs : PackedFloat32Array = PackedFloat32Array()
	var _fp : PackedFloat32Array = PackedFloat32Array()
	var _fa : PackedFloat32Array = PackedFloat32Array()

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
				_fr[i] = rng.randf_range(1.6, 2.5)
				_fs[i] = rng.randf_range(0.036, 0.058)
				_fa[i] = rng.randf_range(0.42, 0.65)
			else:
				_fr[i] = rng.randf_range(2.6, 3.8)
				_fs[i] = rng.randf_range(0.060, 0.088)
				_fa[i] = rng.randf_range(0.55, 0.78)

	func trigger_celebration() -> void:
		pass

	func _process(delta: float) -> void:
		if not visible:
			return
		var dt : float = minf(delta, 0.05)
		_t += dt
		for i in FLAKE_COUNT:
			var ny : float = _fy[i] + _fs[i] * dt
			var nx : float = _fx[i] + (sin(_t * 1.0 + _fp[i]) * 0.014 + 0.005) * dt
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
		for i in FLAKE_COUNT:
			draw_circle(Vector2(_fx[i] * w, _fy[i] * h), _fr[i], Color(1.0, 1.0, 1.0, _fa[i]))


# ───────────────────────────────────────────────────────────────────────────
#  3. LOBBY EVERGREEN PINE GARLAND & FAIRY LIGHTS (top margin accent above logo)
# ───────────────────────────────────────────────────────────────────────────
class Garland extends Control:
	var _t : float = 0.0

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		set_anchors_preset(Control.PRESET_TOP_WIDE)
		offset_top = 0
		offset_bottom = 68

	func _process(delta: float) -> void:
		if not visible:
			return
		_t += minf(delta, 0.05)
		queue_redraw()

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
			# Two gentle swags meeting at center top (0.5)
			var local_f : float = f * 2.0 if f < 0.5 else (f - 0.5) * 2.0
			var sag : float = sin(local_f * PI) * sag_y
			wire_pts.append(Vector2(f * w, 5.0 + sag))

		# Pine needle bough clusters along the garland curve (matches Kenney turquoise-pine palette)
		for i in range(0, wire_pts.size(), 1):
			var pt : Vector2 = wire_pts[i]
			var r_bough : float = 8.0 + 2.2 * sin(float(i) * 1.4)
			draw_circle(pt + Vector2(0.0, 2.0), r_bough, Color(0.07, 0.34, 0.25, 0.94))
			draw_circle(pt + Vector2(0.0, -1.0), r_bough * 0.65, Color(0.11, 0.52, 0.38, 0.92))
			if i % 3 == 0:
				# Tiny snow dusting on pine bough
				draw_circle(pt + Vector2(1.5, -4.0), 2.8, Color(0.95, 0.99, 1.0, 0.85))

		# Subtle dark pine cord
		draw_polyline(wire_pts, Color(0.05, 0.22, 0.16, 0.95), 2.0, true)

		# Alternating warmly glowing fairy lights
		var bulb_cols : Array[Color] = [
			Color(1.00, 0.82, 0.26),  # warm gold
			Color(0.96, 0.26, 0.28),  # cranberry red
			Color(0.45, 0.86, 1.00),  # frost cyan
			Color(0.32, 0.88, 0.48),  # holiday emerald
		]
		for bi in range(2, wire_pts.size() - 1, 2):
			var bp : Vector2 = wire_pts[bi] + Vector2(0.0, 6.0)
			var bc : Color = bulb_cols[(bi / 2) % bulb_cols.size()]
			var pulse : float = 0.72 + 0.28 * sin(_t * 2.4 + float(bi) * 0.85)
			draw_circle(bp, 8.5 * pulse, Color(bc.r, bc.g, bc.b, 0.22 * pulse))
			draw_circle(bp, 4.0, Color(bc.r, bc.g, bc.b, 0.96))
			draw_circle(bp + Vector2(-1.0, -1.0), 1.4, Color(1.0, 1.0, 0.96, 0.85))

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
		draw_line(Vector2(cx - 3.0, cy + 3.0), Vector2(cx - 9.5, cy + 16.0), Color(0.76, 0.11, 0.16), 3.2, true)
		draw_line(Vector2(cx + 3.0, cy + 3.0), Vector2(cx + 9.5, cy + 16.0), Color(0.76, 0.11, 0.16), 3.2, true)
		draw_circle(Vector2(cx, cy), 4.6, Color(0.95, 0.22, 0.24))
		draw_circle(Vector2(cx - 3.4, cy + 7.2), 3.0, Color(1.0, 0.82, 0.24))
		draw_circle(Vector2(cx + 3.4, cy + 7.2), 3.0, Color(1.0, 0.82, 0.24))
