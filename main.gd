extends Node2D

# --- World layout -----------------------------------------------------------
const TILE := 32
const MAP := Vector2i(60, 36)
const WORLD := Rect2(0, 0, 1920, 1152)
const VIEW := Vector2(960, 480)
const HEARTH := Vector2i(30, 18)
const HOUSE := Rect2i(26, 15, 9, 7)
const DOORS := [Vector2i(30, 15), Vector2i(30, 21), Vector2i(26, 18), Vector2i(34, 18)]
const DIRS := [Vector2i.UP, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.LEFT]

# --- Pacing -----------------------------------------------------------------
const NIGHTS_TO_WIN := 5
const FIRST_DAY := 90.0
const DAY_LENGTH := 70.0
const DUSK := 15.0

# --- Player & defenses ------------------------------------------------------
const PLAYER_SPEED := 150.0
const PLAYER_RADIUS := 10.0
const PLAYER_MAX_HP := 10
const REACH := 120.0
const GUN_RANGE := 170.0
const GUN_COOLDOWN := 0.42
const TURRET_RANGE := 150.0
const TURRET_COOLDOWN := 0.6
const HEARTH_MAX_HP := 120.0
const WALL_HP := 45.0
const HOUSE_WALL_HP := 70.0
const TURRET_HP := 30.0
const WALL_WOOD := 3
const TURRET_WOOD := 4
const TURRET_SCRAP := 5
const REPAIR_WOOD := 1
const HEAL_AMOUNT := 4
# Extra path cost for walking "through" a structure: zombies prefer open routes
# but will chew through a wall when the detour is too long.
const STRUCTURE_PATH_COST := 14
const UNREACHABLE := 1 << 30

# --- Input / HUD ------------------------------------------------------------
const JOYSTICK_RADIUS := 40.0
const JOYSTICK_ZONE := 520.0
const RETRY_BUTTON := Rect2(388, 283, 184, 49)
const BUTTONS := {
	"wall": Rect2(548, 414, 92, 54),
	"turret": Rect2(646, 414, 92, 54),
	"heal": Rect2(744, 414, 92, 54),
	"night": Rect2(842, 414, 104, 54),
}

enum Phase { DAY, NIGHT, WON, LOST }
enum Ground { OPEN, TREE, ROCK, WRECK, CRATE }
enum Build { WALL, TURRET, HOUSE }


class Structure:
	var kind: int
	var hp: float
	var max_hp: float
	var cooldown := 0.0
	var aim := Vector2.UP
	var flash := 0.0

	func _init(structure_kind: int, health: float) -> void:
		kind = structure_kind
		hp = health
		max_hp = health


class Zombie:
	var pos := Vector2.ZERO
	var hp := 1.0
	var max_hp := 1.0
	var speed := 40.0
	var damage := 6.0
	var radius := 9.0
	var brute := false
	var seek_core := false
	var facing := Vector2.DOWN
	var attack_cd := 0.0
	var hurt := 0.0
	var stuck := 0.0
	var unstick := 0.0
	var wander_target := Vector2.ZERO
	var wander_time := 0.0
	var sway := 0.0


@onready var camera: Camera2D = $Camera
@onready var shade: ShaderMaterial = $Lighting/Shade.material
@onready var hud: Control = $Hud/Overlay

var rng := RandomNumberGenerator.new()
var terrain := PackedInt32Array()
var yields := PackedInt32Array()
var flow := PackedInt32Array()
var flow_dirty := true
var structures := {}
var zombies: Array[Zombie] = []
var tracers: Array[Dictionary] = []
var floaters: Array[Dictionary] = []
var blotches: Array[Dictionary] = []
var tufts: Array[Vector3] = []
var minimap_image: Image
var minimap: ImageTexture

var phase := Phase.DAY
var night := 1
var day_left := FIRST_DAY
var spawn_queue: Array[bool] = []
var spawn_timer := 0.0
var darkness := 0.0
var night_mix := 0.0
var clock := 0.0
var kills := 0
var lose_reason := ""

var player := Vector2.ZERO
var facing := Vector2.DOWN
var aim := Vector2.DOWN
var hp := PLAYER_MAX_HP
var hurt_timer := 0.0
var gun_cd := 0.0
var wood := 6
var scrap := 0
var medkits := 1
var gather_cell := Vector2i(-1, -1)
var gather_progress := 0.0
var hearth_hp := HEARTH_MAX_HP
var selected := Build.WALL
var message := ""
var message_time := 0.0
var cam_center := Vector2.ZERO

var touch_index := -1
var touch_origin := Vector2.ZERO
var touch_vector := Vector2.ZERO


func _ready() -> void:
	rng.randomize()
	hud.game = self
	_generate_world()
	_rebuild_flow()
	player = _center(HEARTH + Vector2i(0, 2))
	_spawn_roamers()
	_update_view(1.0)
	_say("DAY 1  -  gather supplies, then fortify the house", 4.5)


# =============================================================================
# World generation
# =============================================================================

func _generate_world() -> void:
	var count := MAP.x * MAP.y
	terrain.resize(count)
	terrain.fill(Ground.OPEN)
	yields.resize(count)
	yields.fill(0)
	flow.resize(count)

	for i in range(16):
		var grove := _random_cell()
		for j in range(rng.randi_range(5, 11)):
			var offset := Vector2i(roundi(rng.randfn(0.0, 2.0)), roundi(rng.randfn(0.0, 1.6)))
			_place(grove + offset, Ground.TREE, 3)
	for i in range(26):
		_place(_random_cell(), Ground.ROCK, 0)
	for i in range(11):
		_place(_random_cell(), Ground.WRECK, 4)
	for i in range(14):
		_place(_random_cell(), Ground.CRATE, 1)

	# The starting house: a ring of sturdy walls with four open gaps to seal.
	for x in range(HOUSE.position.x, HOUSE.end.x):
		for y in range(HOUSE.position.y, HOUSE.end.y):
			var cell := Vector2i(x, y)
			var edge := x == HOUSE.position.x or x == HOUSE.end.x - 1 or y == HOUSE.position.y or y == HOUSE.end.y - 1
			if edge and not DOORS.has(cell):
				structures[cell] = Structure.new(Build.HOUSE, HOUSE_WALL_HP)

	for i in range(90):
		var shade_amount := rng.randf_range(-0.035, 0.035)
		blotches.append({
			"pos": Vector2(rng.randf() * WORLD.size.x, rng.randf() * WORLD.size.y),
			"radius": rng.randf_range(40.0, 130.0),
			"color": Color(0.25 + shade_amount, 0.31 + shade_amount * 1.2, 0.20 + shade_amount * 0.6),
		})
	for i in range(900):
		tufts.append(Vector3(rng.randf() * WORLD.size.x, rng.randf() * WORLD.size.y, rng.randi() % 4))

	minimap_image = Image.create(MAP.x, MAP.y, false, Image.FORMAT_RGBA8)
	minimap = ImageTexture.create_from_image(minimap_image)


func _place(cell: Vector2i, kind: int, amount: int) -> bool:
	if not _in_map(cell) or HOUSE.grow(3).has_point(cell):
		return false
	var index := _index(cell)
	if terrain[index] != Ground.OPEN or structures.has(cell):
		return false
	terrain[index] = kind
	yields[index] = amount
	return true


func _scatter_loot() -> void:
	var batches := [[Ground.CRATE, 6 + night, 1], [Ground.WRECK, 2, 4], [Ground.TREE, 10, 3]]
	for batch: Array in batches:
		for i in range(batch[1]):
			for attempt in range(20):
				var cell := _random_cell()
				if _center(cell).distance_to(player) < 90.0 or _zombie_near(_center(cell), 30.0):
					continue
				if _place(cell, batch[0], batch[2]):
					break
	flow_dirty = true


func _random_cell() -> Vector2i:
	return Vector2i(rng.randi_range(1, MAP.x - 2), rng.randi_range(1, MAP.y - 2))


# =============================================================================
# Grid helpers
# =============================================================================

func _index(cell: Vector2i) -> int:
	return cell.y * MAP.x + cell.x


func _in_map(cell: Vector2i) -> bool:
	return cell.x >= 0 and cell.y >= 0 and cell.x < MAP.x and cell.y < MAP.y


func _center(cell: Vector2i) -> Vector2:
	return (Vector2(cell) + Vector2(0.5, 0.5)) * TILE


func _cell(point: Vector2) -> Vector2i:
	return Vector2i((point / TILE).floor())


func _ground(cell: Vector2i) -> int:
	return terrain[_index(cell)] if _in_map(cell) else Ground.ROCK


func _terrain_solid(cell: Vector2i) -> bool:
	var ground := _ground(cell)
	return ground == Ground.TREE or ground == Ground.ROCK or ground == Ground.WRECK or cell == HEARTH


func _hash(cell: Vector2i) -> int:
	return absi((cell.x * 73856093) ^ (cell.y * 19349663))


func _move(from: Vector2, motion: Vector2, radius: float, ghost: bool) -> Vector2:
	# Resolve one axis at a time so actors slide along obstacles.
	var horizontal := from + Vector2(motion.x, 0)
	if not _blocked(horizontal, radius, ghost):
		from.x = horizontal.x
	var vertical := from + Vector2(0, motion.y)
	if not _blocked(vertical, radius, ghost):
		from.y = vertical.y
	return from


func _blocked(point: Vector2, radius: float, ghost: bool) -> bool:
	# `ghost` actors (the player) walk through their own walls and turrets.
	if not WORLD.grow(-radius).has_point(point):
		return true
	var low := _cell(point - Vector2(radius, radius))
	var high := _cell(point + Vector2(radius, radius))
	for x in range(low.x, high.x + 1):
		for y in range(low.y, high.y + 1):
			var cell := Vector2i(x, y)
			if _terrain_solid(cell) or (not ghost and structures.has(cell)):
				var box := Rect2(Vector2(cell * TILE), Vector2(TILE, TILE))
				if point.clamp(box.position, box.end).distance_squared_to(point) < radius * radius:
					return true
	return false


func _clear_line(from: Vector2, to: Vector2) -> bool:
	var steps := ceili(from.distance_to(to) / 10.0)
	for i in range(1, steps):
		var cell := _cell(from.lerp(to, float(i) / steps))
		if _terrain_solid(cell) or structures.has(cell):
			return false
	return true


func _zombie_near(point: Vector2, distance: float) -> bool:
	for zombie: Zombie in zombies:
		if zombie.pos.distance_to(point) < distance:
			return true
	return false


# =============================================================================
# Flow field: every cell stores its cost to reach the hearth.
# =============================================================================

func _rebuild_flow() -> void:
	flow_dirty = false
	flow.fill(UNREACHABLE)
	var heap: Array[int] = []
	var start := _index(HEARTH)
	flow[start] = 0
	_heap_push(heap, start)
	while not heap.is_empty():
		var entry := _heap_pop(heap)
		var cost := entry >> 12
		var index := entry & 4095
		if cost > flow[index]:
			continue
		var cell := Vector2i(index % MAP.x, index / MAP.x)
		for direction: Vector2i in DIRS:
			var next := cell + direction
			if not _in_map(next) or _terrain_solid(next):
				continue
			var step := 1 + (STRUCTURE_PATH_COST if structures.has(next) else 0)
			var next_index := _index(next)
			if cost + step < flow[next_index]:
				flow[next_index] = cost + step
				_heap_push(heap, ((cost + step) << 12) | next_index)
	_refresh_minimap()


func _heap_push(heap: Array[int], value: int) -> void:
	heap.append(value)
	var i := heap.size() - 1
	while i > 0:
		var parent := (i - 1) >> 1
		if heap[parent] <= heap[i]:
			break
		var swap := heap[parent]
		heap[parent] = heap[i]
		heap[i] = swap
		i = parent


func _heap_pop(heap: Array[int]) -> int:
	var top := heap[0]
	var last: int = heap.pop_back()
	if not heap.is_empty():
		heap[0] = last
		var i := 0
		var size := heap.size()
		while true:
			var smallest := i
			var left := i * 2 + 1
			var right := left + 1
			if left < size and heap[left] < heap[smallest]:
				smallest = left
			if right < size and heap[right] < heap[smallest]:
				smallest = right
			if smallest == i:
				break
			var swap := heap[smallest]
			heap[smallest] = heap[i]
			heap[i] = swap
			i = smallest
	return top


func _flow_next(cell: Vector2i) -> Vector2i:
	var best := cell
	var best_cost := flow[_index(cell)] if _in_map(cell) else UNREACHABLE
	for direction: Vector2i in DIRS:
		var next := cell + direction
		if _in_map(next) and flow[_index(next)] < best_cost:
			best = next
			best_cost = flow[_index(next)]
	return best


func _refresh_minimap() -> void:
	for y in range(MAP.y):
		for x in range(MAP.x):
			var cell := Vector2i(x, y)
			var color := Color(0.22, 0.29, 0.18)
			match terrain[_index(cell)]:
				Ground.TREE:
					color = Color(0.11, 0.19, 0.10)
				Ground.ROCK:
					color = Color(0.42, 0.42, 0.40)
				Ground.WRECK:
					color = Color(0.55, 0.33, 0.22)
				Ground.CRATE:
					color = Color(0.95, 0.78, 0.35)
			if HOUSE.has_point(cell):
				color = Color(0.36, 0.28, 0.20)
			if structures.has(cell):
				var structure: Structure = structures[cell]
				color = Color(0.48, 0.80, 0.86) if structure.kind == Build.TURRET else Color(0.70, 0.55, 0.36)
			if cell == HEARTH:
				color = Color(1.0, 0.55, 0.15)
			minimap_image.set_pixel(x, y, color)
	minimap.update(minimap_image)


# =============================================================================
# Main loop
# =============================================================================

func _physics_process(delta: float) -> void:
	if phase == Phase.WON or phase == Phase.LOST:
		_update_view(delta)
		return
	clock += delta
	if flow_dirty:
		_rebuild_flow()
	_update_phase(delta)
	_update_player(delta)
	_update_structures(delta)
	for zombie: Zombie in zombies:
		_update_zombie(zombie, delta)
	_separate_zombies()
	_update_effects(delta)
	_update_view(delta)
	if phase == Phase.WON or phase == Phase.LOST:
		_clear_touch()
	queue_redraw()


func _update_phase(delta: float) -> void:
	if phase == Phase.DAY:
		day_left -= delta
		if day_left <= 0.0:
			_start_night()
		return
	if not spawn_queue.is_empty():
		spawn_timer -= delta
		if spawn_timer <= 0.0:
			spawn_timer = maxf(0.55, 2.3 - night * 0.3)
			var brute: bool = spawn_queue.pop_back()
			if not _spawn_zombie(brute, true):
				spawn_queue.append(brute)
	elif zombies.is_empty():
		_dawn()


func _start_night() -> void:
	phase = Phase.NIGHT
	day_left = 0.0
	spawn_queue.clear()
	for i in range(5 + night * 4):
		spawn_queue.append(false)
	for i in range(maxi(0, night - 1)):
		spawn_queue.append(true)
	spawn_queue.shuffle()
	spawn_timer = 2.0
	for zombie: Zombie in zombies:
		zombie.seek_core = true
	_say("NIGHT %d  -  keep the hearth burning" % night, 3.5)


func _dawn() -> void:
	if night >= NIGHTS_TO_WIN:
		phase = Phase.WON
		return
	night += 1
	phase = Phase.DAY
	day_left = DAY_LENGTH
	hp = mini(PLAYER_MAX_HP, hp + 3)
	_scatter_loot()
	_spawn_roamers()
	_say("DAWN  -  day %d, %d nights left" % [night, NIGHTS_TO_WIN - night + 1], 4.0)


func _spawn_roamers() -> void:
	for i in range(night + 1):
		_spawn_zombie(false, false)


func _spawn_zombie(brute: bool, at_edge: bool) -> bool:
	for attempt in range(60):
		var cell := _random_cell()
		if at_edge:
			match rng.randi() % 4:
				0:
					cell = Vector2i(rng.randi_range(0, MAP.x - 1), 0)
				1:
					cell = Vector2i(rng.randi_range(0, MAP.x - 1), MAP.y - 1)
				2:
					cell = Vector2i(0, rng.randi_range(0, MAP.y - 1))
				_:
					cell = Vector2i(MAP.x - 1, rng.randi_range(0, MAP.y - 1))
		elif HOUSE.grow(7).has_point(cell):
			continue
		if _terrain_solid(cell) or structures.has(cell) or flow[_index(cell)] >= UNREACHABLE:
			continue
		if _center(cell).distance_to(player) < 300.0:
			continue
		zombies.append(_make_zombie(_center(cell), brute))
		return true
	return false


func _make_zombie(at: Vector2, brute: bool) -> Zombie:
	var zombie := Zombie.new()
	zombie.pos = at
	zombie.brute = brute
	if brute:
		zombie.max_hp = 12.0 + night * 4.0
		zombie.speed = 30.0 + night * 1.5
		zombie.damage = 16.0
		zombie.radius = 13.0
	else:
		zombie.max_hp = 2.0 + night
		zombie.speed = 38.0 + night * 3.0 + rng.randf() * 10.0
		zombie.damage = 6.0
	zombie.hp = zombie.max_hp
	zombie.seek_core = phase == Phase.NIGHT
	zombie.wander_target = at
	zombie.sway = rng.randf() * TAU
	return zombie


# =============================================================================
# Player
# =============================================================================

func _update_player(delta: float) -> void:
	hurt_timer = maxf(0.0, hurt_timer - delta)
	gun_cd = maxf(0.0, gun_cd - delta)

	var direction := Input.get_vector("move_left", "move_right", "move_up", "move_down")
	if touch_index != -1:
		direction = touch_vector / JOYSTICK_RADIUS
	if direction.length_squared() > 0.01:
		facing = direction.normalized()
		player = _move(player, direction.limit_length(1.0) * PLAYER_SPEED * delta, PLAYER_RADIUS, true)

	# Crates burst open on touch; trees and wrecks are worked while standing next to them.
	var here := _cell(player)
	var best := Vector2i(-1, -1)
	var best_distance := 40.0
	for x in range(here.x - 1, here.x + 2):
		for y in range(here.y - 1, here.y + 2):
			var cell := Vector2i(x, y)
			var ground := _ground(cell)
			var distance := _center(cell).distance_to(player)
			if ground == Ground.CRATE and distance < 24.0:
				_open_crate(cell)
			elif (ground == Ground.TREE or ground == Ground.WRECK) and distance < best_distance:
				best = cell
				best_distance = distance
	if best != gather_cell:
		gather_cell = best
		gather_progress = 0.0
	if best.x >= 0:
		gather_progress += delta
		if gather_progress >= _gather_time(best):
			gather_progress = 0.0
			_harvest(best)

	var target := _nearest_zombie(player, GUN_RANGE)
	if target:
		aim = player.direction_to(target.pos)
		if gun_cd == 0.0:
			gun_cd = GUN_COOLDOWN
			_shoot(player + aim * 15.0, target, 1.0)
	else:
		aim = facing


func _gather_time(cell: Vector2i) -> float:
	return 0.9 if _ground(cell) == Ground.TREE else 1.3


func _harvest(cell: Vector2i) -> void:
	var index := _index(cell)
	if terrain[index] == Ground.TREE:
		wood += 2
		_float(_center(cell), "+2 wood", Color("#d9a866"))
	else:
		scrap += 2
		_float(_center(cell), "+2 scrap", Color("#bfc8cc"))
	yields[index] -= 1
	if yields[index] <= 0:
		terrain[index] = Ground.OPEN
		flow_dirty = true


func _open_crate(cell: Vector2i) -> void:
	terrain[_index(cell)] = Ground.OPEN
	flow_dirty = true
	var found_wood := rng.randi_range(2, 5)
	var found_scrap := rng.randi_range(1, 4)
	wood += found_wood
	scrap += found_scrap
	var text := "+%d wood  +%d scrap" % [found_wood, found_scrap]
	if rng.randf() < 0.3:
		medkits += 1
		text += "  +medkit"
	_float(_center(cell), text, Color("#f2d27a"))


func _hurt_player(amount: int) -> void:
	if hurt_timer > 0.0:
		return
	hp -= amount
	hurt_timer = 0.8
	if hp <= 0:
		hp = 0
		phase = Phase.LOST
		lose_reason = "You were overrun"


func _heal() -> void:
	if medkits == 0:
		_say("No medkits. Search crates.")
	elif hp >= PLAYER_MAX_HP:
		_say("Already at full health")
	else:
		medkits -= 1
		hp = mini(PLAYER_MAX_HP, hp + HEAL_AMOUNT)
		_float(player, "+%d HP" % HEAL_AMOUNT, Color("#9ec7a4"))


# =============================================================================
# Building
# =============================================================================

func facing_cell() -> Vector2i:
	var step := Vector2i(signi(roundi(facing.x)), 0) if absf(facing.x) > absf(facing.y) else Vector2i(0, signi(roundi(facing.y)))
	return _cell(player) + step


func can_afford(action: String) -> bool:
	match action:
		"wall":
			return wood >= WALL_WOOD
		"turret":
			return wood >= TURRET_WOOD and scrap >= TURRET_SCRAP
		"heal":
			return medkits > 0
	return phase == Phase.DAY


func can_place(cell: Vector2i) -> bool:
	if not _in_map(cell) or _terrain_solid(cell) or _ground(cell) == Ground.CRATE:
		return false
	if structures.has(cell):
		var structure: Structure = structures[cell]
		return structure.hp < structure.max_hp
	var box := Rect2(Vector2(cell * TILE), Vector2(TILE, TILE))
	for zombie: Zombie in zombies:
		if box.grow(zombie.radius).has_point(zombie.pos):
			return false
	return true


func _try_build(kind: int, cell: Vector2i) -> void:
	selected = kind
	if not _in_map(cell) or _center(cell).distance_to(player) > REACH:
		_say("Too far away to build there")
		return
	if structures.has(cell):
		var structure: Structure = structures[cell]
		if structure.hp >= structure.max_hp:
			_say("Already built")
		elif wood < REPAIR_WOOD:
			_say("Need %d wood to repair" % REPAIR_WOOD)
		else:
			wood -= REPAIR_WOOD
			structure.hp = structure.max_hp
			_float(_center(cell), "repaired", Color("#9ec7a4"))
		return
	if not can_place(cell):
		_say("Something is in the way")
		return
	if not can_afford("wall" if kind == Build.WALL else "turret"):
		_say("Need %d wood" % WALL_WOOD if kind == Build.WALL else "Need %d wood + %d scrap" % [TURRET_WOOD, TURRET_SCRAP])
		return
	if kind == Build.WALL:
		wood -= WALL_WOOD
		structures[cell] = Structure.new(Build.WALL, WALL_HP)
	else:
		wood -= TURRET_WOOD
		scrap -= TURRET_SCRAP
		structures[cell] = Structure.new(Build.TURRET, TURRET_HP)
	flow_dirty = true


func _press(action: String) -> void:
	match action:
		"wall":
			_try_build(Build.WALL, facing_cell())
		"turret":
			_try_build(Build.TURRET, facing_cell())
		"heal":
			_heal()
		"night":
			if phase == Phase.DAY:
				_start_night()


# =============================================================================
# Combat
# =============================================================================

func _update_structures(delta: float) -> void:
	for cell: Vector2i in structures:
		var structure: Structure = structures[cell]
		structure.flash = maxf(0.0, structure.flash - delta)
		if structure.kind != Build.TURRET:
			continue
		structure.cooldown = maxf(0.0, structure.cooldown - delta)
		var origin := _center(cell)
		var target := _nearest_zombie(origin, TURRET_RANGE)
		if target:
			structure.aim = origin.direction_to(target.pos)
			if structure.cooldown == 0.0:
				structure.cooldown = TURRET_COOLDOWN
				_shoot(origin + structure.aim * 13.0, target, 1.0)


func _nearest_zombie(origin: Vector2, max_range: float) -> Zombie:
	var best: Zombie = null
	var best_distance := max_range
	for zombie: Zombie in zombies:
		var distance := origin.distance_to(zombie.pos)
		if zombie.hp > 0.0 and distance < best_distance:
			best = zombie
			best_distance = distance
	return best


func _shoot(from: Vector2, zombie: Zombie, damage: float) -> void:
	tracers.append({"from": from, "to": zombie.pos, "life": 0.08})
	zombie.hp -= damage
	zombie.hurt = 0.12


func _update_zombie(zombie: Zombie, delta: float) -> void:
	zombie.attack_cd = maxf(0.0, zombie.attack_cd - delta)
	zombie.hurt = maxf(0.0, zombie.hurt - delta)
	if zombie.hp <= 0.0 or phase == Phase.LOST:
		return

	var to_player := zombie.pos.distance_to(player)
	if to_player < zombie.radius + PLAYER_RADIUS + 3.0:
		zombie.facing = zombie.pos.direction_to(player)
		if zombie.attack_cd == 0.0:
			zombie.attack_cd = 0.9
			_hurt_player(2 if zombie.brute else 1)
		return

	var aggro := 90.0 if zombie.seek_core else 150.0
	if to_player < aggro and _clear_line(zombie.pos, player):
		_step_zombie(zombie, player, delta, 1.15)
		return

	if not zombie.seek_core:
		zombie.wander_time -= delta
		if zombie.wander_time <= 0.0 or zombie.pos.distance_to(zombie.wander_target) < 6.0:
			zombie.wander_time = rng.randf_range(2.0, 4.0)
			var offset := Vector2.from_angle(rng.randf() * TAU) * rng.randf_range(40.0, 120.0)
			zombie.wander_target = (zombie.pos + offset).clamp(WORLD.position + Vector2.ONE * 20, WORLD.end - Vector2.ONE * 20)
		_step_zombie(zombie, zombie.wander_target, delta, 0.5)
		return

	var next := _flow_next(_cell(zombie.pos))
	var contact := TILE * 0.5 + zombie.radius + 8.0
	if next == HEARTH and zombie.pos.distance_to(_center(HEARTH)) < contact:
		zombie.facing = zombie.pos.direction_to(_center(HEARTH))
		if zombie.attack_cd == 0.0:
			zombie.attack_cd = 1.0
			hearth_hp -= zombie.damage
			if hearth_hp <= 0.0:
				hearth_hp = 0.0
				phase = Phase.LOST
				lose_reason = "The hearth went out"
		return
	if structures.has(next) and zombie.pos.distance_to(_center(next)) < contact:
		zombie.facing = zombie.pos.direction_to(_center(next))
		if zombie.attack_cd == 0.0:
			zombie.attack_cd = 1.0
			var structure: Structure = structures[next]
			structure.hp -= zombie.damage
			structure.flash = 0.12
			if structure.hp <= 0.0:
				structures.erase(next)
				flow_dirty = true
				_float(_center(next), "broken!", Color("#e07a5f"))
		return
	_step_zombie(zombie, _center(next), delta, 1.0)


func _step_zombie(zombie: Zombie, target: Vector2, delta: float, speed_scale: float) -> void:
	var desired := (target - zombie.pos).limit_length(zombie.speed * speed_scale * delta)
	if zombie.unstick > 0.0:
		# Back toward the middle of the current tile to get off a corner.
		zombie.unstick -= delta
		desired = (_center(_cell(zombie.pos)) - zombie.pos).limit_length(zombie.speed * delta)
	if desired.length_squared() < 0.0001:
		return
	var previous := zombie.pos
	zombie.pos = _move(previous, desired, zombie.radius, false)
	var moved := zombie.pos.distance_to(previous)
	if moved > 0.01:
		zombie.facing = zombie.facing.slerp(previous.direction_to(zombie.pos), 0.2)
	zombie.stuck = zombie.stuck + delta if moved < desired.length() * 0.25 else 0.0
	if zombie.stuck > 0.5:
		zombie.stuck = 0.0
		zombie.unstick = 0.35


func _separate_zombies() -> void:
	for i in range(zombies.size()):
		var a := zombies[i]
		for j in range(i + 1, zombies.size()):
			var b := zombies[j]
			var offset := b.pos - a.pos
			var minimum := a.radius + b.radius
			var distance := offset.length()
			if distance >= minimum:
				continue
			var push := (offset / distance if distance > 0.01 else Vector2.RIGHT) * (minimum - distance) * 0.5
			a.pos = _move(a.pos, -push, a.radius, false)
			b.pos = _move(b.pos, push, b.radius, false)


func _update_effects(delta: float) -> void:
	for i in range(zombies.size() - 1, -1, -1):
		var zombie := zombies[i]
		if zombie.hp > 0.0:
			continue
		kills += 1
		if rng.randf() < (0.8 if zombie.brute else 0.25):
			var dropped := 3 if zombie.brute else 1
			scrap += dropped
			_float(zombie.pos, "+%d scrap" % dropped, Color("#bfc8cc"))
		zombies.remove_at(i)
	for i in range(tracers.size() - 1, -1, -1):
		tracers[i].life -= delta
		if tracers[i].life <= 0.0:
			tracers.remove_at(i)
	for i in range(floaters.size() - 1, -1, -1):
		floaters[i].life -= delta
		if floaters[i].life <= 0.0:
			floaters.remove_at(i)
	message_time = maxf(0.0, message_time - delta)


func _float(at: Vector2, text: String, color: Color) -> void:
	floaters.append({"pos": at, "text": text, "color": color, "life": 1.2})


func _say(text: String, duration := 2.2) -> void:
	message = text
	message_time = duration


# =============================================================================
# Camera & lighting
# =============================================================================

func _update_view(delta: float) -> void:
	var half := VIEW * 0.5
	cam_center = Vector2(
		clampf(player.x, half.x, WORLD.size.x - half.x),
		clampf(player.y, half.y, WORLD.size.y - half.y)
	)
	camera.position = cam_center

	var target_dark := 0.0
	if phase == Phase.NIGHT or (phase == Phase.LOST and night_mix > 0.5):
		target_dark = 0.86
	elif phase == Phase.DAY and day_left < DUSK:
		target_dark = 0.5 * (1.0 - day_left / DUSK)
	darkness = move_toward(darkness, target_dark, delta * 0.4)
	night_mix = move_toward(night_mix, 1.0 if phase == Phase.NIGHT else 0.0, delta * 0.4)

	var lights := PackedVector4Array()
	lights.resize(24)
	var count := 0
	var flicker := sin(clock * 9.0) * 6.0 + sin(clock * 23.0) * 3.0
	for light: Vector4 in [
		Vector4(player.x, player.y, 165.0, 1.0),
		Vector4(_center(HEARTH).x, _center(HEARTH).y, 215.0 + flicker, hearth_hp / HEARTH_MAX_HP * 0.4 + 0.6),
	]:
		lights[count] = _screen_light(light)
		count += 1
	for cell: Vector2i in structures:
		var structure: Structure = structures[cell]
		if structure.kind == Build.TURRET and count < 20:
			var at := _center(cell)
			lights[count] = _screen_light(Vector4(at.x, at.y, 90.0, 0.7))
			count += 1
	for tracer: Dictionary in tracers:
		if count >= 24:
			break
		var from: Vector2 = tracer.from
		lights[count] = _screen_light(Vector4(from.x, from.y, 60.0, 0.6))
		count += 1

	shade.set_shader_parameter("darkness", darkness)
	shade.set_shader_parameter("tint", Color(0.22, 0.09, 0.04).lerp(Color(0.015, 0.025, 0.07), night_mix))
	shade.set_shader_parameter("lights", lights)


func _screen_light(light: Vector4) -> Vector4:
	var at := to_screen(Vector2(light.x, light.y))
	return Vector4(at.x, at.y, light.z, light.w)


func to_screen(world_point: Vector2) -> Vector2:
	return world_point - cam_center + VIEW * 0.5


func _to_world(screen_point: Vector2) -> Vector2:
	return screen_point + cam_center - VIEW * 0.5


# =============================================================================
# Input
# =============================================================================

func _input(event: InputEvent) -> void:
	if phase == Phase.WON or phase == Phase.LOST:
		var tapped: bool = (event is InputEventScreenTouch and event.pressed) \
			or (event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT)
		if event.is_action_pressed("ui_accept") or (tapped and RETRY_BUTTON.has_point(event.position)):
			get_tree().reload_current_scene()
		return

	if event is InputEventKey and event.pressed and not event.echo:
		match event.physical_keycode:
			KEY_1, KEY_Q:
				_press("wall")
			KEY_2, KEY_E:
				_press("turret")
			KEY_SPACE:
				_try_build(selected, facing_cell())
			KEY_H:
				_press("heal")
			KEY_N:
				_press("night")
	elif event is InputEventScreenTouch:
		if event.pressed:
			var button := _button_at(event.position)
			if button != "":
				_press(button)
			elif event.position.x < JOYSTICK_ZONE and touch_index == -1:
				touch_index = event.index
				touch_origin = event.position
				touch_vector = Vector2.ZERO
			else:
				_try_build(selected, _cell(_to_world(event.position)))
		elif event.index == touch_index:
			_clear_touch()
	elif event is InputEventScreenDrag and event.index == touch_index:
		touch_vector = (event.position - touch_origin).limit_length(JOYSTICK_RADIUS)
	elif event is InputEventMouseButton and event.pressed:
		var button := _button_at(event.position)
		if button != "":
			_press(button)
		elif event.button_index == MOUSE_BUTTON_LEFT:
			_try_build(selected, _cell(_to_world(event.position)))
		elif event.button_index == MOUSE_BUTTON_RIGHT:
			_try_build(Build.TURRET, _cell(_to_world(event.position)))


func _button_at(point: Vector2) -> String:
	for action: String in BUTTONS:
		if BUTTONS[action].has_point(point) and (action != "night" or phase == Phase.DAY):
			return action
	return ""


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_clear_touch()


func _clear_touch() -> void:
	touch_index = -1
	touch_vector = Vector2.ZERO


# =============================================================================
# Drawing (world space; HUD lives in hud.gd)
# =============================================================================

func _draw() -> void:
	var view := Rect2(cam_center - VIEW * 0.5, VIEW).grow(48)
	draw_rect(WORLD.grow(600), Color("#1c2318"))
	draw_rect(WORLD, Color(0.25, 0.31, 0.20))
	for blotch: Dictionary in blotches:
		if view.grow(blotch.radius).has_point(blotch.pos):
			draw_circle(blotch.pos, blotch.radius, blotch.color)
	for tuft: Vector3 in tufts:
		var at := Vector2(tuft.x, tuft.y)
		if view.has_point(at):
			_draw_tuft(at, int(tuft.z))
	_draw_house_floor()

	var low := _cell(view.position)
	var high := _cell(view.end)
	for y in range(maxi(low.y, 0), mini(high.y + 1, MAP.y)):
		for x in range(maxi(low.x, 0), mini(high.x + 1, MAP.x)):
			var cell := Vector2i(x, y)
			match terrain[_index(cell)]:
				Ground.CRATE:
					_draw_crate(cell)
				Ground.ROCK:
					_draw_rock(cell)
				Ground.WRECK:
					_draw_wreck(cell)
				Ground.TREE:
					_draw_tree(cell)
			if structures.has(cell):
				_draw_structure(cell, structures[cell])
	_draw_hearth()

	if gather_cell.x >= 0:
		var ring_at := _center(gather_cell) + Vector2(0, -24)
		draw_arc(ring_at, 7.0, 0.0, TAU, 20, Color(0, 0, 0, 0.5), 3.0, true)
		draw_arc(ring_at, 7.0, -PI * 0.5, -PI * 0.5 + TAU * gather_progress / _gather_time(gather_cell), 20, Color("#f2d27a"), 3.0, true)
	if phase == Phase.DAY or phase == Phase.NIGHT:
		_draw_build_ghost()

	for zombie: Zombie in zombies:
		if view.has_point(zombie.pos):
			_draw_zombie(zombie)
	if hurt_timer == 0.0 or int(hurt_timer * 14.0) % 2 == 0:
		_draw_player()

	for tracer: Dictionary in tracers:
		draw_line(tracer.from, tracer.to, Color(1.0, 0.88, 0.55, tracer.life / 0.08), 2.0, true)
		draw_circle(tracer.from, 3.5, Color(1.0, 0.85, 0.45, 0.8), true, -1.0, true)
	var font := ThemeDB.fallback_font
	for floater: Dictionary in floaters:
		var life: float = floater.life
		var at: Vector2 = floater.pos + Vector2(0, -28 - (1.2 - life) * 22.0)
		var width := font.get_string_size(floater.text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
		var color: Color = floater.color
		color.a = clampf(life * 2.0, 0.0, 1.0)
		draw_string(font, at + Vector2(-width * 0.5 + 1, 1), floater.text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color(0, 0, 0, color.a * 0.7))
		draw_string(font, at - Vector2(width * 0.5, 0), floater.text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, color)


func _draw_tuft(at: Vector2, kind: int) -> void:
	match kind:
		0, 1:
			var color := Color(0.33, 0.42, 0.24) if kind == 0 else Color(0.20, 0.27, 0.16)
			draw_line(at, at + Vector2(-3, -6), color, 1.5)
			draw_line(at, at + Vector2(0, -8), color, 1.5)
			draw_line(at, at + Vector2(3, -6), color, 1.5)
		2:
			draw_circle(at, 1.8, Color(0.82, 0.78, 0.52, 0.7))
		_:
			draw_circle(at, 3.0, Color(0.31, 0.30, 0.27, 0.6))


func _draw_house_floor() -> void:
	var floor_rect := Rect2(Vector2(HOUSE.position * TILE), Vector2(HOUSE.size * TILE))
	draw_rect(floor_rect.grow(26), Color(0.33, 0.28, 0.20, 0.55))
	draw_rect(floor_rect.grow(12), Color(0.36, 0.30, 0.21, 0.7))
	draw_rect(floor_rect, Color("#5a4330"))
	for y in range(int(floor_rect.position.y) + 8, int(floor_rect.end.y), 12):
		draw_line(Vector2(floor_rect.position.x, y), Vector2(floor_rect.end.x, y), Color("#4a3626"), 1.0)
		var seam := floor_rect.position.x + float((y * 37) % 90) + 20.0
		while seam < floor_rect.end.x:
			draw_line(Vector2(seam, y - 12), Vector2(seam, y), Color("#4a3626"), 1.0)
			seam += 90.0
	for door: Vector2i in DOORS:
		if not structures.has(door):
			draw_rect(Rect2(Vector2(door * TILE), Vector2(TILE, TILE)).grow(-3), Color(0.85, 0.35, 0.25, 0.18 + 0.1 * sin(clock * 4.0)))


func _draw_tree(cell: Vector2i) -> void:
	var h := _hash(cell)
	var at := _center(cell) + Vector2(h % 5 - 2, (h / 5) % 5 - 2)
	var size := 0.85 + float(yields[_index(cell)]) * 0.05
	draw_circle(at + Vector2(6, 8), 17.0 * size, Color(0.0, 0.0, 0.0, 0.28), true, -1.0, true)
	draw_circle(at, 17.0 * size, Color("#203520"), true, -1.0, true)
	draw_circle(at + Vector2(-3, -3), 12.5 * size, Color("#2c4a27"), true, -1.0, true)
	draw_circle(at + Vector2(4, -6), 7.0 * size, Color("#365a2d"), true, -1.0, true)
	draw_circle(at + Vector2(-6, -7), 5.0 * size, Color("#44693a"), true, -1.0, true)


func _draw_rock(cell: Vector2i) -> void:
	var h := _hash(cell)
	var at := _center(cell) + Vector2(h % 7 - 3, (h / 7) % 5 - 2)
	draw_circle(at + Vector2(4, 5), 13.0, Color(0, 0, 0, 0.3), true, -1.0, true)
	draw_circle(at, 13.0, Color("#5f605a"), true, -1.0, true)
	draw_circle(at + Vector2(6, 3), 8.0, Color("#56574f"), true, -1.0, true)
	draw_circle(at + Vector2(-3, -4), 8.0, Color("#7a7b72"), true, -1.0, true)
	draw_circle(at + Vector2(-5, -6), 3.0, Color("#8e8f85"), true, -1.0, true)


func _draw_wreck(cell: Vector2i) -> void:
	var h := _hash(cell)
	var angle := float(h % 4) * PI * 0.5 + float(h % 9 - 4) * 0.06
	var body := Color("#7a4a32") if h % 3 != 0 else Color("#4f5d63")
	draw_set_transform(_center(cell) + Vector2(3, 4), angle)
	draw_rect(Rect2(-15, -10, 30, 20), Color(0, 0, 0, 0.3))
	draw_set_transform(_center(cell), angle)
	draw_rect(Rect2(-15, -10, 30, 20), body)
	draw_rect(Rect2(-15, -10, 30, 20), body.darkened(0.4), false, 1.5)
	draw_rect(Rect2(-7, -8, 6, 16), Color("#1f2426"))
	draw_rect(Rect2(5, -8, 4, 16), Color("#2a3033"))
	draw_circle(Vector2(-12, 6), 2.0, Color("#3b2418"))
	draw_set_transform(Vector2.ZERO)
	if yields[_index(cell)] > 0:
		draw_circle(_center(cell) + Vector2(10, -9), 2.0, Color(0.85, 0.88, 0.9, 0.6 + 0.3 * sin(clock * 3.0 + h)))


func _draw_crate(cell: Vector2i) -> void:
	var at := _center(cell)
	var bob := sin(clock * 3.0 + _hash(cell)) * 1.5
	var box := Rect2(at - Vector2(9, 9 + bob), Vector2(18, 18))
	draw_rect(Rect2(at - Vector2(7, 5), Vector2(18, 16)), Color(0, 0, 0, 0.3))
	draw_rect(box, Color("#9a6c3b"))
	draw_rect(box, Color("#5a3b1e"), false, 2.0)
	draw_line(box.position, box.end, Color("#5a3b1e"), 2.0)
	draw_line(Vector2(box.end.x, box.position.y), Vector2(box.position.x, box.end.y), Color("#5a3b1e"), 2.0)
	draw_circle(at + Vector2(0, -18 - bob), 2.0, Color(1.0, 0.85, 0.4, 0.5 + 0.4 * sin(clock * 5.0)))


func _draw_structure(cell: Vector2i, structure: Structure) -> void:
	var box := Rect2(Vector2(cell * TILE), Vector2(TILE, TILE))
	match structure.kind:
		Build.HOUSE:
			draw_rect(Rect2(box.position + Vector2(3, 5), box.size), Color(0, 0, 0, 0.3))
			draw_rect(box, Color("#6f6a60"))
			for row in range(4):
				var y := box.position.y + row * 8
				draw_line(Vector2(box.position.x, y), Vector2(box.end.x, y), Color("#4f4b44"), 1.0)
				var shift := 8.0 if row % 2 == 0 else 0.0
				for x in range(int(box.position.x + shift), int(box.end.x), 16):
					draw_line(Vector2(x, y), Vector2(x, y + 8), Color("#4f4b44"), 1.0)
			draw_rect(box, Color("#3e3b35"), false, 2.0)
		Build.WALL:
			var inner := box.grow(-2)
			draw_rect(Rect2(inner.position + Vector2(3, 5), inner.size), Color(0, 0, 0, 0.3))
			draw_rect(inner, Color("#80592f"))
			for x in range(int(inner.position.x) + 7, int(inner.end.x), 7):
				draw_line(Vector2(x, inner.position.y), Vector2(x, inner.end.y), Color("#5d3f20"), 1.5)
			draw_line(inner.position + Vector2(0, 8), Vector2(inner.end.x, inner.position.y + 8), Color("#4b3219"), 2.0)
			draw_line(Vector2(inner.position.x, inner.end.y - 8), inner.end - Vector2(0, 8), Color("#4b3219"), 2.0)
			draw_rect(inner, Color("#3f2a15"), false, 2.0)
		Build.TURRET:
			var at := box.get_center()
			draw_rect(Rect2(box.position + Vector2(5, 7), box.size - Vector2(6, 6)), Color(0, 0, 0, 0.3))
			draw_rect(box.grow(-3), Color("#3a3f3d"))
			draw_rect(box.grow(-3), Color("#22262a"), false, 2.0)
			draw_circle(at, 9.0, Color("#5c6466"), true, -1.0, true)
			draw_line(at, at + structure.aim * 15.0, Color("#1c1f21"), 4.0, true)
			draw_circle(at, 3.0, Color("#e0a952") if structure.cooldown > TURRET_COOLDOWN * 0.6 else Color("#7fb3b8"), true, -1.0, true)
	var damage := 1.0 - structure.hp / structure.max_hp
	if damage > 0.0:
		draw_rect(box.grow(-2), Color(0.1, 0.0, 0.0, damage * 0.45))
		draw_rect(Rect2(box.position + Vector2(3, -6), Vector2(TILE - 6, 3)), Color(0, 0, 0, 0.6))
		draw_rect(Rect2(box.position + Vector2(3, -6), Vector2((TILE - 6) * (1.0 - damage), 3)), Color("#d9a866"))
	if structure.flash > 0.0:
		draw_rect(box, Color(1, 0.6, 0.5, 0.35))


func _draw_hearth() -> void:
	var at := _center(HEARTH)
	draw_circle(at + Vector2(2, 4), 16.0, Color(0, 0, 0, 0.35), true, -1.0, true)
	for i in range(8):
		draw_circle(at + Vector2.from_angle(i * TAU / 8.0) * 12.0, 5.0, Color("#6b665c") if i % 2 == 0 else Color("#58544c"), true, -1.0, true)
	var strength := hearth_hp / HEARTH_MAX_HP
	var flicker := sin(clock * 11.0) * 1.2 + sin(clock * 17.0) * 0.8
	draw_circle(at, 9.0, Color("#2b1d14"), true, -1.0, true)
	draw_circle(at, (5.0 + 3.0 * strength) + flicker, Color(0.9, 0.35, 0.10, 0.95), true, -1.0, true)
	draw_circle(at + Vector2(0, -1), (3.0 + 2.0 * strength) + flicker * 0.6, Color(1.0, 0.75, 0.30), true, -1.0, true)
	draw_circle(at + Vector2(0, -2), 1.5 + strength, Color(1.0, 0.95, 0.75), true, -1.0, true)
	if strength < 1.0:
		draw_rect(Rect2(at + Vector2(-16, -26), Vector2(32, 4)), Color(0, 0, 0, 0.6))
		draw_rect(Rect2(at + Vector2(-16, -26), Vector2(32 * strength, 4)), Color("#e0a952"))


func _draw_build_ghost() -> void:
	var cell := facing_cell()
	var box := Rect2(Vector2(cell * TILE), Vector2(TILE, TILE)).grow(-1)
	var ok := can_place(cell) and (structures.has(cell) or can_afford("wall" if selected == Build.WALL else "turret"))
	var color := Color(0.62, 0.85, 0.65, 0.55) if ok else Color(0.9, 0.4, 0.3, 0.45)
	draw_rect(box, Color(color, 0.12))
	draw_rect(box, color, false, 1.5)


func _draw_zombie(zombie: Zombie) -> void:
	var angle := zombie.facing.angle()
	var swing := sin(clock * (7.0 if zombie.seek_core else 5.0) + zombie.sway) * 0.25
	var skin := Color("#8b9a6c") if not zombie.brute else Color("#7d8a5c")
	var cloth := Color("#54604a") if not zombie.brute else Color("#4a4f3c")
	if zombie.hurt > 0.0:
		skin = Color("#f0d0c0")
		cloth = Color("#d08070")
	var r := zombie.radius
	draw_circle(zombie.pos + Vector2(3, 4), r, Color(0, 0, 0, 0.3), true, -1.0, true)
	draw_set_transform(zombie.pos, angle + swing * 0.3)
	draw_line(Vector2(0, -r * 0.7), Vector2(r * 1.4, -r * 0.6 + swing * 6.0), skin, r * 0.35, true)
	draw_line(Vector2(0, r * 0.7), Vector2(r * 1.4, r * 0.6 - swing * 6.0), skin, r * 0.35, true)
	draw_circle(Vector2.ZERO, r, cloth, true, -1.0, true)
	draw_circle(Vector2(r * 0.25, 0), r * 0.58, skin, true, -1.0, true)
	draw_circle(Vector2(r * 0.55, -r * 0.2), 1.3, Color("#c8442e"))
	draw_circle(Vector2(r * 0.55, r * 0.2), 1.3, Color("#c8442e"))
	draw_set_transform(Vector2.ZERO)
	if zombie.hp < zombie.max_hp:
		var width := r * 2.2
		draw_rect(Rect2(zombie.pos + Vector2(-width * 0.5, -r - 8), Vector2(width, 3)), Color(0, 0, 0, 0.6))
		draw_rect(Rect2(zombie.pos + Vector2(-width * 0.5, -r - 8), Vector2(width * zombie.hp / zombie.max_hp, 3)), Color("#c9644f"))


func _draw_player() -> void:
	var angle := aim.angle()
	draw_circle(player + Vector2(3, 4), PLAYER_RADIUS, Color(0, 0, 0, 0.32), true, -1.0, true)
	draw_set_transform(player, angle)
	draw_rect(Rect2(-13, -6, 7, 12), Color("#6a4b2c"))
	draw_line(Vector2(4, 4), Vector2(17, 4), Color("#1d1f20"), 3.5, true)
	draw_circle(Vector2.ZERO, PLAYER_RADIUS, Color("#2e6276"), true, -1.0, true)
	draw_circle(Vector2(1, 0), 5.8, Color("#d9b48a"), true, -1.0, true)
	draw_arc(Vector2(1, 0), 5.8, PI * 0.55, PI * 1.45, 8, Color("#3a2a1c"), 3.0, true)
	draw_set_transform(Vector2.ZERO)
