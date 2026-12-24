extends Node3D

@export var target_path: NodePath = NodePath("../Player")
@export var sun_path: NodePath = NodePath("../SunLight")
@export var shell_size: float = 18.0
@export var floor_y: float = 0.0
@export var player_radius_world: float = 1.05
@export var sim_resolution: int = 48

@export_group("Fluid Feel")
@export var velocity_damping: float = 1.75
@export var viscosity: float = 0.14
@export var curl_strength: float = 0.30
@export var divergence_pileup: float = 0.18
@export var refill_rate: float = 0.42
@export var max_fluid_speed: float = 7.5

const REST_DENS: float = 0.60

@onready var fog_shell: MeshInstance3D = $FogShell

var _n: int = 48
var _vx := PackedFloat32Array()
var _vz := PackedFloat32Array()
var _dens := PackedFloat32Array()
var _vx_next := PackedFloat32Array()
var _vz_next := PackedFloat32Array()
var _dens_next := PackedFloat32Array()
var _bytes := PackedByteArray()

var _sim_img: Image
var _sim_tex: ImageTexture
var _mat_shell: ShaderMaterial
var _target: Node3D
var _sun: DirectionalLight3D

var _prev_pos_xz: Vector2 = Vector2.ZERO
var _has_prev_pos: bool = false

func _ready() -> void:
	_n = clampi(sim_resolution, 24, 96)
	var total: int = _n * _n
	_vx.resize(total)
	_vz.resize(total)
	_dens.resize(total)
	_vx_next.resize(total)
	_vz_next.resize(total)
	_dens_next.resize(total)
	_bytes.resize(total * 4)

	_sim_img = Image.create_empty(_n, _n, false, Image.FORMAT_RGBA8)
	_sim_tex = ImageTexture.create_from_image(_sim_img)
	reset_fog()

	_mat_shell = fog_shell.material_override as ShaderMaterial
	if _mat_shell != null:
		_mat_shell.set_shader_parameter("sim_tex", _sim_tex)
		_mat_shell.set_shader_parameter("shell_size", shell_size)

	_target = get_node_or_null(target_path) as Node3D
	_sun = get_node_or_null(sun_path) as DirectionalLight3D

func reset_fog() -> void:
	var total: int = _n * _n
	for i in range(total):
		_vx[i] = 0.0
		_vz[i] = 0.0
		_dens[i] = REST_DENS
		_vx_next[i] = 0.0
		_vz_next[i] = 0.0
		_dens_next[i] = REST_DENS
	_has_prev_pos = false
	_upload_texture()

func _process(delta: float) -> void:
	if _mat_shell == null:
		return

	if Input.is_physical_key_pressed(KEY_R):
		reset_fog()

	var dt: float = clampf(delta, 0.001, 0.033)
	var center_xz := Vector2(fog_shell.global_position.x, fog_shell.global_position.z)

	# 1. Inject player forces in exact world XZ coordinates
	if _target != null:
		var p_pos: Vector3 = _target.global_position
		var cur_xz := Vector2(p_pos.x, p_pos.z)
		if not _has_prev_pos or cur_xz.distance_to(_prev_pos_xz) > 4.0:
			_prev_pos_xz = cur_xz
			_has_prev_pos = true

		var height_above: float = maxf(0.0, p_pos.y - floor_y)
		var interact: float = 1.0 - smoothstep(0.25, 1.40, height_above)
		if interact > 0.001:
			_inject_capsule_force(center_xz, _prev_pos_xz, cur_xz, dt, interact)

		_prev_pos_xz = cur_xz

	# 2. Step 2D fluid (velocity advection + curl swirl + density advection + refill)
	_step_fluid(dt)

	# 3. Upload 48x48 RGBA8 ImageTexture (exact linear mapping, zero flips)
	_upload_texture()

	_mat_shell.set_shader_parameter("shell_center_xz", center_xz)
	_mat_shell.set_shader_parameter("shell_size", shell_size)
	if _sun != null:
		_mat_shell.set_shader_parameter("sun_dir", _sun.global_basis.z.normalized())

func _inject_capsule_force(center_xz: Vector2, prev_xz: Vector2, cur_xz: Vector2, dt: float, strength: float) -> void:
	var n: int = _n
	var inv_size: float = 1.0 / maxf(shell_size, 0.01)
	var inv_cell: float = float(n) * inv_size

	var p_vel: Vector2 = (cur_xz - prev_xz) / dt
	var p_speed: float = p_vel.length()
	var move_amt: float = minf(1.0, p_speed / 6.0)

	# Continuous grid coordinates matching pixel (ix, iz) center = (ix + 0.5) / n
	var ax: float = ((prev_xz.x - center_xz.x) * inv_size + 0.5) * float(n) - 0.5
	var az: float = ((prev_xz.y - center_xz.y) * inv_size + 0.5) * float(n) - 0.5
	var bx: float = ((cur_xz.x - center_xz.x) * inv_size + 0.5) * float(n) - 0.5
	var bz: float = ((cur_xz.y - center_xz.y) * inv_size + 0.5) * float(n) - 0.5
	var abx: float = bx - ax
	var abz: float = bz - az
	var ab_len2: float = abx * abx + abz * abz

	var rad_c: float = player_radius_world * inv_cell
	var push_rad: float = rad_c * 1.70
	var carve_rad: float = rad_c * 1.18
	var ring_outer: float = rad_c * 2.40
	var ring_inner: float = rad_c * 0.85
	var ring_mid: float = rad_c * 1.58
	var ring_half: float = rad_c * 0.80

	var min_x: int = maxi(1, int(floorf(minf(ax, bx) - ring_outer - 1.0)))
	var max_x: int = mini(n - 2, int(ceilf(maxf(ax, bx) + ring_outer + 1.0)))
	var min_z: int = maxi(1, int(floorf(minf(az, bz) - ring_outer - 1.0)))
	var max_z: int = mini(n - 2, int(ceilf(maxf(az, bz) + ring_outer + 1.0)))

	for z in range(min_z, max_z + 1):
		var row: int = z * n
		for x in range(min_x, max_x + 1):
			var t: float = 0.0
			if ab_len2 > 1e-6:
				t = clampf(((float(x) - ax) * abx + (float(z) - az) * abz) / ab_len2, 0.0, 1.0)
			var dx: float = float(x) - (ax + abx * t)
			var dz: float = float(z) - (az + abz * t)
			var d: float = sqrt(dx * dx + dz * dz)
			if d > ring_outer:
				continue

			var i: int = row + x
			var inv_d: float = 1.0 / maxf(d, 0.001)
			var rx: float = dx * inv_d
			var rz: float = dz * inv_d

			# Outward radial parting + gentle trailing wake drag
			if d < push_rad:
				var u: float = 1.0 - d / push_rad
				var push: float = u * u * (3.0 - 2.0 * u) * strength
				var push_spd: float = (2.8 + 5.2 * move_amt) * push * dt * 8.5
				_vx[i] += rx * push_spd + p_vel.x * 0.36 * push * dt * 6.0
				_vz[i] += rz * push_spd + p_vel.y * 0.36 * push * dt * 6.0

			# Carve clean bare tiles right under & behind player
			if d < carve_rad:
				var u2: float = 1.0 - d / carve_rad
				var carve: float = u2 * u2 * (3.0 - 2.0 * u2) * strength
				_dens[i] *= (1.0 - carve * minf(1.0, dt * 18.0))

			# Heap displaced fog into a puffy bow-wave ring flanking the wake
			if d > ring_inner and d < ring_outer:
				var ru: float = 1.0 - absf(d - ring_mid) / ring_half
				if ru > 0.0:
					var ring: float = ru * ru * (3.0 - 2.0 * ru) * strength
					var ahead: float = maxf(0.0, (rx * p_vel.x + rz * p_vel.y) / maxf(p_speed, 0.5)) * move_amt
					_dens[i] = minf(1.0, _dens[i] + ring * (0.28 + 1.0 * move_amt + 0.72 * ahead) * dt)

func _step_fluid(dt: float) -> void:
	var n: int = _n
	var inv_cell: float = float(n) / maxf(shell_size, 0.01)
	var adv_scale: float = dt * inv_cell * 0.55
	var damp: float = exp(-velocity_damping * dt)
	var refill_t: float = 1.0 - exp(-refill_rate * dt)
	var max_v: float = max_fluid_speed
	var max_v2: float = max_v * max_v

	# Pass 1: Velocity advection + viscosity + curl swirl
	for z in range(1, n - 1):
		var row: int = z * n
		for x in range(1, n - 1):
			var i: int = row + x
			var svx: float = float(x) - _vx[i] * adv_scale
			var svz: float = float(z) - _vz[i] * adv_scale
			var ux: float = _sample_bilinear(_vx, svx, svz)
			var uz: float = _sample_bilinear(_vz, svx, svz)

			var avg_x: float = 0.25 * (_vx[i - 1] + _vx[i + 1] + _vx[i - n] + _vx[i + n])
			var avg_z: float = 0.25 * (_vz[i - 1] + _vz[i + 1] + _vz[i - n] + _vz[i + n])
			ux += (avg_x - ux) * viscosity
			uz += (avg_z - uz) * viscosity

			var curl: float = clampf((_vz[i + 1] - _vz[i - 1]) - (_vx[i + n] - _vx[i - n]), -8.0, 8.0)
			var old_ux: float = ux
			ux += -uz * curl * curl_strength * dt
			uz += old_ux * curl * curl_strength * dt

			ux *= damp
			uz *= damp
			var spd2: float = ux * ux + uz * uz
			if spd2 > max_v2:
				var inv_s: float = max_v / sqrt(spd2)
				ux *= inv_s
				uz *= inv_s

			_vx_next[i] = ux
			_vz_next[i] = uz

	# Pass 2: Density advection + divergence pile-up + soft diffusion + refill
	var d_adv_scale: float = adv_scale * 1.35
	for z in range(1, n - 1):
		var row: int = z * n
		for x in range(1, n - 1):
			var i: int = row + x
			var d_adv: float = _sample_bilinear(_dens, float(x) - _vx_next[i] * d_adv_scale, float(z) - _vz_next[i] * d_adv_scale)
			var d_avg: float = 0.25 * (_dens[i - 1] + _dens[i + 1] + _dens[i - n] + _dens[i + n])
			var d_new: float = d_adv + (d_avg - d_adv) * 0.08

			var div: float = clampf((_vx_next[i + 1] - _vx_next[i - 1]) + (_vz_next[i + n] - _vz_next[i - n]), -10.0, 10.0)
			d_new -= div * divergence_pileup * dt
			d_new += (REST_DENS - d_new) * refill_t
			_dens_next[i] = clampf(d_new, 0.0, 1.0)

	# Keep borders calm
	for k in range(n):
		var top: int = k
		var bot: int = (n - 1) * n + k
		var left: int = k * n
		var right: int = k * n + (n - 1)
		_vx_next[top] = 0.0; _vz_next[top] = 0.0; _dens_next[top] = REST_DENS
		_vx_next[bot] = 0.0; _vz_next[bot] = 0.0; _dens_next[bot] = REST_DENS
		_vx_next[left] = 0.0; _vz_next[left] = 0.0; _dens_next[left] = REST_DENS
		_vx_next[right] = 0.0; _vz_next[right] = 0.0; _dens_next[right] = REST_DENS

	# Swap buffers (zero allocation)
	var tvx := _vx; _vx = _vx_next; _vx_next = tvx
	var tvz := _vz; _vz = _vz_next; _vz_next = tvz
	var td := _dens; _dens = _dens_next; _dens_next = td

func _sample_bilinear(arr: PackedFloat32Array, u: float, v: float) -> float:
	var max_c: float = float(_n - 1) - 0.0001
	var cu: float = clampf(u, 0.0, max_c)
	var cv: float = clampf(v, 0.0, max_c)
	var x0: int = int(cu)
	var z0: int = int(cv)
	var x1: int = mini(x0 + 1, _n - 1)
	var z1: int = mini(z0 + 1, _n - 1)
	var fx: float = cu - float(x0)
	var fz: float = cv - float(z0)
	var n: int = _n
	var i00: int = z0 * n + x0
	var i10: int = z0 * n + x1
	var i01: int = z1 * n + x0
	var i11: int = z1 * n + x1
	var top: float = arr[i00] + (arr[i10] - arr[i00]) * fx
	var bot: float = arr[i01] + (arr[i11] - arr[i01]) * fx
	return top + (bot - top) * fz

func _upload_texture() -> void:
	var total: int = _n * _n
	var inv_max_v: float = 127.0 / maxf(max_fluid_speed, 0.01)
	for i in range(total):
		var o: int = i * 4
		_bytes[o] = clampi(int(roundf(_dens[i] * 255.0)), 0, 255)
		_bytes[o + 1] = clampi(int(roundf(_vx[i] * inv_max_v + 128.0)), 0, 255)
		_bytes[o + 2] = clampi(int(roundf(_vz[i] * inv_max_v + 128.0)), 0, 255)
		_bytes[o + 3] = 255
	_sim_img.set_data(_n, _n, false, Image.FORMAT_RGBA8, _bytes)
	_sim_tex.update(_sim_img)
