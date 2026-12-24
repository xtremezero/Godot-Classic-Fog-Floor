extends CharacterBody3D

@export var walk_speed: float = 5.2
@export var sprint_speed: float = 9.0
@export var jump_velocity: float = 5.4
@export var orbit_speed: float = 1.7

@onready var cam_pivot: Node3D = $CameraPivot
@onready var visual: Node3D = $Visual

var _gravity: float = 9.8

func _ready() -> void:
	_gravity = float(ProjectSettings.get_setting("physics/3d/default_gravity", 9.8))

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT):
		cam_pivot.rotation.y -= event.relative.x * 0.0055
		cam_pivot.rotation.x = clampf(cam_pivot.rotation.x - event.relative.y * 0.0045, -1.15, -0.20)

func _physics_process(delta: float) -> void:
	var yaw_input: float = 0.0
	if Input.is_physical_key_pressed(KEY_Q):
		yaw_input += 1.0
	if Input.is_physical_key_pressed(KEY_E):
		yaw_input -= 1.0
	cam_pivot.rotation.y += yaw_input * orbit_speed * delta

	if not is_on_floor():
		velocity.y -= _gravity * delta
	elif Input.is_physical_key_pressed(KEY_SPACE):
		velocity.y = jump_velocity

	var input_vec := Vector2.ZERO
	if Input.is_physical_key_pressed(KEY_W) or Input.is_physical_key_pressed(KEY_UP):
		input_vec.y -= 1.0
	if Input.is_physical_key_pressed(KEY_S) or Input.is_physical_key_pressed(KEY_DOWN):
		input_vec.y += 1.0
	if Input.is_physical_key_pressed(KEY_A) or Input.is_physical_key_pressed(KEY_LEFT):
		input_vec.x -= 1.0
	if Input.is_physical_key_pressed(KEY_D) or Input.is_physical_key_pressed(KEY_RIGHT):
		input_vec.x += 1.0

	var speed: float = sprint_speed if Input.is_physical_key_pressed(KEY_SHIFT) else walk_speed
	var cam_yaw_basis := Basis(Vector3.UP, cam_pivot.rotation.y)
	var move_dir: Vector3 = (cam_yaw_basis * Vector3(input_vec.x, 0.0, input_vec.y)).normalized()

	if move_dir.length_squared() > 0.001:
		velocity.x = move_dir.x * speed
		velocity.z = move_dir.z * speed
		var target_yaw: float = atan2(-move_dir.x, -move_dir.z)
		visual.rotation.y = lerp_angle(visual.rotation.y, target_yaw, 12.0 * delta)
	else:
		velocity.x = move_toward(velocity.x, 0.0, 26.0 * delta)
		velocity.z = move_toward(velocity.z, 0.0, 26.0 * delta)

	move_and_slide()
