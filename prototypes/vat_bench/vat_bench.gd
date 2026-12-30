extends Node3D
## PROTOTYPE, isolated benchmark only. Not wired into any game scene.
##
## Cases (same seed, layout, clip schedule, lights, near/far split):
##   "0" empty level (floor and lights)
##   "S" case A's enemies posed once and never animated (control: isolates animation cost)
##   "A" near = skinned LOD0 rig; far = skinned far rig
##   "B" near = skinned LOD0 rig; far = VAT playback in one MultiMesh per archetype
## Animation LOD (docs/design/performance-budget.md): manual advance, far at 15 Hz,
## frozen beyond 20 m or unseen, at most 24 LOD0 rigs, 12 m switch with 1 m hysteresis.
## Every frame simulates 1/60 s, so per-frame animation work matches a 60 FPS game
## even though frames are rendered uncapped.
##
## User args (after --):
##   --mode=bench|capture   --out=<absolute dir>
##   --lights=N (first N of LIGHT_POS)   --shadowed=K (0..4)   --runs=N
##   --clips=a,b (default: every clip of the model)

const VatBaker := preload("res://prototypes/vat_bench/vat_baker.gd")
const SEED := 1337
const ENEMY_COUNT := 80
const NEAR_SLOTS := 24
const NEAR_ENTER_M := 11.5
const FAR_ENTER_M := 12.5
const FREEZE_M := 20.0
const FAR_HZ := 15.0
const STEP := 1.0 / 60.0
const BLEND_S := 0.15
const HOLD_S := 1.5             # clip switch period; a shorter one-shot holds its last frame
const WARMUP_S := 2.0
const MEASURE_S := 4.0
const VAT_FPS := 30.0
const CASES: Array[String] = ["0", "S", "A", "B"]
## Not animations to play.
const SKIPPED_CLIPS: Array[String] = ["RESET", "A_TPose"]
const MAX_SHADOWED := 4         # desktop limit
const LIGHT_POS: Array[Vector3] = [
	# the first four are the shadowed ones by default: two mid-far, two deep far
	Vector3(-4, 3.0, -15), Vector3(5, 3.0, -18), Vector3(-7, 3.0, -25), Vector3(6, 3.0, -27),
	Vector3(0, 3.0, -7), Vector3(11, 3.0, -15), Vector3(-12, 3.0, -16), Vector3(0, 3.0, -31),
]
const LIGHT_RANGE := 12.0
const LIGHT_ENERGY := 2.0
## Scales the model (60.446 units tall) to a 1.7 m enemy.
const MODEL_SCALE := 0.0282567
## The model has no far LOD, so both bands use it.
const ARCH := {
	"player": {"near": "res://assets/models/player.glb", "far": "res://assets/models/player.glb"},
}
const VAT_SHADER := "res://prototypes/vat_bench/vat_playback.gdshader"

@onready var _camera: Camera3D = $Camera3D

class Enemy extends RefCounted:
	var archetype := ""
	var root: Node3D
	var near: Node3D
	var near_anim: AnimationPlayer
	var far: Node3D
	var far_anim: AnimationPlayer
	var is_near := false
	var clip_i := 0
	var clip_t := 0.0
	var sched := 0.0
	var accum := 0.0
	var row_a := 0.0
	var row_b := 0.0
	var blend := 1.0
	var mm_index := 0
	var dist := 0.0
	var seen := true

## Read from the imported model, see _prepare_archetype().
var _clips: Array[StringName] = []
var _arch := {}
var _mms := {}
var _root: Node3D
var _enemies: Array[Enemy] = []
var _case := ""
var _args := {"mode": "bench", "out": "", "lights": "8", "shadowed": "4", "runs": "3", "clips": ""}
var _bake_ms := 0.0
var _vat_bytes := 0

# bench state
var _queue: Array[String] = []
var _results: Array = []
var _case_start := 0
var _last_us := 0
var _t0 := 0
var _update_us := 0
var _main_us := 0
var _samples := {}
var _measuring := false


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=")
		if kv.size() == 2:
			_args[kv[0]] = kv[1]
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	get_window().size = Vector2i(1280, 720)
	_setup_environment()
	for a in ARCH:
		_prepare_archetype(a)
	var info := {
		"gpu": RenderingServer.get_video_adapter_name(),
		"api": RenderingServer.get_video_adapter_api_version(),
		"method": RenderingServer.get_current_rendering_method(),
		"driver": RenderingServer.get_current_rendering_driver_name(),
		"display": DisplayServer.get_name(),
		"cpu": OS.get_processor_name(),
		"debug_build": OS.is_debug_build(),
		"window": str(get_window().size),
		"lights": _light_count(), "shadowed": _shadowed_count(),
		"light_positions": str(LIGHT_POS.slice(0, _light_count())),
		"vat_texture_bytes": _vat_bytes, "vat_bake_ms": snappedf(_bake_ms, 1.0),
		"meshes": _mesh_info(),
	}
	print("VATINFO ", JSON.stringify(info))
	if RenderingServer.get_video_adapter_type() == RenderingDevice.DEVICE_TYPE_CPU or DisplayServer.get_name() == "headless":
		push_error("No real GPU window; refusing to measure")
		get_tree().quit(1)
		return
	process_priority = -1000
	if _args.mode == "capture":
		set_process(false)
		_capture.call_deferred()
		return
	RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)
	RenderingServer.frame_pre_draw.connect(_on_pre_draw)
	for r in int(_args.runs):
		# rotate the order so drift does not always hit the same case
		for i in CASES.size():
			_queue.append(CASES[(i + r) % CASES.size()])
	_start_bench_case()


func _light_count() -> int:
	return clampi(int(_args.lights), 0, LIGHT_POS.size())


func _shadowed_count() -> int:
	return clampi(int(_args.shadowed), 0, mini(MAX_SHADOWED, _light_count()))


# --- bench -------------------------------------------------------------------

func _start_bench_case() -> void:
	_build_case(_queue.pop_front(), _default_layout())
	_samples = {}
	for k in ["wall", "main", "update", "setup", "render_cpu", "cpu", "gpu", "draws", "shadow_draws", "prims"]:
		_samples[k] = PackedFloat64Array()
	_case_start = Time.get_ticks_usec()
	_last_us = _case_start
	_t0 = 0


func _process(_delta: float) -> void:
	if _root == null or _args.mode != "bench":
		return
	var now := Time.get_ticks_usec()
	# The previous frame is complete here: record it.
	if _measuring and _t0 > 0:
		var vp := get_viewport().get_viewport_rid()
		var setup := RenderingServer.get_frame_setup_time_cpu()
		var rcpu := RenderingServer.viewport_get_measured_render_time_cpu(vp)
		_add("wall", (now - _last_us) / 1000.0)
		_add("main", _main_us / 1000.0)
		_add("update", _update_us / 1000.0)
		_add("setup", setup)
		_add("render_cpu", rcpu)
		_add("cpu", _main_us / 1000.0 + setup + rcpu)
		_add("gpu", RenderingServer.viewport_get_measured_render_time_gpu(vp))
		_add("draws", RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME))
		_add("shadow_draws", RenderingServer.viewport_get_render_info(vp, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_SHADOW, RenderingServer.VIEWPORT_RENDER_INFO_DRAW_CALLS_IN_FRAME))
		_add("prims", RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME))
	_last_us = now
	var elapsed := (now - _case_start) / 1e6
	if elapsed >= WARMUP_S + MEASURE_S:
		_finish_bench_case()
		return
	_measuring = elapsed >= WARMUP_S
	_t0 = Time.get_ticks_usec()
	if _case == "A" or _case == "B":
		_update_enemies(STEP)
	_update_us = Time.get_ticks_usec() - _t0


## Runs after all _process calls, AnimationPlayer advances, the deferred skeleton
## updates (bone globals and skin upload) and transform notifications.
func _on_pre_draw() -> void:
	if _t0 > 0:
		_main_us = Time.get_ticks_usec() - _t0


func _add(k: String, v: float) -> void:
	_samples[k].append(v)


func _finish_bench_case() -> void:
	var r := {"case": _case, "frames": _samples.wall.size()}
	for k in _samples:
		r[k] = snappedf(_pct(_samples[k], 0.5), 0.001)
	for k in ["wall", "main", "cpu", "gpu"]:
		r[k + "_p99"] = snappedf(_pct(_samples[k], 0.99), 0.001)
	var near_n := 0
	var frozen := 0
	var ticking := 0
	for e in _enemies:
		if e.is_near:
			near_n += 1
		elif e.dist > FREEZE_M or not e.seen:
			frozen += 1
		else:
			ticking += 1
	r.near = near_n
	r.far_15hz = ticking
	r.far_frozen = frozen
	print("VATBENCH ", JSON.stringify(r))
	_results.append(r)
	_clear_case()
	if not _queue.is_empty():
		_start_bench_case()
		return
	for c in CASES:
		var runs := _results.filter(func(x): return x.case == c)
		var m := {"case": c, "runs": runs.size()}
		for k in runs[0]:
			if k != "case":
				var vals := PackedFloat64Array(runs.map(func(x): return float(x[k])))
				m[k] = snappedf(_pct(vals, 0.5), 0.001)
				if k in ["cpu", "gpu", "wall", "main"]:
					m[k + "_range"] = [_pct(vals, 0.0), _pct(vals, 1.0)]
		print("VATMEDIAN ", JSON.stringify(m))
	get_tree().quit()


# --- scene -------------------------------------------------------------------

func _setup_environment() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.01, 0.01, 0.012)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_DISABLED
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_white = 6.0
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)


func _build_level() -> void:
	var floor_mi := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(80, 80)
	floor_mi.mesh = pm
	var fm := StandardMaterial3D.new()
	fm.albedo_color = Color(0.22, 0.2, 0.18)
	fm.roughness = 0.9
	floor_mi.material_override = fm
	_root.add_child(floor_mi)
	for i in _light_count():
		var l := OmniLight3D.new()
		l.position = LIGHT_POS[i]
		l.light_color = Color(1.0, 0.78, 0.55)
		l.light_energy = LIGHT_ENERGY
		l.omni_range = LIGHT_RANGE
		l.shadow_enabled = i < _shadowed_count()
		_root.add_child(l)


## [{arch, pos, clip_i, phase}] : 24 near (3..9.9 m), 56 far (13..29.5 m).
func _default_layout() -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = SEED
	var out := []
	for i in ENEMY_COUNT:
		var r := 3.0 + i * 0.3 if i < NEAR_SLOTS else 13.0 + (i - NEAR_SLOTS) * 0.3
		var ang := rng.randf_range(-0.6, 0.6)
		@warning_ignore("integer_division")
		out.append({
			"arch": ARCH.keys()[i % ARCH.size()],
			"pos": Vector3(sin(ang) * r, 0.0, -cos(ang) * r),
			"clip_i": i % _clips.size(),
			"phase": rng.randf_range(0.0, HOLD_S),
		})
	return out


func _build_case(c: String, layout: Array) -> void:
	_case = c
	_root = Node3D.new()
	add_child(_root)
	_enemies.clear()
	_mms.clear()
	_build_level()
	if c == "0":
		return
	var counts := {}
	for d in layout:
		counts[d.arch] = int(counts.get(d.arch, 0)) + 1
	if c == "B":
		for a in counts:
			_mms[a] = _make_multimesh(a, counts[a])
	var next_index := {}
	var cam := _camera.global_position
	for i in layout.size():
		var d: Dictionary = layout[i]
		var entry: Dictionary = _arch[d.arch]
		var e := Enemy.new()
		e.archetype = d.arch
		e.root = Node3D.new()
		e.root.position = d.pos
		e.root.rotation.y = atan2(cam.x - d.pos.x, cam.z - d.pos.z)  # face the camera (+Z front)
		_root.add_child(e.root)
		e.mm_index = int(next_index.get(d.arch, 0))
		next_index[d.arch] = e.mm_index + 1
		e.near = (entry.near_scene as PackedScene).instantiate() as Node3D
		e.near.scale *= MODEL_SCALE
		e.root.add_child(e.near)
		e.near_anim = _manual_anim(e.near)
		_apply_material(e.near, entry.skinned_mat, true)
		if c != "B":
			e.far = (entry.far_scene as PackedScene).instantiate() as Node3D
			e.far.scale *= MODEL_SCALE
			e.root.add_child(e.far)
			e.far_anim = _manual_anim(e.far)
			_apply_material(e.far, entry.skinned_mat, false)
		e.clip_i = d.clip_i
		e.sched = d.phase
		e.clip_t = d.phase
		e.accum = (i % 4) * STEP        # stagger the 15 Hz ticks over four frames
		e.dist = Vector2(d.pos.x - cam.x, d.pos.z - cam.z).length()
		_enemies.append(e)
	var order := _enemies.duplicate()
	order.sort_custom(func(a, b): return a.dist < b.dist)
	for i in order.size():
		_apply_state(order[i], i < NEAR_SLOTS and order[i].dist < NEAR_ENTER_M)


func _clear_case() -> void:
	_enemies.clear()
	_mms.clear()
	_root.free()
	_root = null
	_measuring = false


func _make_multimesh(a: String, count: int) -> MultiMeshInstance3D:
	var entry: Dictionary = _arch[a]
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.instance_count = count
	mm.mesh = entry.far_mesh
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.material_override = entry.vat_mat
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mmi.custom_aabb = AABB(Vector3(-40, -1, -40), Vector3(80, 12, 80))
	_root.add_child(mmi)
	return mmi


# --- per-frame enemy update (same logic for A and B except far playback) ------

func _update_enemies(delta: float) -> void:
	var cam := _camera.global_position
	var planes := _camera.get_frustum()
	var near_count := 0
	for e in _enemies:
		if e.is_near:
			near_count += 1
	var tick := 1.0 / FAR_HZ - 1e-5
	for e in _enemies:
		var p := e.root.global_position
		e.dist = Vector2(p.x - cam.x, p.z - cam.z).length()
		e.seen = true
		for plane in planes:
			if plane.distance_to(p + Vector3(0, 0.6, 0)) > 0.9:
				e.seen = false
				break
		if e.is_near and e.dist > FAR_ENTER_M:
			_apply_state(e, false)
			near_count -= 1
		elif not e.is_near and e.dist < NEAR_ENTER_M and near_count < NEAR_SLOTS:
			_apply_state(e, true)
			near_count += 1
		if not e.seen or (not e.is_near and e.dist > FREEZE_M):
			continue
		var step := delta
		if not e.is_near:
			e.accum += delta
			if e.accum < tick:
				continue
			step = e.accum
			e.accum = 0.0
		e.sched += step
		e.clip_t += step
		if e.sched >= HOLD_S:
			e.sched -= HOLD_S
			_next_clip(e)
		elif e.is_near:
			e.near_anim.advance(step)
		elif _case != "B":
			e.far_anim.advance(step)
		else:
			_vat_tick(e, step)


func _next_clip(e: Enemy) -> void:
	e.clip_i = (e.clip_i + 1) % _clips.size()
	e.clip_t = 0.0
	var clip := _clips[e.clip_i]
	if e.is_near:
		e.near_anim.play(clip, BLEND_S)
		e.near_anim.advance(0.0)
	elif _case != "B":
		e.far_anim.play(clip, BLEND_S)
		e.far_anim.advance(0.0)
	else:
		var res := _vat_res(e)
		e.row_a = e.row_b
		e.row_b = res.row_for(clip, 0.0)
		e.blend = 0.0
		_mm_write_custom(e)


## Near: skinned LOD0. Far: A/S skinned far rig, B VAT. Clip time carries over.
func _apply_state(e: Enemy, near: bool) -> void:
	var clip: StringName = _clips[e.clip_i]
	e.is_near = near
	e.near.visible = near
	e.near.process_mode = Node.PROCESS_MODE_INHERIT if near else Node.PROCESS_MODE_DISABLED
	if e.far:
		e.far.visible = not near
		e.far.process_mode = Node.PROCESS_MODE_INHERIT if not near else Node.PROCESS_MODE_DISABLED
	if near:
		_pose(e.near_anim, clip, e.clip_t)
	elif _case != "B":
		_pose(e.far_anim, clip, e.clip_t)
	else:
		e.row_a = _vat_res(e).row_for(clip, e.clip_t)
		e.row_b = e.row_a
		e.blend = 1.0
	if _case == "B":
		var mm := (_mms[e.archetype] as MultiMeshInstance3D).multimesh
		var b := (Basis(Vector3.UP, e.root.rotation.y).scaled(Vector3.ONE * MODEL_SCALE)
				if not near else Basis.from_scale(Vector3.ZERO))
		mm.set_instance_transform(e.mm_index, Transform3D(b, e.root.position))
		_mm_write_custom(e)


func _pose(ap: AnimationPlayer, clip: StringName, t: float) -> void:
	var anim := ap.get_animation(clip)
	var u := fposmod(t, anim.length) if anim.loop_mode != Animation.LOOP_NONE else minf(t, anim.length)
	ap.stop()
	ap.play(clip)
	ap.seek(u, true)


func _vat_res(e: Enemy) -> VatBaker.Result:
	return _arch[e.archetype].vat


func _vat_tick(e: Enemy, step: float) -> void:
	e.blend = minf(1.0, e.blend + step / BLEND_S)
	e.row_b = _vat_res(e).row_for(_clips[e.clip_i], e.clip_t)
	_mm_write_custom(e)


func _mm_write_custom(e: Enemy) -> void:
	var mm := (_mms[e.archetype] as MultiMeshInstance3D).multimesh
	mm.set_instance_custom_data(e.mm_index, Color(e.row_a, e.row_b, e.blend, 0.0))


# --- capture: fixed-step stills and frame sequences ---------------------------

func _capture() -> void:
	var out: String = _args.out
	DirAccess.make_dir_recursive_absolute(out)
	var home := _camera.global_transform
	var home_fov := _camera.fov

	# 1. busiest-crowd stills and 5 s pan at 10 deg/s
	for c in ["A", "B"]:
		_build_case(c, _default_layout())
		for f in 90:
			_update_enemies(STEP)
			await RenderingServer.frame_post_draw
		await _shot("%s/still_%s.png" % [out, c])
		DirAccess.make_dir_recursive_absolute("%s/pan_%s" % [out, c])
		for f in 300:
			_camera.global_transform = home
			_camera.rotate_y(deg_to_rad(25.0 - 50.0 * f / 299.0))
			_update_enemies(STEP)
			await _shot("%s/pan_%s/%04d.png" % [out, c, f])
		_camera.global_transform = home
		_clear_case()

	# 2. popping and shading at 12 m: same pose, same spot, three renderings
	var pair := [
		{"arch": "player", "pos": Vector3(-0.8, 0, -12), "clip_i": 0, "phase": 0.0},
		{"arch": "player", "pos": Vector3(0.8, 0, -12), "clip_i": 0, "phase": 0.0},
	]
	for pose in [[0, 0.3], [1, 0.2], [2, 1.0], [3, 0.4], [3, 1.3]]:
		for variant in ["near", "skin", "vat"]:
			for d in pair:
				d.clip_i = pose[0] % _clips.size()
				d.phase = pose[1]
			_build_case("B" if variant == "vat" else "A", pair)
			for e in _enemies:
				_apply_state(e, variant == "near")
			for zoom in [false, true]:
				_camera.global_transform = home
				_camera.fov = home_fov
				if zoom:
					_camera.look_at(Vector3(0, 0.6, -12))
					_camera.fov = 11.0
				for f in 4:
					await RenderingServer.frame_post_draw
				await _shot("%s/cmp_%s_%s_%d_%s.png" % [out, _clips[pose[0]], str(pose[1]).replace(".", "p"), int(zoom), variant])
			_clear_case()
	_camera.global_transform = home

	# 3. clip transitions (15 Hz far) and 4. lit far enemies at 17 m vs frozen at 23 m
	var seqs := {
		"trans": [[{"arch": "player", "pos": Vector3(-0.8, 0, -14), "clip_i": 0, "phase": 0.0},
				{"arch": "player", "pos": Vector3(0.8, 0, -14), "clip_i": 0, "phase": 0.0}], Vector3(0, 0.6, -14), 11.0, 360],
		"freeze": [[{"arch": "player", "pos": Vector3(-2.2, 0, -17), "clip_i": 0, "phase": 0.0},
				{"arch": "player", "pos": Vector3(-0.8, 0, -17), "clip_i": 0, "phase": 0.0},
				{"arch": "player", "pos": Vector3(0.9, 0, -23), "clip_i": 0, "phase": 0.3},
				{"arch": "player", "pos": Vector3(2.4, 0, -23), "clip_i": 0, "phase": 0.3}], Vector3(0, 0.5, -19), 18.0, 120],
	}
	for name in seqs:
		var s: Array = seqs[name]
		for c in ["A", "B"]:
			_camera.global_transform = home
			_camera.look_at(s[1])
			_camera.fov = s[2]
			_build_case(c, s[0])
			DirAccess.make_dir_recursive_absolute("%s/%s_%s" % [out, name, c])
			for f in 5:
				await RenderingServer.frame_post_draw
			for f in int(s[3]):
				_update_enemies(STEP)
				await _shot("%s/%s_%s/%04d.png" % [out, name, c, f])
			_clear_case()
	print("VATCAPTURE done")
	get_tree().quit()


func _shot(path: String) -> void:
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(path)


# --- archetype preparation (shared resources, VAT bake) -----------------------

func _prepare_archetype(a: String) -> void:
	var d: Dictionary = ARCH[a]
	var entry := {}
	entry.near_scene = load(d.near) as PackedScene
	entry.far_scene = load(d.far) as PackedScene

	var far_inst := (entry.far_scene as PackedScene).instantiate() as Node3D
	add_child(far_inst)
	var far_mi := _first_mesh(far_inst)
	var mat := _orm_material(far_mi.get_active_material(0) as BaseMaterial3D)
	entry.skinned_mat = mat

	var vmat := ShaderMaterial.new()
	vmat.shader = load(VAT_SHADER)
	vmat.set_shader_parameter("albedo_tex", mat.albedo_texture)
	vmat.set_shader_parameter("orm_tex", mat.orm_texture)
	vmat.set_shader_parameter("normal_tex", mat.normal_texture)
	entry.vat_mat = vmat

	var far_player := far_inst.find_child("AnimationPlayer", true, false) as AnimationPlayer
	if _clips.is_empty():
		_clips = _read_clips(far_player)
	var res := VatBaker.bake(far_mi, far_player, _clips, VAT_FPS)
	entry.vat = res
	entry.far_mesh = far_mi.mesh
	vmat.set_shader_parameter("vat_pos", res.pos_tex)
	vmat.set_shader_parameter("vat_nrm", res.nrm_tex)
	vmat.set_shader_parameter("rows_per_frame", res.rows_per_frame)
	entry.far_info = _info(far_mi)
	far_inst.free()
	_bake_ms += res.bake_ms
	_vat_bytes += res.texture_bytes

	var near_inst := (entry.near_scene as PackedScene).instantiate() as Node3D
	add_child(near_inst)
	entry.near_info = _info(_first_mesh(near_inst))
	near_inst.free()
	_arch[a] = entry


func _info(mi: MeshInstance3D) -> Dictionary:
	var arrays := mi.mesh.surface_get_arrays(0)
	return {
		"verts": (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size(),
		"tris": (arrays[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3,
		"bones": mi.skin.get_bind_count(),
	}


func _mesh_info() -> Dictionary:
	var out := {}
	for a in _arch:
		out[a] = {"near": _arch[a].near_info, "far": _arch[a].far_info, "vat_rows": _arch[a].vat.row_count}
	return out


# --- helpers ------------------------------------------------------------------

## The model's clips, or those named by --clips that it has.
func _read_clips(player: AnimationPlayer) -> Array[StringName]:
	var wanted: PackedStringArray = str(_args.clips).split(",", false)
	var out: Array[StringName] = []
	for clip in player.get_animation_list():
		if not SKIPPED_CLIPS.has(clip) and (wanted.is_empty() or wanted.has(clip)):
			out.append(StringName(clip))
	return out


## The model's material as an ORM material. A texture it lacks becomes one pixel
## of its plain value, so the VAT shader needs no other case.
func _orm_material(source: BaseMaterial3D) -> ORMMaterial3D:
	var mat := ORMMaterial3D.new()
	mat.albedo_texture = source.albedo_texture if source.albedo_texture else _pixel(source.albedo_color)
	mat.orm_texture = _pixel(Color(1.0, source.roughness, source.metallic))
	if source.normal_enabled:
		mat.normal_enabled = true
		mat.normal_texture = source.normal_texture
	mat.rim_enabled = true
	mat.ao_enabled = true
	mat.ao_light_affect = 0.6
	return mat


func _pixel(colour: Color) -> ImageTexture:
	var image := Image.create_empty(1, 1, false, Image.FORMAT_RGBA8)
	image.fill(colour)
	return ImageTexture.create_from_image(image)

func _manual_anim(node: Node3D) -> AnimationPlayer:
	var ap := node.find_child("AnimationPlayer", true, false) as AnimationPlayer
	ap.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
	return ap


func _apply_material(node: Node3D, mat: Material, casts: bool) -> void:
	for mi in node.find_children("*", "MeshInstance3D", true, false):
		(mi as MeshInstance3D).material_override = mat
		if not casts:
			(mi as MeshInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


func _first_mesh(node: Node3D) -> MeshInstance3D:
	return node.find_children("*", "MeshInstance3D", true, false)[0] as MeshInstance3D


static func _pct(arr: PackedFloat64Array, q: float) -> float:
	if arr.is_empty():
		return 0.0
	var s := arr.duplicate()
	s.sort()
	return s[clampi(roundi(q * (s.size() - 1)), 0, s.size() - 1)]
