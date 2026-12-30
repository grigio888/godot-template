class_name VatBaker
extends RefCounted
## PROTOTYPE, isolated benchmark only. Vertex Animation Texture bake.
##
## Samples one skinned surface at a fixed rate for each clip, applies linear blend
## skinning on the CPU (4 influences, bind pose from the Skin), and stores:
##   pos texture: RGBAH (half float), skeleton space, one texel per vertex per frame
##   nrm texture: RGBA8 (octahedral-free, n*0.5+0.5), one texel per vertex per frame
## Frames are numbered with the clips concatenated. A frame takes rows_per_frame
## texture rows, so meshes wider than a texture can be are folded: vertex v of
## frame f is at (v % width, f * rows_per_frame + v / width).
## Runs at load time; a build-time bake to file is a follow-up if the approach is adopted.

## Widest texture used; a GPU's limit is often 16384 and can be 8192.
const MAX_WIDTH := 8192

class Result extends RefCounted:
	var pos_tex: ImageTexture
	var nrm_tex: ImageTexture
	var vertex_count := 0
	## Texture rows of one frame.
	var rows_per_frame := 1
	## Frames of all clips.
	var row_count := 0
	var fps := 30.0
	var clip_start := {}
	var clip_frames := {}
	var clip_length := {}
	var clip_loop := {}
	var aabb := AABB()
	var bake_ms := 0.0
	var texture_bytes := 0

	func row_for(clip: StringName, t: float) -> float:
		var frames: int = clip_frames[clip]
		# Sample k sits at k / fps. Looping clips wrap; others stop on the final sample,
		# which is baked at t = length.
		var u := fposmod(t, clip_length[clip]) if clip_loop[clip] else clampf(t, 0.0, clip_length[clip])
		var f := clampi(int(u * fps + 0.001), 0, frames - 1)
		return float(int(clip_start[clip]) + f)


static func bake(skinned: MeshInstance3D, player: AnimationPlayer, clips: Array[StringName], fps: float) -> Result:
	var t0 := Time.get_ticks_usec()
	var skeleton := skinned.get_parent() as Skeleton3D
	var skin := skinned.skin
	var mesh := skinned.mesh as ArrayMesh
	if skeleton == null or skin == null or mesh == null or mesh.get_surface_count() != 1:
		push_error("VatBaker: need a skinned mesh with one surface under a Skeleton3D")
		return null
	if not skinned.transform.is_equal_approx(Transform3D.IDENTITY):
		push_warning("VatBaker: skinned mesh is not identity relative to its skeleton; output is skeleton space")

	var arrays := mesh.surface_get_arrays(0)
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var norms: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var bones: PackedInt32Array = arrays[Mesh.ARRAY_BONES]
	var weights: PackedFloat32Array = arrays[Mesh.ARRAY_WEIGHTS]
	var n := verts.size()
	var bind_count := skin.get_bind_count()

	var bind_bone := PackedInt32Array()
	for b in bind_count:
		var bone := skin.get_bind_bone(b)
		if bone < 0:
			bone = skeleton.find_bone(skin.get_bind_name(b))
		if bone < 0:
			push_error("VatBaker: bind %d has no skeleton bone" % b)
			return null
		bind_bone.append(bone)

	var res := Result.new()
	res.vertex_count = n
	res.fps = fps
	var rows := 0
	for c in clips:
		var anim := player.get_animation(c)
		var loop := anim.loop_mode != Animation.LOOP_NONE
		var frames := maxi(1, roundi(anim.length * fps)) + (0 if loop else 1)
		res.clip_length[c] = anim.length
		res.clip_loop[c] = loop
		res.clip_start[c] = rows
		res.clip_frames[c] = frames
		rows += frames
	res.row_count = rows
	var width := mini(n, MAX_WIDTH)
	res.rows_per_frame = ceili(float(n) / width)
	var height := rows * res.rows_per_frame

	var pos_img := Image.create_empty(width, height, false, Image.FORMAT_RGBAH)
	var nrm_img := Image.create_empty(width, height, false, Image.FORMAT_RGBA8)
	var xforms: Array[Transform3D] = []
	xforms.resize(bind_count)
	var mn := Vector3(INF, INF, INF)
	var mx := Vector3(-INF, -INF, -INF)

	player.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
	for c in clips:
		var frames: int = res.clip_frames[c]
		var start: int = res.clip_start[c]
		player.play(c)
		for f in frames:
			player.seek(minf(float(f) / fps, res.clip_length[c]), true)
			if skeleton.has_method("force_update_all_bone_transforms"):
				skeleton.force_update_all_bone_transforms()
			for b in bind_count:
				xforms[b] = skeleton.get_bone_global_pose(bind_bone[b]) * skin.get_bind_pose(b)
			var row := start + f
			for v in n:
				var p := Vector3.ZERO
				var nn := Vector3.ZERO
				for k in 4:
					var w := weights[v * 4 + k]
					if w <= 0.0:
						continue
					var xf := xforms[bones[v * 4 + k]]
					p += w * (xf * verts[v])
					nn += w * (xf.basis * norms[v])
				mn = mn.min(p)
				mx = mx.max(p)
				var x := v % width
				@warning_ignore("integer_division")
				var y := row * res.rows_per_frame + v / width
				pos_img.set_pixel(x, y, Color(p.x, p.y, p.z, 1.0))
				var nv := nn.normalized()
				nrm_img.set_pixel(x, y, Color(nv.x * 0.5 + 0.5, nv.y * 0.5 + 0.5, nv.z * 0.5 + 0.5, 1.0))
	player.stop()
	skeleton.reset_bone_poses()

	res.aabb = AABB(mn, mx - mn).grow(0.25)
	res.pos_tex = ImageTexture.create_from_image(pos_img)
	res.nrm_tex = ImageTexture.create_from_image(nrm_img)
	res.texture_bytes = width * height * (8 + 4)
	res.bake_ms = (Time.get_ticks_usec() - t0) / 1000.0
	return res
